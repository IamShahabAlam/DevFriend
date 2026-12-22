/// Postman connection, pull sync and confirmed publishing. The only place that talks to a [PostmanTransport].
///
/// - Connecting (API key or browser sign-in) always ends in the same pull: the account is identified, its
///   workspaces are discovered, the remembered (or only) selection is imported.
/// - A sync only ever reads. It never turns into a push, keeps every local change and drafts, and marks
///   conflicts and remote deletions instead of overwriting or erasing anything.
/// - A publish writes exactly one request, once, for a [PublishApproval] the user just gave. Nothing is
///   retried automatically, and an ambiguous outcome is checked before another confirmed attempt is offered.
library;

import 'dart:async';
import 'dart:isolate';

import 'package:get/get.dart';

import '../../providers/platform/auth_browser.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../repositories/api_lab/api_workspace.dart';
import '../../repositories/api_lab/postman_store.dart';
import '../../providers/api_lab/mcp_client.dart';
import '../../providers/api_lab/mcp_oauth.dart';
import '../../providers/api_lab/postman_client.dart';
import '../../providers/api_lab/postman_mcp.dart';
import '../../../domain/api_lab/import_types.dart';
import '../../../domain/api_lab/model.dart';
import '../../../domain/api_lab/postman.dart';
import '../../../domain/api_lab/postman_cloud.dart';

typedef RestTransportFactory = PostmanTransport Function(String apiKey, PostmanRegion region);
typedef McpTransportFactory = PostmanTransport Function(Uri endpoint, Future<String?> Function() token, PostmanRegion region);

enum PostmanPhase { idle, connecting, syncing, publishing, disconnecting }

/// A connection attempt that did not connect (nothing was stored).
class PostmanConnectException implements Exception {
  PostmanConnectException(this.message, {this.offerApiKey = false, this.cancelled = false});
  final String message;

  /// The browser route is not usable here; the API key route may be.
  final bool offerApiKey;
  final bool cancelled;
  @override
  String toString() => message;
}

/// Outcome of connecting: the workspaces found and whether the user must choose some.
class ConnectOutcome {
  const ConnectOutcome({required this.account, required this.workspaces, required this.needsSelection, this.note});
  final PostmanAccount account;
  final List<RemoteWorkspace> workspaces;
  final bool needsSelection;
  final String? note;
}

/// Where a request that is not linked yet would be created.
class PublishDestination {
  const PublishDestination({required this.collectionId, this.folderId});

  /// Local ids of a collection (and folder) linked to the connected account.
  final String collectionId;
  final String? folderId;
}

enum PublishCheckKind { ready, conflict, remoteDeleted, unavailable, needsDestination }

/// Everything the final confirmation shows, plus the one-shot approval it would authorise.
class PublishReview {
  PublishReview({
    required this.account,
    required this.workspaceId,
    required this.workspaceName,
    required this.collectionName,
    required this.folderName,
    required this.requestName,
    required this.plan,
    required this.draft,
    required this.approval,
    required this.link,
    required this.destination,
  });
  final PostmanAccount account;
  final String workspaceId;
  final String workspaceName;
  final String collectionName;

  /// null = collection root.
  final String? folderName;
  final String requestName;
  final PublishPlan plan;

  /// Frozen copy of the request as reviewed (hydrated). The write sends this, never a later edit.
  final ApiRequest draft;
  final PublishApproval approval;

  /// Link of the request after the write (remote id filled in for a create once Postman answers).
  final CloudLink link;
  final PublishDestination destination;

  bool get isCreate => approval.isCreate;
  String get actionLabel => isCreate ? 'Create as new request' : 'Update the linked request';
}

class PublishCheck {
  const PublishCheck(this.kind, {this.review, this.message, this.rows = const []});
  final PublishCheckKind kind;
  final PublishReview? review;
  final String? message;

  /// Three-way rows for a conflict.
  final List<ThreeWayRow> rows;
}

class PublishResult {
  const PublishResult({required this.ok, required this.message, this.saved, this.ambiguous = false, this.conflict = false, this.warning});
  final bool ok;
  final String message;
  final ApiRequest? saved;

  /// Postman's answer was lost; the remote state was checked and the outcome is still unknown.
  final bool ambiguous;
  final bool conflict;

  /// The save succeeded but Postman stored some fields differently than sent.
  final String? warning;
}

class _SyncAbort implements Exception {
  _SyncAbort(this.message);
  final String message;
}

/// Holds the browser-session credentials for one transport and refreshes them when they expire.
class _McpSession {
  _McpSession(this.creds);
  McpCredentials creds;
  Future<void>? _refreshing;
}

class PostmanService extends GetxService {
  PostmanService({PostmanStore? store, AuthBrowser? browser, RestTransportFactory? rest, McpTransportFactory? mcp, McpOAuth? oauth, this.parallelism = 3})
      : store = store ?? PostmanStore(),
        _browser = browser ?? const ChannelAuthBrowser(),
        _rest = rest ?? ((key, region) => RestPostmanTransport(apiKey: key, region: region)),
        _mcp = mcp ?? ((endpoint, token, region) => McpPostmanTransport(client: McpHttpClient(endpoint: endpoint, token: token), region: region)),
        _oauthOverride = oauth;

  static PostmanService get to => Get.find();

  final PostmanStore store;
  final AuthBrowser _browser;
  final RestTransportFactory _rest;
  final McpTransportFactory _mcp;
  final McpOAuth? _oauthOverride;
  late final McpOAuth _oauth = _oauthOverride ?? McpOAuth(browser: _browser);

  /// Maximum resources downloaded at the same time.
  final int parallelism;

  ApiWorkspace get _ws => ApiWorkspace.to;

  final account = Rxn<PostmanAccount>();
  final phase = PostmanPhase.idle.obs;
  final progress = RxnDouble();
  final progressText = ''.obs;
  final summary = Rxn<SyncSummary>();
  final workspaces = <RemoteWorkspace>[].obs;
  final capsNote = RxnString();
  final error = RxnString();

