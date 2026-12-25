import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../routes/app_pages.dart';
import '../../app/utils/custom_functions/logger.dart';
import '../../app/config/app_theme.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_functions/format.dart';
import '../../app/utils/custom_functions/ids.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_io.dart';
import '../../app/utils/custom_widgets/df_local.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import '../../app/utils/custom_widgets/df_prompt.dart';
import '../../data/repositories/api_lab/api_workspace.dart';
import '../../domain/api_lab/curl.dart';
import '../../domain/api_lab/model.dart';
import '../../domain/api_lab/postman_cloud.dart';
import '../../domain/api_lab/request_builder.dart';
import '../../domain/api_lab/variable_suggest.dart';
import '../../domain/api_lab/variables.dart';
import '../../data/services/api_lab/api_lab_service.dart';
import '../../data/services/api_lab/postman_service.dart';
import 'widgets/api_widgets.dart';
import 'widgets/editors.dart';
import 'widgets/postman_widgets.dart';
import 'widgets/response_panel.dart';
import 'widgets/script_review.dart';
import 'widgets/variable_fields.dart';

const _tabs = ['Params', 'Auth', 'Headers', 'Body', 'Scripts', 'Settings'];

/// Canonical form used for the dirty indicator (identity, ordering and timestamps excluded).
String canonicalRequest(ApiRequest r) {
  final m = r.toJson(includeSecrets: true)..removeWhere((k, _) => const {'id', 'createdAt', 'updatedAt', 'order', 'favorite'}.contains(k));
  final a = r.auth;
  m['auth'] = a == null ? null : {'type': a.type, 'values': a.values};
  return jsonEncode(m);
}

/// API-S06 / S07 / S09 request editor.
class RequestEditorController extends GetxController {
  final ws = ApiWorkspace.to;
  final svc = ApiLabService.to;
  final pm = PostmanService.to;

  ApiRequest draft = ApiRequest();
  late String draftId;
  String _baseline = '';

  final ready = false.obs;
  final loadError = RxnString();
  final rev = 0.obs;
  final dirty = false.obs;
  final restored = false.obs;
  final sending = false.obs;
  final received = 0.obs;
  final total = RxnInt();
  final result = Rxn<ExecutionResult>();
  final plan = Rxn<SendPlan>();
  final tab = 'Params'.obs;
  final preflightOpen = false.obs;
  final publishing = false.obs;

  /// Whether the inline row of further actions is shown.
  final actionsOpen = false.obs;

  /// Requests sent to the target API from this editor (none of them writes to Postman).
  int sentCount = 0;

  /// Bumped when [draft] is replaced, so stateful row editors rebuild from the new object.
  int epoch = 0;

  final url = VarHighlightController();
  final name = TextEditingController();
  final bodyText = VarHighlightController();
  final gqlQuery = VarHighlightController();
  final gqlVars = TextEditingController();
  final preScript = TextEditingController();
  final testScript = TextEditingController();
  final responseKey = GlobalKey();

  VarStatus? Function(String)? lookup;

  /// Variables that apply to this request, for autocomplete.
  ResolutionContext? vars;
  CancelToken? _cancel;
  Timer? _saveTimer;
  Timer? _planTimer;
  Worker? _wsWorker;

  bool get isSaved => ws.request(draft.id) != null;

  @override
  void onInit() {
    super.onInit();
    unawaited(pm.restore());
    _open();
  }

  Future<void> _open() async {
    try {
      await ws.ensureLoaded();
      if (ws.loadError.value != null) {
        loadError.value = ws.loadError.value;
        return;
      }
      final args = Get.arguments is Map ? Get.arguments as Map : const {};
      final requestId = args['requestId'] as String?;
      final newDraft = args['draftId'] as String?;
      if (requestId != null) {
        final saved = await ws.hydratedRequest(requestId);
        if (saved == null) {
          loadError.value = 'This request no longer exists.';
          return;
        }
        draftId = requestId;
        _baseline = canonicalRequest(saved);
        final d = ws.hasDraft(requestId) ? await ws.loadDraft(requestId) : null;
        draft = d ?? saved;
        restored.value = d != null;
        unawaited(ws.markUsed(requestId));
      } else if (newDraft != null) {
        final d = await ws.loadDraft(newDraft);
        draft = d ?? ApiRequest();
        draftId = newDraft;
        draft.id = newDraft;
        _baseline = canonicalRequest(ApiRequest(collectionId: draft.collectionId, folderId: draft.folderId));
        restored.value = d != null;
      } else if (args['request'] is ApiRequest) {
        draft = (args['request'] as ApiRequest).copy();
        draftId = draft.id;
        _baseline = canonicalRequest(ApiRequest());
      } else {
        draft = ApiRequest(collectionId: args['collectionId'] as String?, folderId: args['folderId'] as String?);
        draftId = draft.id;
        _baseline = canonicalRequest(ApiRequest(collectionId: draft.collectionId, folderId: draft.folderId));
      }
      _syncText();
      dirty.value = canonicalRequest(draft) != _baseline;
      if (dirty.value && !restored.value) _scheduleSave();
      _wsWorker = ever(ws.revision, (_) {
        _refreshLookup();
        _schedulePlan();
        rev.value++;
      });
      _refreshLookup();
      ready.value = true;
      await refreshPlan();
    } catch (e) {
      Logger.logs('Request editor open failed: $e');
      loadError.value = 'The request could not be opened: $e';
    }
  }

  void _syncText() {
    url.text = draft.rawUrl;
    name.text = draft.name;
    bodyText.text = draft.body.raw;
    gqlQuery.text = draft.body.graphqlQuery;
    gqlVars.text = draft.body.graphqlVariables;
    preScript.text = _event(ScriptListen.preRequest)?.source ?? '';
    testScript.text = _event(ScriptListen.test)?.source ?? '';
    epoch++;
  }

  ApiEvent? _event(String listen) => draft.events.firstWhereOrNull((e) => e.listen == listen);

  void setScript(String listen, String source) {
    final e = _event(listen);
    if (e == null) {
      if (source.trim().isEmpty) return;
      draft.events.add(ApiEvent(listen: listen, source: source));
    } else {
      e.source = source;
    }
    changed();
  }

  void _refreshLookup() {
    final chain = plan.value?.chain ?? const RequestChain();
    final ctx = vars = svc.contextFor(chain);
    final l = lookupFor(ctx);
    lookup = l;
    url.lookup = l;
    bodyText.lookup = l;
    gqlQuery.lookup = l;
  }

