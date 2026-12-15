import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../../app/routes/app_pages.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../core/widgets/df_components.dart';
import '../data/api_workspace.dart';
import '../logic/model.dart';
import '../logic/variables.dart';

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
class KvRowsEditor extends StatefulWidget {
  const KvRowsEditor({
    super.key,
    required this.rows,
    required this.onChanged,
    this.keyLabel = 'Key',
    this.valueLabel = 'Value',
    this.lookup,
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

  @override
  State<KvRowsEditor> createState() => _KvRowsEditorState();
}

class _KvRowsEditorState extends State<KvRowsEditor> {
  final Map<KvRow, (VarHighlightController, VarHighlightController)> _c = {};
  final Set<KvRow> _revealed = {};

  (VarHighlightController, VarHighlightController) _ctrl(KvRow r) {
    final existing = _c[r];
    if (existing != null) {
      existing.$1.lookup = widget.lookup;
      existing.$2.lookup = widget.lookup;
      if (existing.$1.text != r.key) existing.$1.text = r.key;
      if (existing.$2.text != r.value) existing.$2.text = r.value;
      return existing;
    }
    return _c[r] = (VarHighlightController(text: r.key, lookup: widget.lookup), VarHighlightController(text: r.value, lookup: widget.lookup));
  }

  @override
  void didUpdateWidget(covariant KvRowsEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    final gone = _c.keys.where((k) => !widget.rows.contains(k)).toList();
    for (final g in gone) {
      final c = _c.remove(g)!;
      c.$1.dispose();
      c.$2.dispose();
    }
  }

  @override
  void dispose() {
    for (final c in _c.values) {
      c.$1.dispose();
      c.$2.dispose();
    }
    super.dispose();
  }

  void _changed() {
    setState(() {});
    widget.onChanged();
  }

  Future<void> _paste() async {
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
    widget.rows.addAll(added);
    _changed();
  }

  @override
  Widget build(BuildContext context) {
    final rows = widget.rows;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (rows.isEmpty && widget.emptyText != null)
          Padding(padding: const EdgeInsets.symmetric(vertical: 8), child: Text(widget.emptyText!, style: context.tt.bodySmall)),
        for (var i = 0; i < rows.length; i++) _row(context, i, rows[i]),
        if (!widget.fixedKeys)
          Wrap(
            spacing: 8,
            children: [
              TextButton.icon(
                key: ValueKey('${widget.idPrefix}-add'),
                onPressed: () {
                  rows.add(KvRow());
                  _changed();
                },
                icon: const Icon(Icons.add_rounded, size: 18),
                label: Text(widget.addLabel),
              ),
              TextButton.icon(onPressed: _paste, icon: const Icon(Icons.content_paste_rounded, size: 18), label: const Text('Paste rows')),
            ],
          ),
      ],
    );
  }