  /// The session expired or was revoked: the user must reconnect.
  final needsReconnect = false.obs;

  /// Postman data writes issued by this service (update/create request calls), for audits and tests.
  int dataMutations = 0;

  PostmanTransport? _transport;
  Future<SyncSummary>? _syncing;
  bool _cancelled = false;
  bool _publishing = false;
  Future<void>? _restoring;

  bool get connected => account.value?.connected ?? false;
  bool get syncing => _syncing != null;
  RateLimitInfo? get rateLimit => _transport?.rateLimit;
  TransportCaps? get caps => _transport?.caps;

  /// Loads the connected account (if any). No network call is made. Called by the API Lab screens when they
  /// open (not at app start, so the API Lab data is only loaded when the module is used).
  Future<void> restore() => _restoring ??= _restore();

  Future<void> _restore() async {
    try {
      await _ws.ensureLoaded();
      final all = await store.accounts();
      final active = all.where((a) => a.connected).toList()..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      final a = active.firstOrNull;
      account.value = a;
      if (a != null) {
        workspaces.assignAll([for (final id in a.selectedWorkspaces) RemoteWorkspace(id: id, name: a.workspaceName(id))]);
        if (a.lastSummary != null) summary.value = SyncSummary.fromJson(a.lastSummary);
        if (_ws.cloudAccountId.value != a.userId) await _ws.cloudAccountId.save(a.userId);
      } else if (_ws.cloudAccountId.value.isNotEmpty) {
        await _ws.cloudAccountId.save('');
      }
    } catch (e) {
      Logger.logs('Postman restore failed: ${e.runtimeType}');
    }
  }

  // ───────────────────────────────────────────────────────── connect

  /// Validates [apiKey] with `GET /me` on the documented origin of [region], then pulls.
  Future<ConnectOutcome> connectWithKey(String apiKey, {PostmanRegion region = PostmanRegion.us}) async {
    final key = apiKey.trim();
    if (key.isEmpty) throw PostmanConnectException('Paste your Postman API key first.');
    if (key.contains(RegExp(r'\s'))) throw PostmanConnectException('The API key contains spaces or line breaks. Copy it again from Postman.');
    await restore();
    _guardIdle();
    phase.value = PostmanPhase.connecting;
    error.value = null;
    final t = _rest(key, region);
    try {
      final RemoteUser me;
      try {
        me = await t.me();
      } on PostmanApiException catch (e) {
        if (e.kind == PostmanErrorKind.unauthorized) throw PostmanConnectException('Postman rejected this API key. Check that it is complete and not expired or revoked.');
        if (e.kind == PostmanErrorKind.forbidden) throw PostmanConnectException('This API key may not read the account (${e.message}).');
        throw PostmanConnectException(e.message);
      }
      final acc = await _accountFor(me, ConnectionMethod.apiKey, region);
      return await _activate(acc, t, {'type': 'apiKey', 'key': key});
    } catch (e) {
      await t.close();
      rethrow;
    } finally {
      if (phase.value == PostmanPhase.connecting) phase.value = PostmanPhase.idle;
    }
  }

  /// Signs in through the system browser (US remote MCP server), checks the advertised tools, then pulls.
  Future<ConnectOutcome> connectWithBrowser() async {
    const region = PostmanRegion.us;
    await restore();
    _guardIdle();
    phase.value = PostmanPhase.connecting;
    error.value = null;
    PostmanTransport? t;
    try {
      final previous = (await store.accounts()).where((a) => a.method == ConnectionMethod.browser).toList();
      String? clientId;
      for (final a in previous) {
        final c = await store.readCredential(a);
        if (c?['type'] == 'oauth' && c?['clientId'] is String) clientId = c!['clientId'] as String;
      }
      final McpCredentials creds;
      try {
        creds = await _oauth.signIn(Uri.parse(region.mcpUrl), clientId: clientId);
      } on McpAuthException catch (e) {
        throw PostmanConnectException(
          e.message,
          cancelled: e.kind == McpAuthFailure.cancelled,
          offerApiKey: const {McpAuthFailure.unsupported, McpAuthFailure.redirectRejected, McpAuthFailure.invalidResponse}.contains(e.kind),
        );
      }
      final session = _McpSession(creds);
      t = _mcp(Uri.parse(region.mcpUrl), () => _token(session), region);
      try {
        await t.open();
      } on McpAuthRequired catch (e) {
        throw PostmanConnectException('Postman did not accept the sign-in ($e). Use an API key instead.', offerApiKey: true);
      } on PostmanApiException catch (e) {
        throw PostmanConnectException('The Postman MCP server could not be used: ${e.message}', offerApiKey: true);
      }
      const core = [PostmanMcpTools.me, PostmanMcpTools.workspaces, PostmanMcpTools.collections, PostmanMcpTools.collection];
      final missing = t.caps.missingReads.where(core.contains).toList();
      if (missing.isNotEmpty) {
        throw PostmanConnectException('Signed in, but the Postman MCP server does not offer what is needed to read your data (${missing.join(', ')}). Use an API key instead.', offerApiKey: true);
      }
      final RemoteUser me;
      try {
        me = await t.me();
      } on PostmanApiException catch (e) {
        throw PostmanConnectException('Signed in, but the account could not be read: ${e.message}', offerApiKey: true);
      }
      final acc = await _accountFor(me, ConnectionMethod.browser, region);
      return await _activate(acc, t, creds.toJson());
    } catch (e) {
      await t?.close();
      rethrow;
    } finally {
      if (phase.value == PostmanPhase.connecting) phase.value = PostmanPhase.idle;
    }
  }

  void _guardIdle() {
    if (phase.value == PostmanPhase.publishing) throw PostmanConnectException('Wait until the save to Postman has finished.');
    if (phase.value == PostmanPhase.connecting) throw PostmanConnectException('A connection is already being set up.');
  }

  Future<PostmanAccount> _accountFor(RemoteUser me, ConnectionMethod method, PostmanRegion region) async {
    final acc = await store.byUser(me.id, region) ?? PostmanAccount(userId: me.id, region: region);
    acc
      ..applyUser(me)
      ..method = method
      ..region = region;
    return acc;
  }

