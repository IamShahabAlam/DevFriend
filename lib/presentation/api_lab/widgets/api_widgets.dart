import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../../routes/app_pages.dart';
import '../../../app/utils/custom_functions/format.dart';
import '../../../app/config/app_theme.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import '../../../app/utils/custom_widgets/df_prompt.dart';
import '../../../data/repositories/api_lab/api_workspace.dart';
import '../../../domain/api_lab/model.dart';
import '../../../domain/api_lab/variables.dart';
import 'variable_fields.dart';

/// HTTP method label. The text always carries the meaning; colour only supports it.
class MethodBadge extends StatelessWidget {
  const MethodBadge(this.method, {super.key, this.compact = false});
  final String method;
  final bool compact;

  static DfTone toneOf(String m) => switch (m.toUpperCase()) {
        'GET' => DfTone.success,
        'POST' => DfTone.info,
        'PUT' || 'PATCH' => DfTone.warning,
        'DELETE' => DfTone.error,
        _ => DfTone.neutral,
      };

  @override
  Widget build(BuildContext context) {
    final c = context.df;
    final (fg, bg) = switch (toneOf(method)) {
      DfTone.success => (c.success, c.successBg),
      DfTone.info => (c.info, c.infoBg),
      DfTone.warning => (c.warning, c.warningBg),
      DfTone.error => (c.error, c.errorBg),
      DfTone.neutral => (c.textMuted, c.surfaceMuted),
    };
    return Container(
      constraints: BoxConstraints(minWidth: compact ? 0 : 52),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(DfTokens.rSmall)),
      child: Text(method.toUpperCase(), textAlign: TextAlign.center, style: AppTheme.mono(context, size: 11, color: fg).copyWith(fontWeight: FontWeight.w700)),
    );
  }
}

/// Text controller that highlights `{{variable}}` references: resolved in the success colour, unresolved
/// (missing, disabled, secret without value, cycle, unsupported dynamic) in the error colour with an
/// underline, so the state is not conveyed by colour alone.
class VarHighlightController extends TextEditingController {
  VarHighlightController({super.text, this.lookup});

  /// Returns the status of one reference name, or null when unknown (no highlighting).
  VarStatus? Function(String name)? lookup;

  static final RegExp _ref = RegExp(r'\{\{([^{}]+?)\}\}');

  @override
  TextSpan buildTextSpan({required BuildContext context, TextStyle? style, required bool withComposing}) {
    final l = lookup;
    if (l == null || !text.contains('{{') || (withComposing && value.isComposingRangeValid)) {
      return super.buildTextSpan(context: context, style: style, withComposing: withComposing);
    }
    final df = context.df;
    final spans = <InlineSpan>[];
    var last = 0;
    for (final m in _ref.allMatches(text)) {
      if (m.start > last) spans.add(TextSpan(text: text.substring(last, m.start)));
      final st = l(m.group(1)!.trim());
      final bad = st == null ? false : varStatusBlocks(st);
      spans.add(TextSpan(
        text: m.group(0),
        style: TextStyle(
          color: st == null ? null : (bad ? df.error : df.success),
          fontWeight: FontWeight.w600,
          decoration: bad ? TextDecoration.underline : null,
          decorationStyle: TextDecorationStyle.wavy,
          decorationColor: df.error,
        ),
      ));
      last = m.end;
    }
    if (last < text.length) spans.add(TextSpan(text: text.substring(last)));
    return TextSpan(style: style, children: spans);
  }
}

/// Builds a [VarHighlightController.lookup] from a resolution context.
VarStatus? Function(String) lookupFor(ResolutionContext ctx) {
  final cache = <String, VarStatus>{};
  return (name) => cache[name] ??= (() {
        final uses = VariableResolver(ctx).resolve('{{$name}}').uses;
        return uses.isEmpty ? VarStatus.missing : uses.first.status;
      })();
}

