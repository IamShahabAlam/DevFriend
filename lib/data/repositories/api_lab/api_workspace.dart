import 'dart:async';
import 'dart:io';

import 'package:get/get.dart';
import 'package:hive_ce/hive.dart';
import 'package:path_provider/path_provider.dart';

import '../../../app/service/data_events.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/service/service_handler/cache_field.dart';
import '../../../app/service/getx_service/hive_service.dart';
import '../../../app/service/getx_service/secure_store.dart';
import '../../../app/utils/custom_functions/ids.dart';
import '../../providers/api_lab/oauth2.dart';
import '../../../domain/api_lab/import_sources.dart';
import '../../../domain/api_lab/import_types.dart';
import '../../../domain/api_lab/model.dart';
import '../../../domain/api_lab/postman_cloud.dart';
import 'api_secrets.dart';

/// Counts of the cached Postman records of one account (for the Disconnect choice).
class CloudCacheStats {
  const CloudCacheStats({this.collections = 0, this.requests = 0, this.environments = 0, this.locallyChanged = 0});
  final int collections;
  final int requests;
  final int environments;

  /// Records with changes made on this phone that were not saved to Postman.
  final int locallyChanged;
  bool get isEmpty => collections == 0 && requests == 0 && environments == 0;
}

/// What a refresh did to one linked collection.
class CloudApplyResult {
  CloudApplyResult(this.merge, this.collectionId);
  final CollectionMerge merge;
  final String collectionId;
}

/// What kind of linked record has local changes.
enum LinkedKind { collection, folder, request }

/// Review of a rollback before it happens. [changes] go from this phone's version to the last synced one.
class RollbackPreview {
  const RollbackPreview({required this.kind, required this.id, required this.name, required this.changes, required this.restorable, required this.link, this.hasDraft = false});
  final LinkedKind kind;
  final String id;
  final String name;
  final List<FieldChange> changes;

  /// False when this phone holds no copy of the last synced version: the next sync downloads it instead.
  final bool restorable;
  final CloudLink link;

  /// An unsaved editor draft exists and is dropped too.
  final bool hasDraft;
}

/// Outcome of a rollback. Nothing is ever written to Postman.
enum RollbackResult {
  /// The last synced version is back.
  restored,

  /// Back in step with Postman only after the next sync: the last synced copy (or its secret auth value) is
  /// not stored on this phone.
  needsSync,

  /// The record is gone or no longer linked.
  notLinked,
}

/// A search hit over the request index.
class RequestHit {
  const RequestHit(this.request, this.breadcrumb);
  final ApiRequest request;
  final String breadcrumb;
}

/// A child of a collection/folder in display order.
class TreeChild {
  const TreeChild.folder(ApiFolder this.folder) : request = null;
  const TreeChild.request(ApiRequest this.request) : folder = null;
  final ApiFolder? folder;
  final ApiRequest? request;
  double get order => folder?.order ?? request!.order;
  String get id => folder?.id ?? request!.id;
}

/// Hydrated (secrets loaded) inheritance chain of a request: what the preparer and scripts need.
class RequestChain {
  const RequestChain({this.collection, this.folders = const []});
  final ApiCollection? collection;
  final List<ApiFolder> folders; // outer -> inner
}

enum ConflictChoice { keepBoth, replace, skip }

String conflictChoiceLabel(ConflictChoice c) => switch (c) {
      ConflictChoice.keepBoth => 'Keep both',
      ConflictChoice.replace => 'Replace',
      ConflictChoice.skip => 'Skip',
    };

/// Globals conflicts are grouped (spec §9.4): keep existing values, replace them, or skip the file.
enum GlobalsChoice { mergeKeepExisting, replaceConflicting, skip }

/// One importable item with the user's choices.
class ImportPlanItem {
  ImportPlanItem(this.source, {this.conflictId, this.conflictReason}) : choice = ConflictChoice.keepBoth;
  final ParsedSource source;
  bool selected = true;
  ConflictChoice choice;

  /// Existing collection/environment that matches by source id or content hash.
  final String? conflictId;
  final String? conflictReason;

  String get title => source.collection?.collection.name ?? source.environment?.environment.name ?? source.fileName;
}

class ImportResult {
  int collections = 0;
  int folders = 0;
  int requests = 0;
  int environments = 0;
  int globals = 0;
  int replaced = 0;
  int skipped = 0;
}

/// API Lab persistence + in-memory index over the encrypted `api_*` boxes. Opened lazily on first use.
class ApiWorkspace extends GetxService {
  ApiWorkspace({SecureStore? secureStore}) : _secureOverride = secureStore;

  static ApiWorkspace get to => Get.find();

  final SecureStore? _secureOverride;
  late final ApiSecrets secrets = ApiSecrets(_secureOverride ?? HiveService.to.secure);
  late final OAuthTokenStore tokens = OAuthTokenStore(_secureOverride ?? HiveService.to.secure);

  /// Increments on every change; views observe it.
  final revision = 0.obs;
  final loading = false.obs;
  final loadError = RxnString();

  Completer<void>? _loading;
  StreamSubscription<Set<String>>? _dataSub;

  late Box<dynamic> _collections;
  late Box<dynamic> _folders;
  late Box<dynamic> _requests;
  late Box<dynamic> _envs;
  late Box<dynamic> _globals;
  late Box<dynamic> _drafts;
  late Box<dynamic> _cloud;

  final Map<String, ApiCollection> _c = {};
  final Map<String, ApiFolder> _f = {};
  final Map<String, ApiRequest> _r = {};
  final Map<String, ApiEnvironment> _e = {};
  ApiEnvironment? _g;

  /// Postman workspace globals by `accountId/workspaceId` (kept apart from the phone's own globals).
  final Map<String, ApiEnvironment> _cg = {};
  Map<String, String>? _haystack;

  /// Postman user id of the connected account ('' = none). Linked records of any other account are hidden.
  late CacheField<String> cloudAccountId;
  late CacheField<String> activeEnvironmentId;
  late CacheField<List<String>> recentIds;
  late CacheField<bool> cookiesEnabled;
  late CacheField<bool> historyEnabled;
  String? _docsDir;

  static const _journalKey = 'api.importJournal';
  static const apiBoxes = [Boxes.apiCollections, Boxes.apiFolders, Boxes.apiRequests, Boxes.apiEnvironments, Boxes.apiGlobals, Boxes.apiDrafts];

  bool get isLoaded => _loading?.isCompleted == true && loadError.value == null;

  @override
  void onInit() {
    super.onInit();
    _dataSub = DataEvents.changes.listen((boxes) {
      if (boxes.any((b) => b.startsWith('api_') || b == Boxes.toolPreferences)) reload();
    });
  }

  @override
  void onClose() {
    _dataSub?.cancel();
    super.onClose();
  }

  /// Drops the in-memory index and loads again (after a backup restore / module reset).
  Future<void> reload() async {
    _loading = null;
    await ensureLoaded();
  }

  Future<void> ensureLoaded() {
    final l = _loading;
    if (l != null) return l.future;
    final c = _loading = Completer<void>();
    _load().then(c.complete, onError: (Object e, StackTrace s) {
      loadError.value = 'API Lab data could not be opened: $e';
      Logger.logs('ApiWorkspace load failed: $e');
      c.complete();
    });
    return c.future;
  }

  Future<void> _load() async {
    loading.value = true;
    try {
      loadError.value = null;
      final hs = HiveService.to;
      _collections = await hs.box(Boxes.apiCollections);
      _folders = await hs.box(Boxes.apiFolders);
      _requests = await hs.box(Boxes.apiRequests);
      _envs = await hs.box(Boxes.apiEnvironments);
      _globals = await hs.box(Boxes.apiGlobals);
      _drafts = await hs.box(Boxes.apiDrafts);
      _cloud = await hs.box(Boxes.apiPostman);
      await hs.box(Boxes.toolPreferences);
      cloudAccountId = CacheField<String>('api.postman.activeUser', '', boxName: Boxes.toolPreferences);
      activeEnvironmentId = CacheField<String>('api.activeEnvironment', '', boxName: Boxes.toolPreferences);
      recentIds = CacheField<List<String>>('api.recentRequests', const [], boxName: Boxes.toolPreferences);
      cookiesEnabled = CacheField<bool>('api.cookieJarEnabled', false, boxName: Boxes.toolPreferences);
      historyEnabled = CacheField<bool>('api.historyEnabled', true, boxName: Boxes.toolPreferences);
      await _recoverJournal();
      _c.clear();
      _f.clear();
      _r.clear();
      _e.clear();
      _g = null;
      _cg.clear();
      _readAll(_collections, (m) => ApiCollection.fromJson(m), (x) => _c[x.id] = x);
      _readAll(_folders, (m) => ApiFolder.fromJson(m), (x) => _f[x.id] = x);
      _readAll(_requests, (m) => ApiRequest.fromJson(m), (x) => _r[x.id] = x);
      _readAll(_envs, (m) => ApiEnvironment.fromJson(m), (x) => _e[x.id] = x);
      _readAll(_globals, (m) => ApiEnvironment.fromJson(m), (x) => _g ??= x);
      _readAll(_cloud, (m) => m['kind'] == 'globals' ? ApiEnvironment.fromJson(m) : null, (ApiEnvironment? x) {
        if (x?.cloud != null) _cg[x!.cloud!.scopeKey] = x;
      });
      for (final env in [..._e.values, ?_g, ..._cg.values]) {
        await secrets.hydrateVariables(env.variables);
      }
      try {
        _docsDir = (await getApplicationDocumentsDirectory()).path;
      } catch (_) {
        _docsDir = null;
      }
      unawaited(_cleanBodyTemp());
      _touch();
    } finally {
      loading.value = false;
    }
  }