  Future<ConnectOutcome> _activate(PostmanAccount acc, PostmanTransport t, Map<String, dynamic> credential) async {
    // One connection at a time: another account's credentials are removed (its cache stays, hidden).
    for (final other in await store.accounts()) {
      if (other.id != acc.id && other.connected) {
        await store.deleteCredential(other);
        await store.save(other);
      }
    }
    await _closeTransport();
    await store.writeCredential(acc, credential);
    await store.save(acc);
    _transport = t;
    account.value = acc;
    needsReconnect.value = false;
    capsNote.value = t.caps.note;
    await _ws.cloudAccountId.save(acc.userId);

    // The sign-in itself succeeded and is kept: a failed workspace read is reported and can be retried from
    // "Choose workspaces" instead of leaving a connection that has nothing selected and nothing to sync.
    final List<RemoteWorkspace> found;
    try {
      found = await _guard(() => t.workspaces());
    } on PostmanApiException catch (e) {
      Logger.logs('Postman workspace list failed after connect: ${e.kind.name}');
      final retry = acc.selectedWorkspaces.isNotEmpty;
      error.value = 'Connected, but the workspace list could not be read: ${e.message}'
          '${retry ? '' : ' Tap "Choose workspaces" to try again.'}';
      if (retry) unawaited(sync().then((_) {}, onError: (Object e) => Logger.logs('Postman sync after connect failed: ${e.runtimeType}')));
      return ConnectOutcome(account: acc, workspaces: const [], needsSelection: false, note: error.value);
    }
    workspaces.assignAll(found);
    acc.workspaceNames = {for (final w in found) w.id: w.name};
    final ids = {for (final w in found) w.id};
    final remembered = acc.selectedWorkspaces.where(ids.contains).toList();
    if (remembered.isEmpty && found.length == 1) remembered.add(found.single.id);
    acc.selectedWorkspaces = remembered;
    await store.save(acc);
    account.refresh();
    final needs = remembered.isEmpty && found.isNotEmpty;
    if (!needs && found.isNotEmpty) unawaited(sync().then((_) {}, onError: (Object e) => Logger.logs('Postman sync after connect failed: ${e.runtimeType}')));
    return ConnectOutcome(
      account: acc,
      workspaces: found,
      needsSelection: needs,
      note: found.isEmpty ? 'This account has no workspaces that the connection can read.' : t.caps.note,
    );
  }

  /// Remembers the workspaces of the connected account and pulls them.
  Future<SyncSummary?> selectWorkspaces(List<String> ids) async {
    final acc = account.value;
    if (acc == null) return null;
    acc.selectedWorkspaces = [...ids];
    for (final w in workspaces) {
      acc.workspaceNames[w.id] = w.name;
    }
    await store.save(acc);
    account.refresh();
    if (ids.isEmpty) return null;
    return sync();
  }

  /// Reads the workspace list again (for changing the selection).
  Future<List<RemoteWorkspace>> discoverWorkspaces() async {
    final t = await _ensureTransport();
    final found = await _guard(() => t.workspaces());
    workspaces.assignAll(found);
    if (!syncing) error.value = null;
    final acc = account.value!;
    for (final w in found) {
      acc.workspaceNames[w.id] = w.name;
    }
    await store.save(acc);
    return found;
  }

  Future<String?> _token(_McpSession s) async {
    if (!s.creds.expired) return s.creds.accessToken;
    await (s._refreshing ??= _refresh(s).whenComplete(() => s._refreshing = null));
    return s.creds.accessToken;
  }

  Future<void> _refresh(_McpSession s) async {
    try {
      s.creds = await _oauth.refresh(s.creds);
      final acc = account.value;
      if (acc != null && acc.connected) await store.writeCredential(acc, s.creds.toJson());
    } on McpAuthException catch (e) {
      needsReconnect.value = true;
      throw PostmanApiException(PostmanErrorKind.unauthorized, e.kind == McpAuthFailure.expired ? 'The Postman sign-in has expired. Sign in again.' : e.message);
    }
  }

  Future<PostmanTransport> _ensureTransport() async {
    final existing = _transport;
    if (existing != null) return existing;
    await restore();
    final acc = account.value;
    if (acc == null || !acc.connected) throw PostmanApiException(PostmanErrorKind.unauthorized, 'Connect to Postman first.');
    final cred = await store.readCredential(acc);
    if (cred == null) {
      needsReconnect.value = true;
      throw PostmanApiException(PostmanErrorKind.unauthorized, 'The Postman credentials are no longer on this phone. Connect again.');
    }
    final PostmanTransport t;
    if (cred['type'] == 'apiKey') {
      t = _rest(str(cred['key']), acc.region);
    } else {
      final s = _McpSession(McpCredentials.fromJson(cred));
      t = _mcp(Uri.parse(acc.region.mcpUrl), () => _token(s), acc.region);
    }
    _transport = t;
    return t;
  }

  /// Maps an expired browser session to one clear error and flags the reconnect.
  Future<T> _guard<T>(Future<T> Function() op) async {
    try {
      return await op();
    } on McpAuthRequired catch (e) {
      needsReconnect.value = true;
      throw PostmanApiException(PostmanErrorKind.unauthorized, e.insufficientScope ? 'Postman needs additional permission for this. Sign in again.' : 'The Postman sign-in has expired. Sign in again.');
    } on PostmanApiException catch (e) {
      if (e.kind == PostmanErrorKind.unauthorized) needsReconnect.value = true;
      rethrow;
    }
  }

  // ───────────────────────────────────────────────────────── sync

  /// Pulls the selected workspaces. Overlapping calls share one run. [retryFailedOnly] re-reads only the
  /// resources that failed in the last run.
  Future<SyncSummary> sync({bool retryFailedOnly = false}) {
    final running = _syncing;
    if (running != null) return running;
    final f = _syncing = _sync(retryFailedOnly: retryFailedOnly).whenComplete(() => _syncing = null);
    return f;
  }