/// Editable ordered key/value rows (query params, headers, form fields, path variables). Rows support
/// enable/disable, duplicate keys, duplicate row, delete and pasting `key: value` / `key=value` lines.
class KvRowsEditor extends StatelessWidget {
  const KvRowsEditor({
    super.key,
    required this.rows,
    required this.onChanged,
    this.keyLabel = 'Key',
    this.valueLabel = 'Value',
    this.lookup,
    this.vars,
    this.onCreateVariable,
    this.fixedKeys = false,
    this.allowFiles = false,
    this.onPickFile,
    this.isSecretKey,
    this.addLabel = 'Add',
    this.emptyText,
    this.idPrefix = 'kv',
  });

  final List<KvRow> rows;
  final VoidCallback onChanged;
  final String keyLabel;
  final String valueLabel;
  final VarStatus? Function(String)? lookup;

  /// Variables offered while typing `{{` in a key or value.
  final ResolutionContext? vars;
  final ValueChanged<String>? onCreateVariable;

  /// Path variables: keys come from the URL and cannot be added/removed here.
  final bool fixedKeys;

  /// form-data: rows can switch between text and file.
  final bool allowFiles;
  final Future<void> Function(KvRow row)? onPickFile;

  /// Masks values of sensitive keys (e.g. Authorization) until revealed.
  final bool Function(String key)? isSecretKey;
  final String addLabel;
  final String? emptyText;
  final String idPrefix;

  void _changed(KvRowsEditorController c) {
    c.update();
    onChanged();
  }

  Future<void> _paste(KvRowsEditorController c) async {
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    final text = d?.text ?? '';
    final added = <KvRow>[];
    for (final line in text.split(RegExp(r'\r?\n'))) {
      final t = line.trim();
      if (t.isEmpty) continue;
      final i = t.indexOf(RegExp('[:=]'));
      added.add(i <= 0 ? KvRow(key: t) : KvRow(key: t.substring(0, i).trim(), value: t.substring(i + 1).trim()));
    }
    if (added.isEmpty) return;
    rows.addAll(added);
    _changed(c);
  }

  @override
  Widget build(BuildContext context) {
    return DfLocal<KvRowsEditorController>(
      create: KvRowsEditorController.new,
      didUpdate: (c) => c.prune(rows),
      builder: (c) => _body(context, c),
    );
  }

