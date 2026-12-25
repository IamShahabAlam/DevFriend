import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../routes/app_pages.dart';
import '../../app/utils/custom_functions/logger.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_functions/format.dart';
import '../../app/utils/custom_functions/ids.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_io.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import '../../data/repositories/api_lab/api_workspace.dart';
import '../../data/repositories/api_lab/postman_store.dart';
import '../../data/providers/api_lab/postman_client.dart';
import '../../domain/api_lab/model.dart';
import '../../domain/api_lab/postman_cloud.dart';
import '../../data/services/api_lab/postman_service.dart';
import 'widgets/api_widgets.dart';
import 'widgets/postman_widgets.dart';

/// Postman's documentation of API keys (Settings → Account settings → API keys → Generate API Key).
final Uri postmanKeyHelp = Uri.parse('https://learning.postman.com/docs/reference/postman-api/authentication');

// ─────────────────────────────────────────────────────────────────────────────
// Connect sheet

/// State of the "Postman" bottom sheet: import from file, browser sign-in or API key.
class PostmanConnectController extends GetxController {
  final svc = PostmanService.to;
  final key = TextEditingController();
  final region = PostmanRegion.us.obs;
  final busy = RxnString();
  final error = RxnString();
  final offerKey = false.obs;

  Future<ConnectOutcome?> connectKey() async {
    if (busy.value != null) return null;
    busy.value = 'Checking the API key…';
    error.value = null;
    try {
      final o = await svc.connectWithKey(key.text, region: region.value);
      key.clear();
      return o;
    } on PostmanConnectException catch (e) {
      error.value = e.message;
    } on PostmanApiException catch (e) {
      error.value = e.message;
    } catch (e) {
      Logger.logs('Postman key connect failed: ${e.runtimeType}');
      error.value = 'Could not connect to Postman.';
    } finally {
      busy.value = null;
    }
    return null;
  }

  Future<ConnectOutcome?> connectBrowser() async {
    if (busy.value != null) return null;
    busy.value = 'Waiting for the browser sign-in…';
    error.value = null;
    offerKey.value = false;
    try {
      return await svc.connectWithBrowser();
    } on PostmanConnectException catch (e) {
      error.value = e.message;
      offerKey.value = e.offerApiKey;
    } on PostmanApiException catch (e) {
      error.value = e.message;
      offerKey.value = true;
    } catch (e) {
      Logger.logs('Postman browser connect failed: ${e.runtimeType}');
      error.value = 'Could not sign in to Postman.';
      offerKey.value = true;
    } finally {
      busy.value = null;
    }
    return null;
  }

  Future<void> openKeyHelp() async {
    try {
      await launchUrl(postmanKeyHelp, mode: LaunchMode.externalApplication);
    } catch (e) {
      Logger.logs('Open help failed: ${e.runtimeType}');
      DfFeedback.toast('The help page could not be opened', error: true);
    }
  }

  @override
  void onClose() {
    key.dispose();
    super.onClose();
  }
}

/// The Postman entry (toolbar, empty state, Postman screen). Returns the connection when one was made.
Future<ConnectOutcome?> showPostmanSheet(BuildContext context) async {
  final tag = Ids.uuid();
  Get.put(PostmanConnectController(), tag: tag);
  return showModalBottomSheet<ConnectOutcome>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (s) => _PostmanSheetHost(tag: tag),
  );
}

/// Owns the sheet controller: it is deleted when the sheet leaves the tree (after its closing animation),
/// so the key field's controller is never used after disposal.
class _PostmanSheetHost extends StatelessWidget {
  const _PostmanSheetHost({required this.tag});
  final String tag;

  @override
  Widget build(BuildContext context) => GetBuilder<PostmanConnectController>(tag: tag, assignId: true, builder: (c) => _PostmanSheet(c));
}

class _PostmanSheet extends StatelessWidget {
  const _PostmanSheet(this.c);
  final PostmanConnectController c;