  Future<void> cancelSync() async {
    if (_syncing == null) return;
    _cancelled = true;
    try {
      await _syncing;
    } catch (_) {}
  }

  void _check() {
    if (_cancelled) throw _SyncAbort('Sync was cancelled. The last complete copy of each item was kept.');
  }

  Future<SyncSummary> _sync({required bool retryFailedOnly}) async {
    final acc = account.value;
    final s = SyncSummary();
    if (acc == null || !acc.connected) {
      s
        ..notes.add('Connect to Postman to sync.')
        ..finishedAt = nowIso();
      return s;
    }
    _cancelled = false;
    phase.value = PostmanPhase.syncing;
    progress.value = null;
    progressText.value = 'Connecting to Postman…';
    error.value = null;
    final previous = summary.value;
    try {
      await _ws.ensureLoaded();
      final t = await _ensureTransport();
      await _guard(() => t.open());
      capsNote.value = t.caps.note;
      final me = await _guard(() => t.me());
      if (me.id != acc.userId) {
        throw _SyncAbort('These credentials belong to another Postman account (${me.display}). Nothing was linked; reconnect with the account you used before.');
      }
      if (retryFailedOnly && previous != null) {
        await _retryFailures(t, acc, previous, s);
      } else {
        final ids = acc.selectedWorkspaces;
        for (var i = 0; i < ids.length; i++) {
          _check();
          await _syncWorkspace(t, acc, ids[i], s, i, ids.length);
        }
        if (ids.isEmpty) s.notes.add('No workspace is selected.');
      }
    } on _SyncAbort catch (e) {
      s.cancelled = _cancelled;
      if (!_cancelled) {
        error.value = e.message;
        s.failures.add(SyncFailure(kind: 'connection', name: 'Postman', reason: e.message, retryable: false));
      }
      s.notes.add(e.message);
    } on PostmanApiException catch (e) {
      error.value = e.message;
      s.failures.add(SyncFailure(kind: 'connection', name: 'Postman', reason: e.message, retryable: e.retryable));
    } catch (e) {
      Logger.logs('Postman sync failed: ${e.runtimeType}');
      error.value = 'The sync stopped unexpectedly. The last complete copy of each item was kept.';
      s.failures.add(SyncFailure(kind: 'connection', name: 'Postman', reason: 'Unexpected error (${e.runtimeType})'));
    } finally {
      s.finishedAt = nowIso();
      acc.lastAttemptAt = s.finishedAt;
      if (s.ok) acc.lastSyncAt = s.finishedAt;
      acc.lastSummary = s.toJson();
      try {
        await store.save(acc);
      } catch (e) {
        Logger.logs('Postman account save failed: ${e.runtimeType}');
      }
      summary.value = s;
      account.refresh();
      phase.value = PostmanPhase.idle;
      progress.value = null;
      progressText.value = '';
      _cancelled = false;
    }
    return s;
  }

  /// Runs [jobs] at most [parallelism] at a time.
  Future<void> _pool(List<Future<void> Function()> jobs) async {
    var next = 0;
    Future<void> worker() async {
      while (next < jobs.length) {
        _check();
        final job = jobs[next++];
        await job();
      }
    }

    await Future.wait([for (var i = 0; i < parallelism.clamp(1, 8); i++) worker()]);
  }

  bool _fatal(PostmanApiException e) => const {PostmanErrorKind.unauthorized, PostmanErrorKind.quotaExhausted, PostmanErrorKind.cancelled}.contains(e.kind);

  Future<void> _syncWorkspace(PostmanTransport t, PostmanAccount acc, String wsId, SyncSummary s, int index, int count) async {
    final wsName = acc.workspaceName(wsId);
    progressText.value = 'Reading "$wsName"…';
    progress.value = count == 0 ? null : index / count;

    // Collections.
    List<RemoteRef>? cols;
    try {
      cols = await _guard(() => t.collections(wsId));
    } on PostmanApiException catch (e) {
      if (_fatal(e)) throw _SyncAbort(e.message);
      s.failures.add(SyncFailure(kind: 'collections', name: '$wsName (collection list)', reason: e.message, workspaceId: wsId, retryable: e.retryable || e.kind == PostmanErrorKind.unavailable));
    }
    if (cols != null) {
      var done = 0;
      await _pool([
        for (final ref in cols)
          () async {
            await _pullCollection(t, acc, wsId, ref, s);
            done++;
            progressText.value = 'Collections in "$wsName": $done of ${cols!.length}';
            progress.value = count == 0 ? null : (index + 0.6 * done / cols.length) / count;
          },
      ]);
      // A complete listing: linked collections no longer in it were removed in Postman (or access was lost).
      final seen = {for (final r in cols) r.id};
      for (final c in _ws.linkedCollections(acc.userId, workspaceId: wsId)) {
        if (!seen.contains(c.cloud!.remoteId) && c.cloud!.state != CloudState.remoteDeleted) {
          await _ws.markCollectionRemoteDeleted(c.id);
          s.removedRemotely++;
        }
      }
    }
    _check();

    // Environments.
    List<RemoteRef>? envs;
    try {
      envs = await _guard(() => t.environments(wsId));
    } on PostmanApiException catch (e) {
      if (_fatal(e)) throw _SyncAbort(e.message);
      s.failures.add(SyncFailure(kind: 'environments', name: '$wsName (environment list)', reason: e.message, workspaceId: wsId, retryable: e.retryable || e.kind == PostmanErrorKind.unavailable));
    }
    if (envs != null) {
      progressText.value = 'Environments in "$wsName"…';
      await _pool([for (final ref in envs) () => _pullEnvironment(t, acc, wsId, ref, s)]);
      final seen = {for (final r in envs) r.id};
      for (final e in _ws.linkedEnvironments(acc.userId, workspaceId: wsId)) {
        if (!seen.contains(e.cloud!.remoteId) && e.cloud!.state != CloudState.remoteDeleted) {
          await _ws.markEnvironmentRemoteDeleted(e);
          s.removedRemotely++;
        }
      }
    }
    _check();

    // Workspace globals, refreshed separately.
    progressText.value = 'Globals of "$wsName"…';
    await _pullGlobals(t, acc, wsId, s);
  }