  Widget _row(BuildContext context, int i, KvRow r) {
    final (k, v) = _ctrl(r);
    final rows = widget.rows;
    final secret = (widget.isSecretKey?.call(r.key) ?? false) && !_revealed.contains(r);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Opacity(
        opacity: r.enabled ? 1 : 0.6,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Checkbox(
                  key: ValueKey('${widget.idPrefix}-enabled-$i'),
                  value: r.enabled,
                  semanticLabel: r.enabled ? 'Row enabled' : 'Row disabled',
                  onChanged: (x) {
                    r.enabled = x ?? true;
                    _changed();
                  },
                ),
                Expanded(
                  child: TextField(
                    key: ValueKey('${widget.idPrefix}-key-$i'),
                    controller: k,
                    readOnly: widget.fixedKeys,
                    style: AppTheme.mono(context),
                    decoration: InputDecoration(labelText: widget.keyLabel, isDense: true),
                    onChanged: (s) {
                      r.key = s;
                      widget.onChanged();
                    },
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: 'Row actions',
                  onSelected: (a) async {
                    switch (a) {
                      case 'dup':
                        rows.insert(i + 1, r.copy());
                      case 'del':
                        rows.removeAt(i);
                      case 'file':
                        r.type = 'file';
                      case 'text':
                        r.type = 'text';
                      case 'pick':
                        await widget.onPickFile?.call(r);
                    }
                    _changed();
                  },
                  itemBuilder: (_) => [
                    if (!widget.fixedKeys) const PopupMenuItem(value: 'dup', child: Text('Duplicate row')),
                    if (widget.allowFiles && !r.isFile) const PopupMenuItem(value: 'file', child: Text('Make file field')),
                    if (widget.allowFiles && r.isFile) const PopupMenuItem(value: 'text', child: Text('Make text field')),
                    if (widget.allowFiles && r.isFile) const PopupMenuItem(value: 'pick', child: Text('Choose file…')),
                    if (!widget.fixedKeys) const PopupMenuItem(value: 'del', child: Text('Delete row')),
                  ],
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(left: 48, right: 8),
              child: r.isFile
                  ? Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      children: [
                        Text(r.fileName ?? (r.src == null ? 'No file chosen' : 'Imported reference: ${r.src}'), style: context.tt.bodySmall),
                        TextButton(onPressed: () async {
                          await widget.onPickFile?.call(r);
                          _changed();
                        }, child: const Text('Choose file')),
                      ],
                    )
                  : TextField(
                      key: ValueKey('${widget.idPrefix}-value-$i'),
                      controller: v,
                      obscureText: secret,
                      style: AppTheme.mono(context),
                      decoration: InputDecoration(
                        labelText: widget.valueLabel,
                        isDense: true,
                        suffixIcon: (widget.isSecretKey?.call(r.key) ?? false)
                            ? IconButton(
                                tooltip: secret ? 'Reveal value' : 'Hide value',
                                icon: Icon(secret ? Icons.visibility_rounded : Icons.visibility_off_rounded),
                                onPressed: () => setState(() => secret ? _revealed.add(r) : _revealed.remove(r)),
                              )
                            : null,
                      ),
                      onChanged: (s) {
                        r.value = s;
                        widget.onChanged();
                      },
                    ),
            ),
          ],
        ),
      ),
    );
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
    builder: (c) {
      final active = ws.activeEnvironmentId.value;
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.8),
          child: ListView(
            shrinkWrap: true,
            children: [
              Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: Text('Environment', style: c.tt.titleMedium)),
              RadioGroup<String>(
                groupValue: active,
                onChanged: (v) async {
                  await ws.setActiveEnvironment(v == '' ? null : v);
                  if (c.mounted) Navigator.pop(c);
                },
                child: Column(
                  children: [
                    const RadioListTile<String>(value: '', title: Text('No environment')),
                    for (final e in ws.environments)
                      RadioListTile<String>(value: e.id, title: Text(e.name), subtitle: Text('${e.variables.length} variables')),
                  ],
                ),
              ),
              ListTile(
                leading: const Icon(Icons.edit_rounded),
                title: const Text('Manage environments & globals'),
                onTap: () {
                  Navigator.pop(c);
                  Get.toNamed<void>(PageNames.apiEnvironments);
                },
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// Single text input dialog. Returns null when cancelled.
Future<String?> promptText(BuildContext context, {required String title, String initial = '', String label = 'Name', String confirm = 'Save'}) async {
  final c = TextEditingController(text: initial);
  final r = await showDialog<String>(
    context: context,
    builder: (d) => AlertDialog(
      title: Text(title),
      content: TextField(
        key: const ValueKey('api-prompt-field'),
        controller: c,
        autofocus: true,
        decoration: InputDecoration(labelText: label),
        onSubmitted: (v) => Navigator.pop(d, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Cancel')),
        FilledButton(key: const ValueKey('api-prompt-ok'), onPressed: () => Navigator.pop(d, c.text), child: Text(confirm)),
      ],
    ),
  );
  c.dispose();
  final t = r?.trim();
  return t == null || t.isEmpty ? null : t;
}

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
class MaskedValue extends StatefulWidget {
  const MaskedValue(this.value, {super.key, this.hint, this.missing = false});
  final String value;
  final String? hint;
  final bool missing;

  @override
  State<MaskedValue> createState() => _MaskedValueState();
}

class _MaskedValueState extends State<MaskedValue> {
  bool _show = false;

  @override
  Widget build(BuildContext context) {
    if (widget.missing) return Text('Secret value missing', style: context.tt.bodySmall?.copyWith(color: context.df.error));
    return Row(
      children: [
        Expanded(child: Text(_show ? widget.value : (widget.hint ?? secretHint(widget.value)), style: AppTheme.mono(context))),
        IconButton(
          tooltip: _show ? 'Hide value' : 'Reveal value',
          icon: Icon(_show ? Icons.visibility_off_rounded : Icons.visibility_rounded, size: 20),
          onPressed: () => setState(() => _show = !_show),
        ),
      ],
    );
  }
}
