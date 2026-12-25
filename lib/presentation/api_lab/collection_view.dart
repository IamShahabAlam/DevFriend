import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../routes/app_pages.dart';
import '../../app/utils/custom_functions/format.dart';
import '../../app/utils/custom_functions/logger.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_io.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import 'api_home_view.dart';
import '../../data/repositories/api_lab/api_workspace.dart';
import '../../domain/api_lab/curl.dart';
import '../../domain/api_lab/model.dart';
import '../../domain/api_lab/postman.dart';
import 'widgets/api_widgets.dart';
import 'widgets/editors.dart';
import 'widgets/postman_widgets.dart';
import 'widgets/script_review.dart';

/// API-S03 collection / folder browser with breadcrumb and a collapsible tree.
class CollectionController extends GetxController {
  final ws = ApiWorkspace.to;
  late final String collectionId;
  final folderId = RxnString();
  final expanded = <String>{}.obs;

  /// Whether the inline collection tools (scripts, variables, auth, export) are shown.
  final toolsOpen = false.obs;

  @override
  void onInit() {
    super.onInit();
    final args = Get.arguments is Map ? Get.arguments as Map : const {};
    collectionId = (args['collectionId'] as String?) ?? '';
    folderId.value = args['folderId'] as String?;
    ws.ensureLoaded();
  }

  ApiCollection? get collection => ws.collection(collectionId);

  void openFolder(String? id) {
    folderId.value = id;
    expanded.clear();
  }

  bool goUp() {
    final f = ws.folder(folderId.value);
    if (f == null) return false;
    openFolder(f.parentId);
    return true;
  }

  void toggle(String id) => expanded.contains(id) ? expanded.remove(id) : expanded.add(id);

  Future<void> _guard(Future<void> Function() f, String failure) async {
    try {
      await f();
    } catch (e) {
      Logger.logs('$failure: $e');
      DfFeedback.toast(failure, error: true);
    }
  }

  Future<void> newFolder(BuildContext context) async {
    final name = await promptText(context, title: 'New folder', confirm: 'Create');
    if (name == null) return;
    await _guard(() => ws.createFolder(collectionId, folderId.value, name), 'Could not create the folder');
  }

  void newRequest() => Get.toNamed<void>(PageNames.apiRequest, arguments: {'collectionId': collectionId, 'folderId': folderId.value});

  Future<void> folderAction(BuildContext context, ApiFolder f, String action, int index, int count) async {
    switch (action) {
      case 'rename':
        final n = await promptText(context, title: 'Rename folder', initial: f.name);
        if (n != null) await _guard(() => ws.renameFolder(f.id, n), 'Could not rename the folder');
      case 'dup':
        await _guard(() => ws.duplicateFolder(f.id), 'Could not duplicate the folder');
      case 'move':
        final dest = await pickContainer(context, title: 'Move folder to', allowCreate: false, excludeFolderSubtree: f.id);
        if (dest == null) return;
        if (dest.$1 != f.collectionId) {
          DfFeedback.toast('Folders can be moved within the same collection', error: true);
          return;
        }
        await _guard(() async {
          if (!await ws.moveFolder(f.id, dest.$2)) DfFeedback.toast('A folder cannot be moved into itself', error: true);
        }, 'Could not move the folder');
      case 'up':
        await _guard(() => ws.reorder(collectionId, f.parentId, index, index - 1), 'Could not reorder');
      case 'down':
        await _guard(() => ws.reorder(collectionId, f.parentId, index, index + 1), 'Could not reorder');
      case 'auth':
        if (context.mounted) await editFolderAuth(context, f.id);
      case 'run':
        Get.toNamed<void>(PageNames.apiRunner, arguments: {'collectionId': collectionId, 'folderId': f.id});
      case 'delete':
        final n = ws.requestCount(collectionId, folderId: f.id);
        final ok = await DfFeedback.confirm('Delete folder?', '"${f.name}" and its $n request${n == 1 ? '' : 's'} will be deleted, including their stored secrets.', confirm: 'Delete', destructive: true);
        if (ok) await _guard(() => ws.deleteFolder(f.id), 'Could not delete the folder');
    }
  }