  Future<void> _retryFailures(PostmanTransport t, PostmanAccount acc, SyncSummary previous, SyncSummary s) async {
    final failed = previous.failures.where((f) => f.retryable).toList();
    if (failed.isEmpty) {
      s.notes.add('Nothing to retry.');
      return;
    }
    final fullWorkspaces = <String>{
      for (final f in failed)
        if (f.remoteId == null && f.workspaceId != null && f.kind != 'globals') f.workspaceId!,
    };
    for (final wsId in fullWorkspaces) {
      _check();
      await _syncWorkspace(t, acc, wsId, s, 0, 1);
    }
    for (final f in failed) {
      _check();
      final wsId = f.workspaceId;
      if (wsId == null || fullWorkspaces.contains(wsId)) continue;
      switch (f.kind) {
        case 'collections' when f.remoteId != null:
          await _pullCollection(t, acc, wsId, RemoteRef(id: f.remoteId!, name: f.name), s);
        case 'environments' when f.remoteId != null:
          await _pullEnvironment(t, acc, wsId, RemoteRef(id: f.remoteId!, name: f.name), s);
        case 'globals':
          await _pullGlobals(t, acc, wsId, s);
      }
    }
  }

  Future<void> _pullCollection(PostmanTransport t, PostmanAccount acc, String wsId, RemoteRef ref, SyncSummary s) async {
    final local = _ws.linkedCollection(acc.userId, ref.id);
    final tally = s.tally('collections');
    if (local != null && ref.updatedAt != null && local.cloud!.remoteUpdatedAt == ref.updatedAt && local.cloud!.state != CloudState.remoteDeleted && local.cloud!.workspaceId == wsId) {
      tally.unchanged++;
      s.tally('requests').unchanged += _ws.requestCount(local.id);
      return;
    }
    try {
      final json = await _guard(() => t.collection(ref.id));
      _check();
      final imported = await _convertCollection(json, ref.name);
      final link = CloudLink(accountId: acc.userId, workspaceId: wsId, region: acc.region.name, kind: 'collection', remoteId: ref.id, remoteUpdatedAt: ref.updatedAt);
      final r = await _ws.applyCloudCollection(imported, link);
      final m = r.merge;
      if (m.collectionNew) {
        tally.imported++;
      } else if (m.collectionUpdated) {
        tally.updated++;
      } else {
        tally.unchanged++;
      }
      s.tally('requests').add(m.requestTally);
      s.conflicts += m.conflicts;
      s.removedRemotely += m.removedRemotely;
      s.missingValues += variablesNeedingLocalValue(m.collection.variables);
    } on _SyncAbort {
      rethrow;
    } on PostmanApiException catch (e) {
      if (_cancelled) throw _SyncAbort('Sync was cancelled.');
      if (_fatal(e)) throw _SyncAbort(e.message);
      if (e.kind == PostmanErrorKind.notFound && local != null) {
        await _ws.markCollectionRemoteDeleted(local.id);
        s.removedRemotely++;
        return;
      }
      tally.failed++;
      s.failures.add(SyncFailure(kind: 'collections', name: ref.name, reason: e.message, remoteId: ref.id, workspaceId: wsId, retryable: e.retryable));
    } on ImportLimitException catch (e) {
      tally.failed++;
      s.failures.add(SyncFailure(kind: 'collections', name: ref.name, reason: e.message, remoteId: ref.id, workspaceId: wsId, retryable: false));
    } on ImportFormatException catch (e) {
      tally.failed++;
      s.failures.add(SyncFailure(kind: 'collections', name: ref.name, reason: e.message, remoteId: ref.id, workspaceId: wsId, retryable: false));
    }
  }

  /// Converts with the same importer as files. Large collections are converted off the UI isolate.
  Future<ImportedCollection> _convertCollection(Map<String, dynamic> json, String name) async {
    var items = 0;
    void count(dynamic list) {
      for (final x in jsonList(list)) {
        items++;
        if (x is Map) count(x['item']);
      }
    }

    count(json['item']);
    if (items < 400) return importPostmanCollection(json, fileName: name);
    return Isolate.run(() => importPostmanCollection(json, fileName: name));
  }

  Future<void> _pullEnvironment(PostmanTransport t, PostmanAccount acc, String wsId, RemoteRef ref, SyncSummary s) async {
    final local = _ws.linkedEnvironment(acc.userId, ref.id);
    final tally = s.tally('environments');
    if (local != null && ref.updatedAt != null && local.cloud!.remoteUpdatedAt == ref.updatedAt && local.cloud!.state != CloudState.remoteDeleted) {
      tally.unchanged++;
      return;
    }
    try {
      final json = await _guard(() => t.environment(ref.id));
      _check();
      final env = importPostmanEnvironment({...json, '_postman_variable_scope': 'environment', 'name': json['name'] ?? ref.name}).environment;
      final link = CloudLink(accountId: acc.userId, workspaceId: wsId, region: acc.region.name, kind: 'environment', remoteId: ref.id, remoteUpdatedAt: ref.updatedAt);
      final r = await _ws.applyCloudEnvironment(env, link);
      if (r.created) {
        tally.imported++;
      } else if (r.changed) {
        tally.updated++;
      } else {
        tally.unchanged++;
      }
      s.missingValues += variablesNeedingLocalValue(r.env.variables);
    } on _SyncAbort {
      rethrow;
    } on PostmanApiException catch (e) {
      if (_cancelled) throw _SyncAbort('Sync was cancelled.');
      if (_fatal(e)) throw _SyncAbort(e.message);
      if (e.kind == PostmanErrorKind.notFound && local != null) {
        await _ws.markEnvironmentRemoteDeleted(local);
        s.removedRemotely++;
        return;
      }
      tally.failed++;
      s.failures.add(SyncFailure(kind: 'environments', name: ref.name, reason: e.message, remoteId: ref.id, workspaceId: wsId, retryable: e.retryable));
    } on ImportFormatException catch (e) {
      tally.failed++;
      s.failures.add(SyncFailure(kind: 'environments', name: ref.name, reason: e.message, remoteId: ref.id, workspaceId: wsId, retryable: false));
    }
  }

