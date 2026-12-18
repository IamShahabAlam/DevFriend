import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../routes/app_pages.dart';
import '../../app/utils/custom_functions/logger.dart';
import '../../app/config/tokens.dart';
import '../../app/utils/custom_functions/ids.dart';
import '../../app/utils/custom_widgets/df_components.dart';
import '../../app/utils/custom_widgets/df_io.dart';
import '../../app/utils/custom_widgets/df_page.dart';
import '../../data/repositories/api_lab/api_workspace.dart';
import '../../domain/api_lab/model.dart';
import '../../domain/api_lab/postman.dart';
import '../../data/services/api_lab/postman_service.dart';
import 'widgets/api_widgets.dart';
import 'widgets/editors.dart';
import 'widgets/postman_widgets.dart';

const _globalsKey = 'globals';

/// API-S05 environments and globals editor. Edits work on a copy and are saved explicitly; secret values
/// go to the system keystore and are masked until revealed.
class EnvironmentsController extends GetxController {
  final ws = ApiWorkspace.to;
  final selected = ''.obs;
  final dirty = false.obs;
  final rev = 0.obs;
  final ready = false.obs;
  ApiEnvironment? editing;

  /// Bumped on every (re)load so row editors drop stale text controllers.
  int epoch = 0;

  @override
  void onInit() {
    super.onInit();
    _init();
  }

  Future<void> _init() async {
    await ws.ensureLoaded();
    if (!ws.isLoaded) return;
    final args = Get.arguments is Map ? Get.arguments as Map : const {};
    final want = args['select'] as String? ?? (ws.activeEnvironment?.id ?? (ws.environments.isEmpty ? _globalsKey : ws.environments.first.id));
    _load(want);
    ready.value = true;
  }

  void _load(String id) {
    selected.value = id;
    final src = id == _globalsKey ? ws.globals : ws.environment(id);
    editing = src?.copy();
    epoch++;
    dirty.value = false;
    rev.value++;
  }

  Future<bool> confirmLeave() async {
    if (!dirty.value) return true;
    return DfFeedback.confirm('Discard changes?', 'Unsaved variable changes will be lost.', confirm: 'Discard', destructive: true);
  }

  Future<void> select(String id) async {
    if (id == selected.value) return;
    if (!await confirmLeave()) return;
    _load(id);
  }

  void markDirty() {
    dirty.value = true;
    rev.value++;
  }

  Future<void> save() async {
    final e = editing;
    if (e == null) return;
    try {
      await ws.saveEnvironment(e);
      _load(selected.value);
      DfFeedback.toast('Saved');
    } catch (err) {
      Logger.logs('Save environment failed: $err');
      DfFeedback.toast('Could not save the environment', error: true);
    }
  }

  void discard() => _load(selected.value);

  /// Display name of a Postman workspace globals record.
  String cloudGlobalsName(ApiEnvironment g) {
    final acc = Get.isRegistered<PostmanService>() ? PostmanService.to.account.value : null;
    final id = g.cloud?.workspaceId;
    return 'Postman globals · ${id == null ? 'workspace' : (acc?.workspaceNames[id] ?? 'workspace')}';
  }

  /// Sets or clears this phone's value of a shared (Postman) variable; the shared value stays unchanged.
  Future<void> setLocal(BuildContext context, VariableEntry v) async {
    final e = editing;
    if (e == null) return;
    final r = await showLocalValueDialog(context, v);
    if (r == null) return;
    try {
      await ws.setLocalValue(environmentId: e.id, variableId: v.id, value: r.$1);
      _load(selected.value);
      DfFeedback.toast(r.$1 == null ? 'Local value cleared' : 'Local value set on this phone');
    } catch (err) {
      Logger.logs('Set local value failed: ${err.runtimeType}');
      DfFeedback.toast('Could not save the local value', error: true);
    }
  }