  /// Every edit goes through here: dirty indicator, debounced encrypted autosave, debounced preflight.
  void changed() {
    rev.value++;
    dirty.value = canonicalRequest(draft) != _baseline;
    _scheduleSave();
    _schedulePlan();
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), flush);
  }

  void _schedulePlan() {
    _planTimer?.cancel();
    _planTimer = Timer(const Duration(milliseconds: 300), refreshPlan);
  }

  /// Writes (or removes) the encrypted draft now.
  Future<void> flush() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    if (!ready.value) return;
    try {
      if (dirty.value) {
        await ws.saveDraft(draftId, draft);
      } else if (ws.hasDraft(draftId)) {
        await ws.discardDraft(draftId);
      }
    } catch (e) {
      Logger.logs('Draft autosave failed: $e');
    }
  }

  Future<void> refreshPlan() async {
    _planTimer?.cancel();
    if (!ready.value) return;
    try {
      plan.value = await svc.plan(draft);
      _refreshLookup();
      rev.value++;
    } catch (e) {
      Logger.logs('Preflight failed: $e');
    }
  }

  void onUrlChanged(String s) {
    draft.setRawUrl(s);
    changed();
  }

  // ─────────────────────────────────────────── variables

  /// Where a variable created from this request goes: the active environment, else the Postman collection
  /// (phone globals do not apply to its requests), else the phone's globals.
  (String, Future<void> Function(Map<String, String?>)) _variableTarget() {
    final env = ws.activeEnvironment;
    if (env != null) return (env.name, (ch) => ws.applyVariableChanges(ws.environment(env.id)!, ch));
    final col = ws.collection(draft.collectionId);
    if (col?.cloud != null) return ('${col!.name} (this phone)', (ch) => ws.applyCollectionVariableChanges(col.id, ch));
    return ('Globals', (ch) => ws.applyVariableChanges(ws.globals, ch));
  }

  /// Asks for a value and stores it where this request can use it.
  Future<void> createVariable(BuildContext context, String name, {String initial = ''}) async {
    final (target, write) = _variableTarget();
    final value = await dfPrompt(context, title: 'Set {{$name}}', label: 'Value in $target', initial: initial, code: true, allowEmpty: true);
    if (value == null) return;
    try {
      await write({name: value});
      await refreshPlan();
      DfFeedback.toast('Saved in $target');
    } catch (e) {
      Logger.logs('Create variable failed: ${e.runtimeType}');
      DfFeedback.toast('Could not save the variable', error: true);
    }
  }

  Future<void> useEnvironment(ApiEnvironment e) async {
    await ws.setActiveEnvironment(e.id);
    await refreshPlan();
    DfFeedback.toast('"${e.name}" is active');
  }

  /// Other environments that define [name] with a usable value.
  List<ApiEnvironment> environmentsDefining(String name) => [
        for (final e in ws.environments)
          if (e.id != ws.activeEnvironment?.id && !varStatusBlocks(lookupFor(ResolutionContext.fromEntries(environment: e.variables))(name) ?? VarStatus.missing)) e,
      ];

  List<String> similarTo(String name) =>
      renameReferences(draft, name, name, dryRun: true) == 0 ? const [] : similarNames(name, [for (final s in vars?.scopes.values ?? const <Map<String, VarValue>>[]) ...s.keys]);

  void replaceVariable(String from, String to) {
    renameReferences(draft, from, to);
    _syncText();
    changed();
  }

  // ─────────────────────────────────────────── rollback

  bool get canRollBack => link != null && (link!.hasLocalChanges || link!.state == CloudState.conflict);

  Future<void> rollBack(BuildContext context) async {
    if (pm.phase.value == PostmanPhase.syncing) {
      DfFeedback.toast('Wait until the sync has finished', error: true);
      return;
    }
    try {
      await flush();
      final p = await ws.rollbackPreview(LinkedKind.request, draft.id);
      if (p == null || !context.mounted) return;
      if (!await showRollbackSheet(context, p)) return;
      final r = await ws.rollback(LinkedKind.request, draft.id);
      final saved = await ws.hydratedRequest(draft.id);
      if (saved != null) {
        _saveTimer?.cancel();
        draftId = saved.id;
        _replaceDraft(saved);
        _baseline = canonicalRequest(saved);
        dirty.value = false;
        restored.value = false;
      }
      DfFeedback.toast(rollbackMessage(r));
      await refreshPlan();
    } catch (e) {
      Logger.logs('Rollback failed: ${e.runtimeType}');
      DfFeedback.toast('The changes could not be rolled back', error: true);
    }
  }

  void onQueryRowsChanged() {
    final sel = url.selection;
    url.text = draft.rawUrl;
    if (sel.isValid && sel.end <= url.text.length) url.selection = sel;
    changed();
  }

  void setMethod(String m) {
    draft.method = m.trim().toUpperCase();
    changed();
  }

  void onNameChanged(String s) {
    draft.name = s.trim().isEmpty ? 'Untitled request' : s.trim();
    changed();
  }

  // ─────────────────────────────────────────── send

  Future<void> send() async {
    // Not while saving to Postman: a fast second tap on "Confirm save" falls through the closing sheet onto
    // this button and would otherwise send the request to its target.
    if (sending.value || !ready.value || publishing.value) return;
    try {
      var p = await svc.plan(draft);
      plan.value = p;
      var allowPlain = false;
      var allowUnresolved = false;
      var skipAuth = false;
      var runScripts = true;
      if (p.gate.needsAcknowledgement) {
        final ok = await confirmList(
          'Send without scripts?',
          p.gate.reason,
          [for (final u in p.gate.units) '${u.where} · ${u.event.isPreRequest ? 'pre-request' : 'post-response'}'],
          confirm: 'Send without scripts',
        );
        if (!ok) return;
        runScripts = false;
      }
      if (p.confirmations.isNotEmpty) {
        final ok = await confirmList('Confirm before sending', 'Review this before the request leaves the phone:', [for (final i in p.confirmations) i.message], confirm: 'Send anyway');
        if (!ok) return;
        allowPlain = true;
      }
      final blocking = p.blocking;
      if (blocking.isNotEmpty) {
        final handled = blocking.every((i) => i.code == IssueCode.unresolved || i.code == IssueCode.unsupportedAuth);
        if (!handled) {
          preflightOpen.value = true;
          DfFeedback.toast(blocking.first.message, error: true);
          return;
        }
        if (blocking.any((i) => i.code == IssueCode.unresolved) && !(runScripts && p.scriptsMaySetVariables)) {
          final ok = await confirmList(
            'Unresolved variables',
            'These placeholders have no usable value. Set them in the environment, or send them literally as text.',
            [for (final u in p.preflight.unresolved) '{{${u.name}}}: ${varStatusLabel(u.status)}'],
            confirm: 'Send placeholders as text',
          );
          if (!ok) {
            preflightOpen.value = true;
            return;
          }
          allowUnresolved = true;
        }
        if (blocking.any((i) => i.code == IssueCode.unsupportedAuth)) {
          final ok = await confirmList('Unsupported auth', blocking.firstWhere((i) => i.code == IssueCode.unsupportedAuth).message, const [], confirm: 'Send without auth');
          if (!ok) return;
          skipAuth = true;
        }
      }
      await _execute(PreflightOverrides(allowPlainHttp: allowPlain, allowUnresolved: allowUnresolved, skipUnsupportedAuth: skipAuth), runScripts);
    } catch (e) {
      Logger.logs('Send failed: $e');
      sending.value = false;
      DfFeedback.toast('The request could not be sent', error: true);
    }
  }

  Future<void> _execute(PreflightOverrides ov, bool runScripts) async {
    sending.value = true;
    received.value = 0;
    total.value = null;
    final token = _cancel = CancelToken();
    final r = await svc.execute(draft, overrides: ov, runScripts: runScripts, cancel: token, onProgress: (a, b) {
      received.value = a;
      total.value = b;
    });
    result.value = r;
    if (r.sent) sentCount++;
    svc.lastResult.value = r;
    sending.value = false;
    _cancel = null;
    if (isSaved) unawaited(ws.markUsed(draft.id));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final c = responseKey.currentContext;
      if (c != null && c.mounted) Scrollable.ensureVisible(c, duration: const Duration(milliseconds: 250));
    });
  }

  void cancelSend() => _cancel?.cancel('Cancelled by user');

  // ─────────────────────────────────────────── save / discard

  void _replaceDraft(ApiRequest r) {
    draft = r;
    _syncText();
    rev.value++;
  }

  /// The saved record's Postman link (null = local only or never saved).
  CloudLink? get link => ws.request(draft.id)?.cloud;

  bool get _publishAvailable {
    final acc = pm.account.value;
    if (acc == null || !acc.connected || pm.needsReconnect.value) return false;
    final l = link;
    return l == null || l.accountId == acc.userId;
  }

  String get _publishNote {
    final acc = pm.account.value;
    if (acc == null || !acc.connected) return 'Connect to Postman to save there.';
    if (pm.needsReconnect.value) return 'The Postman connection expired. Reconnect to save there.';
    return 'This request is linked to another Postman account.';
  }

  Future<SaveDecision> _ask(BuildContext context) => showSaveDecisionSheet(
        context,
        name: draft.name,
        canDiscard: true,
        publishAvailable: _publishAvailable,
        publishNote: _publishNote,
        sentToTarget: sentCount > 0,
        linked: link != null,
      );

  /// Save: a changed request asks where to save; an unchanged saved request writes nothing.
  Future<void> save(BuildContext context) async {
    if (!dirty.value && isSaved) {
      DfFeedback.toast('No changes to save');
      return;
    }
    if (!dirty.value) {
      await saveLocally(context);
      return;
    }
    final d = await _ask(context);
    if (!context.mounted) return;
    await _apply(context, d);
  }

  /// Whether the editor may close: asks about unsaved changes (Back, swipe back, close, switching away).
  Future<bool> confirmLeave(BuildContext context) async {
    if (!ready.value || !dirty.value) return true;
    final d = await _ask(context);
    if (!context.mounted) return false;
    return _apply(context, d);
  }

  Future<bool> _apply(BuildContext context, SaveDecision d) async {
    switch (d) {
      case SaveDecision.saveLocally:
        return saveLocally(context);
      case SaveDecision.saveToPostman:
        return publish(context);
      case SaveDecision.discard:
        await _discardNow();
        return true;
      case SaveDecision.keepEditing:
        return false;
    }
  }

  /// Commits the draft on this phone only. A linked request keeps its Postman baseline (Local changes);
  /// nothing is queued for upload.
  Future<bool> saveLocally(BuildContext context) async {
    try {
      if (draft.collectionId == null || ws.collection(draft.collectionId) == null) {
        final dest = await pickContainer(context, title: 'Save request to');
        if (dest == null) return false;
        draft
          ..collectionId = dest.$1
          ..folderId = dest.$2;
      }
      final oldDraft = draftId;
      await ws.saveRequest(draft);
      if (ws.hasDraft(oldDraft)) await ws.discardDraft(oldDraft);
      draftId = draft.id;
      _baseline = canonicalRequest(draft);
      dirty.value = false;
      restored.value = false;
      await ws.markUsed(draft.id);
      rev.value++;
      DfFeedback.toast(link == null ? 'Saved on this phone' : 'Saved on this phone (not in Postman yet)');
      await refreshPlan();
      return true;
    } catch (e) {
      Logger.logs('Save request failed: $e');
      DfFeedback.toast('Could not save the request', error: true);
      return false;
    }
  }

  /// Save to Postman: verify access and destination, check for conflicts, show the final confirmation,
  /// then write exactly once. Returns true when Postman (and the phone copy) now hold the request.
  Future<bool> publish(BuildContext context, {bool asNew = false}) async {
    if (publishing.value) return false;
    publishing.value = true;
    try {
      var check = await pm.preparePublish(draft, asNew: asNew);
      if (!context.mounted) return false;
      if (check.kind == PublishCheckKind.needsDestination) {
        if (check.message != null) DfFeedback.toast(check.message!);
        final acc = pm.account.value;
        if (acc == null) return false;
        final dest = await pickPostmanDestination(context, acc.userId);
        if (dest == null || !context.mounted) return false;
        check = await pm.preparePublish(draft, destination: dest, asNew: asNew);
        if (!context.mounted) return false;
      }
      switch (check.kind) {
        case PublishCheckKind.ready:
          break;
        case PublishCheckKind.conflict:
          rev.value++;
          await _resolve(context, check.rows, intro: check.message);
          return false;
        case PublishCheckKind.remoteDeleted:
          rev.value++;
          await _notSaved(context, check.message ?? 'The request no longer exists in Postman.');
          return false;
        case PublishCheckKind.unavailable || PublishCheckKind.needsDestination:
          await _notSaved(context, check.message ?? 'Saving to Postman is not available.');
          return false;
      }
      final review = check.review!;
      if (!context.mounted) return false;
      final ok = await showPublishConfirmSheet(context, review);
      if (!ok || !context.mounted) return false; // Cancel keeps the draft as it is.
      final r = await pm.confirmPublish(review, draft);
      if (!context.mounted) return r.ok;
      if (!r.ok) {
        rev.value++;
        if (r.conflict && ws.pendingRemoteOf(draft.id) != null) {
          await _resolve(context, _conflictRows(), intro: r.message);
        } else {
          await _notSaved(context, r.message);
        }
        return false;
      }
      final saved = await ws.hydratedRequest(r.saved!.id);
      if (saved != null) {
        if (ws.hasDraft(draftId)) await ws.discardDraft(draftId);
        draftId = saved.id;
        _replaceDraft(saved);
        _baseline = canonicalRequest(saved);
        dirty.value = false;
        restored.value = false;
      }
      DfFeedback.toast(r.warning == null ? r.message : '${r.message} ${r.warning}');
      await refreshPlan();
      return true;
    } catch (e) {
      Logger.logs('Publish failed: ${e.runtimeType}');
      DfFeedback.toast('Could not save to Postman. Your draft is kept.', error: true);
      return false;
    } finally {
      publishing.value = false;
      rev.value++;
    }
  }

  Future<void> _notSaved(BuildContext context, String message) async {
    if (dirty.value) {
      final local = await DfFeedback.confirm('Not saved to Postman', '$message\n\nYour draft is kept. You can save it on this phone instead.', confirm: 'Save locally');
      if (local && context.mounted) await saveLocally(context);
    } else {
      await DfFeedback.confirm('Not saved to Postman', message, confirm: 'OK');
    }
  }

  List<ThreeWayRow> _conflictRows() {
    final remote = ws.pendingRemoteOf(draft.id);
    if (remote == null) return const [];
    return threeWayRows(ws.baselineOf(draft.id), draft, remote);
  }

  /// Opens the three-way review for a request in conflict.
  Future<void> resolveConflict(BuildContext context) => _resolve(context, _conflictRows());

  Future<void> _resolve(BuildContext context, List<ThreeWayRow> rows, {String? intro}) async {
    if (intro != null) DfFeedback.toast(intro);
    if (ws.pendingRemoteOf(draft.id) == null) return;
    final choice = await showConflictSheet(context, name: draft.name, rows: rows);
    if (choice == null) return;
    try {
      if (choice == ConflictResolution.usePostman) {
        if (await ws.usePendingRemote(draft.id)) {
          if (ws.hasDraft(draftId)) await ws.discardDraft(draftId);
          final saved = await ws.hydratedRequest(draft.id);
          if (saved != null) {
            _replaceDraft(saved);
            _baseline = canonicalRequest(saved);
            dirty.value = false;
            restored.value = false;
          }
          DfFeedback.toast('Replaced with the Postman version');
        }
      } else {
        await ws.keepLocalCopy(draft.id);
        DfFeedback.toast('Kept your copy. Use Save to Postman to publish it.');
      }
      rev.value++;
      await refreshPlan();
    } catch (e) {
      Logger.logs('Conflict resolution failed: ${e.runtimeType}');
      DfFeedback.toast('The conflict could not be resolved', error: true);
    }
  }

  /// A request deleted in Postman becomes a phone-only request (its content is unchanged).
  Future<void> keepAsLocalOnly() async {
    await ws.unlinkRequest(draft.id);
    draft.cloud = null;
    rev.value++;
    DfFeedback.toast('Kept as a phone-only request');
  }

  Future<void> saveAs(BuildContext context) async {
    try {
      final n = await promptText(context, title: 'Save as new request', initial: '${draft.name} copy');
      if (n == null || !context.mounted) return;
      final dest = await pickContainer(context, title: 'Save new request to');
      if (dest == null) return;
      final copy = draft.copy()
        ..id = Ids.uuid()
        ..name = n
        ..collectionId = dest.$1
        ..folderId = dest.$2
        ..favorite = false
        ..createdAt = nowIso();
      copy.auth?.secretRefs.clear();
      copy.auth?.secretHints.clear();
      await ws.saveRequest(copy);
      if (ws.hasDraft(draftId)) await ws.discardDraft(draftId);
      draftId = copy.id;
      _replaceDraft(copy);
      _baseline = canonicalRequest(copy);
      dirty.value = false;
      restored.value = false;
      await ws.markUsed(copy.id);
      DfFeedback.toast('Saved as "$n"');
      await refreshPlan();
    } catch (e) {
      Logger.logs('Save as failed: $e');
      DfFeedback.toast('Could not save the request', error: true);
    }
  }

  Future<void> discard() async {
    final ok = await DfFeedback.confirm(
      'Discard draft?',
      'Unsaved changes to this request will be lost; the last saved version is restored.${sentCount > 0 ? ' Requests you already sent may have changed the system you tested.' : ''}',
      confirm: 'Discard',
      destructive: true,
    );
    if (!ok) return;
    await _discardNow();
  }

  /// Restores the last locally saved version (drops a never-saved draft). The Postman copy, other drafts
  /// and earlier saves are untouched.
  Future<void> _discardNow() async {
    try {
      _saveTimer?.cancel();
      await ws.discardDraft(draftId);
      final saved = ws.request(draftId) == null ? null : await ws.hydratedRequest(draftId);
      _replaceDraft(saved ?? (ApiRequest(collectionId: draft.collectionId, folderId: draft.folderId)..id = draftId));
      _baseline = canonicalRequest(draft);
      dirty.value = false;
      restored.value = false;
      result.value = null;
      await refreshPlan();
    } catch (e) {
      Logger.logs('Discard draft failed: $e');
    }
  }

  Future<void> toggleFavorite() async {
    if (!isSaved) return;
    await ws.toggleFavorite(draft.id);
    draft.favorite = ws.request(draft.id)?.favorite ?? false;
    rev.value++;
  }

  Future<void> copyCurl({bool share = false}) async {
    final c = exportCurl(draft);
    if (share) {
      await DfFeedback.shareText(c, subject: draft.name);
    } else {
      await DfFeedback.copy(c, what: 'cURL command (secrets redacted)');
    }
  }

  Future<void> pickFormFile(KvRow row) async {
    final f = await _pick();
    if (f == null) return;
    row
      ..type = 'file'
      ..fileRef = f.$1
      ..fileName = f.$2;
    changed();
  }

  Future<void> pickBodyFile() async {
    final f = await _pick();
    if (f == null) return;
    draft.body
      ..fileRef = f.$1
      ..fileName = f.$2;
    changed();
  }

  Future<(String, String)?> _pick() async {
    try {
      final r = await FilePicker.platform.pickFiles();
      final p = r?.files.single;
      if (p == null || p.path == null) return null;
      final ref = await ws.importFile(p.path!, p.name);
      return (ref, p.name);
    } catch (e) {
      Logger.logs('File pick failed: $e');
      DfFeedback.toast('The file could not be opened', error: true);
      return null;
    }
  }

  void formatJson() {
    try {
      final pretty = const JsonEncoder.withIndent('  ').convert(jsonDecode(bodyText.text));
      bodyText.text = pretty;
      draft.body.raw = pretty;
      changed();
      DfFeedback.toast('Valid JSON');
    } on FormatException catch (e) {
      DfFeedback.toast('Not valid JSON: ${e.message}. It can still be sent as written.', error: true);
    }
  }

  @override
  void onClose() {
    _wsWorker?.dispose();
    _planTimer?.cancel();
    if (_saveTimer != null) unawaited(flush());
    _cancel?.cancel('Editor closed');
    for (final c in [url, name, bodyText, gqlQuery, gqlVars, preScript, testScript]) {
      c.dispose();
    }
    super.onClose();
  }
}