  void _readAll<T>(Box<dynamic> box, T Function(Map<String, dynamic>) decode, void Function(T) put) {
    for (final key in box.keys) {
      try {
        final raw = box.get(key);
        if (raw is! Map) throw const FormatException('not a map');
        final m = jsonMap(raw);
        final schema = m['schema'];
        if (schema is num && schema > apiRecordSchema) throw FormatException('newer schema $schema');
        put(decode(m));
      } catch (e) {
        Logger.logs('Skipped corrupt API record ${box.name}/$key: $e');
      }
    }
  }

  Future<void> _cleanBodyTemp() async {
    try {
      final dir = Directory('${(await getTemporaryDirectory()).path}/api_bodies');
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  void _touch() {
    _haystack = null;
    revision.value++;
  }

  // ───────────────────────────────────────────────────────── reading

  /// Linked records of another Postman account stay on the phone but are not shown while a different
  /// account is connected (per-account isolation).
  bool isVisible(CloudLink? link) {
    if (link == null) return true;
    final active = cloudAccountId.value;
    return active.isEmpty || link.accountId == active;
  }

  bool _requestVisible(ApiRequest r) => isVisible(r.cloud) && isVisible(_c[r.collectionId]?.cloud);

  List<ApiCollection> get collections => _c.values.where((c) => isVisible(c.cloud)).toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  ApiCollection? collection(String? id) => id == null ? null : _c[id];
  ApiFolder? folder(String? id) => id == null ? null : _f[id];
  ApiRequest? request(String? id) => id == null ? null : _r[id];
  Iterable<ApiRequest> get allRequests => _r.values;
  Iterable<ApiFolder> get allFolders => _f.values;

  List<TreeChild> children(String collectionId, String? parentId) {
    final out = <TreeChild>[
      for (final f in _f.values)
        if (f.collectionId == collectionId && f.parentId == parentId) TreeChild.folder(f),
      for (final r in _r.values)
        if (r.collectionId == collectionId && r.folderId == parentId) TreeChild.request(r),
    ];
    out.sort((a, b) => a.order.compareTo(b.order));
    return out;
  }

  /// Folders from the collection root down to [folderId] (outer -> inner).
  List<ApiFolder> folderChain(String? folderId) {
    final out = <ApiFolder>[];
    var id = folderId;
    final seen = <String>{};
    while (id != null && seen.add(id)) {
      final f = _f[id];
      if (f == null) break;
      out.insert(0, f);
      id = f.parentId;
    }
    return out;
  }

  String breadcrumbOf(String? collectionId, String? folderId) {
    final c = _c[collectionId];
    final parts = [if (c != null) c.name, for (final f in folderChain(folderId)) f.name];
    return parts.join(' / ');
  }

  String breadcrumb(ApiRequest r) => r.collectionId == null ? 'Unsaved request' : breadcrumbOf(r.collectionId, r.folderId);

  int requestCount(String collectionId, {String? folderId}) {
    if (folderId == null) return _r.values.where((r) => r.collectionId == collectionId).length;
    final ids = {folderId, ...descendantFolderIds(folderId)};
    return _r.values.where((r) => ids.contains(r.folderId)).length;
  }

  int folderCount(String collectionId) => _f.values.where((f) => f.collectionId == collectionId).length;

  Set<String> descendantFolderIds(String folderId) {
    final out = <String>{};
    final queue = [folderId];
    while (queue.isNotEmpty) {
      final id = queue.removeLast();
      for (final f in _f.values) {
        if (f.parentId == id && out.add(f.id)) queue.add(f.id);
      }
    }
    return out;
  }

  /// Local search over name, method, raw URL, collection and folder names (spec §9.3). Every
  /// whitespace-separated term must match.
  List<RequestHit> search(String query, {String? method, int limit = 200}) {
    final terms = query.toLowerCase().split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    final hay = _haystack ??= {for (final r in _r.values) r.id: '${r.name}\n${r.method}\n${r.rawUrl}\n${breadcrumb(r)}'.toLowerCase()};
    final hits = <(int, ApiRequest)>[];
    for (final r in _r.values) {
      if (method != null && r.method != method) continue;
      if (!_requestVisible(r)) continue;
      final h = hay[r.id] ?? '';
      if (!terms.every(h.contains)) continue;
      final name = r.name.toLowerCase();
      final url = r.rawUrl.toLowerCase();
      final score = terms.isEmpty ? 4 : (name.startsWith(terms.first) ? 0 : (terms.every(name.contains) ? 1 : (terms.every(url.contains) ? 2 : 3)));
      hits.add((score, r));
    }
    hits.sort((a, b) {
      final s = a.$1.compareTo(b.$1);
      return s != 0 ? s : a.$2.name.toLowerCase().compareTo(b.$2.name.toLowerCase());
    });
    return [for (final h in hits.take(limit)) RequestHit(h.$2, breadcrumb(h.$2))];
  }

  List<ApiRequest> get favorites => _r.values.where((r) => r.favorite && _requestVisible(r)).toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  List<ApiRequest> get recents => [for (final id in recentIds.value) ?_r[id]].where(_requestVisible).toList();

  // ───────────────────────────────────────────────────────── environments

  List<ApiEnvironment> get environments => _e.values.where((e) => isVisible(e.cloud)).toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  ApiEnvironment? get activeEnvironment {
    final e = _e[activeEnvironmentId.value];
    return e != null && isVisible(e.cloud) ? e : null;
  }

  /// The phone's own globals (used by requests that are not linked to Postman).
  ApiEnvironment get globals => _g ??= ApiEnvironment(name: 'Globals', kind: 'globals');

  /// Globals that apply to requests of [collection]: the Postman workspace globals for a linked collection
  /// (so values of one workspace never leak into another), the phone's globals otherwise.
  ApiEnvironment globalsFor(ApiCollection? collection) {
    final link = collection?.cloud;
    if (link == null) return globals;
    return _cg.putIfAbsent(
      link.scopeKey,
      () => ApiEnvironment(name: 'Postman globals', kind: 'globals', cloud: CloudLink(accountId: link.accountId, workspaceId: link.workspaceId, region: link.region, kind: 'globals', remoteId: link.workspaceId)),
    );
  }

  /// Postman workspace globals cached on this phone, visible ones only.
  List<ApiEnvironment> get cloudGlobals => [
        for (final g in _cg.values)
          if (isVisible(g.cloud) && _cloud.containsKey(g.id)) g,
      ];

  ApiEnvironment? cloudGlobalsFor(String accountId, String workspaceId) => _cg['$accountId/$workspaceId'];

  ApiEnvironment? environment(String? id) => id == null ? null : (_e[id] ?? _cg.values.where((g) => g.id == id).firstOrNull);

  Future<void> setActiveEnvironment(String? id) async {
    await activeEnvironmentId.save(id ?? '');
    _touch();
  }

  Future<void> saveEnvironment(ApiEnvironment env) async {
    env.updatedAt = nowIso();
    if (env.cloud == null) await _tidyVariables(env.variables, environment(env.id)?.variables ?? (env.isGlobals ? _g?.variables : null));
    await secrets.persistVariables(env.variables);
    if (env.isGlobals && env.cloud != null) {
      _cg[env.cloud!.scopeKey] = env;
      await _cloud.put(env.id, env.toJson());
    } else if (env.isGlobals) {
      _g = env;
      await _globals.put(env.id, env.toJson());
    } else {
      _e[env.id] = env;
      await _envs.put(env.id, env.toJson());
    }
    _touch();
  }

  /// Trims keys, drops rows left completely empty and deletes the stored values of removed variables.
  Future<void> _tidyVariables(List<VariableEntry> vars, List<VariableEntry>? previous) async {
    for (final v in vars) {
      v.key = v.key.trim();
    }
    vars.removeWhere((v) => v.key.isEmpty && v.value.isEmpty && !v.hasLocalValue && v.secretRef == null);
    if (previous == null || identical(previous, vars)) return;
    final kept = {for (final v in vars) ...[v.secretRef, v.localRef]};
    for (final v in previous) {
      for (final ref in [v.secretRef, v.localRef]) {
        if (ref != null && !kept.contains(ref)) await secrets.store.delete(ref);
      }
    }
  }

  Future<void> deleteEnvironment(String id) async {
    final env = _e.remove(id);
    if (env == null) return;
    await secrets.deleteVariables(env.variables);
    await _envs.delete(id);
    if (activeEnvironmentId.value == id) await activeEnvironmentId.save('');
    _touch();
  }

  /// Applies committed script changes to a persistent scope (spec §9.8). Unset removes the entry. In a
  /// Postman-linked scope the shared values are never changed: scripts write this phone's local value.
  Future<void> applyVariableChanges(ApiEnvironment env, Map<String, String?> changes) async {
    if (changes.isEmpty) return;
    _applyChanges(env.variables, changes, linked: env.cloud != null);
    await saveEnvironment(env);
  }

  static void _applyChanges(List<VariableEntry> vars, Map<String, String?> changes, {required bool linked}) {
    for (final e in changes.entries) {
      final idx = vars.lastIndexWhere((v) => v.key.trim() == e.key && v.enabled);
      if (linked) {
        if (e.value == null) {
          if (idx >= 0) {
            vars[idx]
              ..localValue = null
              ..localCleared = true;
          }
        } else if (idx >= 0) {
          vars[idx]
            ..localValue = e.value
            ..localCleared = false;
        } else {
          vars.add(VariableEntry(key: e.key, value: '', valueKind: ValueKind.missing, localValue: e.value, extra: {'localOnly': true}));
        }
        continue;
      }
      if (e.value == null) {
        if (idx >= 0) vars.removeAt(idx);
      } else if (idx >= 0) {
        vars[idx]
          ..value = e.value!
          ..secretMissing = false;
      } else {
        vars.add(VariableEntry(key: e.key, value: e.value!));
      }
    }
  }

  /// Sets (or with null clears) this phone's own value of a variable of a Postman-linked scope. The shared
  /// value stays as Postman has it; the local value applies only to this key of this scope.
  Future<void> setLocalValue({String? environmentId, String? collectionId, required String variableId, String? value}) async {
    String? removedRef;
    void apply(List<VariableEntry> vars) {
      final v = vars.where((x) => x.id == variableId).firstOrNull;
      if (v == null) return;
      if (value == null && (v.extra['localOnly'] == true || v.extra['removedInPostman'] == true)) {
        // Nothing is left of a variable that existed on this phone only.
        vars.remove(v);
        removedRef = v.localRef;
        return;
      }
      v
        ..localValue = value
        ..localCleared = value == null;
    }

    if (collectionId != null) {
      final copy = await hydratedCollection(collectionId);
      if (copy == null) return;
      apply(copy.variables);
      await saveCollection(copy);
    } else {
      final env = environment(environmentId);
      if (env == null) return;
      apply(env.variables);
      await saveEnvironment(env);
    }
    if (removedRef != null) await secrets.store.delete(removedRef!);
  }

  Future<void> applyCollectionVariableChanges(String collectionId, Map<String, String?> changes) async {
    final c = _c[collectionId];
    if (c == null || changes.isEmpty) return;
    final copy = await hydratedCollection(collectionId);
    if (copy == null) return;
    _applyChanges(copy.variables, changes, linked: copy.cloud != null);
    await saveCollection(copy);
  }

  // ───────────────────────────────────────────────────────── hydration

  Future<ApiCollection?> hydratedCollection(String? id) async {
    final c = _c[id];
    if (c == null) return null;
    final copy = c.copy();
    await secrets.hydrateVariables(copy.variables);
    await secrets.hydrateAuth(copy.auth);
    return copy;
  }

  Future<ApiFolder?> hydratedFolder(String id) async {
    final f = _f[id];
    if (f == null) return null;
    final copy = f.copy();
    await secrets.hydrateAuth(copy.auth);
    return copy;
  }

  /// A copy of the saved request with secrets loaded (for editing / sending).
  Future<ApiRequest?> hydratedRequest(String id) async {
    final r = _r[id];
    if (r == null) return null;
    final copy = r.copy();
    await secrets.hydrateAuth(copy.auth);
    return copy;
  }

  Future<RequestChain> chainFor(ApiRequest r) async {
    if (r.collectionId == null) return const RequestChain();
    final folders = <ApiFolder>[];
    for (final f in folderChain(r.folderId)) {
      final h = await hydratedFolder(f.id);
      if (h != null) folders.add(h);
    }
    return RequestChain(collection: await hydratedCollection(r.collectionId), folders: folders);
  }

  /// Absolute path of a stored file reference (relative to the documents directory), if it exists.
  String? resolveFile(String fileRef) {
    final d = _docsDir;
    if (d == null || fileRef.contains('..')) return null;
    final p = '$d/$fileRef';
    return File(p).existsSync() ? p : null;
  }

  /// Copies a user-picked file into app-private storage and returns its relative reference.
  Future<String> importFile(String sourcePath, String fileName) async {
    final d = _docsDir ?? (await getApplicationDocumentsDirectory()).path;
    _docsDir = d;
    final safe = fileName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final rel = 'api_files/${Ids.uuid()}-$safe';
    final target = File('$d/$rel');
    await target.parent.create(recursive: true);
    await File(sourcePath).copy(target.path);
    return rel;
  }

  // ───────────────────────────────────────────────────────── writing

  double _nextOrder(String collectionId, String? parentId) {
    final kids = children(collectionId, parentId);
    return kids.isEmpty ? 0 : kids.last.order + 1;
  }

  Future<ApiCollection> createCollection(String name) async {
    final c = ApiCollection(name: name.trim().isEmpty ? 'New collection' : name.trim(), scriptsEnabled: true);
    await saveCollection(c);
    return c;
  }

/// [c] must be hydrated (secrets in memory): a linked record's local fingerprint is taken here.
  Future<void> saveCollection(ApiCollection c) async {
    c.updatedAt = nowIso();
    final prev = _c[c.id];
    if (c.cloud == null) {
      await _tidyVariables(c.variables, prev?.variables);
    } else {
      await _captureBaseline(c.id, prev?.cloud, () async => (await hydratedCollection(c.id))!, (x) => (x.toJson(), x.auth));
    }
    c.cloud?.localHash = collectionFingerprint(c);
    await secrets.persistAuth(c.auth);
    await secrets.persistVariables(c.variables);
    final stored = c.copy();
    await _collections.put(c.id, stored.toJson());
    _c[c.id] = ApiCollection.fromJson(stored.toJson());
    _touch();
  }

  Future<ApiFolder> createFolder(String collectionId, String? parentId, String name) async {
    final f = ApiFolder(collectionId: collectionId, parentId: parentId, name: name.trim().isEmpty ? 'New folder' : name.trim(), order: _nextOrder(collectionId, parentId));
    await saveFolder(f);
    return f;
  }

  /// [f] must be hydrated (see [saveCollection]).
  Future<void> saveFolder(ApiFolder f) async {
    f.updatedAt = nowIso();
    if (f.cloud != null) await _captureBaseline(f.id, _f[f.id]?.cloud, () async => (await hydratedFolder(f.id))!, (x) => (x.toJson(), x.auth));
    f.cloud?.localHash = folderFingerprint(f);
    await secrets.persistAuth(f.auth);
    await _folders.put(f.id, f.toJson());
    _f[f.id] = ApiFolder.fromJson(f.toJson());
    _touch();
  }

  /// Saves the request definition (explicit Save). A new request without a collection is stored as
  /// standalone only when [collectionId] is given; otherwise it is placed in that collection/folder.
  Future<ApiRequest> saveRequest(ApiRequest r) async {
    if (r.collectionId != null && !_r.containsKey(r.id)) r.order = _nextOrder(r.collectionId!, r.folderId);
    r.updatedAt = nowIso();
    if (r.cloud != null) await _captureBaseline(r.id, _r[r.id]?.cloud, () async => (await hydratedRequest(r.id))!, (x) => (x.toJson(), x.auth));
    // [r] is hydrated at every call site, so its fingerprint matches what a Postman download would give.
    r.cloud?.localHash = requestFingerprint(r);
    await secrets.persistAuth(r.auth);
    await _requests.put(r.id, r.toJson());
    _r[r.id] = ApiRequest.fromJson(r.toJson());
    _touch();
    return r;
  }

  Future<void> _deleteRequestRecord(String id) async {
    final r = _r.remove(id);
    if (r == null) return;
    await secrets.deleteAuth(r.auth);
    await tokens.delete(id);
    await _requests.delete(id);
    await _dropAux(id);
  }

  Future<void> deleteRequest(String id) async {
    await _deleteRequestRecord(id);
    await recentIds.save(recentIds.value.where((x) => x != id).toList());
    _touch();
  }

  Future<void> deleteFolder(String id) async {
    final ids = {id, ...descendantFolderIds(id)};
    for (final r in _r.values.where((r) => ids.contains(r.folderId)).toList()) {
      await _deleteRequestRecord(r.id);
    }
    for (final fid in ids) {
      final f = _f.remove(fid);
      if (f != null) {
        await secrets.deleteAuth(f.auth);
        await tokens.delete(fid);
        await _folders.delete(fid);
        await _dropAux(fid);
      }
    }
    _touch();
  }

  Future<void> deleteCollection(String id) async {
    for (final r in _r.values.where((r) => r.collectionId == id).toList()) {
      await _deleteRequestRecord(r.id);
    }
    for (final f in _f.values.where((f) => f.collectionId == id).toList()) {
      _f.remove(f.id);
      await secrets.deleteAuth(f.auth);
      await tokens.delete(f.id);
      await _folders.delete(f.id);
      await _dropAux(f.id);
    }
    final c = _c.remove(id);
    if (c != null) {
      await secrets.deleteAuth(c.auth);
      await secrets.deleteVariables(c.variables);
      await tokens.delete(id);
      await _collections.delete(id);
      await _dropAux(id);
    }
    _touch();
  }

  Future<ApiRequest?> duplicateRequest(String id) async {
    final src = await hydratedRequest(id);
    if (src == null) return null;
    final copy = src.copy()
      ..id = Ids.uuid()
      ..name = '${src.name} copy'
      ..favorite = false
      ..cloud = null
      ..createdAt = nowIso();
    copy.auth?.secretRefs.clear();
    copy.order = src.order + 0.5;
    await saveRequest(copy);
    await _renumber(copy.collectionId!, copy.folderId);
    return copy;
  }

  /// Duplicates a folder subtree inside the same parent.
  Future<void> duplicateFolder(String id) async {
    final f = _f[id];
    if (f == null) return;
    await _copyFolderTree(f, f.collectionId, f.parentId, '${f.name} copy', f.order + 0.5);
    await _renumber(f.collectionId, f.parentId);
  }

  Future<void> _copyFolderTree(ApiFolder src, String collectionId, String? parentId, String name, double order) async {
    final h = await hydratedFolder(src.id);
    final nf = h!.copy()
      ..id = Ids.uuid()
      ..collectionId = collectionId
      ..parentId = parentId
      ..name = name
      ..cloud = null
      ..order = order;
    nf.auth?.secretRefs.clear();
    await saveFolder(nf);
    for (final child in children(src.collectionId, src.id)) {
      if (child.folder != null) {
        await _copyFolderTree(child.folder!, collectionId, nf.id, child.folder!.name, child.order);
      } else {
        final r = (await hydratedRequest(child.request!.id))!.copy()
          ..id = Ids.uuid()
          ..collectionId = collectionId
          ..folderId = nf.id
          ..cloud = null
          ..favorite = false;
        r.auth?.secretRefs.clear();
        await secrets.persistAuth(r.auth);
        await _requests.put(r.id, r.toJson());
        _r[r.id] = ApiRequest.fromJson(r.toJson());
      }
    }
  }

  Future<ApiCollection?> duplicateCollection(String id) async {
    final src = await hydratedCollection(id);
    if (src == null) return null;
    final nc = src.copy()
      ..id = Ids.uuid()
      ..name = '${src.name} copy'
      ..sourceId = null
      ..contentHash = null
      ..cloud = null;
    nc.auth?.secretRefs.clear();
    for (final v in nc.variables) {
      v.secretRef = null;
      v.localRef = null; // the copy gets its own stored local values
    }
    await saveCollection(nc);
    for (final child in children(id, null)) {
      if (child.folder != null) {
        await _copyFolderTree(child.folder!, nc.id, null, child.folder!.name, child.order);
      } else {
        final r = (await hydratedRequest(child.request!.id))!.copy()
          ..id = Ids.uuid()
          ..collectionId = nc.id
          ..cloud = null
          ..favorite = false;
        r.auth?.secretRefs.clear();
        await secrets.persistAuth(r.auth);
        await _requests.put(r.id, r.toJson());
        _r[r.id] = ApiRequest.fromJson(r.toJson());
      }
    }
    _touch();
    return nc;
  }

  Future<void> _renumber(String collectionId, String? parentId) async {
    final kids = children(collectionId, parentId);
    for (var i = 0; i < kids.length; i++) {
      final k = kids[i];
      if (k.order == i.toDouble()) continue;
      if (k.folder != null) {
        k.folder!.order = i.toDouble();
        await _folders.put(k.folder!.id, k.folder!.toJson());
      } else {
        k.request!.order = i.toDouble();
        await _requests.put(k.request!.id, k.request!.toJson());
      }
    }
    _touch();
  }

  /// Moves one sibling up/down within its container.
  Future<void> reorder(String collectionId, String? parentId, int from, int to) async {
    final kids = children(collectionId, parentId);
    if (from < 0 || from >= kids.length || to < 0 || to >= kids.length || from == to) return;
    final moved = kids.removeAt(from);
    kids.insert(to, moved);
    for (var i = 0; i < kids.length; i++) {
      final k = kids[i];
      if (k.folder != null) {
        k.folder!.order = i.toDouble();
        await _folders.put(k.folder!.id, k.folder!.toJson());
      } else {
        k.request!.order = i.toDouble();
        await _requests.put(k.request!.id, k.request!.toJson());
      }
    }
    _touch();
  }

  /// Moves a request to another collection/folder (appended at the end).
  Future<void> moveRequest(String id, String collectionId, String? folderId) async {
    final r = _r[id];
    if (r == null) return;
    final oldC = r.collectionId;
    final oldF = r.folderId;
    r
      ..collectionId = collectionId
      ..folderId = folderId
      ..order = _nextOrder(collectionId, folderId) + 1
      ..updatedAt = nowIso();
    await _requests.put(id, r.toJson());
    if (oldC != null) await _renumber(oldC, oldF);
    _touch();
  }

  /// Moves a folder (and its subtree) under another parent of the same collection. Refuses cycles.
  Future<bool> moveFolder(String id, String? newParentId) async {
    final f = _f[id];
    if (f == null) return false;
    if (newParentId == id || (newParentId != null && descendantFolderIds(id).contains(newParentId))) return false;
    final oldParent = f.parentId;
    f
      ..parentId = newParentId
      ..order = _nextOrder(f.collectionId, newParentId) + 1
      ..updatedAt = nowIso();
    await _folders.put(id, f.toJson());
    await _renumber(f.collectionId, oldParent);
    return true;
  }

  Future<void> renameCollection(String id, String name) async {
    final c = await hydratedCollection(id);
    if (c == null || name.trim().isEmpty) return;
    c.name = name.trim();
    await saveCollection(c);
  }

  Future<void> renameFolder(String id, String name) async {
    final f = await hydratedFolder(id);
    if (f == null || name.trim().isEmpty) return;
    f.name = name.trim();
    await saveFolder(f);
  }

  Future<void> setScriptsEnabled(String collectionId, bool enabled) async {
    final c = _c[collectionId];
    if (c == null) return;
    c
      ..scriptsEnabled = enabled
      ..updatedAt = nowIso();
    await _collections.put(c.id, c.toJson());
    _touch();
  }

  Future<void> toggleFavorite(String id) async {
    final r = _r[id];
    if (r == null) return;
    r.favorite = !r.favorite;
    await _requests.put(id, r.toJson());
    _touch();
  }

  Future<void> markUsed(String id) async {
    final list = [id, ...recentIds.value.where((x) => x != id)].take(20).toList();
    await recentIds.save(list);
    _touch();
  }

  // ───────────────────────────────────────────────────────── drafts

  /// Encrypted draft autosave (spec §9.3). The draft id equals the request id for saved requests, or a
  /// fresh id for a new request.
  Future<void> saveDraft(String draftId, ApiRequest draft) async {
    final params = await secrets.persistDraftAuth(draftId, draft.auth);
    await _drafts.put(draftId, {
      'id': draftId,
      'schema': apiRecordSchema,
      'requestId': _r.containsKey(draft.id) ? draft.id : null,
      'request': draft.toJson(),
      'draftSecretParams': params,
      'createdAt': draft.createdAt,
      'updatedAt': nowIso(),
    });
  }

  Future<ApiRequest?> loadDraft(String draftId) async {
    final raw = _drafts.get(draftId);
    if (raw is! Map) return null;
    try {
      final m = jsonMap(raw);
      final r = ApiRequest.fromJson(m['request']);
      await secrets.hydrateDraftAuth(draftId, r.auth, [for (final p in jsonList(m['draftSecretParams'])) str(p)]);
      return r;
    } catch (e) {
      Logger.logs('Corrupt API draft $draftId skipped: $e');
      return null;
    }
  }

  bool hasDraft(String draftId) => _drafts.containsKey(draftId);

  /// Unsaved new-request drafts (not attached to a saved request), newest first.
  List<(String id, String name, String updatedAt)> get newRequestDrafts {
    final out = <(String, String, String)>[];
    for (final k in _drafts.keys) {
      final m = jsonMap(_drafts.get(k));
      if (m['requestId'] != null) continue;
      out.add((k.toString(), str(jsonMap(m['request'])['name'], 'New request'), str(m['updatedAt'])));
    }
    out.sort((a, b) => b.$3.compareTo(a.$3));
    return out;
  }

  Future<void> discardDraft(String draftId) async {
    final m = jsonMap(_drafts.get(draftId));
    await secrets.deleteDraftAuth(draftId, [for (final p in jsonList(m['draftSecretParams'])) str(p)]);
    await _drafts.delete(draftId);
  }

  // ───────────────────────────────────────────────────────── Postman links

  static String baselineKey(String requestId) => 'baseline.$requestId';
  static String pendingKey(String requestId) => 'pending.$requestId';

  /// The last verified Postman copy of a linked request (stored without secret values).
  ApiRequest? baselineOf(String requestId) => _aux(baselineKey(requestId));

  /// The Postman version that arrived while the phone copy had changes (for the three-way review).
  ApiRequest? pendingRemoteOf(String requestId) => _aux(pendingKey(requestId));

  ApiRequest? _aux(String key) {
    final raw = _cloud.get(key);
    if (raw is! Map) return null;
    try {
      return ApiRequest.fromJson(jsonMap(raw)['request']);
    } catch (e) {
      Logger.logs('Corrupt Postman baseline $key skipped: $e');
      return null;
    }
  }

  /// Secret auth values of a baseline or pending record live in secure storage under keys owned by it.
  static String _auxSecretKey(String key, String param) => 'devfriend.secret.api.$key-$param';

  /// Writes a baseline or pending copy. [auth] carries the secret values (kept only in secure storage); null
  /// means they are not known, which a later rollback must not mistake for "there were none".
  Future<void> _putAux(String key, String id, Map<String, dynamic> record, {ApiAuth? auth, bool secretsKnown = false}) async {
    await _deleteAuxSecrets(key);
    final params = <String>[];
    if (auth != null) {
      for (final e in auth.values.entries) {
        if (!AuthTypes.isSecretParam(auth.type, e.key) || e.value.isEmpty || isPureReference(e.value)) continue;
        await secrets.store.write(_auxSecretKey(key, e.key), e.value);
        params.add(e.key);
      }
    }
    await _cloud.put(key, {..._auxRecord(key, id, record), if (secretsKnown) 'secretParams': params});
  }

  Future<void> _deleteAuxSecrets(String key) async {
    for (final p in jsonList(jsonMap(_cloud.get(key))['secretParams'])) {
      await secrets.store.delete(_auxSecretKey(key, str(p)));
    }
  }

  /// Fills [auth] with the secret values stored for [key]. False when they were never captured or are gone.
  Future<bool> _readAuxSecrets(String key, ApiAuth? auth) async {
    final params = jsonMap(_cloud.get(key))['secretParams'];
    if (params is! List) return false;
    var ok = true;
    for (final p in params.map(str)) {
      final v = await secrets.store.read(_auxSecretKey(key, p));
      if (v == null) {
        auth?.missingSecrets.add(p);
        ok = false;
      } else {
        auth?.values[p] = v;
      }
    }
    return ok;
  }

  Future<void> _dropAux(String id) async {
    for (final key in [baselineKey(id), pendingKey(id)]) {
      await _deleteAuxSecrets(key);
      await _cloud.delete(key);
    }
  }

  /// Before the first local change to a linked record that still matches Postman: keeps that version, with its
  /// secret values, so the change can be rolled back without a download.
  Future<void> _captureBaseline<T>(String id, CloudLink? stored, Future<T> Function() hydrated, (Map<String, dynamic>, ApiAuth?) Function(T) read) async {
    if (stored == null || stored.hasLocalChanges || stored.state == CloudState.conflict) return;
    final key = baselineKey(id);
    final (json, auth) = read(await hydrated());
    final known = jsonMap(jsonMap(_cloud.get(key))['request']);
    await _putAux(key, id, known.isEmpty ? json : known, auth: auth, secretsKnown: true);
  }

  Map<String, dynamic> _auxRecord(String key, String requestId, Map<String, dynamic> request) => {
        'id': key,
        'schema': apiRecordSchema,
        'kind': key.startsWith('baseline.') ? 'baseline' : 'pending',
        'requestId': requestId,
        'request': request,
        'createdAt': nowIso(),
        'updatedAt': nowIso(),
      };

  /// Linked collection of [accountId] for the Postman collection [remoteId], if cached.
  ApiCollection? linkedCollection(String accountId, String remoteId) => _c.values.where((c) => c.cloud != null && c.cloud!.accountId == accountId && c.cloud!.kind == 'collection' && c.cloud!.remoteId == remoteId).firstOrNull;

  ApiEnvironment? linkedEnvironment(String accountId, String remoteId) => _e.values.where((e) => e.cloud != null && e.cloud!.accountId == accountId && e.cloud!.remoteId == remoteId).firstOrNull;

  /// Linked collections and environments of one account and workspace.
  List<ApiCollection> linkedCollections(String accountId, {String? workspaceId}) => [
        for (final c in _c.values)
          if (c.cloud != null && c.cloud!.accountId == accountId && (workspaceId == null || c.cloud!.workspaceId == workspaceId)) c,
      ];

  List<ApiEnvironment> linkedEnvironments(String accountId, {String? workspaceId}) => [
        for (final e in _e.values)
          if (e.cloud != null && e.cloud!.accountId == accountId && (workspaceId == null || e.cloud!.workspaceId == workspaceId)) e,
      ];

  /// Requests of a linked collection that need attention (conflicts, deleted in Postman, local changes).
  List<ApiRequest> requestsWithState(String collectionId, bool Function(CloudLink) test) => [
        for (final r in _r.values)
          if (r.collectionId == collectionId && r.cloud != null && test(r.cloud!)) r,
      ];

  /// Folders of a linked collection that need attention.
  List<ApiFolder> foldersWithState(String collectionId, bool Function(CloudLink) test) => [
        for (final f in _f.values)
          if (f.collectionId == collectionId && f.cloud != null && test(f.cloud!)) f,
      ];

  // ───────────────────────────────────────────────────────── rollback of local changes

  CloudLink? _linkOf(LinkedKind kind, String id) => switch (kind) {
        LinkedKind.collection => _c[id]?.cloud,
        LinkedKind.folder => _f[id]?.cloud,
        LinkedKind.request => _r[id]?.cloud,
      };

  /// What [rollback] would undo. null when the record is gone or not linked to Postman.
  Future<RollbackPreview?> rollbackPreview(LinkedKind kind, String id) async {
    final link = _linkOf(kind, id);
    if (link == null) return null;
    final key = baselineKey(id);
    final base = jsonMap(jsonMap(_cloud.get(key))['request']);
    final restorable = base.isNotEmpty;
    final name = switch (kind) { LinkedKind.collection => _c[id]!.name, LinkedKind.folder => _f[id]!.name, LinkedKind.request => _r[id]!.name };
    var changes = const <FieldChange>[];
    if (restorable) {
      Future<void> fill(ApiAuth? to, ApiAuth? local) async {
        if (!await _readAuxSecrets(key, to) && to != null && local?.type == to.type) {
          // Unknown base secret: compare the rest of the auth fields only.
          for (final e in local!.values.entries) {
            if (AuthTypes.isSecretParam(to.type, e.key)) to.values.putIfAbsent(e.key, () => e.value);
          }
        }
      }

      switch (kind) {
        case LinkedKind.request:
          final local = (await hydratedRequest(id))!;
          final to = ApiRequest.fromJson(base);
          await fill(to.auth, local.auth);
          changes = requestDiff(local, to);
        case LinkedKind.folder:
          final local = (await hydratedFolder(id))!;
          final to = ApiFolder.fromJson(base);
          await fill(to.auth, local.auth);
          changes = containerDiff(beforeName: local.name, afterName: to.name, beforeDescription: local.description, afterDescription: to.description, beforeAuth: local.auth, afterAuth: to.auth, beforeEvents: local.events, afterEvents: to.events);
        case LinkedKind.collection:
          final local = (await hydratedCollection(id))!;
          final to = ApiCollection.fromJson(base);
          await fill(to.auth, local.auth);
          changes = containerDiff(beforeName: local.name, afterName: to.name, beforeDescription: local.description, afterDescription: to.description, beforeAuth: local.auth, afterAuth: to.auth, beforeEvents: local.events, afterEvents: to.events);
      }
    }
    return RollbackPreview(kind: kind, id: id, name: name, changes: changes, restorable: restorable, link: link, hasDraft: kind == LinkedKind.request && hasDraft(id));
  }

  /// Discards the local changes of exactly one linked record and restores its last synced version. Other
  /// records, variables' local values, favorites, assertions and chosen files are kept, and nothing is sent to
  /// Postman. A record in conflict also returns to the last synced version; the newer Postman version arrives
  /// with the next sync, because the phone copy no longer has changes to protect.
  Future<RollbackResult> rollback(LinkedKind kind, String id) async {
    final stored = _linkOf(kind, id);
    if (stored == null) return RollbackResult.notLinked;
    final key = baselineKey(id);
    final base = jsonMap(jsonMap(_cloud.get(key))['request']);
    final link = stored.copy()
      ..localHash = stored.baseHash
      ..pendingRemoteHash = null
      ..state = stored.state == CloudState.remoteDeleted ? CloudState.remoteDeleted : CloudState.synced;
    // Without a stored copy the content stays until the next sync, which then replaces it.
    var complete = false;

    /// Puts the base secrets into [to]; reuses the local secure-storage slots and removes unused ones.
    Future<void> restoreAuth(ApiAuth? to, ApiAuth? local, String Function() fingerprint) async {
      final lost = <String>{};
      final known = await _readAuxSecrets(key, to);
      if (!known && to != null && local?.type == to.type) {
        // Older baselines did not keep secrets: the phone's value is right only if the fingerprint proves it.
        final added = <String>[];
        for (final e in local!.values.entries) {
          if (!AuthTypes.isSecretParam(to.type, e.key) || (to.values[e.key] ?? '').isNotEmpty) continue;
          to.values[e.key] = e.value;
          added.add(e.key);
        }
        if (fingerprint() != stored.baseHash) {
          for (final p in added) {
            to.values.remove(p);
          }
          lost.addAll(added);
        }
      }
      complete = fingerprint() == stored.baseHash;
      if (to != null) {
        to.secretRefs = {
          if (local != null && local.type == to.type)
            for (final e in local.secretRefs.entries)
              if ((to.values[e.key] ?? '').isNotEmpty) e.key: e.value,
        };
        await secrets.persistAuth(to);
        // A reference without a stored value reads as "secret missing", never as an empty secret.
        for (final p in lost) {
          to.secretRefs[p] = ApiSecrets.newRef();
        }
      }
      for (final ref in {...?local?.secretRefs.values}.difference({...?to?.secretRefs.values})) {
        await secrets.store.delete(ref);
      }
    }

    void finish() {
      // Unverified content must be read again: forgetting the remote version makes the next sync replace it.
      if (!complete) link.remoteHash = null;
    }

    switch (kind) {
      case LinkedKind.request:
        final local = (await hydratedRequest(id))!;
        var next = _r[id]!;
        if (base.isNotEmpty) {
          next = carryLocalRequestFields(ApiRequest.fromJson(base), local)
            ..collectionId = local.collectionId
            ..folderId = local.folderId
            ..order = local.order;
          await restoreAuth(next.auth, local.auth, () => requestFingerprint(next));
        }
        finish();
        next
          ..cloud = link
          ..updatedAt = nowIso();
        await _requests.put(id, next.toJson());
        _r[id] = ApiRequest.fromJson(next.toJson());
        if (hasDraft(id)) await discardDraft(id);
      case LinkedKind.folder:
        final next = (await hydratedFolder(id))!;
        if (base.isNotEmpty) {
          final b = ApiFolder.fromJson(base);
          final localAuth = next.auth;
          next
            ..name = b.name
            ..description = b.description
            ..events = b.events
            ..auth = b.auth;
          await restoreAuth(next.auth, localAuth, () => folderFingerprint(next));
        }
        finish();
        next
          ..cloud = link
          ..updatedAt = nowIso();
        await _folders.put(id, next.toJson());
        _f[id] = ApiFolder.fromJson(next.toJson());
      case LinkedKind.collection:
        final next = (await hydratedCollection(id))!;
        if (base.isNotEmpty) {
          final b = ApiCollection.fromJson(base);
          final localAuth = next.auth;
          next
            ..name = b.name
            ..description = b.description
            ..events = b.events
            ..auth = b.auth;
          await restoreAuth(next.auth, localAuth, () => collectionFingerprint(next));
        }
        finish();
        next
          ..cloud = link
          ..updatedAt = nowIso();
        await _collections.put(id, next.toJson());
        _c[id] = ApiCollection.fromJson(next.toJson());
    }
    await _deleteAuxSecrets(pendingKey(id));
    await _cloud.delete(pendingKey(id));
    if (!complete || stored.state == CloudState.conflict) await _forceDownload(kind == LinkedKind.collection ? id : (_r[id]?.collectionId ?? _f[id]?.collectionId));
    _touch();
    return complete ? RollbackResult.restored : RollbackResult.needsSync;
  }

  /// Sync skips a collection that Postman has not changed since the last download. Forgetting that date makes
  /// the next sync read it again.
  Future<void> _forceDownload(String? collectionId) async {
    final c = _c[collectionId];
    if (c?.cloud == null) return;
    c!.cloud!.remoteUpdatedAt = null;
    await _collections.put(c.id, c.toJson());
  }

  /// Merges a downloaded collection into its local copy (or creates it) and writes the result. The
  /// collection record is written first so an interrupted refresh can be completed by the next one; every
  /// record keeps its local id, so drafts, history and favorites stay attached.
  Future<CloudApplyResult> applyCloudCollection(ImportedCollection remote, CloudLink link) async {
    await ensureLoaded();
    final existing = linkedCollection(link.accountId, link.remoteId);
    final local = existing == null ? null : await hydratedCollection(existing.id);
    final localFolders = [
      for (final f in _f.values)
        if (existing != null && f.collectionId == existing.id) f.copy(),
    ];
    final localRequests = [
      for (final r in _r.values)
        if (existing != null && r.collectionId == existing.id) r.copy(),
    ];
    final kept = Set<Object>.identity()
      ..addAll(localFolders)
      ..addAll(localRequests);
    final m = mergeCloudCollection(remote: remote, collectionLink: link, local: local, localFolders: localFolders, localRequests: localRequests);

    // The collection is either the downloaded one or the hydrated local copy, so writing its secrets is safe.
    final c = m.collection;
    await secrets.persistAuth(c.auth);
    await secrets.persistVariables(c.variables);
    await _collections.put(c.id, c.toJson());
    _c[c.id] = ApiCollection.fromJson(c.toJson());

    final folderBatch = <String, dynamic>{};
    for (final f in m.folders) {
      if (!kept.contains(f)) await secrets.persistAuth(f.auth);
      folderBatch[f.id] = f.toJson();
    }
    if (folderBatch.isNotEmpty) await _folders.putAll(folderBatch);
    for (final f in m.folders) {
      _f[f.id] = ApiFolder.fromJson(f.toJson());
    }

    const chunk = 250;
    for (var i = 0; i < m.requests.length; i += chunk) {
      final batch = <String, dynamic>{};
      for (final r in m.requests.skip(i).take(chunk)) {
        if (!kept.contains(r)) await secrets.persistAuth(r.auth);
        batch[r.id] = r.toJson();
      }
      await _requests.putAll(batch);
      for (final r in m.requests.skip(i).take(chunk)) {
        _r[r.id] = ApiRequest.fromJson(r.toJson());
      }
      await Future<void>.delayed(Duration.zero);
    }
    // A record that follows Postman again needs no copy of an older version.
    for (final id in [
      ...m.baselines.keys,
      for (final f in m.folders)
        if (!(f.cloud?.hasLocalChanges ?? true)) f.id,
      if (!c.cloud!.hasLocalChanges) c.id,
    ]) {
      if (_cloud.containsKey(baselineKey(id))) {
        await _deleteAuxSecrets(baselineKey(id));
        await _cloud.delete(baselineKey(id));
      }
    }
    for (final e in m.pendingRemote.entries) {
      final p = ApiRequest.fromJson(e.value);
      await _putAux(pendingKey(e.key), e.key, p.toJson(), auth: p.auth, secretsKnown: true);
    }
    final aux = <String, dynamic>{
      for (final e in m.baselines.entries) baselineKey(e.key): _auxRecord(baselineKey(e.key), e.key, e.value),
    };
    if (aux.isNotEmpty) await _cloud.putAll(aux);
    // A request that follows Postman again has no pending remote version any more.
    final cleared = [for (final id in m.baselines.keys) if (_cloud.containsKey(pendingKey(id))) pendingKey(id)];
    for (final key in cleared) {
      await _deleteAuxSecrets(key);
    }
    if (cleared.isNotEmpty) await _cloud.deleteAll(cleared);
    for (final ref in m.staleSecretRefs) {
      try {
        await secrets.store.delete(ref);
      } catch (_) {}
    }
    _touch();
    return CloudApplyResult(m, c.id);
  }

  /// Marks a linked collection (and its records) as removed from Postman or no longer readable. Nothing is
  /// deleted: the phone copy stays usable.
  Future<void> markCollectionRemoteDeleted(String collectionId) async {
    final c = _c[collectionId];
    if (c?.cloud == null || c!.cloud!.state == CloudState.remoteDeleted) return;
    c.cloud!.state = CloudState.remoteDeleted;
    await _collections.put(c.id, c.toJson());
    _touch();
  }

  /// Refreshes a linked environment (or workspace globals) while keeping every local value.
  Future<({ApiEnvironment env, bool created, bool changed})> applyCloudEnvironment(ApiEnvironment remote, CloudLink link) async {
    await ensureLoaded();
    final local = link.kind == 'globals' ? _cg[link.scopeKey] : linkedEnvironment(link.accountId, link.remoteId);
    final storedGlobals = local != null && link.kind == 'globals' && _cloud.containsKey(local.id);
    final created = local == null || (link.kind == 'globals' && !storedGlobals);
    if (link.kind == 'globals') {
      remote
        ..kind = 'globals'
        ..name = 'Postman globals';
    }
    final merged = mergeCloudEnvironment(remote: remote, link: link, local: local);
    for (final ref in merged.staleRefs) {
      try {
        await secrets.store.delete(ref);
      } catch (_) {}
    }
    await saveEnvironment(merged.env);
    return (env: merged.env, created: created, changed: merged.changed || created);
  }

  Future<void> markEnvironmentRemoteDeleted(ApiEnvironment env) async {
    if (env.cloud == null || env.cloud!.state == CloudState.remoteDeleted) return;
    env.cloud!.state = CloudState.remoteDeleted;
    await saveEnvironment(env);
  }

  /// Records the outcome of a verified save to Postman: the request, its link and its baseline change
  /// together. [saved] is the hydrated local request; [verified] the copy read back from Postman. With
  /// [inSync] false (Postman stored some fields differently) the phone copy shows as changed.
  Future<ApiRequest> commitPublished({required ApiRequest saved, required CloudLink link, required ApiRequest verified, bool inSync = true}) async {
    final rh = requestFingerprint(verified);
    saved.cloud = link
      ..remoteHash = rh
      ..baseHash = rh
      ..state = CloudState.synced
      ..pendingRemoteHash = null
      ..verifiedAt = nowIso();
    if (saved.collectionId != null && !_r.containsKey(saved.id)) saved.order = _nextOrder(saved.collectionId!, saved.folderId);
    saved.updatedAt = nowIso();
    // What Postman now holds is the confirmed content, so the phone copy counts as synced with it.
    saved.cloud!.localHash = inSync ? rh : requestFingerprint(saved);
    await secrets.persistAuth(saved.auth);
    final baseline = (verified.copy()..id = saved.id).toJson();
    await _requests.put(saved.id, saved.toJson());
    await _putAux(baselineKey(saved.id), saved.id, baseline, auth: verified.auth, secretsKnown: true);
    await _deleteAuxSecrets(pendingKey(saved.id));
    await _cloud.delete(pendingKey(saved.id));
    _r[saved.id] = ApiRequest.fromJson(saved.toJson());
    _touch();
    return saved;
  }

  /// Conflict resolution: the phone copy takes the Postman version (from the pending copy). Device-only
  /// data and stored secrets are kept.
  Future<bool> usePendingRemote(String requestId) async {
    final pending = pendingRemoteOf(requestId);
    final local = _r[requestId];
    if (pending == null || local?.cloud == null) return false;
    final merged = carryLocalRequestFields(pending, local!.copy())
      ..collectionId = local.collectionId
      ..folderId = local.folderId
      ..order = local.order;
    final rh = local.cloud!.pendingRemoteHash ?? requestFingerprint(merged);
    merged.cloud = local.cloud!.copy()
      ..remoteHash = rh
      ..baseHash = rh
      ..localHash = rh
      ..state = CloudState.synced
      ..pendingRemoteHash = null
      ..verifiedAt = nowIso();
    merged.updatedAt = nowIso();
    // The Postman version brings its own secret auth values; without them the phone keeps its stored ones.
    if (!await _readAuxSecrets(pendingKey(requestId), merged.auth)) await secrets.hydrateAuth(merged.auth);
    await secrets.persistAuth(merged.auth);
    await _requests.put(merged.id, merged.toJson());
    await _putAux(baselineKey(requestId), requestId, pending.toJson(), auth: merged.auth, secretsKnown: true);
    await _deleteAuxSecrets(pendingKey(requestId));
    await _cloud.delete(pendingKey(requestId));
    _r[merged.id] = ApiRequest.fromJson(merged.toJson());
    _touch();
    return true;
  }

  /// Conflict resolution: keeps the phone copy; the Postman version becomes the new base, so the phone
  /// copy shows as changed and can be saved to Postman later with explicit confirmation.
  Future<void> keepLocalCopy(String requestId) async {
    final local = _r[requestId];
    final l = local?.cloud;
    if (local == null || l == null) return;
    final pending = pendingRemoteOf(requestId);
    if (l.pendingRemoteHash != null) {
      l
        ..remoteHash = l.pendingRemoteHash
        ..baseHash = l.pendingRemoteHash;
    }
    l
      ..state = CloudState.synced
      ..pendingRemoteHash = null;
    await _requests.put(local.id, local.toJson());
    if (pending != null) {
      final known = await _readAuxSecrets(pendingKey(requestId), pending.auth);
      await _putAux(baselineKey(requestId), requestId, pending.toJson(), auth: pending.auth, secretsKnown: known);
    }
    await _deleteAuxSecrets(pendingKey(requestId));
    await _cloud.delete(pendingKey(requestId));
    _touch();
  }

  /// Records that Postman holds a different version than the one this phone last saw ([remote] is kept,
  /// without secret values, for the three-way review).
  Future<void> markRequestConflict(String requestId, ApiRequest remote, String remoteHash) async {
    final r = _r[requestId];
    if (r?.cloud == null) return;
    r!.cloud!
      ..state = CloudState.conflict
      ..pendingRemoteHash = remoteHash
      ..verifiedAt = nowIso();
    await _requests.put(r.id, r.toJson());
    await _putAux(pendingKey(requestId), requestId, (remote.copy()..id = requestId).toJson(), auth: remote.auth, secretsKnown: true);
    _touch();
  }

  Future<void> markRequestRemoteDeleted(String requestId) async {
    final r = _r[requestId];
    if (r?.cloud == null || r!.cloud!.state == CloudState.remoteDeleted) return;
    r.cloud!.state = CloudState.remoteDeleted;
    await _requests.put(r.id, r.toJson());
    _touch();
  }

  /// Unlinks a request whose Postman copy was deleted: it becomes a phone-only request.
  Future<void> unlinkRequest(String requestId) async {
    final r = _r[requestId];
    if (r == null) return;
    r.cloud = null;
    await _requests.put(r.id, r.toJson());
    await _dropAux(requestId);
    _touch();
  }

  CloudCacheStats cloudCacheStats(String accountId) {
    final cols = linkedCollections(accountId);
    final ids = {for (final c in cols) c.id};
    final reqs = _r.values.where((r) => ids.contains(r.collectionId)).toList();
    final changed = reqs.where((r) => r.cloud != null && (r.cloud!.hasLocalChanges || r.cloud!.state == CloudState.conflict)).length + cols.where((c) => c.cloud!.hasLocalChanges).length;
    final unlinked = reqs.where((r) => r.cloud == null).length;
    return CloudCacheStats(collections: cols.length, requests: reqs.length, environments: linkedEnvironments(accountId).length + _cg.values.where((g) => g.cloud?.accountId == accountId && _cloud.containsKey(g.id)).length, locallyChanged: changed + unlinked);
  }

  /// Removes every cached record of one Postman account (and only that account), with their secrets.
  Future<void> removeCloudData(String accountId) async {
    await ensureLoaded();
    for (final c in linkedCollections(accountId)) {
      await deleteCollection(c.id);
    }
    for (final e in linkedEnvironments(accountId)) {
      await deleteEnvironment(e.id);
    }
    for (final g in _cg.values.where((g) => g.cloud?.accountId == accountId).toList()) {
      await secrets.deleteVariables(g.variables);
      await _cloud.delete(g.id);
      _cg.remove(g.cloud!.scopeKey);
    }
    _touch();
  }

  // ───────────────────────────────────────────────────────── import

  /// Builds the plan with conflicts detected by retained source id and content hash (never by name alone).
  /// Records linked to a Postman account are never matched: a file is not a cloud link. Identical content
  /// defaults to Skip, so importing the same file twice creates no duplicates.
  List<ImportPlanItem> planImport(ImportBundle bundle) {
    final localCols = _c.values.where((c) => c.cloud == null);
    final localEnvs = _e.values.where((e) => e.cloud == null);
    final out = <ImportPlanItem>[];
    for (final s in bundle.items.where((s) => s.kind != SourceKind.skipped)) {
      final ic = s.collection;
      if (ic != null) {
        final match = localCols.where((c) => (ic.collection.sourceId != null && c.sourceId == ic.collection.sourceId) || (ic.collection.contentHash != null && c.contentHash == ic.collection.contentHash)).firstOrNull;
        final identical = match != null && ic.collection.contentHash != null && match.contentHash == ic.collection.contentHash;
        final item = ImportPlanItem(s, conflictId: match?.id, conflictReason: match == null ? null : (identical ? 'Identical to "${match.name}"' : 'Same source collection as "${match.name}"'));
        if (identical) item.choice = ConflictChoice.skip;
        out.add(item);
        continue;
      }
      final ie = s.environment!;
      if (ie.environment.isGlobals) {
        final existing = globals.variables.map((v) => v.key).toSet();
        final clash = ie.environment.variables.where((v) => existing.contains(v.key)).length;
        out.add(ImportPlanItem(s, conflictReason: clash == 0 ? null : '$clash global${clash == 1 ? '' : 's'} already exist'));
        continue;
      }
      final match = localEnvs.where((e) => (ie.environment.sourceId != null && e.sourceId == ie.environment.sourceId) || (ie.environment.contentHash != null && e.contentHash == ie.environment.contentHash)).firstOrNull;
      final identical = match != null && ie.environment.contentHash != null && match.contentHash == ie.environment.contentHash;
      final item = ImportPlanItem(s, conflictId: match?.id, conflictReason: match == null ? null : (identical ? 'Identical to environment "${match.name}"' : 'Matches environment "${match.name}"'));
      if (identical) item.choice = ConflictChoice.skip;
      out.add(item);
    }
    return out;
  }

  String _uniqueName(String name, Iterable<String> existing) {
    final names = existing.map((n) => n.toLowerCase()).toSet();
    if (!names.contains(name.toLowerCase())) return name;
    var i = 2;
    while (names.contains('$name ($i)'.toLowerCase())) {
      i++;
    }
    return '$name ($i)';
  }

  /// Commits the selected plan items through a journal: new records are written first, replaced records
  /// are deleted afterwards. Cancel (or a crash) before the commit point removes every added record, so the
  /// active data is unchanged (spec §4.2, §9.4).
  Future<ImportResult> commitImport(List<ImportPlanItem> plan, {GlobalsChoice globalsChoice = GlobalsChoice.mergeKeepExisting, ImportCancel? cancel, void Function(double)? onProgress}) async {
    await ensureLoaded();
    final result = ImportResult();
    final added = <String, List<String>>{Boxes.apiCollections: [], Boxes.apiFolders: [], Boxes.apiRequests: [], Boxes.apiEnvironments: []};
    final addedSecrets = <String>[];
    final toDeleteCollections = <String>[];
    final toDeleteEnvs = <String>[];
    final prefs = HiveService.to.openedBox(Boxes.toolPreferences);
    Future<void> journal(String phase) => prefs.put(_journalKey, {'phase': phase, 'added': added, 'secrets': addedSecrets, 'deleteCollections': toDeleteCollections, 'deleteEnvironments': toDeleteEnvs});

    final selected = plan.where((p) => p.selected && p.choice != ConflictChoice.skip).toList();
    result.skipped = plan.length - selected.length;
    final total = selected.fold<int>(0, (n, p) => n + 1 + (p.source.collection?.requests.length ?? 0) + (p.source.collection?.folders.length ?? 0));
    var done = 0;
    void tick([int n = 1]) {
      done += n;
      if (total > 0) onProgress?.call(done / total);
    }

    Map<String, dynamic>? globalsBackup;
    try {
      await journal('adding');
      final names = _c.values.map((c) => c.name).toList();
      for (final p in selected) {
        cancel?.check();
        final ic = p.source.collection;
        if (ic != null) {
          final c = ic.collection;
          if (p.choice == ConflictChoice.replace && p.conflictId != null) {
            toDeleteCollections.add(p.conflictId!);
            result.replaced++;
          } else {
            c.name = _uniqueName(c.name, names);
          }
          names.add(c.name);
          await _persistSecretsTracked(c.auth, addedSecrets);
          await secrets.persistVariables(c.variables);
          addedSecrets.addAll(c.variables.map((v) => v.secretRef).whereType<String>());
          added[Boxes.apiCollections]!.add(c.id);
          await journal('adding');
          await _collections.put(c.id, c.toJson());
          final folderBatch = <String, dynamic>{};
          for (final f in ic.folders) {
            await _persistSecretsTracked(f.auth, addedSecrets);
            folderBatch[f.id] = f.toJson();
          }
          added[Boxes.apiFolders]!.addAll(folderBatch.keys);
          await journal('adding');
          await _folders.putAll(folderBatch);
          tick(1 + ic.folders.length);
          const chunk = 250;
          for (var i = 0; i < ic.requests.length; i += chunk) {
            cancel?.check();
            final batch = <String, dynamic>{};
            for (final r in ic.requests.skip(i).take(chunk)) {
              await _persistSecretsTracked(r.auth, addedSecrets);
              batch[r.id] = r.toJson();
            }
            added[Boxes.apiRequests]!.addAll(batch.keys);
            await journal('adding');
            await _requests.putAll(batch);
            tick(batch.length);
            await Future<void>.delayed(Duration.zero); // keep the UI responsive
          }
          result.collections++;
          result.folders += ic.folders.length;
          result.requests += ic.requests.length;
          continue;
        }
        final env = p.source.environment!.environment;
        if (env.isGlobals) {
          if (globalsChoice == GlobalsChoice.skip) {
            result.skipped++;
            tick();
            continue;
          }
          globalsBackup ??= globals.toJson();
          final g = globals;
          for (final v in env.variables) {
            final idx = g.variables.indexWhere((x) => x.key == v.key);
            if (idx < 0) {
              g.variables.add(v);
            } else if (globalsChoice == GlobalsChoice.replaceConflicting) {
              g.variables[idx] = v..id = g.variables[idx].id;
            }
          }
          await secrets.persistVariables(g.variables);
          addedSecrets.addAll(env.variables.map((v) => v.secretRef).whereType<String>());
          await journal('adding');
          await _globals.put(g.id, g.toJson());
          result.globals++;
          tick();
          continue;
        }
        if (p.choice == ConflictChoice.replace && p.conflictId != null) {
          toDeleteEnvs.add(p.conflictId!);
          result.replaced++;
        } else {
          env.name = _uniqueName(env.name, _e.values.map((e) => e.name));
        }
        await secrets.persistVariables(env.variables);
        addedSecrets.addAll(env.variables.map((v) => v.secretRef).whereType<String>());
        added[Boxes.apiEnvironments]!.add(env.id);
        await journal('adding');
        await _envs.put(env.id, env.toJson());
        result.environments++;
        tick();
      }
      cancel?.check();
      // Commit point: from here on the import is applied; replaced records are removed.
      await journal('deleting');
      for (final id in toDeleteCollections) {
        await deleteCollection(id);
      }
      for (final id in toDeleteEnvs) {
        final wasActive = activeEnvironmentId.value == id;
        await deleteEnvironment(id);
        final replacement = plan.firstWhereOrNull((p) => p.conflictId == id)?.source.environment?.environment.id;
        if (wasActive && replacement != null) await activeEnvironmentId.save(replacement);
      }
      await prefs.delete(_journalKey);
    } catch (e) {
      await _rollback(added, addedSecrets);
      if (globalsBackup != null) {
        await _globals.put(globalsBackup['id'], globalsBackup);
      }
      await prefs.delete(_journalKey);
      await reload();
      rethrow;
    }
    await reload();
    return result;
  }

  Future<void> _persistSecretsTracked(ApiAuth? a, List<String> sink) async {
    await secrets.persistAuth(a);
    if (a != null) sink.addAll(a.secretRefs.values);
  }

  Future<void> _rollback(Map<String, List<String>> added, List<String> secretRefs) async {
    final boxes = {Boxes.apiCollections: _collections, Boxes.apiFolders: _folders, Boxes.apiRequests: _requests, Boxes.apiEnvironments: _envs};
    for (final e in added.entries) {
      final b = boxes[e.key];
      if (b != null && e.value.isNotEmpty) await b.deleteAll(e.value);
    }
    for (final r in secretRefs) {
      try {
        await secrets.store.delete(r);
      } catch (_) {}
    }
  }

  /// Interrupted-import recovery: an import that crashed before its commit point is rolled back; one that
  /// crashed while deleting replaced records finishes the deletes.
  Future<void> _recoverJournal() async {
    final prefs = HiveService.to.openedBox(Boxes.toolPreferences);
    final j = prefs.get(_journalKey);
    if (j is! Map) return;
    final m = jsonMap(j);
    try {
      if (m['phase'] == 'adding') {
        await _rollback({for (final e in jsonMap(m['added']).entries) e.key: [for (final x in jsonList(e.value)) str(x)]}, [for (final x in jsonList(m['secrets'])) str(x)]);
        Logger.logs('Rolled back an interrupted API import');
      } else if (m['phase'] == 'deleting') {
        final cols = [for (final x in jsonList(m['deleteCollections'])) str(x)];
        final envs = [for (final x in jsonList(m['deleteEnvironments'])) str(x)];
        for (final id in cols) {
          await _folders.deleteAll(_folders.keys.where((k) => jsonMap(_folders.get(k))['collectionId'] == id).toList());
          await _requests.deleteAll(_requests.keys.where((k) => jsonMap(_requests.get(k))['collectionId'] == id).toList());
          await _collections.delete(id);
        }
        await _envs.deleteAll(envs);
      }
    } finally {
      await prefs.delete(_journalKey);
    }
  }
}