  Future<void> create(BuildContext context) async {
    if (!await confirmLeave()) return;
    if (!context.mounted) return;
    final name = await promptText(context, title: 'New environment', confirm: 'Create');
    if (name == null) return;
    try {
      final e = ApiEnvironment(name: name);
      await ws.saveEnvironment(e);
      _load(e.id);
    } catch (err) {
      Logger.logs('Create environment failed: $err');
      DfFeedback.toast('Could not create the environment', error: true);
    }
  }

  Future<void> action(BuildContext context, String a) async {
    final e = editing;
    if (e == null) return;
    try {
      switch (a) {
        case 'active':
          await ws.setActiveEnvironment(e.isGlobals ? null : e.id);
          DfFeedback.toast(e.isGlobals ? 'No environment active' : '"${e.name}" is active');
        case 'rename':
          final n = await promptText(context, title: 'Rename environment', initial: e.name);
          if (n == null) return;
          e.name = n;
          markDirty();
          await save();
        case 'dup':
          if (dirty.value) await save();
          final src = ws.environment(e.id);
          if (src == null) return;
          final copy = src.copy()
            ..id = Ids.uuid()
            ..name = '${src.name} copy'
            ..sourceId = null
            ..contentHash = null
            ..cloud = null;
          for (final v in copy.variables) {
            v.secretRef = null;
            v.localRef = null;
          }
          await ws.saveEnvironment(copy);
          _load(copy.id);
        case 'export':
          if (context.mounted) await _export(context, e);
        case 'delete':
          final ok = await DfFeedback.confirm('Delete environment?', '"${e.name}" and its stored secret values will be deleted. Collections are not affected.', confirm: 'Delete', destructive: true);
          if (!ok) return;
          await ws.deleteEnvironment(e.id);
          dirty.value = false;
          _load(ws.environments.isEmpty ? _globalsKey : ws.environments.first.id);
      }
    } catch (err) {
      Logger.logs('Environment action $a failed: $err');
      DfFeedback.toast('The action failed', error: true);
    }
  }

  Future<void> _export(BuildContext context, ApiEnvironment e) async {
    final include = await showDialog<bool>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text('Export ${e.isGlobals ? 'globals' : 'environment'}'),
        children: [
          SimpleDialogOption(onPressed: () => Navigator.pop(c, false), child: const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Text('Without secret values (recommended)'))),
          SimpleDialogOption(onPressed: () => Navigator.pop(c, true), child: const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Text('Include secret values…'))),
        ],
      ),
    );
    if (include == null) return;
    if (include && !await DfFeedback.confirm('Include secrets?', 'Secret values will be written in plain text into the exported file.', confirm: 'Include secrets', destructive: true)) return;
    final src = e.isGlobals ? ws.globals : (ws.environment(e.id) ?? e);
    final json = exportPostmanEnvironment(src, includeSecrets: include);
    final safe = src.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '_');
    await DfFeedback.shareBytes(utf8.encode(const JsonEncoder.withIndent('  ').convert(json)), '$safe.postman_${e.isGlobals ? 'globals' : 'environment'}.json', mime: 'application/json');
  }
}

class EnvironmentsBinding extends Bindings {
  @override
  void dependencies() => Get.lazyPut(() => EnvironmentsController());
}