  Future<void> _pullGlobals(PostmanTransport t, PostmanAccount acc, String wsId, SyncSummary s) async {
    final tally = s.tally('globals');
    try {
      final values = await _guard(() => t.globals(wsId));
      final env = importPostmanEnvironment({'_postman_variable_scope': 'globals', 'name': 'Postman globals', 'values': values}).environment;
      final link = CloudLink(accountId: acc.userId, workspaceId: wsId, region: acc.region.name, kind: 'globals', remoteId: wsId);
      final r = await _ws.applyCloudEnvironment(env, link);
      if (r.created) {
        tally.imported++;
      } else if (r.changed) {
        tally.updated++;
      } else {
        tally.unchanged++;
      }
      s.missingValues += variablesNeedingLocalValue(r.env.variables);
    } on PostmanApiException catch (e) {
      if (_cancelled) throw _SyncAbort('Sync was cancelled.');
      if (_fatal(e)) throw _SyncAbort(e.message);
      tally.failed++;
      s.failures.add(SyncFailure(kind: 'globals', name: '${acc.workspaceName(wsId)} globals', reason: e.message, workspaceId: wsId, retryable: e.retryable || e.kind == PostmanErrorKind.unavailable));
    }
  }

  // ───────────────────────────────────────────────────────── publish

  /// Checks access, destination and the current remote version of [draft] (a hydrated copy of what the
  /// editor shows) and builds the review for the final confirmation. No data is written. [asNew] creates a
  /// new Postman request even when [draft] is linked (for a request that was deleted in Postman).
  Future<PublishCheck> preparePublish(ApiRequest draft, {PublishDestination? destination, bool asNew = false}) async {
    final acc = account.value;
    if (acc == null || !acc.connected) return const PublishCheck(PublishCheckKind.unavailable, message: 'Connect to Postman to save requests there. Saving on this phone still works.');
    if (needsReconnect.value) return const PublishCheck(PublishCheckKind.unavailable, message: 'The Postman connection expired. Reconnect, then try again. Saving on this phone still works.');
    if (_syncing != null) return const PublishCheck(PublishCheckKind.unavailable, message: 'Wait until the sync has finished, then try again.');
    final frozen = draft.copy();
    try {
      final t = await _ensureTransport();
      await _guard(() => t.open());
      if (!t.caps.canWrite) {
        return PublishCheck(PublishCheckKind.unavailable, message: 'This connection cannot save requests to Postman (${t.caps.missingWrites.join(', ')}). ${acc.method == ConnectionMethod.browser ? 'Connect with an API key to publish.' : ''}'.trim());
      }
      final me = await _guard(() => t.me());
      if (me.id != acc.userId) return PublishCheck(PublishCheckKind.unavailable, message: 'The connected credentials belong to another Postman account (${me.display}). Nothing was saved.');

      final stored = _ws.request(frozen.id);
      final link = stored?.cloud ?? frozen.cloud;
      if (!asNew && link != null && link.kind == 'request') {
        if (link.accountId != acc.userId) {
          return const PublishCheck(PublishCheckKind.unavailable, message: 'This request is linked to another Postman account. Connect with that account to save it there.');
        }
        if (!acc.selectedWorkspaces.contains(link.workspaceId)) {
          return const PublishCheck(PublishCheckKind.unavailable, message: 'This request belongs to a workspace that is not selected for this account. Select it, sync, then try again.');
        }
        final remoteModel = await _guard(() => t.request(link.collectionRemoteId!, link.remoteId));
        if (remoteModel == null) {
          await _ws.markRequestRemoteDeleted(frozen.id);
          return const PublishCheck(PublishCheckKind.remoteDeleted, message: 'This request was deleted in Postman (or you lost access to it). Your phone copy is kept. You can create it again as a new request.');
        }
        final remote = requestFromPostmanModel(remoteModel);
        final base = _ws.baselineOf(frozen.id) ?? remote;
        final remoteChanged = threeWayRows(base, base, remote).any((r) => r.remoteChanged);
        if (remoteChanged) {
          await _ws.markRequestConflict(frozen.id, remote, requestFingerprint(remote));
          return PublishCheck(PublishCheckKind.conflict, message: 'This request was changed in Postman since your phone copy was last synced. Nothing was saved.', rows: threeWayRows(base, frozen, remote));
        }
        final plan = buildPublishPlan(draft: frozen, base: remote, caps: t.caps.payload);
        final col = _ws.collection(frozen.collectionId);
        final folder = _ws.folder(frozen.folderId);
        return PublishCheck(PublishCheckKind.ready,
            review: PublishReview(
              account: acc,
              workspaceId: link.workspaceId,
              workspaceName: acc.workspaceName(link.workspaceId),
              collectionName: col?.name ?? 'Collection',
              folderName: folder?.name,
              requestName: frozen.name,
              plan: plan,
              draft: frozen,
              link: link.copy(),
              destination: PublishDestination(collectionId: frozen.collectionId ?? '', folderId: frozen.folderId),
              approval: PublishApproval(
                accountId: acc.userId,
                workspaceId: link.workspaceId,
                collectionRemoteId: link.collectionRemoteId!,
                folderRemoteId: link.parentRemoteId,
                requestRemoteId: link.remoteId,
                payloadHash: plan.payloadHash,
                draftHash: requestFingerprint(frozen),
                remoteHash: requestFingerprint(remote),
                localRequestId: frozen.id,
              ),
            ));
      }

      // Create as new: the destination must be a collection (and folder) linked to this account.
      final dest = destination ?? _defaultDestination(frozen, acc);
      if (dest == null) return const PublishCheck(PublishCheckKind.needsDestination);
      final col = _ws.collection(dest.collectionId);
      final cl = col?.cloud;
      if (col == null || cl == null || cl.accountId != acc.userId) {
        return const PublishCheck(PublishCheckKind.needsDestination, message: 'Choose a collection that comes from this Postman account.');
      }
      if (cl.state == CloudState.remoteDeleted) return const PublishCheck(PublishCheckKind.unavailable, message: 'That collection no longer exists in Postman.');
      final folder = _ws.folder(dest.folderId);
      if (dest.folderId != null && (folder?.cloud == null || folder!.collectionId != col.id || folder.cloud!.state == CloudState.remoteDeleted)) {
        return const PublishCheck(PublishCheckKind.needsDestination, message: 'That folder exists only on this phone. Choose a folder that is in Postman, or the collection root.');
      }
      final plan = buildPublishPlan(draft: frozen, caps: t.caps.payload);
      return PublishCheck(PublishCheckKind.ready,
          review: PublishReview(
            account: acc,
            workspaceId: cl.workspaceId,
            workspaceName: acc.workspaceName(cl.workspaceId),
            collectionName: col.name,
            folderName: folder?.name,
            requestName: frozen.name,
            plan: plan,
            draft: frozen,
            destination: dest,
            link: CloudLink(accountId: acc.userId, workspaceId: cl.workspaceId, region: acc.region.name, kind: 'request', remoteId: '', collectionRemoteId: cl.remoteId, parentRemoteId: folder?.cloud?.remoteId),
            approval: PublishApproval(
              accountId: acc.userId,
              workspaceId: cl.workspaceId,
              collectionRemoteId: cl.remoteId,
              folderRemoteId: folder?.cloud?.remoteId,
              requestRemoteId: null,
              payloadHash: plan.payloadHash,
              draftHash: requestFingerprint(frozen),
              remoteHash: null,
              localRequestId: frozen.id,
            ),
          ));
    } on PostmanApiException catch (e) {
      return PublishCheck(PublishCheckKind.unavailable, message: _publishError(e));
    }
  }

