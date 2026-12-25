import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../routes/app_pages.dart';
import '../../app/utils/custom_functions/format.dart';
import '../../app/utils/custom_functions/logger.dart';
import '../../app/config/app_theme.dart';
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
import 'widgets/variable_fields.dart';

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

  final search = TextEditingController();
  final query = ''.obs;

  /// Variables of the open environment that do not match the search. Fixed when the search changes, so a row
  /// never disappears while it is being edited.
  Set<String> hidden = const {};

  /// Position of the open editor, to bring it into view.
  final openKey = GlobalKey();

  @override
  void onClose() {
    search.dispose();
    super.onClose();
  }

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
    _reveal();
  }

  void _load(String id) {
    selected.value = id;
    final src = id == _globalsKey ? ws.globals : ws.environment(id);
    editing = src?.copy();
    // An empty environment starts with a row to fill in.
    if (editing != null && editing!.cloud == null && editing!.variables.isEmpty) editing!.variables.add(VariableEntry());
    epoch++;
    _updateHidden();
    dirty.value = false;
    rev.value++;
  }

  /// Key of an environment in the list ('globals' for the phone's own globals).
  String idOf(ApiEnvironment e) => e.isGlobals && e.cloud == null ? _globalsKey : e.id;

  /// Scrolls the open environment to the top once it is laid out.
  void _reveal() {
    if (selected.value.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = openKey.currentContext;
      if (ctx != null && ctx.mounted) Scrollable.ensureVisible(ctx, duration: const Duration(milliseconds: 200));
    });
  }

  bool _nameMatches(ApiEnvironment e, String q) => (e.isGlobals ? (e.cloud == null ? 'globals' : cloudGlobalsName(e)) : e.name).toLowerCase().contains(q);

  /// Secret values are never searched: a match would reveal part of them.
  static bool _variableMatches(VariableEntry v, String q) => v.key.toLowerCase().contains(q) || (!v.secret && v.value.toLowerCase().contains(q));

  List<String> matchingKeys(ApiEnvironment e) {
    final q = query.value.trim().toLowerCase();
    if (q.isEmpty) return const [];
    return [for (final v in e.variables) if (_variableMatches(v, q)) v.key];
  }

  /// Environments that match the search by name, key or value. The one with unsaved changes always stays.
  List<ApiEnvironment> visibleEnvironments() {
    final q = query.value.trim().toLowerCase();
    return [
      for (final e in [ws.globals, ...ws.environments, ...ws.cloudGlobals])
        if (q.isEmpty || _nameMatches(e, q) || matchingKeys(e).isNotEmpty || (dirty.value && idOf(e) == selected.value)) e,
    ];
  }

  void _updateHidden() {
    final q = query.value.trim().toLowerCase();
    final e = editing;
    hidden = q.isEmpty || e == null || _nameMatches(e, q)
        ? const {}
        : {for (final v in e.variables) if (v.key.isNotEmpty && !_variableMatches(v, q)) v.id};
    if (e != null && hidden.length == e.variables.length) hidden = const {};
  }

  void onSearch(String s) {
    query.value = s;
    _updateHidden();
    rev.value++;
  }

  void clearSearch() {
    search.clear();
    onSearch('');
  }

  Future<bool> confirmLeave() async {
    if (!dirty.value) return true;
    return DfFeedback.confirm('Discard changes?', 'Unsaved variable changes will be lost.', confirm: 'Discard', destructive: true);
  }

  Future<void> select(String id) async {
    if (!await confirmLeave()) return;
    if (id == selected.value) {
      // A second tap closes the editor.
      selected.value = '';
      editing = null;
      dirty.value = false;
      rev.value++;
      return;
    }
    _load(id);
    _reveal();
  }

  void markDirty() {
    dirty.value = true;
    rev.value++;
  }

  Future<void> save() async {
    final e = editing;
    if (e == null) return;
    try {
      // A key is needed to refer to a value; an unnamed row would be saved but never usable.
      if (e.variables.any((v) => v.key.trim().isEmpty && v.value.isNotEmpty)) {
        DfFeedback.toast('Enter a key for every value', error: true);
        return;
      }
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

  /// Adds a variable to a Postman-linked environment on this phone only.
  Future<void> addLocalVariable(BuildContext context) async {
    final id = editing?.id;
    if (id == null) return;
    final key = await promptText(context, title: 'Local variable', label: 'Key', confirm: 'Next', code: true);
    if (key == null || !context.mounted) return;
    final env = ws.environment(id);
    if (env == null) return;
    if (env.variables.any((v) => v.key.trim() == key)) {
      DfFeedback.toast('“$key” already exists: set its local value instead', error: true);
      return;
    }
    final r = await showLocalValueDialog(context, VariableEntry(key: key));
    if (r == null) return;
    try {
      await ws.applyVariableChanges(env, {key: r.$1 ?? ''});
      _load(selected.value);
      DfFeedback.toast('Added on this phone');
    } catch (err) {
      Logger.logs('Add local variable failed: ${err.runtimeType}');
      DfFeedback.toast('Could not add the variable', error: true);
    }
  }

  Future<void> create(BuildContext context) async {
    if (!await confirmLeave()) return;
    if (!context.mounted) return;
    final name = await promptText(context, title: 'New environment', confirm: 'Create', validate: _nameError);
    if (name == null) return;
    try {
      final e = ApiEnvironment(name: name);
      await ws.saveEnvironment(e);
      // With no other environment in use the new one becomes active, so requests see its variables right away.
      if (ws.activeEnvironment == null) await ws.setActiveEnvironment(e.id);
      clearSearch();
      _load(e.id);
      _reveal();
    } catch (err) {
      Logger.logs('Create environment failed: $err');
      DfFeedback.toast('Could not create the environment', error: true);
    }
  }

  String? _nameError(String name, [String? except]) =>
      ws.environments.any((e) => e.id != except && e.name.toLowerCase() == name.toLowerCase()) ? 'An environment with this name exists' : null;

  Future<void> action(BuildContext context, String a) async {
    final e = editing;
    if (e == null) return;
    try {
      switch (a) {
        case 'active':
          await ws.setActiveEnvironment(e.id);
          DfFeedback.toast('"${e.name}" is active');
        case 'inactive':
          await ws.setActiveEnvironment(null);
          DfFeedback.toast('No environment active');
        case 'rename':
          final n = await promptText(context, title: 'Rename environment', initial: e.name, validate: (s) => _nameError(s, e.id));
          if (n == null) return;
          // Only the name is saved: unsaved variable edits stay unsaved.
          final stored = ws.environment(e.id)?.copy();
          if (stored == null) return;
          stored.name = n;
          await ws.saveEnvironment(stored);
          e.name = n;
          rev.value++;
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
          final ok = await DfFeedback.confirm('Delete environment?', '"${e.name}" and its ${Format.count(e.variables.where((v) => v.key.isNotEmpty).length, 'variable')} will be deleted from this phone, including secret values.${ws.activeEnvironment?.id == e.id ? ' It is the active environment: requests using its variables will show them as missing.' : ''}${e.cloud == null ? '' : ' It stays in Postman and comes back with the next sync.'}', confirm: 'Delete', destructive: true);
          if (!ok) return;
          await ws.deleteEnvironment(e.id);
          dirty.value = false;
          selected.value = '';
          editing = null;
          rev.value++;
          DfFeedback.toast('Environment deleted');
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
      final q = c.query.value;
      final entries = c.ready.value ? c.visibleEnvironments() : const <ApiEnvironment>[];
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
                  OutlinedButton(key: const ValueKey('api-env-discard'), onPressed: c.discard, child: const Text('Discard')),
                  FilledButton(key: const ValueKey('api-env-save'), onPressed: c.save, child: const Text('Save')),
                ])
              : null,
          body: !c.ready.value
              ? const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            key: const ValueKey('api-env-search'),
                            controller: c.search,
                            autocorrect: false,
                            enableSuggestions: false,
                            textInputAction: TextInputAction.search,
                            decoration: InputDecoration(
                              prefixIcon: const Icon(Icons.search_rounded, size: 20),
                              hintText: 'Search name, key or value',
                              suffixIcon: q.isEmpty ? null : DfRowIcon(Icons.close_rounded, key: const ValueKey('api-env-search-clear'), tooltip: 'Clear search', onPressed: c.clearSearch),
                            ),
                            onChanged: c.onSearch,
                          ),
                        ),
                        const SizedBox(width: 4),
                        IconButton(tooltip: 'Import environment', onPressed: () => Get.toNamed<void>(PageNames.apiImport), icon: const Icon(Icons.file_download_outlined)),
                        IconButton.filled(key: const ValueKey('api-env-new'), tooltip: 'New environment', onPressed: () => c.create(context), icon: const Icon(Icons.add_rounded)),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (entries.isEmpty)
                      DfEmptyState(icon: Icons.search_off_rounded, title: 'No matches', message: 'No environment, key or value contains “$q”.', action: 'Clear search', onAction: c.clearSearch)
                    else
                      DfListGroup(children: [for (final e in entries) _entry(context, e)]),
                    if (ws.environments.isEmpty && q.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: DfEmptyState(
                          icon: Icons.layers_rounded,
                          title: 'No environments yet',
                          message: 'Use one per server, for example Dev and Production.',
                          action: 'Create environment',
                          onAction: () => c.create(context),
                        ),
                      ),
                  ],
                ),
        ),
      );
    });
  }

  /// One environment: a row that opens its editor in place.
  Widget _entry(BuildContext context, ApiEnvironment env) {
    final c = controller;
    final id = c.idOf(env);
    final open = c.selected.value == id;
    final active = !env.isGlobals && c.ws.activeEnvironmentId.value == env.id;
    final terms = [c.query.value.trim()];
    final n = env.variables.length;
    final matches = c.matchingKeys(env);
    final name = env.isGlobals ? (env.cloud == null ? 'Globals' : c.cloudGlobalsName(env)) : env.name;
    final details = [
      '$n variable${n == 1 ? '' : 's'}',
      if (env.isGlobals && env.cloud != null) 'requests of its workspace',
      if (!env.isGlobals && env.cloud != null) 'Postman: ${cloudStateOf(env.cloud).$1}',
    ].join(' · ');
    return Column(
      key: open ? c.openKey : null,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          key: ValueKey('api-env-$id'),
          leading: Icon(env.isGlobals ? Icons.public_rounded : Icons.layers_rounded, size: 20),
          title: Text.rich(highlightSpan(context, name, terms), maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: matches.isEmpty
              ? Text(details)
              : Text.rich(TextSpan(children: [TextSpan(text: '${matches.length} matching: '), highlightSpan(context, matches.take(4).join(', '), terms, style: AppTheme.mono(context, size: 12))]), maxLines: 2, overflow: TextOverflow.ellipsis),
          selected: open,
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            if (active) const DfStatusChip('Active', tone: DfTone.success),
            const SizedBox(width: 4),
            Icon(open ? Icons.expand_less_rounded : Icons.expand_more_rounded, semanticLabel: open ? 'Close' : 'Edit variables'),
          ]),
          onTap: () => c.select(id),
        ),
        if (open && c.editing != null) Padding(padding: const EdgeInsets.fromLTRB(8, 0, 8, 8), child: _editor(context, c.editing!, active)),
      ],
    );
  }

  Widget _editor(BuildContext context, ApiEnvironment e, bool active) {
    final c = controller;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (!e.isGlobals)
              active
                  ? TextButton.icon(key: const ValueKey('api-env-deactivate'), onPressed: () => c.action(context, 'inactive'), icon: const Icon(Icons.check_circle_rounded, size: 18), label: const Text('Active'))
                  : TextButton.icon(key: const ValueKey('api-env-activate'), onPressed: () => c.action(context, 'active'), icon: const Icon(Icons.radio_button_unchecked_rounded, size: 18), label: const Text('Set active')),
            if (!e.isGlobals) ...[
              DfRowIcon(Icons.edit_outlined, key: const ValueKey('api-env-rename'), tooltip: 'Rename environment', onPressed: () => c.action(context, 'rename')),
              DfRowIcon(Icons.copy_rounded, key: const ValueKey('api-env-duplicate'), tooltip: 'Duplicate environment', onPressed: () => c.action(context, 'dup')),
            ],
            DfRowIcon(Icons.ios_share_rounded, key: const ValueKey('api-env-export'), tooltip: 'Export (Postman JSON)', onPressed: () => c.action(context, 'export')),
            if (!e.isGlobals) DfRowIcon(Icons.delete_outline_rounded, key: const ValueKey('api-env-delete'), tooltip: 'Delete environment', color: context.df.error, onPressed: () => c.action(context, 'delete')),
          ],
        ),
        if (e.cloud == null)
          VariablesEditor(key: ValueKey('vars-${c.epoch}'), variables: e.variables, onChanged: c.markDirty, idPrefix: 'env', hidden: c.hidden)
        else ...[
          Text('Shared values come from Postman. Local values stay on this phone.', style: context.tt.bodySmall),
          const SizedBox(height: 6),
          LinkedVariablesList(
            key: ValueKey('linked-${c.epoch}'),
            variables: [for (final v in e.variables) if (!c.hidden.contains(v.id)) v],
            onSetLocal: (v) => c.setLocal(context, v),
            onAdd: () => c.addLocalVariable(context),
          ),
        ],
      ],
    );
  }
}