class RequestEditorBinding extends Bindings {
  @override
  void dependencies() => Get.lazyPut(() => RequestEditorController());
}

class RequestEditorView extends GetView<RequestEditorController> {
  const RequestEditorView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Obx(() {
      c.rev.value;
      return PopScope(
        canPop: !c.ready.value || !c.dirty.value,
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop) {
            c.flush();
            return;
          }
          if (await c.confirmLeave(context) && context.mounted) Navigator.of(context).pop();
        },
        child: _page(context),
      );
    });
  }

  Widget _page(BuildContext context) {
    final c = controller;
    return Obx(() {
        c.rev.value;
        c.pm.account.value;
        final saved = c.ready.value && c.isSaved;
        return DfPage(
          title: 'Request editor',
          toolId: 'api.request',
          actions: [
            if (saved)
              IconButton(
                tooltip: c.draft.favorite ? 'Unfavorite request' : 'Favorite request',
                icon: Icon(c.draft.favorite ? Icons.bookmark_rounded : Icons.bookmark_border_rounded),
                onPressed: c.toggleFavorite,
              ),
          ],
          bottom: c.ready.value
              ? DfPrimaryBar(children: [
                  c.sending.value
                      ? FilledButton.icon(
                          key: const ValueKey('api-cancel'),
                          style: FilledButton.styleFrom(backgroundColor: context.df.error, foregroundColor: context.cs.onError, minimumSize: const Size.fromHeight(48)),
                          onPressed: c.cancelSend,
                          icon: const Icon(Icons.close_rounded),
                          label: Text(c.received.value > 0 ? 'Cancel (${Format.bytes(c.received.value)})' : 'Cancel'),
                        )
                      : FilledButton.icon(
                          key: const ValueKey('api-send'),
                          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48)),
                          onPressed: c.publishing.value ? null : c.send,
                          icon: const Icon(Icons.send_rounded),
                          label: const Text('Send'),
                        ),
                ])
              : null,
          body: c.loadError.value != null
              ? DfEmptyState(icon: Icons.error_outline_rounded, title: 'Cannot open request', message: c.loadError.value!, action: 'Back', onAction: Get.back<void>)
              : !c.ready.value
                  ? const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
                  : _body(context),
        );
      });
  }

  Widget _body(BuildContext context) {
    final c = controller;
    final ws = c.ws;
    final d = c.draft;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(flex: 3, child: Text(d.collectionId == null ? 'New request · not saved' : ws.breadcrumbOf(d.collectionId, d.folderId), style: context.tt.bodySmall, maxLines: 2, overflow: TextOverflow.ellipsis)),
            const SizedBox(width: 8),
            // Flexible, so the chips wrap onto a second line in narrow space instead of overflowing.
            Flexible(
              flex: 2,
              child: Wrap(spacing: 6, runSpacing: 4, alignment: WrapAlignment.end, children: [
              DfStatusChip(
                c.dirty.value ? 'Unsaved' : (c.isSaved ? 'Saved' : 'New'),
                key: const ValueKey('api-dirty'),
                tone: c.dirty.value ? DfTone.warning : DfTone.neutral,
                icon: c.dirty.value ? Icons.edit_rounded : null,
              ),
              if (c.isSaved) CloudStateChip(c.link),
              ]),
            ),
          ],
        ),
        if (c.link?.state == CloudState.conflict) ...[
          const SizedBox(height: 8),
          DfBanner(
            'This request was changed in Postman and on this phone. Nothing was overwritten.',
            key: const ValueKey('api-conflict-banner'),
            title: 'Conflict',
            tone: DfTone.error,
            action: 'Review and resolve',
            onAction: () => c.resolveConflict(context),
          ),
        ],
        if (c.link?.state == CloudState.remoteDeleted) ...[
          const SizedBox(height: 8),
          DfBanner(
            'This request no longer exists in Postman (or you lost access). Your phone copy is kept.',
            title: 'Deleted in Postman',
            tone: DfTone.warning,
            action: 'Keep as phone-only request',
            onAction: c.keepAsLocalOnly,
          ),
          if (c.pm.connected)
            Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: () => c.publish(context, asNew: true), child: const Text('Create it again in Postman…'))),
        ],
        if (c.restored.value) ...[
          const SizedBox(height: 8),
          DfBanner('Unsaved changes from your last session were restored.', title: 'Draft restored', tone: DfTone.info, action: 'Discard draft', onAction: c.discard),
        ],
        const SizedBox(height: 6),
        DfCard(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(builder: (context, box) {
                final method = _MethodButton(method: d.method, onSelected: c.setMethod);
                final urlField = TextField(
                  key: const ValueKey('api-url'),
                  controller: c.url,
                  style: AppTheme.mono(context),
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  enableSuggestions: false,
                  minLines: 1,
                  maxLines: 3,
                  inputFormatters: [FilteringTextInputFormatter.deny(RegExp(r'[\r\n]'))],
                  decoration: const InputDecoration(hintText: 'https://api.example.com or {{baseUrl}}'),
                  onChanged: c.onUrlChanged,
                );
                if (!DfPair.fits(context, box.maxWidth, 280)) return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [method, const SizedBox(height: 6), urlField]);
                return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [method, const SizedBox(width: 6), Expanded(child: urlField)]);
              }),
              VarSuggestions(field: c.url, vars: c.vars, onChanged: c.onUrlChanged, onCreate: (n) => c.createVariable(context, n)),
              _unresolved(context),
              const SizedBox(height: 6),
              DfPair(
                TextField(key: const ValueKey('api-name'), controller: c.name, decoration: const InputDecoration(hintText: 'Request name', isDense: true), onChanged: c.onNameChanged),
                Align(alignment: Alignment.centerLeft, child: EnvChip(onChanged: c.refreshPlan)),
                flex: const (3, 2),
              ),
              _actions(context),
            ],
          ),
        ),
        const SizedBox(height: 6),
        _preflight(context),
        const SizedBox(height: 4),
        DfChoiceChips<String>(values: _tabs, selected: c.tab.value, label: (t) => _tabLabel(t), onSelected: (t) => c.tab.value = t),
        const SizedBox(height: 4),
        DfCard(key: ValueKey('api-tab-${c.tab.value}-${c.epoch}'), padding: const EdgeInsets.all(8), child: _tab(context)),
        if (c.sending.value) ...[
          const SizedBox(height: 16),
          LinearProgressIndicator(value: c.total.value == null || c.total.value == 0 ? null : (c.received.value / c.total.value!).clamp(0, 1)),
          const SizedBox(height: 4),
          Text(c.received.value == 0 ? 'Sending…' : 'Received ${Format.bytes(c.received.value)}${c.total.value == null ? '' : ' of ${Format.bytes(c.total.value!)}'}', style: context.tt.bodySmall),
        ],
        if (c.result.value != null) ...[
          const SizedBox(height: 16),
          Container(
            key: c.responseKey,
            child: ResponsePanel(
              key: const ValueKey('api-response'),
              response: c.result.value!.response,
              result: c.result.value,
              name: d.name,
              requestId: c.isSaved ? d.id : null,
              onOpenFull: () => Get.toNamed<void>(PageNames.apiResponse),
            ),
          ),
        ],
      ],
    );
  }

  /// Save, discard and an inline row with the less frequent actions, next to what they act on.
  Widget _actions(BuildContext context) {
    final c = controller;
    final open = c.actionsOpen.value;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.tonalIcon(key: const ValueKey('api-save'), onPressed: () => c.save(context), icon: const Icon(Icons.save_outlined, size: 18), label: const Text('Save')),
            if (c.dirty.value || c.restored.value) TextButton(key: const ValueKey('api-discard'), onPressed: c.discard, child: const Text('Discard')),
            TextButton.icon(
              key: const ValueKey('api-more'),
              onPressed: c.actionsOpen.toggle,
              icon: Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18),
              label: Text(open ? 'Less' : 'More'),
            ),
          ],
        ),
        if (open)
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton.icon(key: const ValueKey('api-save-as'), onPressed: () => c.saveAs(context), icon: const Icon(Icons.note_add_outlined, size: 18), label: const Text('Save as')),
              if (c.pm.connected && c.link?.state != CloudState.remoteDeleted)
                OutlinedButton.icon(
                  key: const ValueKey('api-publish'),
                  onPressed: c.publishing.value ? null : () => c.publish(context),
                  icon: const Icon(Icons.cloud_upload_outlined, size: 18),
                  label: const Text('Save to Postman'),
                ),
              if (c.canRollBack)
                OutlinedButton.icon(
                  key: const ValueKey('api-rollback-open'),
                  onPressed: () => c.rollBack(context),
                  icon: const Icon(Icons.undo_rounded, size: 18),
                  label: const Text('Roll back local changes'),
                ),
              OutlinedButton.icon(onPressed: c.copyCurl, icon: const Icon(Icons.copy_rounded, size: 18), label: const Text('Copy cURL')),
              OutlinedButton.icon(onPressed: () => c.copyCurl(share: true), icon: const Icon(Icons.ios_share_rounded, size: 18), label: const Text('Share cURL')),
            ],
          ),
      ],
    );
  }

  /// Variables of this request that have no usable value. Each opens its ways out.
  Widget _unresolved(BuildContext context) {
    final bad = controller.plan.value?.preflight.unresolved ?? const <VarUse>[];
    if (bad.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Wrap(
        spacing: 6,
        children: [
          for (final v in bad.take(8))
            ActionChip(
              key: ValueKey('api-unresolved-${v.name}'),
              visualDensity: VisualDensity.compact,
              backgroundColor: context.df.errorBg,
              side: BorderSide(color: context.df.error),
              avatar: Icon(Icons.error_outline_rounded, size: 16, color: context.df.error),
              label: Text('{{${v.name}}} · ${varStatusLabel(v.status)}', overflow: TextOverflow.ellipsis),
              tooltip: 'Fix this variable',
              onPressed: () => _variableSheet(context, v),
            ),
        ],
      ),
    );
  }

  String _tabLabel(String t) {
    final d = controller.draft;
    int n(List<KvRow> rows) => rows.where((r) => r.enabled && r.key.isNotEmpty).length;
    final count = switch (t) {
      'Params' => n(d.query) + n(d.pathVars),
      'Headers' => n(d.headers),
      'Scripts' => d.events.where((e) => e.hasCode).length + d.assertions.length,
      _ => 0,
    };
    return count == 0 ? t : '$t ($count)';
  }

  Widget _preflight(BuildContext context) {
    final c = controller;
    final p = c.plan.value;
    final unresolved = p?.preflight.unresolved.length ?? 0;
    final blocking = p?.blocking.length ?? 0;
    final warn = p?.warnings.where((i) => i.level == IssueLevel.warning).length ?? 0;
    final summary = p == null
        ? 'Checking…'
        : [
            unresolved == 0 ? 'Variables resolved' : '$unresolved unresolved',
            'auth: ${p.preflight.auth.auth == null ? 'none' : AuthTypes.label(p.preflight.auth.auth!.type)}${p.preflight.auth.inherited ? ' (inherited)' : ''}',
            if (p.gate.hasScripts) '${p.gate.units.length} scripts',
            if (blocking > 0) '$blocking blocking',
            if (warn > 0) '$warn warnings',
          ].join(' · ');
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            key: const ValueKey('api-preflight'),
            leading: Icon(blocking > 0 ? Icons.report_gmailerrorred_rounded : Icons.fact_check_outlined, color: blocking > 0 ? context.df.error : null),
            dense: true,
            visualDensity: VisualDensity.compact,
            title: Text.rich(TextSpan(children: [const TextSpan(text: 'Preflight  '), TextSpan(text: summary, style: context.tt.bodySmall)]), maxLines: 3, overflow: TextOverflow.ellipsis),
            trailing: Icon(c.preflightOpen.value ? Icons.expand_less_rounded : Icons.expand_more_rounded),
            onTap: () => c.preflightOpen.toggle(),
          ),
          if (c.preflightOpen.value && p != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DfKeyValue('Environment', p.environment?.name ?? 'None', copyable: false),
                  DfKeyValue('Destination', '${c.draft.method} ${redactUrl(p.preflight.resolvedUrl)}', mono: true),
                  DfKeyValue(
                    'Transport',
                    p.preflight.scheme == 'https'
                        ? 'HTTPS · certificate validation on'
                        : p.preflight.scheme == 'http'
                            ? 'Plain HTTP · unencrypted'
                            : 'Not a sendable URL',
                    copyable: false,
                  ),
                  DfKeyValue('Auth', p.preflight.auth.auth == null ? 'None (${p.preflight.auth.source})' : '${AuthTypes.label(p.preflight.auth.auth!.type)} · ${p.preflight.auth.source}', copyable: false),
                  const DfSectionHeader('Variables', padding: EdgeInsets.fromLTRB(0, 12, 0, 6)),
                  if (p.preflight.variables.isEmpty) Text('No {{variables}} used.', style: context.tt.bodySmall),
                  for (final v in p.preflight.variables)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      leading: Icon(v.blocks ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded, color: v.blocks ? context.df.error : context.df.success),
                      title: Text('{{${v.name}}}', style: AppTheme.mono(context)),
                      subtitle: Text('${varStatusLabel(v.status)}${v.scope == null ? '' : ' · ${varScopeLabel(v.scope!)}'}${v.value == null || v.blocks ? '' : ' · ${v.displayValue}'}'),
                      onTap: () => _variableSheet(context, v),
                    ),
                  const DfSectionHeader('Scripts', padding: EdgeInsets.fromLTRB(0, 12, 0, 6)),
                  Text(
                    !p.gate.hasScripts
                        ? 'No scripts around this request.'
                        : p.scriptsWillRun
                            ? '${p.gate.units.length} supported script${p.gate.units.length == 1 ? '' : 's'} will run in the sandbox.'
                            : p.gate.reason,
                    style: context.tt.bodySmall,
                  ),
                  for (final (u, a) in p.gate.unsupported) Text('• ${u.where}: ${analysisLabel(a)}', style: context.tt.bodySmall),
                  if (p.issues.isNotEmpty) const DfSectionHeader('Checks', padding: EdgeInsets.fromLTRB(0, 12, 0, 6)),
                  for (final i in p.issues)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: DfBanner(i.message, tone: switch (i.level) {
                        IssueLevel.block => DfTone.error,
                        IssueLevel.confirm || IssueLevel.warning => DfTone.warning,
                        IssueLevel.info => DfTone.info,
                      }),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  void _variableSheet(BuildContext context, VarUse v) {
    final ctl = controller;
    final elsewhere = v.blocks ? ctl.environmentsDefining(v.name) : const <ApiEnvironment>[];
    final similar = v.status == VarStatus.missing ? ctl.similarTo(v.name) : const <String>[];
    final phoneGlobal = v.blocks && ctl.ws.collection(ctl.draft.collectionId)?.cloud != null ? ctl.ws.globals.variables.firstWhereOrNull((x) => x.key.trim() == v.name && x.enabled) : null;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: SingleChildScrollView(
          key: const ValueKey('api-variable-sheet'),
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('{{${v.name}}}', style: AppTheme.mono(c, size: 16)),
              const SizedBox(height: 8),
              DfKeyValue('Status', varStatusLabel(v.status), copyable: false),
              DfKeyValue('Source', v.scope == null ? 'Not defined in any enabled scope' : varScopeLabel(v.scope!), copyable: false),
              if (v.value != null && !v.blocks) v.secret ? MaskedValue(v.value!) : DfKeyValue('Value', v.value!, mono: true),
              if (phoneGlobal != null) Text('It exists in the phone globals, which do not apply to Postman requests.', style: c.tt.bodySmall),
              if (similar.isNotEmpty) ...[
                const DfSectionHeader('Did you mean', padding: EdgeInsets.fromLTRB(0, 8, 0, 0)),
                Wrap(spacing: 8, children: [
                  for (final s in similar)
                    ActionChip(
                      key: ValueKey('api-similar-$s'),
                      label: Text('{{$s}}', style: AppTheme.mono(c)),
                      onPressed: () {
                        Navigator.pop(c);
                        ctl.replaceVariable(v.name, s);
                      },
                    ),
                ]),
              ],
              if (elsewhere.isNotEmpty) ...[
                const DfSectionHeader('Defined in another environment', padding: EdgeInsets.fromLTRB(0, 8, 0, 0)),
                Wrap(spacing: 8, children: [
                  for (final e in elsewhere.take(6))
                    ActionChip(
                      key: ValueKey('api-use-env-${e.id}'),
                      avatar: const Icon(Icons.layers_rounded, size: 18),
                      label: Text('Use ${e.name}'),
                      onPressed: () {
                        Navigator.pop(c);
                        ctl.useEnvironment(e);
                      },
                    ),
                ]),
              ],
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: [
                if (const {VarStatus.missing, VarStatus.noValue, VarStatus.secretMissing}.contains(v.status))
                  FilledButton.icon(
                    key: const ValueKey('api-variable-create'),
                    onPressed: () {
                      Navigator.pop(c);
                      ctl.createVariable(context, v.name, initial: phoneGlobal == null || phoneGlobal.secret ? '' : phoneGlobal.value);
                    },
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Set value'),
                  ),
                OutlinedButton(
                  onPressed: () {
                    Navigator.pop(c);
                    Get.toNamed<void>(PageNames.apiEnvironments);
                  },
                  child: const Text('Edit environments'),
                ),
              ]),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tab(BuildContext context) {
    final c = controller;
    final d = c.draft;
    switch (c.tab.value) {
      case 'Auth':
        final eff = c.plan.value?.preflight.auth;
        return AuthEditor(
          vars: c.vars,
          onCreateVariable: (n) => c.createVariable(context, n),
          auth: d.auth,
          ownerId: d.id,
          allowInherit: true,
          inheritedFrom: eff == null ? null : (eff.auth == null ? eff.source : '${AuthTypes.label(eff.auth!.type)} from ${eff.source}'),
          chain: c.plan.value?.chain,
          lookup: c.lookup,
          onChanged: (a) {
            d.auth = a;
            c.changed();
          },
        );
      case 'Headers':
        return KvRowsEditor(rows: d.headers, vars: c.vars, onCreateVariable: (n) => c.createVariable(context, n), onChanged: c.changed, lookup: c.lookup, isSecretKey: isSensitiveHeader, idPrefix: 'h', addLabel: 'Add header', emptyText: 'No headers.');
      case 'Body':
        return _bodyTab(context);
      case 'Scripts':
        return _scriptsTab(context);
      case 'Settings':
        return _settingsTab(context);
      default:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (d.pathVars.isNotEmpty) Text('Query parameters', style: context.tt.titleSmall),
            KvRowsEditor(rows: d.query, vars: c.vars, onCreateVariable: (n) => c.createVariable(context, n), onChanged: c.onQueryRowsChanged, lookup: c.lookup, idPrefix: 'q', addLabel: 'Add parameter', emptyText: 'No query parameters.'),
            if (d.pathVars.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('Path variables', style: context.tt.titleSmall),
              const SizedBox(height: 4),
              KvRowsEditor(rows: d.pathVars, vars: c.vars, onCreateVariable: (n) => c.createVariable(context, n), onChanged: c.changed, lookup: c.lookup, fixedKeys: true, idPrefix: 'pv'),
            ],
          ],
        );
    }
  }

  Widget _bodyTab(BuildContext context) {
    final c = controller;
    final b = c.draft.body;
    const modes = [BodyMode.none, BodyMode.raw, BodyMode.urlencoded, BodyMode.formdata, BodyMode.file, BodyMode.graphql];
    String label(BodyMode m) => switch (m) {
          BodyMode.none => 'None',
          BodyMode.raw => 'Raw',
          BodyMode.urlencoded => 'URL-encoded',
          BodyMode.formdata => 'Form data',
          BodyMode.file => 'Binary file',
          BodyMode.graphql => 'GraphQL',
        };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DfChoiceChips<BodyMode>(values: modes, selected: b.mode, label: label, onSelected: (m) {
          b.mode = m;
          c.changed();
        }),
        ...switch (b.mode) {
          BodyMode.none => const <Widget>[],
          BodyMode.raw => [
              Row(children: [
                Expanded(
                  child: DfChoiceChips<String>(
                    values: const ['json', 'text', 'xml', 'html', 'javascript'],
                    selected: b.language,
                    label: (l) => switch (l) { 'json' => 'JSON', 'text' => 'Text', 'xml' => 'XML', 'html' => 'HTML', _ => 'JavaScript' },
                    onSelected: (l) {
                      b.language = l;
                      c.changed();
                    },
                  ),
                ),
                if (b.language == 'json') DfRowIcon(Icons.data_object_rounded, key: const ValueKey('api-format-json'), tooltip: 'Format and validate JSON', onPressed: c.formatJson),
              ]),
              const SizedBox(height: 4),
              TextField(
                key: const ValueKey('api-body-raw'),
                controller: c.bodyText,
                minLines: 6,
                maxLines: 18,
                style: AppTheme.mono(context),
                autocorrect: false,
                enableSuggestions: false,
                smartQuotesType: SmartQuotesType.disabled,
                smartDashesType: SmartDashesType.disabled,
                decoration: const InputDecoration(hintText: '{\n  "name": "value"\n}'),
                onChanged: (s) {
                  b.raw = s;
                  c.changed();
                },
              ),
              VarSuggestions(
                field: c.bodyText,
                vars: c.vars,
                onChanged: (s) {
                  b.raw = s;
                  c.changed();
                },
                onCreate: (n) => c.createVariable(context, n),
              ),
            ],
          BodyMode.urlencoded => [KvRowsEditor(rows: b.urlencoded, vars: c.vars, onCreateVariable: (n) => c.createVariable(context, n), onChanged: c.changed, lookup: c.lookup, idPrefix: 'ue', addLabel: 'Add field')],
          BodyMode.formdata => [
              KvRowsEditor(rows: b.formdata, vars: c.vars, onCreateVariable: (n) => c.createVariable(context, n), onChanged: c.changed, lookup: c.lookup, idPrefix: 'fd', allowFiles: true, onPickFile: c.pickFormFile, addLabel: 'Add field'),
            ],
          BodyMode.file => [
              Align(alignment: Alignment.centerLeft, child: OutlinedButton.icon(onPressed: c.pickBodyFile, icon: const Icon(Icons.attach_file_rounded, size: 18), label: Text(b.fileName ?? (b.fileSrc == null ? 'Choose file' : 'Choose again: ${b.fileSrc}'), maxLines: 1, overflow: TextOverflow.ellipsis))),
            ],
          BodyMode.graphql => [
              TextField(controller: c.gqlQuery, minLines: 5, maxLines: 14, style: AppTheme.mono(context), decoration: const InputDecoration(labelText: 'Query'), onChanged: (s) {
                b.graphqlQuery = s;
                c.changed();
              }),
              const SizedBox(height: 8),
              TextField(controller: c.gqlVars, minLines: 2, maxLines: 8, style: AppTheme.mono(context), decoration: const InputDecoration(labelText: 'Variables (JSON)'), onChanged: (s) {
                b.graphqlVariables = s;
                c.changed();
              }),
            ],
        },
      ],
    );
  }

  Widget _scriptsTab(BuildContext context) {
    final c = controller;
    final d = c.draft;
    final p = c.plan.value;
    final col = c.ws.collection(d.collectionId);
    final inherited = p?.gate.units.where((u) => u.ownerKind != 'request').toList() ?? const [];
    Widget analysis(String src) {
      if (src.trim().isEmpty) return const SizedBox.shrink();
      final a = c.svc.analyzer.analyze(src);
      return Padding(padding: const EdgeInsets.only(top: 4), child: Text(analysisLabel(a), style: context.tt.bodySmall?.copyWith(color: a.supported ? context.df.success : context.df.warning)));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (col != null)
          Row(children: [
            Expanded(child: Align(alignment: Alignment.centerLeft, child: DfStatusChip(col.scriptsEnabled ? 'Scripts enabled' : 'Scripts disabled', tone: col.scriptsEnabled ? DfTone.success : DfTone.warning))),
            TextButton(onPressed: () => showScriptReview(context, col.id), child: const Text('Review scripts')),
          ])
        else
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Allow scripts for this request'),
            value: d.scriptsEnabled,
            onChanged: (v) {
              d.scriptsEnabled = v;
              c.changed();
            },
          ),
        if (inherited.isNotEmpty) ...[
          const DfSectionHeader('Inherited scripts', padding: EdgeInsets.fromLTRB(0, 12, 0, 6)),
          for (final u in inherited) Text('• ${u.where} · ${u.event.isPreRequest ? 'pre-request' : 'post-response'}', style: context.tt.bodySmall),
        ],
        const DfSectionHeader('Pre-request script', padding: EdgeInsets.fromLTRB(0, 12, 0, 6)),
        TextField(controller: c.preScript, minLines: 3, maxLines: 14, style: AppTheme.mono(context), decoration: const InputDecoration(hintText: "pm.variables.set('ts', Date.now());"), onChanged: (s) => c.setScript(ScriptListen.preRequest, s)),
        analysis(c.preScript.text),
        const DfSectionHeader('Post-response script', padding: EdgeInsets.fromLTRB(0, 12, 0, 6)),
        TextField(
          controller: c.testScript,
          minLines: 3,
          maxLines: 14,
          style: AppTheme.mono(context),
          decoration: const InputDecoration(hintText: "pm.test('OK', () => pm.response.to.have.status(200));"),
          onChanged: (s) => c.setScript(ScriptListen.test, s),
        ),
        analysis(c.testScript.text),
        const SizedBox(height: 4),
        const DfAdvancedSection(title: 'Supported script API', children: [Text(supportedScriptHelp)]),
        const DfSectionHeader('Assertions (no JavaScript)', padding: EdgeInsets.fromLTRB(0, 16, 0, 6)),
        for (final a in d.assertions) _AssertionRow(key: ValueKey('as-${a.id}'), def: a, onChanged: c.changed, onDelete: () {
          d.assertions.remove(a);
          c.changed();
        }),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('api-add-assertion'),
            onPressed: () {
              d.assertions.add(AssertionDef(type: AssertionType.statusEquals, expected: '200'));
              c.changed();
            },
            icon: const Icon(Icons.add_rounded),
            label: const Text('Add assertion'),
          ),
        ),
      ],
    );
  }

  Widget _settingsTab(BuildContext context) {
    final c = controller;
    final s = c.draft.settings;
    final ws = c.ws;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DfSliderField(
          label: 'Timeout',
          value: s.effectiveTimeoutMs / 1000,
          min: 1,
          max: 300,
          unit: 's',
          onChanged: (v) {
            s.timeoutMs = (v * 1000).round();
            c.changed();
          },
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Follow redirects'),
          value: s.followRedirects,
          onChanged: (v) {
            s.followRedirects = v;
            c.changed();
          },
        ),
        if (s.followRedirects)
          DfSliderField(
            label: 'Max redirects',
            value: s.maxRedirects.toDouble(),
            min: 0,
            max: 10,
            divisions: 10,
            onChanged: (v) {
              s.maxRedirects = v.round();
              c.changed();
            },
          ),
        const Divider(),
        Text('Workspace settings', style: context.tt.titleSmall),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Cookie jar (in memory)'),
          subtitle: const Text('Per environment, until the app closes'),
          value: ws.cookiesEnabled.value,
          onChanged: (v) async {
            await ws.cookiesEnabled.save(v);
            c.rev.value++;
          },
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: () {
              c.svc.cookies.clearAll();
              DfFeedback.toast('All cookies cleared');
            },
            child: const Text('Clear all cookies'),
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Record history'),
          subtitle: const Text('Redacted, without bodies: last 200 requests, 30 days'),
          value: ws.historyEnabled.value,
          onChanged: (v) async {
            await ws.historyEnabled.save(v);
            c.rev.value++;
          },
        ),
      ],
    );
  }
}