  PublishDestination? _defaultDestination(ApiRequest r, PostmanAccount acc) {
    final col = _ws.collection(r.collectionId);
    if (col?.cloud == null || col!.cloud!.accountId != acc.userId) return null;
    final folder = _ws.folder(r.folderId);
    if (r.folderId != null && folder?.cloud == null) return null;
    return PublishDestination(collectionId: col.id, folderId: r.folderId);
  }

  String _publishError(PostmanApiException e) => switch (e.kind) {
        PostmanErrorKind.offline => 'You are offline, so nothing can be saved to Postman now. Save on this phone and publish later.',
        PostmanErrorKind.unauthorized => '${e.message} Saving on this phone still works.',
        PostmanErrorKind.forbidden => 'Your Postman role is read-only for this collection, so it cannot be saved there. Saving on this phone still works.',
        PostmanErrorKind.quotaExhausted => '${e.message} Nothing was saved to Postman.',
        PostmanErrorKind.rateLimited => 'Postman is rate limiting requests. Try again in a moment; nothing was saved.',
        _ => e.message,
      };

  /// Performs the one write that [review] authorises, if [current] (the editor's request now) is still
  /// exactly what was reviewed. Returns quickly (and writes nothing) on a repeated tap.
  Future<PublishResult> confirmPublish(PublishReview review, ApiRequest current) async {
    if (_publishing) return const PublishResult(ok: false, message: 'Already saving to Postman.');
    final acc = account.value;
    final approval = review.approval;
    final invalid = approval.invalidReason(accountId: acc?.userId ?? '', draftHash: requestFingerprint(current), payloadHash: fingerprintOf(review.plan.payload));
    if (invalid != null) return PublishResult(ok: false, message: '$invalid Review the save again.');
    if (!review.plan.canPublish) return PublishResult(ok: false, message: review.plan.blockers.first);
    if (acc == null || !acc.connected || needsReconnect.value) return const PublishResult(ok: false, message: 'The Postman connection is no longer active. Nothing was saved.');
    _publishing = true;
    phase.value = PostmanPhase.publishing;
    try {
      final t = await _ensureTransport();
      // Recheck the target right before writing (Postman documents no conditional update for requests).
      if (!approval.isCreate) {
        final now = await _guard(() => t.request(approval.collectionRemoteId, approval.requestRemoteId!));
        if (now == null) {
          approval.consume();
          await _ws.markRequestRemoteDeleted(review.draft.id);
          return const PublishResult(ok: false, conflict: true, message: 'The request was deleted in Postman just now. Nothing was saved; your draft is kept.');
        }
        final remote = requestFromPostmanModel(now);
        if (requestFingerprint(remote) != approval.remoteHash) {
          approval.consume();
          await _ws.markRequestConflict(review.draft.id, remote, requestFingerprint(remote));
          return const PublishResult(ok: false, conflict: true, message: 'Someone changed this request in Postman just now. Nothing was saved; review the differences first.');
        }
      }
      if (!approval.consume()) return const PublishResult(ok: false, message: 'This confirmation was already used.');
      Map<String, dynamic> written;
      try {
        dataMutations++;
        written = approval.isCreate
            ? await _guard(() => t.createRequest(approval.collectionRemoteId, approval.folderRemoteId, review.plan.payload))
            : await _guard(() => t.updateRequest(approval.collectionRemoteId, approval.requestRemoteId!, review.plan.payload));
      } on PostmanApiException catch (e) {
        if (!e.ambiguous) return PublishResult(ok: false, message: '${_publishError(e)} Your draft is kept.');
        return await _resolveAmbiguous(t, review);
      }
      return await _finishPublish(t, review, str(written['id']));
    } on PostmanApiException catch (e) {
      return PublishResult(ok: false, message: '${_publishError(e)} Your draft is kept.');
    } catch (e) {
      Logger.logs('Publish failed: ${e.runtimeType}');
      return const PublishResult(ok: false, message: 'The save to Postman failed unexpectedly. Your draft is kept.');
    } finally {
      _publishing = false;
      phase.value = PostmanPhase.idle;
    }
  }