  Future<void> requestAction(BuildContext context, ApiRequest r, String action, int index) async {
    switch (action) {
      case 'rename':
        final n = await promptText(context, title: 'Rename request', initial: r.name);
        if (n == null) return;
        await _guard(() async {
          final h = await ws.hydratedRequest(r.id);
          if (h == null) return;
          h.name = n;
          await ws.saveRequest(h);
        }, 'Could not rename the request');
      case 'dup':
        await _guard(() => ws.duplicateRequest(r.id), 'Could not duplicate the request');
      case 'move':
        final dest = await pickContainer(context, title: 'Move request to', allowCreate: false);
        if (dest != null) await _guard(() => ws.moveRequest(r.id, dest.$1, dest.$2), 'Could not move the request');
      case 'up':
        await _guard(() => ws.reorder(collectionId, r.folderId, index, index - 1), 'Could not reorder');
      case 'down':
        await _guard(() => ws.reorder(collectionId, r.folderId, index, index + 1), 'Could not reorder');
      case 'fav':
        await _guard(() => ws.toggleFavorite(r.id), 'Could not update favorites');
      case 'curl':
        final h = await ws.hydratedRequest(r.id);
        if (h != null) await DfFeedback.copy(exportCurl(h), what: 'cURL command (secrets redacted)');
      case 'delete':
        final ok = await DfFeedback.confirm('Delete request?', '"${r.name}" will be deleted, including its stored secrets and draft.', confirm: 'Delete', destructive: true);
        if (!ok) return;
        await _guard(() async {
          if (ws.hasDraft(r.id)) await ws.discardDraft(r.id);
          await ws.deleteRequest(r.id);
        }, 'Could not delete the request');
    }
  }

  Future<void> collectionAction(BuildContext context, String action) async {
    final col = collection;
    if (col == null) return;
    switch (action) {
      case 'rename':
        final n = await promptText(context, title: 'Rename collection', initial: col.name);
        if (n != null) await _guard(() => ws.renameCollection(col.id, n), 'Could not rename the collection');
      case 'dup':
        await _guard(() async {
          final c = await ws.duplicateCollection(col.id);
          if (c != null) DfFeedback.toast('Duplicated as "${c.name}"');
        }, 'Could not duplicate the collection');
      case 'export':
        if (context.mounted) await exportCollection(context, col.id);
      case 'run':
        Get.toNamed<void>(PageNames.apiRunner, arguments: {'collectionId': col.id});
      case 'delete':
        final ok = await DfFeedback.confirm('Delete collection?', '"${col.name}" with ${Format.count(ws.requestCount(col.id), 'request')} will be deleted, including stored secrets. Environments are not affected.', confirm: 'Delete', destructive: true);
        if (!ok) return;
        await _guard(() async {
          await ws.deleteCollection(col.id);
          Get.back<void>();
        }, 'Could not delete the collection');
    }
  }
}

/// Exports a collection as Postman v2.1 JSON through the share sheet. Secret values are omitted unless the
/// user explicitly includes them after a warning.
Future<void> exportCollection(BuildContext context, String collectionId) async {
  final ws = ApiWorkspace.to;
  final include = await showDialog<bool>(
    context: context,
    builder: (c) => SimpleDialog(
      title: const Text('Export Postman v2.1'),
      children: [
        SimpleDialogOption(onPressed: () => Navigator.pop(c, false), child: const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Text('Without secrets (recommended)'))),
        SimpleDialogOption(onPressed: () => Navigator.pop(c, true), child: const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Text('Include secret values…'))),
      ],
    ),
  );
  if (include == null) return;
  if (include) {
    final ok = await DfFeedback.confirm('Include secrets?', 'Passwords, tokens and secret variables will be written in plain text into the exported file. Anyone with the file can read them.', confirm: 'Include secrets', destructive: true);
    if (!ok) return;
  }
  try {
    final col = include ? await ws.hydratedCollection(collectionId) : ws.collection(collectionId);
    if (col == null) return;
    final folders = <ApiFolder>[];
    for (final f in ws.allFolders.where((f) => f.collectionId == collectionId)) {
      folders.add(include ? (await ws.hydratedFolder(f.id))! : f);
    }
    final requests = <ApiRequest>[];
    for (final r in ws.allRequests.where((r) => r.collectionId == collectionId)) {
      requests.add(include ? (await ws.hydratedRequest(r.id))! : r);
    }
    final json = exportPostmanCollection(col, folders, requests, includeSecrets: include);
    final safe = col.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');
    await DfFeedback.shareBytes(utf8.encode(const JsonEncoder.withIndent('  ').convert(json)), '$safe.postman_collection.json', mime: 'application/json');
  } catch (e) {
    Logger.logs('Collection export failed: $e');
    DfFeedback.toast('The collection could not be exported', error: true);
  }
}