class _MethodButton extends StatelessWidget {
  const _MethodButton({required this.method, required this.onSelected});
  final String method;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      key: const ValueKey('api-method'),
      tooltip: 'HTTP method',
      onSelected: (m) async {
        if (m != '__custom') return onSelected(m);
        final v = await promptText(context, title: 'Custom method', label: 'Method (token)', initial: method);
        if (v == null) return;
        if (!isHttpToken(v.toUpperCase())) {
          DfFeedback.toast('"$v" is not a valid HTTP method token', error: true);
          return;
        }
        onSelected(v);
      },
      itemBuilder: (_) => [
        for (final m in standardMethods) PopupMenuItem(value: m, child: MethodBadge(m)),
        const PopupMenuItem(value: '__custom', child: Text('Custom…')),
      ],
      child: Container(
        constraints: const BoxConstraints(minHeight: 42, minWidth: 48),
        padding: const EdgeInsets.only(left: 6),
        decoration: BoxDecoration(border: Border.all(color: context.df.border), borderRadius: BorderRadius.circular(DfTokens.rMedium)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [MethodBadge(method), const Icon(Icons.arrow_drop_down_rounded)]),
      ),
    );
  }
}

class _AssertionRow extends StatelessWidget {
  const _AssertionRow({super.key, required this.def, required this.onChanged, required this.onDelete});
  final AssertionDef def;
  final VoidCallback onChanged;
  final VoidCallback onDelete;