  /// Reads the written request back, then updates the phone copy, its link and its baseline together.
  Future<PublishResult> _finishPublish(PostmanTransport t, PublishReview review, String remoteId) async {
    final approval = review.approval;
    if (remoteId.isEmpty || (!approval.isCreate && remoteId != approval.requestRemoteId)) {
      return const PublishResult(ok: false, ambiguous: true, message: 'Postman answered with an unexpected request id. Check the request in Postman before trying again.');
    }
    Map<String, dynamic>? back;
    try {
      back = await _guard(() => t.request(approval.collectionRemoteId, remoteId));
    } on PostmanApiException catch (e) {
      Logger.logs('Publish verification read failed: ${e.kind}');
    }
    final verified = back == null ? null : requestFromPostmanModel(back);
    final saved = review.draft.copy();
    if (approval.isCreate) {
      saved
        ..collectionId = review.destination.collectionId
        ..folderId = review.destination.folderId;
    }
    final link = review.link.copy()
      ..remoteId = remoteId
      ..parentRemoteId = approval.folderRemoteId ?? review.link.parentRemoteId;
    String? warning;
    if (verified == null) {
      warning = 'Saved, but Postman could not be read back to verify it. The next sync checks it again.';
      // Without a verified copy the phone copy is the best known baseline.
      await _ws.commitPublished(saved: saved, link: link, verified: saved.copy(), inSync: true);
    } else {
      final changed = {for (final c in review.plan.changes) c.field};
      final differ = requestDiff(verified, saved).where((c) => changed.contains(c.field)).map((c) => c.field).toList();
      if (differ.isNotEmpty) warning = 'Postman stored ${differ.join(', ')} differently than sent. The phone copy keeps your version and shows it as changed.';
      await _ws.commitPublished(saved: saved, link: link, verified: verified, inSync: differ.isEmpty);
    }
    return PublishResult(ok: true, saved: _ws.request(saved.id), warning: warning, message: approval.isCreate ? 'Created "${saved.name}" in Postman.' : 'Saved "${saved.name}" to Postman.');
  }

  /// The write may or may not have happened. Postman is read to find out; nothing is written again.
  Future<PublishResult> _resolveAmbiguous(PostmanTransport t, PublishReview review) async {
    final approval = review.approval;
    try {
      if (!approval.isCreate) {
        final now = await _guard(() => t.request(approval.collectionRemoteId, approval.requestRemoteId!));
        if (now != null) {
          final remote = requestFromPostmanModel(now);
          final changed = {for (final c in review.plan.changes) c.field};
          if (requestDiff(remote, review.draft).where((c) => changed.contains(c.field)).isEmpty) {
            return _finishPublish(t, review, approval.requestRemoteId!);
          }
          if (requestFingerprint(remote) == approval.remoteHash) {
            return const PublishResult(ok: false, ambiguous: true, message: 'Postman did not confirm the save, and it still has the previous version. Nothing changed; you can confirm a new save.');
          }
        }
        return const PublishResult(ok: false, ambiguous: true, message: 'Postman did not confirm the save and the request now differs from both versions. Sync and review it before saving again.');
      }
      // A lost create answer: look for a request with this name that the phone does not know yet.
      final json = await _guard(() => t.collection(approval.collectionRemoteId));
      final known = {
        for (final r in _ws.requestsWithState(review.destination.collectionId, (_) => true)) r.cloud!.remoteId,
      };
      final found = <String>[];
      void walk(dynamic items) {
        for (final x in jsonList(items)) {
          if (x is! Map) continue;
          final m = jsonMap(x);
          if (m['item'] is List) {
            walk(m['item']);
          } else if (str(m['name']) == review.draft.name && !known.contains(str(m['id']))) {
            found.add(str(m['id']));
          }
        }
      }

      walk(json['item']);
      if (found.length == 1) return _finishPublish(t, review, found.single);
      if (found.isEmpty) {
        return const PublishResult(ok: false, ambiguous: true, message: 'Postman did not confirm the save and no new request was found. Nothing seems to have been created; you can confirm a new save.');
      }
      return const PublishResult(ok: false, ambiguous: true, message: 'Postman did not confirm the save and several requests with this name exist. Check the collection in Postman before saving again.');
    } on PostmanApiException {
      return const PublishResult(ok: false, ambiguous: true, message: 'Postman did not confirm the save and could not be checked. Check the request in Postman before saving again; nothing will be retried automatically.');
    }
  }

  // ───────────────────────────────────────────────────────── disconnect

  CloudCacheStats cacheStats() {
    final acc = account.value;
    return acc == null ? const CloudCacheStats() : _ws.cloudCacheStats(acc.userId);
  }

  /// Cancels any sync, revokes and removes the credentials and ends the session. [removeCache] also
  /// removes every record imported for this account (and only this account).
  Future<void> disconnect({bool removeCache = false}) async {
    final acc = account.value;
    if (acc == null) return;
    phase.value = PostmanPhase.disconnecting;
    try {
      await cancelSync();
      final cred = await store.readCredential(acc);
      if (cred?['type'] == 'oauth') {
        try {
          await _oauth.revoke(McpCredentials.fromJson(cred!));
        } catch (_) {}
      }
      await _closeTransport();
      await store.deleteCredential(acc);
      if (removeCache) {
        await _ws.removeCloudData(acc.userId);
        await store.delete(acc);
      } else {
        await store.save(acc);
      }
      await _ws.cloudAccountId.save('');
      account.value = null;
      workspaces.clear();
      summary.value = null;
      capsNote.value = null;
      error.value = null;
      needsReconnect.value = false;
    } finally {
      phase.value = PostmanPhase.idle;
    }
  }

  Future<void> _closeTransport() async {
    final t = _transport;
    _transport = null;
    if (t == null) return;
    try {
      await t.close();
    } catch (_) {}
  }

  @override
  void onClose() {
    _cancelled = true;
    unawaited(_closeTransport());
    super.onClose();
  }
}