Future<void> editCollectionVariables(BuildContext context, String collectionId) async {
  final ws = ApiWorkspace.to;
  final copy = await ws.hydratedCollection(collectionId);
  if (copy == null || !context.mounted) return;
  if (copy.cloud != null) return _linkedVariablesSheet(context, collectionId);
  await _editorSheet(context, 'Collection variables', VariablesEditor(variables: copy.variables, onChanged: () {}, idPrefix: 'cv'), () => ws.saveCollection(copy));
}

/// Variables of a collection synced from Postman: shared values are shown, local values can be set.
Future<void> _linkedVariablesSheet(BuildContext context, String collectionId) async {
  final ws = ApiWorkspace.to;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.9),
        child: Obx(() {
          ws.revision.value;
          final col = ws.collection(collectionId);
          return ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              Text('Collection variables', style: c.tt.titleMedium),
              const SizedBox(height: 8),
              Text('Shared values come from Postman. Local values stay on this phone.', style: c.tt.bodySmall),
              const SizedBox(height: 8),
              if (col != null)
                LinkedVariablesList(
                  variables: col.variables,
                  onSetLocal: (v) async {
                    final r = await showLocalValueDialog(c, v);
                    if (r == null) return;
                    try {
                      await ws.setLocalValue(collectionId: collectionId, variableId: v.id, value: r.$1);
                    } catch (e) {
                      Logger.logs('Set local value failed: ${e.runtimeType}');
                      DfFeedback.toast('Could not save the local value', error: true);
                    }
                  },
                ),
            ],
          );
        }),
      ),
    ),
  );
}

Future<void> editCollectionAuth(BuildContext context, String collectionId) async {
  final ws = ApiWorkspace.to;
  final copy = await ws.hydratedCollection(collectionId);
  if (copy == null || !context.mounted) return;
  final rev = 0.obs;
  await _editorSheet(
    context,
    'Collection auth',
    Obx(() {
      rev.value;
      return AuthEditor(auth: copy.auth, ownerId: copy.id, allowInherit: false, onChanged: (a) {
        copy.auth = a?.type == AuthTypes.noauth ? null : a;
        rev.value++;
      });
    }),
    () => ws.saveCollection(copy),
  );
}

Future<void> editFolderAuth(BuildContext context, String folderId) async {
  final ws = ApiWorkspace.to;
  final copy = await ws.hydratedFolder(folderId);
  if (copy == null || !context.mounted) return;
  final rev = 0.obs;
  await _editorSheet(
    context,
    'Folder auth',
    Obx(() {
      rev.value;
      return AuthEditor(auth: copy.auth, ownerId: copy.id, inheritedFrom: 'the parent folder or collection', onChanged: (a) {
        copy.auth = a;
        rev.value++;
      });
    }),
    () => ws.saveFolder(copy),
  );
}