class EnvironmentsView extends GetView<EnvironmentsController> {
  const EnvironmentsView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final ws = c.ws;
    return Obx(() {
      c.rev.value;
      ws.revision.value;
      final e = c.editing;
      return PopScope(
        canPop: !c.dirty.value,
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop) return;
          if (await c.confirmLeave()) {
            c.dirty.value = false;
            Get.back<void>();
          }
        },
        child: DfPage(
          title: 'Environments',
          toolId: 'api.environments',
          bottom: c.dirty.value
              ? DfPrimaryBar(children: [
                  OutlinedButton(onPressed: c.discard, child: const Text('Discard')),
                  FilledButton(key: const ValueKey('api-env-save'), onPressed: c.save, child: const Text('Save')),
                ])
              : null,
          body: !c.ready.value
              ? const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      children: [
                        FilledButton.tonalIcon(key: const ValueKey('api-env-new'), onPressed: () => c.create(context), icon: const Icon(Icons.add_rounded), label: const Text('New')),
                        OutlinedButton.icon(onPressed: () => Get.toNamed<void>(PageNames.apiImport), icon: const Icon(Icons.file_download_rounded), label: const Text('Import')),
                      ],
                    ),
                    const DfSectionHeader('Environment context'),
                    DfListGroup(children: [
                      _envTile(context, _globalsKey, 'Globals', '${ws.globals.variables.length} variables · lowest priority', false),
                      for (final env in ws.environments)
                        _envTile(context, env.id, env.name, '${env.variables.length} variables${env.cloud == null ? '' : ' · Postman: ${cloudStateOf(env.cloud).$1}'}', ws.activeEnvironmentId.value == env.id),
                      for (final g in ws.cloudGlobals) _envTile(context, g.id, c.cloudGlobalsName(g), '${g.variables.length} variables · requests of its workspace', false),
                    ]),
                    if (ws.environments.isEmpty)
                      const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: DfBanner('No environments yet. Create one, or import a Postman environment file.', tone: DfTone.info),
                      ),
                    if (e != null) ...[
                      const SizedBox(height: 16),
                      DfCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Expanded(child: Text(e.name, style: context.tt.titleMedium)),
                                if (!e.isGlobals && ws.activeEnvironmentId.value != e.id)
                                  TextButton(key: const ValueKey('api-env-activate'), onPressed: () => c.action(context, 'active'), child: const Text('Set active')),
                                PopupMenuButton<String>(
                                  tooltip: 'Environment actions',
                                  onSelected: (a) => c.action(context, a),
                                  itemBuilder: (_) => [
                                    if (!e.isGlobals) const PopupMenuItem(value: 'rename', child: Text('Rename')),
                                    if (!e.isGlobals) const PopupMenuItem(value: 'dup', child: Text('Duplicate')),
                                    const PopupMenuItem(value: 'export', child: Text('Export (Postman JSON)')),
                                    if (!e.isGlobals) const PopupMenuItem(value: 'delete', child: Text('Delete')),
                                  ],
                                ),
                              ],
                            ),
                            Text(
                              e.cloud != null && e.isGlobals
                                  ? 'Postman globals apply only to requests of collections from the same workspace.'
                                  : e.isGlobals
                                  ? 'Globals apply to every request; collection, environment, runner data and local values override them.'
                                  : 'Environment values override globals and collection variables.',
                              style: context.tt.bodySmall,
                            ),
                            const SizedBox(height: 12),
                            if (e.cloud == null)
                              VariablesEditor(key: ValueKey('vars-${c.epoch}'), variables: e.variables, onChanged: c.markDirty, idPrefix: 'env')
                            else ...[
                              const DfBanner(
                                'Shared values come from Postman and are refreshed on every sync. Set a local value to override one on this phone only; the shared value stays as it is and nothing is uploaded.',
                                tone: DfTone.info,
                              ),
                              const SizedBox(height: 12),
                              LinkedVariablesList(key: ValueKey('linked-${c.epoch}'), variables: e.variables, onSetLocal: (v) => c.setLocal(context, v)),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
        ),
      );
    });
  }

  Widget _envTile(BuildContext context, String id, String name, String subtitle, bool active) {
    final c = controller;
    final editing = c.selected.value == id;
    return ListTile(
      key: ValueKey('api-env-$id'),
      leading: Icon(id == _globalsKey ? Icons.public_rounded : Icons.layers_rounded),
      title: Text(name, style: context.tt.titleSmall),
      subtitle: Text(subtitle, style: context.tt.bodySmall),
      selected: editing,
      trailing: Wrap(spacing: 4, children: [
        if (active) const DfStatusChip('Active', tone: DfTone.success),
        if (editing) const DfStatusChip('Editing', tone: DfTone.info),
      ]),
      onTap: () => c.select(id),
    );
  }
}