  Widget _body(BuildContext context, KvRowsEditorController c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (rows.isEmpty && emptyText != null)
          Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Text(emptyText!, style: context.tt.bodySmall)),
        for (var i = 0; i < rows.length; i++) _row(context, c, i, rows[i]),
        if (!fixedKeys)
          Wrap(
            spacing: 8,
            children: [
              TextButton.icon(
                key: ValueKey('$idPrefix-add'),
                onPressed: () {
                  rows.add(KvRow());
                  _changed(c);
                },
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(addLabel),
              ),
              TextButton.icon(onPressed: () => _paste(c), icon: const Icon(Icons.content_paste_rounded, size: 18), label: const Text('Paste rows')),
            ],
          ),
      ],
    );
  }

  Widget _row(BuildContext context, KvRowsEditorController c, int i, KvRow r) {
    final (k, v) = c.fieldsFor(r, lookup);
    final sensitive = isSecretKey?.call(r.key) ?? false;
    final secret = sensitive && !c.revealed.contains(r);
    final mono = AppTheme.mono(context, size: 12.5);
    void setKey(String s) {
      final was = isSecretKey?.call(r.key) ?? false;
      r.key = s;
      onChanged();
      if (was != (isSecretKey?.call(s) ?? false)) c.update();
    }

    void setValue(String s) {
      r.value = s;
      onChanged();
    }

    InputDecoration deco(String label, {Widget? suffix}) => InputDecoration(
          hintText: label,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
          suffixIcon: suffix,
          suffixIconConstraints: const BoxConstraints(maxWidth: 36, maxHeight: 40),
        );
    final keyField = TextField(
      key: ValueKey('$idPrefix-key-$i'),
      controller: k,
      readOnly: fixedKeys,
      style: mono,
      autocorrect: false,
      enableSuggestions: false,
      decoration: deco(keyLabel),
      onChanged: setKey,
    );
    final valueField = r.isFile
        ? OutlinedButton.icon(
            key: ValueKey('$idPrefix-file-$i'),
            style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8), alignment: Alignment.centerLeft),
            onPressed: () async {
              await onPickFile?.call(r);
              _changed(c);
            },
            icon: const Icon(Icons.attach_file_rounded, size: 16),
            label: Text(r.fileName ?? (r.src == null ? 'Choose file' : 'Choose again: ${r.src}'), maxLines: 1, overflow: TextOverflow.ellipsis),
          )
        : TextField(
            key: ValueKey('$idPrefix-value-$i'),
            controller: v,
            obscureText: secret,
            style: mono,
            autocorrect: false,
            enableSuggestions: false,
            decoration: deco(
              valueLabel,
              suffix: sensitive ? DfRowIcon(secret ? Icons.visibility_rounded : Icons.visibility_off_rounded, tooltip: secret ? 'Reveal value' : 'Hide value', onPressed: () => c.toggleReveal(r)) : null,
            ),
            onChanged: setValue,
          );
    final actions = [
      if (allowFiles)
        DfRowIcon(
          r.isFile ? Icons.text_fields_rounded : Icons.attach_file_rounded,
          tooltip: r.isFile ? 'Make text field' : 'Make file field',
          onPressed: () {
            r.type = r.isFile ? 'text' : 'file';
            _changed(c);
          },
        ),
      if (!fixedKeys) ...[
        DfRowIcon(Icons.copy_rounded, key: ValueKey('$idPrefix-dup-$i'), tooltip: 'Duplicate row', onPressed: () {
          rows.insert(i + 1, r.copy());
          _changed(c);
        }),
        DfRowIcon(Icons.delete_outline_rounded, key: ValueKey('$idPrefix-delete-$i'), tooltip: 'Delete row', color: context.df.error, onPressed: () {
          rows.removeAt(i);
          _changed(c);
        }),
      ],
    ];
    final enabled = SizedBox(
      width: 36,
      height: 40,
      child: Checkbox(
        key: ValueKey('$idPrefix-enabled-$i'),
        value: r.enabled,
        semanticLabel: r.enabled ? 'Row enabled' : 'Row disabled',
        onChanged: (x) {
          r.enabled = x ?? true;
          _changed(c);
        },
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Opacity(
        opacity: r.enabled ? 1 : 0.6,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LayoutBuilder(
              builder: (context, box) => DfPair.fits(context, box.maxWidth, allowFiles ? 340 : 290)
                  ? Row(children: [enabled, Expanded(flex: 4, child: keyField), const SizedBox(width: 4), Expanded(flex: 5, child: valueField), ...actions])
                  : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Row(children: [enabled, Expanded(child: keyField), ...actions]),
                      Padding(padding: const EdgeInsets.only(left: 36, top: 4), child: valueField),
                    ]),
            ),
            if (!fixedKeys) VarSuggestions(field: k, vars: vars, onChanged: setKey, onCreate: onCreateVariable),
            if (!r.isFile) VarSuggestions(field: v, vars: vars, onChanged: setValue, onCreate: onCreateVariable),
          ],
        ),
      ),
    );
  }
}

/// Local state of one [KvRowsEditor]: the text controllers of each row and which secret values are revealed.
class KvRowsEditorController extends GetxController {
  final Map<KvRow, (VarHighlightController, VarHighlightController)> _fields = {};
  final Set<KvRow> revealed = {};

  /// Key and value controllers of [r], created on first use and kept in step with the row.
  (VarHighlightController, VarHighlightController) fieldsFor(KvRow r, VarStatus? Function(String)? lookup) {
    final existing = _fields[r];
    if (existing != null) {
      existing.$1.lookup = lookup;
      existing.$2.lookup = lookup;
      if (existing.$1.text != r.key) existing.$1.text = r.key;
      if (existing.$2.text != r.value) existing.$2.text = r.value;
      return existing;
    }
    return _fields[r] = (VarHighlightController(text: r.key, lookup: lookup), VarHighlightController(text: r.value, lookup: lookup));
  }

  /// Disposes the controllers of rows the parent no longer passes.
  void prune(List<KvRow> rows) {
    for (final g in _fields.keys.where((k) => !rows.contains(k)).toList()) {
      final c = _fields.remove(g)!;
      c.$1.dispose();
      c.$2.dispose();
    }
  }

  void toggleReveal(KvRow r) {
    if (!revealed.remove(r)) revealed.add(r);
    update();
  }