  static String typeLabel(AssertionType t) => switch (t) {
        AssertionType.statusEquals => 'Status equals',
        AssertionType.statusRange => 'Status in range',
        AssertionType.responseTimeBelow => 'Response time below (ms)',
        AssertionType.headerExists => 'Header exists',
        AssertionType.headerEquals => 'Header equals',
        AssertionType.jsonPathExists => 'JSON path exists',
        AssertionType.jsonPathEquals => 'JSON path equals',
        AssertionType.jsonPathType => 'JSON path type',
        AssertionType.bodyContains => 'Body contains text',
      };

  @override
  Widget build(BuildContext context) {
    return DfLocal<_AssertionRowController>(
      create: () => _AssertionRowController(def.target, def.expected, def.expected2),
      builder: (c) => _body(context, c),
    );
  }

  Widget _body(BuildContext context, _AssertionRowController c) {
    final d = def;
    final needsTarget = const {AssertionType.headerExists, AssertionType.headerEquals, AssertionType.jsonPathExists, AssertionType.jsonPathEquals, AssertionType.jsonPathType}.contains(d.type);
    final needsExpected = !const {AssertionType.headerExists, AssertionType.jsonPathExists}.contains(d.type);
    final targetLabel = d.type.name.startsWith('header') ? 'Header name' : r'JSON path (e.g. $.data[0].id)';
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(0, 0, 4, 6),
      decoration: BoxDecoration(border: Border.all(color: context.df.border), borderRadius: BorderRadius.circular(DfTokens.rMedium)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Checkbox(value: d.enabled, semanticLabel: 'Assertion enabled', onChanged: (v) {
                d.enabled = v ?? true;
                c.update();
                onChanged();
              }),
              Expanded(
                child: DropdownButton<AssertionType>(
                  isExpanded: true,
                  value: d.type,
                  items: [for (final t in AssertionType.values) DropdownMenuItem(value: t, child: Text(typeLabel(t), overflow: TextOverflow.ellipsis))],
                  onChanged: (t) {
                    if (t == null) return;
                    d.type = t;
                    c.update();
                    onChanged();
                  },
                ),
              ),
              DfRowIcon(Icons.delete_outline_rounded, tooltip: 'Delete assertion', color: context.df.error, onPressed: onDelete),
            ],
          ),
          if (needsTarget)
            Padding(
              padding: const EdgeInsets.only(left: 12, bottom: 8),
              child: TextField(controller: c.target, decoration: InputDecoration(labelText: targetLabel, isDense: true), onChanged: (s) {
                d.target = s;
                onChanged();
              }),
            ),
          if (needsExpected)
            Padding(
              padding: const EdgeInsets.only(left: 12),
              child: TextField(
                controller: c.expected,
                decoration: InputDecoration(
                  labelText: switch (d.type) {
                    AssertionType.statusRange => 'From status',
                    AssertionType.jsonPathType => 'Type (string, number, boolean, object, array, null)',
                    AssertionType.jsonPathEquals => 'Expected JSON value or text',
                    _ => 'Expected',
                  },
                  isDense: true,
                ),
                onChanged: (s) {
                  d.expected = s;
                  onChanged();
                },
              ),
            ),
          if (d.type == AssertionType.statusRange)
            Padding(
              padding: const EdgeInsets.only(left: 12, top: 8),
              child: TextField(controller: c.expected2, decoration: const InputDecoration(labelText: 'To status', isDense: true), onChanged: (s) {
                d.expected2 = s;
                onChanged();
              }),
            ),
        ],
      ),
    );
  }
}

/// Local state of one [_AssertionRow]: its three text fields.
class _AssertionRowController extends GetxController {
  _AssertionRowController(this._target, this._expected, this._expected2);
  final String _target;
  final String _expected;
  final String _expected2;
  late final TextEditingController target;
  late final TextEditingController expected;
  late final TextEditingController expected2;

  @override
  void onInit() {
    super.onInit();
    target = TextEditingController(text: _target);
    expected = TextEditingController(text: _expected);
    expected2 = TextEditingController(text: _expected2);
  }

  @override
  void onClose() {
    target.dispose();
    expected.dispose();
    expected2.dispose();
    super.onClose();
  }
}