Future<void> _editorSheet(BuildContext context, String title, Widget child, Future<void> Function() onSave) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (c) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
      child: SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.9),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(title, style: c.tt.titleMedium),
                const SizedBox(height: 12),
                child,
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () async {
                    try {
                      await onSave();
                      if (c.mounted) Navigator.pop(c);
                      DfFeedback.toast('Saved');
                    } catch (e) {
                      Logger.logs('Save failed: $e');
                      DfFeedback.toast('Could not save', error: true);
                    }
                  },
                  child: const Text('Save'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class CollectionBinding extends Bindings {
  @override
  void dependencies() => Get.lazyPut(() => CollectionController());
}

class CollectionView extends GetView<CollectionController> {
  const CollectionView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final ws = c.ws;
    return Obx(() {
      ws.revision.value;
      final col = ws.isLoaded ? c.collection : null;
      final fid = c.folderId.value;
      return PopScope(
        canPop: fid == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) c.goUp();
        },
        child: DfPage(
          title: col?.name ?? 'Collection',
          toolId: 'api.home',
          actions: [
            IconButton(tooltip: 'Search requests', icon: const Icon(Icons.search_rounded), onPressed: () => Get.toNamed<void>(PageNames.apiSearch)),
            if (col != null)
              PopupMenuButton<String>(
                tooltip: 'Collection actions',
                onSelected: (a) => c.collectionAction(context, a),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'rename', child: Text('Rename collection')),
                  PopupMenuItem(value: 'dup', child: Text('Duplicate collection')),
                  PopupMenuItem(value: 'export', child: Text('Export Postman v2.1')),
                  PopupMenuItem(value: 'run', child: Text('Run collection')),
                  PopupMenuItem(value: 'delete', child: Text('Delete collection')),
                ],
              ),
          ],
          body: !ws.isLoaded
              ? const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
              : col == null
                  ? DfEmptyState(icon: Icons.folder_off_rounded, title: 'Collection not found', message: 'It may have been deleted or replaced by an import.', action: 'Back', onAction: Get.back<void>)
                  : _body(context, col, fid),
        ),
      );
    });
  }

  Widget _body(BuildContext context, ApiCollection col, String? fid) {
    final c = controller;
    final ws = c.ws;
    final chain = ws.folderChain(fid);
    final kids = ws.children(col.id, fid);
    final scripts = [
      ...col.events.where((e) => e.hasCode),
      for (final f in ws.allFolders.where((f) => f.collectionId == col.id)) ...f.events.where((e) => e.hasCode),
      for (final r in ws.allRequests.where((r) => r.collectionId == col.id)) ...r.events.where((e) => e.hasCode),
    ].length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          label: 'Breadcrumb',
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton(onPressed: () => c.openFolder(null), child: Text(col.name)),
              for (final f in chain) ...[
                Icon(Icons.chevron_right_rounded, size: 18, color: context.df.textMuted),
                TextButton(onPressed: () => c.openFolder(f.id), child: Text(f.name)),
              ],
            ],
          ),
        ),
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.icon(key: const ValueKey('api-new-in-folder'), onPressed: c.newRequest, icon: const Icon(Icons.add_rounded, size: 18), label: const Text('New request')),
            OutlinedButton.icon(key: const ValueKey('api-new-folder'), onPressed: () => c.newFolder(context), icon: const Icon(Icons.create_new_folder_outlined, size: 18), label: const Text('New folder')),
            OutlinedButton.icon(
              key: const ValueKey('api-run-collection'),
              onPressed: () => Get.toNamed<void>(PageNames.apiRunner, arguments: {'collectionId': col.id, 'folderId': fid}),
              icon: const Icon(Icons.playlist_play_rounded, size: 18),
              label: Text(fid == null ? 'Run' : 'Run folder'),
            ),
            const EnvChip(),
            TextButton.icon(
              key: const ValueKey('api-collection-tools'),
              onPressed: c.toolsOpen.toggle,
              icon: Icon(c.toolsOpen.value ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: 18),
              label: const Text('Variables, auth, scripts'),
            ),
          ],
        ),
        if (c.toolsOpen.value) ..._tools(context, col, scripts),
        DfSectionHeader(chain.isEmpty ? '${Format.count(ws.requestCount(col.id), 'request')} · ${Format.count(ws.folderCount(col.id), 'folder')}' : chain.last.name),
        if (kids.isEmpty)
          DfCard(child: DfEmptyState(icon: Icons.folder_open_rounded, title: 'Empty', message: 'Add a request or a sub-folder.', action: 'New request', onAction: c.newRequest))
        else
          DfListGroup(children: _rows(context, col.id, fid, 0)),
        if (fid != null) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(onPressed: c.goUp, icon: const Icon(Icons.arrow_upward_rounded), label: const Text('Parent folder')),
        ],
      ],
    );
  }

  List<Widget> _tools(BuildContext context, ApiCollection col, int scripts) => [
        DfListGroup(children: [
          DfTile(title: 'Collection variables', subtitle: Format.count(col.variables.length, 'variable'), icon: Icons.data_array_rounded, module: 'API', onTap: () => editCollectionVariables(context, col.id)),
          DfTile(
            title: 'Collection auth',
            subtitle: col.auth == null ? 'No auth' : AuthTypes.label(col.auth!.type),
            icon: Icons.lock_outline_rounded,
            module: 'API',
            onTap: () => editCollectionAuth(context, col.id),
          ),
          DfTile(
            title: 'Scripts',
            subtitle: scripts == 0 ? 'No scripts' : '$scripts script${scripts == 1 ? '' : 's'} · ${col.scriptsEnabled ? 'enabled' : 'disabled until you enable them'}',
            icon: Icons.code_rounded,
            module: 'API',
            onTap: () => showScriptReview(context, col.id),
          ),
          DfTile(title: 'Export Postman v2.1', subtitle: 'Secrets omitted by default', icon: Icons.ios_share_rounded, module: 'API', onTap: () => exportCollection(context, col.id)),
        ]),
      ];

  List<Widget> _rows(BuildContext context, String colId, String? parent, int depth) {
    final c = controller;
    final ws = c.ws;
    final kids = ws.children(colId, parent);
    final out = <Widget>[];
    for (var i = 0; i < kids.length; i++) {
      final k = kids[i];
      final pad = EdgeInsets.only(left: 16.0 * depth.clamp(0, 5));
      if (k.folder != null) {
        final f = k.folder!;
        final open = c.expanded.contains(f.id);
        out.add(Padding(
          padding: pad,
          child: ListTile(
            key: ValueKey('api-folder-${f.id}'),
            contentPadding: const EdgeInsets.only(left: 4, right: 4),
            leading: IconButton(
              tooltip: open ? 'Collapse ${f.name}' : 'Expand ${f.name}',
              icon: Icon(open ? Icons.expand_more_rounded : Icons.chevron_right_rounded),
              onPressed: () => c.toggle(f.id),
            ),
            title: Row(children: [const Icon(Icons.folder_rounded, size: 20), const SizedBox(width: 8), Flexible(child: Text(f.name, style: context.tt.titleSmall))]),
            subtitle: Text('${Format.count(ws.requestCount(colId, folderId: f.id), 'request')}${f.auth != null ? ' · own auth' : ''}', style: context.tt.bodySmall),
            onTap: () => c.openFolder(f.id),
            trailing: PopupMenuButton<String>(
              tooltip: 'Folder actions',
              onSelected: (a) => c.folderAction(context, f, a, i, kids.length),
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'rename', child: Text('Rename')),
                const PopupMenuItem(value: 'dup', child: Text('Duplicate')),
                const PopupMenuItem(value: 'move', child: Text('Move…')),
                if (i > 0) const PopupMenuItem(value: 'up', child: Text('Move up')),
                if (i < kids.length - 1) const PopupMenuItem(value: 'down', child: Text('Move down')),
                const PopupMenuItem(value: 'auth', child: Text('Folder auth…')),
                const PopupMenuItem(value: 'run', child: Text('Run folder')),
                const PopupMenuItem(value: 'delete', child: Text('Delete')),
              ],
            ),
          ),
        ));
        if (open) out.addAll(_rows(context, colId, f.id, depth + 1));
      } else {
        final r = k.request!;
        out.add(Padding(
          padding: pad,
          child: RequestTile(
            r,
            key: ValueKey('api-req-${r.id}'),
            breadcrumb: '',
            onTap: () => Get.toNamed<void>(PageNames.apiRequest, arguments: {'requestId': r.id}),
            trailing: PopupMenuButton<String>(
              tooltip: 'Request actions',
              onSelected: (a) => c.requestAction(context, r, a, i),
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'rename', child: Text('Rename')),
                const PopupMenuItem(value: 'dup', child: Text('Duplicate')),
                const PopupMenuItem(value: 'move', child: Text('Move…')),
                if (i > 0) const PopupMenuItem(value: 'up', child: Text('Move up')),
                if (i < kids.length - 1) const PopupMenuItem(value: 'down', child: Text('Move down')),
                PopupMenuItem(value: 'fav', child: Text(r.favorite ? 'Remove favorite' : 'Add to favorites')),
                const PopupMenuItem(value: 'curl', child: Text('Copy cURL')),
                const PopupMenuItem(value: 'delete', child: Text('Delete')),
              ],
            ),
          ),
        ));
      }
    }
    if (out.isEmpty && depth > 0) out.add(Padding(padding: EdgeInsets.only(left: 16.0 * depth + 16, top: 8, bottom: 8), child: Text('Empty folder', style: context.tt.bodySmall)));
    return out;
  }
}