  @override
  Widget build(BuildContext context) {
    final svc = c.svc;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.9),
          child: Obx(() {
            final busy = c.busy.value;
            final acc = svc.account.value;
            return ListView(
              key: const ValueKey('api-postman-sheet'),
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              children: [
                Text('Postman', style: context.tt.titleMedium),
                const SizedBox(height: 8),
                ListTile(
                  key: const ValueKey('api-postman-file'),
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.upload_file_rounded),
                  title: const Text('Import from file'),
                  subtitle: const Text('Collection v2.1/v2.0, environment and globals JSON (several at once). No sign-in.'),
                  onTap: () {
                    Navigator.pop(context);
                    Get.toNamed<void>(PageNames.apiImport);
                  },
                ),
                const Divider(),
                Text('Connect to Postman', style: context.tt.titleSmall),
                const SizedBox(height: 4),
                Text('Brings in your collections, environments and globals and refreshes them on every sign-in. Nothing is written to Postman unless you confirm a save.', style: context.tt.bodySmall),
                const SizedBox(height: 12),
                if (acc != null && acc.connected) ...[
                  DfBanner('Connected as ${acc.display} (${connectionMethodLabel(acc.method)}).', tone: DfTone.success),
                  const SizedBox(height: 8),
                  FilledButton(
                    onPressed: () {
                      Navigator.pop(context);
                      Get.toNamed<void>(PageNames.apiPostman);
                    },
                    child: const Text('Open Postman sync'),
                  ),
                ] else ...[
                  FilledButton.icon(
                    key: const ValueKey('api-postman-browser'),
                    onPressed: busy != null
                        ? null
                        : () async {
                            final o = await c.connectBrowser();
                            if (o != null && context.mounted) Navigator.pop(context, o);
                          },
                    icon: const Icon(Icons.open_in_browser_rounded),
                    label: const Text('Sign in with Postman'),
                  ),
                  const SizedBox(height: 4),
                  Text('Opens the system browser. US data region only; for an EU account use an API key.', style: context.tt.bodySmall),
                  const SizedBox(height: 16),
                  Text('Use Postman API key', style: context.tt.titleSmall),
                  const SizedBox(height: 4),
                  Text('In Postman: Settings → Account settings → API keys → Generate API Key. The key is stored in this phone\'s secure storage and sent only to Postman.', style: context.tt.bodySmall),
                  Align(alignment: Alignment.centerLeft, child: TextButton.icon(onPressed: c.openKeyHelp, icon: const Icon(Icons.help_outline_rounded), label: const Text('How to create a key'))),
                  ApiKeyField(controller: c.key, onSubmitted: () => _key(context)),
                  const SizedBox(height: 8),
                  DfChoiceChips<PostmanRegion>(values: PostmanRegion.values, selected: c.region.value, label: (r) => '${r.label} region', onSelected: (r) => c.region.value = r),
                  const SizedBox(height: 8),
                  FilledButton.tonal(key: const ValueKey('api-postman-key-connect'), onPressed: busy != null ? null : () => _key(context), child: const Text('Connect with API key')),
                ],
                if (busy != null) ...[
                  const SizedBox(height: 12),
                  const LinearProgressIndicator(),
                  const SizedBox(height: 4),
                  Text(busy, style: context.tt.bodySmall),
                ],
                if (c.error.value != null) ...[
                  const SizedBox(height: 12),
                  DfBanner(c.error.value!, tone: DfTone.error, title: c.offerKey.value && !(acc?.connected ?? false) ? 'Browser sign-in is not available' : null),
                ],
              ],
            );
          }),
        ),
      ),
    );
  }

  Future<void> _key(BuildContext context) async {
    final o = await c.connectKey();
    if (o != null && context.mounted) Navigator.pop(context, o);
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Postman screen

class PostmanController extends GetxController {
  final svc = PostmanService.to;
  final ws = ApiWorkspace.to;

  @override
  void onInit() {
    super.onInit();
    unawaited(ws.ensureLoaded());
    unawaited(svc.restore());
  }

  @override
  void onReady() {
    super.onReady();
    final args = Get.arguments is Map ? Get.arguments as Map : const {};
    final ctx = Get.context;
    if (args['select'] == true && ctx != null) unawaited(chooseWorkspaces(ctx, rediscover: false));
  }

  Future<void> connect(BuildContext context) async {
    final o = await showPostmanSheet(context);
    if (o == null || !context.mounted) return;
    if (o.note != null) DfFeedback.toast(o.note!);
    if (o.needsSelection) await chooseWorkspaces(context, rediscover: false);
  }

  Future<void> chooseWorkspaces(BuildContext context, {bool rediscover = true}) async {
    try {
      final all = rediscover ? await svc.discoverWorkspaces() : svc.workspaces.toList();
      if (!context.mounted) return;
      if (all.isEmpty) {
        DfFeedback.toast('No workspaces are available to this connection', error: true);
        return;
      }
      final ids = await showWorkspacePicker(context, all, {...?svc.account.value?.selectedWorkspaces});
      if (ids == null) return;
      unawaited(svc.selectWorkspaces(ids).then((s) => _report(s), onError: (Object e) => Logger.logs('Workspace sync failed: ${e.runtimeType}')));
    } on PostmanApiException catch (e) {
      DfFeedback.toast(e.message, error: true);
    } catch (e) {
      Logger.logs('Choose workspaces failed: ${e.runtimeType}');
      DfFeedback.toast('The workspaces could not be loaded', error: true);
    }
  }

  void _report(SyncSummary? s) {
    if (s == null) return;
    if (s.cancelled) {
      DfFeedback.toast('Sync cancelled');
    } else if (s.partial) {
      DfFeedback.toast('Sync finished with ${s.failures.length} problem${s.failures.length == 1 ? '' : 's'}', error: true);
    } else {
      DfFeedback.toast('Postman data is up to date');
    }
  }

  Future<void> syncNow() async {
    try {
      _report(await svc.sync());
    } catch (e) {
      Logger.logs('Sync failed: ${e.runtimeType}');
      DfFeedback.toast('Sync failed', error: true);
    }
  }

  Future<void> retryFailed() async {
    try {
      _report(await svc.sync(retryFailedOnly: true));
    } catch (e) {
      Logger.logs('Retry failed: ${e.runtimeType}');
      DfFeedback.toast('Retry failed', error: true);
    }
  }

  Future<void> cancelSync() => svc.cancelSync();

  Future<void> disconnect(BuildContext context) async {
    final stats = svc.cacheStats();
    final choice = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Disconnect Postman?'),
        content: SingleChildScrollView(
          child: Text(
            'Sign-in data and the API key are removed from this phone and any sync stops.\n\n'
            'Imported from this account: ${stats.collections} collection${stats.collections == 1 ? '' : 's'}, ${stats.requests} requests, ${stats.environments} environments/globals.'
            '${stats.locallyChanged > 0 ? '\n\n${stats.locallyChanged} of them have changes made on this phone that are not in Postman.' : ''}\n\n'
            'Keep the imported copies on this phone, or remove them? Data of other accounts and your own local data are not touched.',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
          TextButton(key: const ValueKey('api-disconnect-remove'), style: TextButton.styleFrom(foregroundColor: d.df.error), onPressed: () => Navigator.pop(d, 'remove'), child: const Text('Remove copies')),
          FilledButton(key: const ValueKey('api-disconnect-keep'), onPressed: () => Navigator.pop(d, 'keep'), child: const Text('Keep copies')),
        ],
      ),
    );
    if (choice == null) return;
    if (choice == 'remove' && stats.locallyChanged > 0) {
      final ok = await DfFeedback.confirm('Remove changed copies?', '${stats.locallyChanged} imported item${stats.locallyChanged == 1 ? ' has' : 's have'} changes that exist only on this phone. They will be deleted.', confirm: 'Remove', destructive: true);
      if (!ok) return;
    }
    try {
      await svc.disconnect(removeCache: choice == 'remove');
      DfFeedback.toast(choice == 'remove' ? 'Disconnected and imported copies removed' : 'Disconnected; imported copies kept on this phone');
    } catch (e) {
      Logger.logs('Disconnect failed: ${e.runtimeType}');
      DfFeedback.toast('Disconnect failed', error: true);
    }
  }

  /// Linked collections, folders and requests of the connected account that need attention.
  List<AttentionItem> attention() {
    final acc = svc.account.value;
    if (acc == null) return const [];
    bool test(CloudLink l) => l.state != CloudState.synced || l.hasLocalChanges;
    return [
      for (final c in ws.linkedCollections(acc.userId)) ...[
        if (test(c.cloud!)) AttentionItem(LinkedKind.collection, c.id, c.name, 'Collection settings', c.cloud!, c.id),
        for (final f in ws.foldersWithState(c.id, test)) AttentionItem(LinkedKind.folder, f.id, f.name, 'Folder · ${ws.breadcrumbOf(c.id, f.parentId)}', f.cloud!, c.id),
        for (final r in ws.requestsWithState(c.id, test)) AttentionItem(LinkedKind.request, r.id, r.name, ws.breadcrumb(r), r.cloud!, c.id),
      ],
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  bool _syncing() {
    if (svc.phase.value != PostmanPhase.syncing) return false;
    DfFeedback.toast('Wait until the sync has finished', error: true);
    return true;
  }

  /// Shows what changed on this phone and, once confirmed, restores the last synced version of this item.
  Future<void> rollBack(BuildContext context, AttentionItem i) async {
    if (_syncing()) return;
    try {
      final p = await ws.rollbackPreview(i.kind, i.id);
      if (p == null || !context.mounted) return;
      if (!await showRollbackSheet(context, p) || _syncing()) return;
      DfFeedback.toast(rollbackMessage(await ws.rollback(i.kind, i.id)));
    } catch (e) {
      Logger.logs('Rollback failed: ${e.runtimeType}');
      DfFeedback.toast('The changes could not be rolled back', error: true);
    }
  }

  /// Rolls back every item that only has local changes. Conflicts and items deleted in Postman need their own
  /// decision and are left alone.
  Future<void> rollBackAll(BuildContext context, List<AttentionItem> items) async {
    if (_syncing()) return;
    final ok = await confirmList(
      'Roll back ${items.length} items?',
      'Their changes on this phone are discarded and the last synced versions restored. This cannot be undone. Postman is not changed.',
      [for (final i in items) i.name],
      confirm: 'Roll back all',
      destructive: true,
    );
    if (!ok || _syncing()) return;
    var restored = 0, pending = 0, failed = 0;
    for (final i in items) {
      try {
        switch (await ws.rollback(i.kind, i.id)) {
          case RollbackResult.restored:
            restored++;
          case RollbackResult.needsSync:
            pending++;
          case RollbackResult.notLinked:
            break;
        }
      } catch (e) {
        failed++;
        Logger.logs('Rollback failed: ${e.runtimeType}');
      }
    }
    DfFeedback.toast(['$restored restored', if (pending > 0) '$pending restored by the next sync', if (failed > 0) '$failed failed'].join(' · '), error: failed > 0);
  }

  /// Linked environments/globals and collections with variables that need a value on this phone.
  List<(String, String, int, bool)> missingValues() {
    final acc = svc.account.value;
    if (acc == null) return const [];
    final out = <(String, String, int, bool)>[];
    for (final e in [...ws.environments.where((e) => e.cloud?.accountId == acc.userId), ...ws.cloudGlobals.where((g) => g.cloud?.accountId == acc.userId)]) {
      final n = variablesNeedingLocalValue(e.variables);
      if (n > 0) out.add((e.id, e.isGlobals ? 'Postman globals · ${acc.workspaceName(e.cloud!.workspaceId)}' : e.name, n, false));
    }
    for (final c in ws.linkedCollections(acc.userId)) {
      final n = variablesNeedingLocalValue(c.variables);
      if (n > 0) out.add((c.id, c.name, n, true));
    }
    return out;
  }
}

/// One linked record in "Needs attention".
class AttentionItem {
  const AttentionItem(this.kind, this.id, this.name, this.where, this.link, this.collectionId);
  final LinkedKind kind;
  final String id;
  final String name;
  final String where;
  final CloudLink link;
  final String collectionId;

  bool get canRollBack => link.hasLocalChanges || link.state == CloudState.conflict;
  bool get onlyLocalChanges => link.hasLocalChanges && link.state == CloudState.synced;
}

class PostmanBinding extends Bindings {
  @override
  void dependencies() => Get.lazyPut(() => PostmanController());
}

class PostmanView extends GetView<PostmanController> {
  const PostmanView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final svc = c.svc;
    return DfPage(
      title: 'Postman',
      toolId: 'api.postman',
      body: Obx(() {
        c.ws.revision.value;
        final acc = svc.account.value;
        svc.phase.value;
        if (acc == null || !acc.connected) return _disconnected(context);
        return _connected(context, acc);
      }),
    );
  }

  Widget _disconnected(BuildContext context) {
    final c = controller;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DfCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Not connected', style: context.tt.titleMedium),
              const SizedBox(height: 6),
              Text('Bring in your collections, environments and globals. API Lab also works without an account.', style: context.tt.bodySmall),
              const SizedBox(height: 4),
              Wrap(spacing: 8, children: [
                FilledButton.icon(key: const ValueKey('api-postman-connect'), onPressed: () => c.connect(context), icon: const Icon(Icons.cloud_sync_rounded), label: const Text('Connect to Postman')),
                OutlinedButton.icon(onPressed: () => Get.toNamed<void>(PageNames.apiImport), icon: const Icon(Icons.upload_file_rounded), label: const Text('Import from file')),
              ]),
            ],
          ),
        ),
      ],
    );
  }

  Widget _connected(BuildContext context, PostmanAccount acc) {
    final c = controller;
    final svc = c.svc;
    final syncing = svc.phase.value == PostmanPhase.syncing;
    final s = svc.summary.value;
    final attention = c.attention();
    final localOnly = attention.where((i) => i.onlyLocalChanges).toList();
    final missing = c.missingValues();
    final rl = svc.rateLimit;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DfCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Text(acc.display, style: context.tt.titleMedium),
                svc.needsReconnect.value ? const DfStatusChip('Reconnect needed', tone: DfTone.error, icon: Icons.link_off_rounded) : const DfStatusChip('Connected', tone: DfTone.success, icon: Icons.link_rounded),
              ]),
              if (acc.email.isNotEmpty) Text(acc.email, style: context.tt.bodySmall),
              Text('${connectionMethodLabel(acc.method)} · ${acc.region.label} region${acc.teamName.isEmpty ? '' : ' · ${acc.teamName}'}', style: context.tt.bodySmall),
              const SizedBox(height: 4),
              Text(acc.selectedWorkspaces.isEmpty ? 'No workspace selected' : 'Workspaces: ${acc.selectedWorkspaces.map(acc.workspaceName).join(', ')}', style: context.tt.bodyMedium),
              Text('Last successful sync: ${acc.lastSyncAt == null ? 'never' : Format.relative(DateTime.parse(acc.lastSyncAt!))}', key: const ValueKey('api-postman-last-sync'), style: context.tt.bodySmall),
              const SizedBox(height: 4),
              Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                if (syncing)
                  OutlinedButton.icon(key: const ValueKey('api-postman-cancel'), onPressed: c.cancelSync, icon: const Icon(Icons.stop_rounded), label: const Text('Cancel sync'))
                else
                if (acc.selectedWorkspaces.isEmpty)
                  FilledButton.icon(key: const ValueKey('api-postman-choose'), onPressed: () => c.chooseWorkspaces(context), icon: const Icon(Icons.workspaces_rounded), label: const Text('Choose workspaces'))
                else
                  FilledButton.icon(key: const ValueKey('api-postman-sync'), onPressed: c.syncNow, icon: const Icon(Icons.sync_rounded), label: const Text('Sync now')),
                TextButton(key: const ValueKey('api-postman-workspaces'), onPressed: syncing ? null : () => c.chooseWorkspaces(context), child: const Text('Change workspaces')),
                const EnvChip(),
                if (svc.needsReconnect.value) OutlinedButton(onPressed: () => c.connect(context), child: const Text('Reconnect')),
              ]),
              if (syncing) ...[
                const SizedBox(height: 12),
                LinearProgressIndicator(value: svc.progress.value),
                const SizedBox(height: 4),
                Text(svc.progressText.value, style: context.tt.bodySmall),
              ],
            ],
          ),
        ),
        if (svc.error.value != null) Padding(padding: const EdgeInsets.only(top: 12), child: DfBanner(svc.error.value!, tone: DfTone.error)),
        if (svc.capsNote.value != null) Padding(padding: const EdgeInsets.only(top: 12), child: DfBanner(svc.capsNote.value!, tone: DfTone.warning, title: 'Limited connection')),
        if (s != null && !syncing) ..._summary(context, s),
        if (attention.isNotEmpty) ...[
          DfSectionHeader(
            'Needs attention (${attention.length})',
            action: localOnly.length > 1 ? 'Roll back all' : null,
            onAction: syncing ? null : () => c.rollBackAll(context, localOnly),
          ),
          DfListGroup(children: [
            for (final i in attention.take(100))
              ListTile(
                key: ValueKey('api-attn-${i.id}'),
                contentPadding: const EdgeInsets.only(left: 12, right: 4),
                title: Wrap(spacing: 8, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: [Text(i.name), CloudStateChip(i.link)]),
                subtitle: Text(i.where, maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: i.canRollBack
                    ? IconButton(key: ValueKey('api-rollback-${i.id}'), tooltip: 'Review and roll back local changes', icon: const Icon(Icons.undo_rounded), onPressed: syncing ? null : () => c.rollBack(context, i))
                    : null,
                onTap: () => i.kind == LinkedKind.request
                    ? Get.toNamed<void>(PageNames.apiRequest, arguments: {'requestId': i.id})
                    : Get.toNamed<void>(PageNames.apiCollection, arguments: {'collectionId': i.collectionId, 'folderId': i.kind == LinkedKind.folder ? i.id : null}),
              ),
          ]),
        ],
        if (missing.isNotEmpty) ...[
          const DfSectionHeader('Missing values'),
          DfListGroup(children: [
            for (final (id, name, n, isCollection) in missing)
              ListTile(
                title: Text(name),
                subtitle: Text('$n variable${n == 1 ? ' needs' : 's need'} a local value'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => isCollection ? Get.toNamed<void>(PageNames.apiCollection, arguments: {'collectionId': id}) : Get.toNamed<void>(PageNames.apiEnvironments, arguments: {'select': id}),
              ),
          ]),
        ],
        if (rl?.remainingMonth != null)
          Padding(padding: const EdgeInsets.only(top: 12), child: Text('Postman API calls left this month: ${rl!.remainingMonth}${rl.limitMonth == null ? '' : ' of ${rl.limitMonth}'}', style: context.tt.bodySmall)),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: const ValueKey('api-postman-disconnect'),
            style: OutlinedButton.styleFrom(foregroundColor: context.df.error),
            onPressed: () => c.disconnect(context),
            icon: const Icon(Icons.link_off_rounded, size: 18),
            label: const Text('Disconnect'),
          ),
        ),
      ],
    );
  }

  List<Widget> _summary(BuildContext context, SyncSummary s) {
    final c = controller;
    return [
      const DfSectionHeader('Last sync'),
      DfCard(
        key: const ValueKey('api-postman-summary'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(spacing: 8, runSpacing: 4, children: [
              DfStatusChip(s.cancelled ? 'Cancelled' : (s.partial ? 'Partial' : 'Complete'), tone: s.partial ? DfTone.warning : DfTone.success),
              if (s.conflicts > 0) DfStatusChip('${s.conflicts} conflict${s.conflicts == 1 ? '' : 's'}', tone: DfTone.error),
              if (s.removedRemotely > 0) DfStatusChip('${s.removedRemotely} removed in Postman', tone: DfTone.warning),
              if (s.missingValues > 0) DfStatusChip('${s.missingValues} missing value${s.missingValues == 1 ? '' : 's'}', tone: DfTone.warning),
            ]),
            const SizedBox(height: 8),
            for (final k in syncKinds)
              if ((s.byKind[k]?.total ?? 0) > 0)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text.rich(
                    TextSpan(children: [
                      TextSpan(text: '${syncKindLabel(k)}: ', style: const TextStyle(fontWeight: FontWeight.w600)),
                      TextSpan(text: _tallyText(s.byKind[k]!)),
                    ]),
                    key: ValueKey('api-sum-$k'),
                  ),
                ),
            for (final n in s.notes) Text(n, style: context.tt.bodySmall),
            if (s.failures.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('Failed', style: context.tt.titleSmall),
              for (final f in s.failures.take(20))
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('• ${f.name}: ${f.reason}${f.retryable ? '' : ' (not retryable)'}', style: context.tt.bodySmall),
                ),
              if (s.failures.any((f) => f.retryable))
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(key: const ValueKey('api-postman-retry'), onPressed: c.retryFailed, icon: const Icon(Icons.refresh_rounded), label: const Text('Retry failed')),
                ),
            ],
          ],
        ),
      ),
    ];
  }

  static String _tallyText(SyncTally t) => [
        '${t.imported} imported',
        '${t.updated} updated',
        '${t.unchanged} unchanged',
        if (t.skipped > 0) '${t.skipped} skipped',
        if (t.failed > 0) '${t.failed} failed',
      ].join(' · ');
}