  @override
  void onClose() {
    for (final c in _fields.values) {
      c.$1.dispose();
      c.$2.dispose();
    }
    super.onClose();
  }
}

/// Active-environment chip; opens the picker. Reachable from every API screen without losing drafts.
class EnvChip extends StatelessWidget {
  const EnvChip({super.key, this.onChanged});
  final VoidCallback? onChanged;

  @override
  Widget build(BuildContext context) {
    final ws = ApiWorkspace.to;
    return Obx(() {
      ws.revision.value;
      final env = ws.isLoaded ? ws.activeEnvironment : null;
      return ActionChip(
        key: const ValueKey('api-env-chip'),
        avatar: const Icon(Icons.layers_rounded, size: 18),
        label: Text(env == null ? 'No environment' : env.name, overflow: TextOverflow.ellipsis),
        tooltip: 'Change environment',
        onPressed: () async {
          await showEnvironmentPicker(context);
          onChanged?.call();
        },
      );
    });
  }
}

Future<void> showEnvironmentPicker(BuildContext context) async {
  final ws = ApiWorkspace.to;
  await ws.ensureLoaded();
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => DfLocal<_EnvironmentPickerController>(create: _EnvironmentPickerController.new, builder: (p) => _EnvironmentPicker(p)),
  );
}

class _EnvironmentPickerController extends GetxController {
  final search = TextEditingController();
  final query = ''.obs;

  void clear() {
    search.clear();
    query.value = '';
  }

  @override
  void onClose() {
    search.dispose();
    super.onClose();
  }
}

class _EnvironmentPicker extends StatelessWidget {
  const _EnvironmentPicker(this.picker);
  final _EnvironmentPickerController picker;

  @override
  Widget build(BuildContext context) {
    final ws = ApiWorkspace.to;
    final media = MediaQuery.of(context);
    return Padding(
      // Keeps the results above the keyboard.
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: media.size.height * 0.8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('Environment', style: context.tt.titleMedium)),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Obx(
                  () => TextField(
                    key: const ValueKey('api-env-picker-search'),
                    controller: picker.search,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search_rounded, size: 20),
                      hintText: 'Search environments',
                      suffixIcon: picker.query.value.isEmpty
                          ? null
                          : DfRowIcon(Icons.close_rounded, key: const ValueKey('api-env-picker-search-clear'), tooltip: 'Clear search', onPressed: picker.clear),
                    ),
                    onChanged: (v) => picker.query.value = v,
                  ),
                ),
              ),
              Flexible(
                child: Obx(() {
                  ws.revision.value;
                  final text = picker.query.value.trim();
                  final q = text.toLowerCase();
                  final found = [for (final e in ws.environments) if (e.name.toLowerCase().contains(q)) e];
                  return RadioGroup<String>(
                    groupValue: ws.activeEnvironmentId.value,
                    onChanged: (v) async {
                      await ws.setActiveEnvironment(v == '' ? null : v);
                      if (context.mounted) Navigator.pop(context);
                    },
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        if (q.isEmpty) const RadioListTile<String>(value: '', title: Text('No environment')),
                        for (final e in found)
                          RadioListTile<String>(key: ValueKey('api-env-pick-${e.id}'), value: e.id, title: Text(e.name), subtitle: Text(Format.count(e.variables.length, 'variable'))),
                        if (found.isEmpty && q.isNotEmpty)
                          DfEmptyState(icon: Icons.search_off_rounded, title: 'No matches', message: 'No environment name contains “$text”.', action: 'Clear search', onAction: picker.clear),
                        ListTile(
                          leading: const Icon(Icons.edit_rounded),
                          title: const Text('Manage environments & globals'),
                          onTap: () {
                            Navigator.pop(context);
                            Get.toNamed<void>(PageNames.apiEnvironments);
                          },
                        ),
                      ],
                    ),
                  );
                }),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Single text input dialog. Returns null when cancelled.
Future<String?> promptText(BuildContext context, {required String title, String initial = '', String label = 'Name', String confirm = 'Save', bool code = false, String? Function(String value)? validate}) =>
    dfPrompt(context, title: title, initial: initial, label: label, confirm: confirm, code: code, validate: validate);

/// Chooses a collection and optional folder. Returns (collectionId, folderId) or null.
Future<(String, String?)?> pickContainer(BuildContext context, {String title = 'Save to', bool allowCreate = true, String? excludeFolderSubtree}) async {
  final ws = ApiWorkspace.to;
  await ws.ensureLoaded();
  if (!context.mounted) return null;
  return showModalBottomSheet<(String, String?)>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (c) {
      final excluded = excludeFolderSubtree == null ? <String>{} : {excludeFolderSubtree, ...ws.descendantFolderIds(excludeFolderSubtree)};
      final tiles = <Widget>[];
      for (final col in ws.collections) {
        tiles.add(ListTile(
          leading: const Icon(Icons.folder_special_rounded),
          title: Text(col.name),
          subtitle: const Text('Collection root'),
          onTap: () => Navigator.pop(c, (col.id, null)),
        ));
        void walk(String? parent, int depth) {
          for (final ch in ws.children(col.id, parent)) {
            final f = ch.folder;
            if (f == null || excluded.contains(f.id)) continue;
            tiles.add(ListTile(
              contentPadding: EdgeInsets.only(left: 16.0 + 16 * depth.clamp(0, 6), right: 16),
              leading: const Icon(Icons.folder_outlined),
              title: Text(f.name),
              onTap: () => Navigator.pop(c, (col.id, f.id)),
            ));
            walk(f.id, depth + 1);
          }
        }

        walk(null, 1);
      }
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.85),
          child: ListView(
            shrinkWrap: true,
            children: [
              Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text(title, style: c.tt.titleMedium)),
              if (allowCreate)
                ListTile(
                  key: const ValueKey('api-pick-new-collection'),
                  leading: const Icon(Icons.create_new_folder_rounded),
                  title: const Text('New collection…'),
                  onTap: () async {
                    final name = await promptText(c, title: 'New collection', confirm: 'Create');
                    if (name == null) return;
                    final col = await ws.createCollection(name);
                    if (c.mounted) Navigator.pop(c, (col.id, null));
                  },
                ),
              if (tiles.isEmpty && !allowCreate) const ListTile(title: Text('No collections yet')),
              ...tiles,
            ],
          ),
        ),
      );
    },
  );
}

/// Shows a list of preflight-style messages in a dialog and returns the user's choice.
Future<bool> confirmList(String title, String intro, List<String> items, {String confirm = 'Continue', bool destructive = false}) async {
  final ctx = Get.context!;
  final r = await showDialog<bool>(
    context: ctx,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(intro),
            const SizedBox(height: 8),
            for (final i in items) Padding(padding: const EdgeInsets.only(top: 6), child: Text('• $i')),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
        FilledButton(
          key: const ValueKey('api-confirm-ok'),
          style: destructive ? FilledButton.styleFrom(backgroundColor: c.df.error, foregroundColor: c.cs.onError) : null,
          onPressed: () => Navigator.pop(c, true),
          child: Text(confirm),
        ),
      ],
    ),
  );
  return r ?? false;
}

/// Masked value with an explicit reveal toggle.
class MaskedValue extends StatelessWidget {
  const MaskedValue(this.value, {super.key, this.hint, this.missing = false});
  final String value;
  final String? hint;
  final bool missing;

  @override
  Widget build(BuildContext context) {
    return DfLocal<MaskedValueController>(
      create: MaskedValueController.new,
      builder: (c) {
        if (missing) return Text('Secret value missing', style: context.tt.bodySmall?.copyWith(color: context.df.error));
        return Row(
          children: [
            Expanded(child: Text(c.show ? value : (hint ?? secretHint(value)), style: AppTheme.mono(context))),
            IconButton(
              tooltip: c.show ? 'Hide value' : 'Reveal value',
              icon: Icon(c.show ? Icons.visibility_off_rounded : Icons.visibility_rounded, size: 20),
              onPressed: c.toggle,
            ),
          ],
        );
      },
    );
  }
}

/// Local state of one [MaskedValue]: whether the value is revealed.
class MaskedValueController extends GetxController {
  bool show = false;

  void toggle() {
    show = !show;
    update();
  }
}
