import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/config/app_theme.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_io.dart';
import '../../../app/utils/custom_widgets/df_page.dart';
import '../../../data/repositories/dev_toolkit/kit_prefs.dart';
import '../../../domain/dev_toolkit/json_tools.dart';
import 'kit_widgets.dart';

/// KIT-01 JSON formatter & validator: pretty/minify, strict validation with line/column, collapsible
/// tree with search and copy. Invalid JSON is never repaired. Only the format preference persists.
class JsonToolController extends GetxController {
  static const tool = 'json';
  static const example = '{"service":"devfriend-demo","version":2,"active":true,"price":19.90,'
      '"id":12345678901234567890,"tags":["network","api"],"owner":{"name":"Ada Example","email":"ada@example.test"},"retries":null}';
  static const backgroundThreshold = 200000; // chars: parse off the UI isolate above this

  final input = TextEditingController();
  final format = JsonFormat.pretty2.obs;
  final sortKeys = false.obs;
  final busy = false.obs;
  final output = RxnString();
  final error = Rxn<JsonError>();
  final excerpt = ''.obs;
  final inputHint = RxnString(); // empty input: a hint, not a JSON error
  final root = Rxn<JsonNode>();
  final stats = Rxn<JsonStats>();
  final duplicates = <String>[].obs;
  final view = 0.obs; // 0 text, 1 tree
  final treeQuery = ''.obs;
  final expanded = <String>{r'$'}.obs;

  @override
  void onInit() {
    super.onInit();
    _loadPrefs();
  }

  Future<void> _loadPrefs() async {
    final f = await KitPrefs.get<String>(tool, 'format', JsonFormat.pretty2.name);
    format.value = JsonFormat.values.firstWhere((e) => e.name == f, orElse: () => JsonFormat.pretty2);
    sortKeys.value = await KitPrefs.get<bool>(tool, 'sortKeys', false);
  }

  void setFormat(JsonFormat f) {
    format.value = f;
    KitPrefs.set(tool, 'format', f.name);
    if (root.value != null) output.value = JsonTools.format(root.value!, f, sortKeys: sortKeys.value);
  }

  void setSortKeys(bool v) {
    sortKeys.value = v;
    KitPrefs.set(tool, 'sortKeys', v);
    if (root.value != null) output.value = JsonTools.format(root.value!, format.value, sortKeys: v);
  }

  void loadExample() {
    input.text = example;
    _clearResult();
  }

  void _clearResult() {
    output.value = null;
    error.value = null;
    inputHint.value = null;
    root.value = null;
    stats.value = null;
    duplicates.clear();
    expanded
      ..clear()
      ..add(r'$');
  }

  Future<void> run() async {
    final src = input.text;
    _clearResult();
    if (src.trim().isEmpty) {
      inputHint.value = 'Paste or type JSON first.';
      return;
    }
    busy.value = true;
    try {
      final f = format.value;
      final sort = sortKeys.value;
      final r = src.length > backgroundThreshold ? await Isolate.run(() => JsonTools.formatSource(src, f, sortKeys: sort)) : JsonTools.formatSource(src, f, sortKeys: sort);
      if (r.result.ok) {
        root.value = r.result.root;
        output.value = r.output;
        stats.value = r.result.stats;
        duplicates.assignAll(r.result.duplicateKeys);
      } else {
        error.value = r.result.error;
        excerpt.value = JsonTools.excerpt(src, r.result.error!);
      }
    } catch (e) {
      Logger.logs('JsonToolController.run: $e');
      error.value = const JsonError('The JSON could not be processed (it may be too large for this device).', 0, 1, 1);
    } finally {
      busy.value = false;
    }
  }

  void reset() {
    input.clear();
    treeQuery.value = '';
    view.value = 0;
    _clearResult();
  }

  void toggle(String path) => expanded.contains(path) ? expanded.remove(path) : expanded.add(path);

  void expandAll() {
    final r = root.value;
    if (r == null) return;
    final all = <String>{};
    void walk(JsonNode n, String p) {
      if (!n.isContainer) return;
      all.add(p);
      if (all.length > 5000) return;
      if (n.kind == JsonKind.object) {
        for (final e in n.entries) {
          walk(e.value, JsonTools.childPath(p, JsonTools.unescape(e.key)));
        }
      } else {
        for (var i = 0; i < n.items.length; i++) {
          walk(n.items[i], JsonTools.childPath(p, i));
        }
      }
    }

    walk(r, r'$');
    expanded.assignAll(all);
  }

  void collapseAll() => expanded.assignAll({r'$'});

  @override
  void onClose() {
    input.dispose();
    super.onClose();
  }
}

class JsonToolBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(JsonToolController.new);
}

class JsonToolView extends GetView<JsonToolController> {
  const JsonToolView({super.key});

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return DfPage(
      title: 'JSON formatter & validator',
      toolId: 'kit.json',
      bottom: DfPrimaryBar(children: [
        OutlinedButton(onPressed: c.reset, child: const Text('Reset')),
        Obx(() => FilledButton(onPressed: c.busy.value ? null : c.run, child: Text(c.busy.value ? 'Working…' : 'Format JSON'))),
      ]),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const KitIntro(icon: Icons.data_object_rounded, text: 'Pretty-print, minify and validate JSON. Invalid JSON is reported with its line and column, never repaired.'),
          DfCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DfTextArea(controller: c.input, label: 'JSON input', hint: '{"key": "value"}', minLines: 5, maxLines: 14),
                KitExampleButton(onPressed: c.loadExample),
                KitField(
                  label: 'Output format',
                  child: Obx(() => KitChoice<JsonFormat>(values: JsonFormat.values, selected: c.format.value, label: (f) => f.label, onSelected: c.setFormat)),
                ),
                Obx(() => KitSwitch(title: 'Sort object keys', subtitle: 'Off keeps the original key order.', value: c.sortKeys.value, onChanged: c.setSortKeys)),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Obx(() {
            if (c.inputHint.value != null) return DfBanner(c.inputHint.value!, tone: DfTone.warning);
            final err = c.error.value;
            if (err != null) return KitError(err.message, title: 'Invalid JSON · line ${err.line}, column ${err.column}', detail: c.excerpt.value);
            final out = c.output.value;
            if (out == null) return const KitResultPlaceholder(message: 'Paste JSON and tap Format JSON. Tip: load the example.');
            final s = c.stats.value!;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (c.duplicates.isNotEmpty) ...[
                  DfBanner('Duplicate keys found: ${c.duplicates.take(5).join(', ')}${c.duplicates.length > 5 ? ' …' : ''}. Most parsers keep only the last value; DevFriend keeps all of them as written.',
                      tone: DfTone.warning, title: 'Valid, with duplicate keys'),
                  const SizedBox(height: 12),
                ],
                KitResultCard(
                  title: 'Valid JSON',
                  status: '${s.objects} objects · ${s.arrays} arrays · ${s.values} values',
                  onCopy: () => DfFeedback.copy(out, what: 'JSON'),
                  onShare: () => DfFeedback.shareText(out),
                  onSave: () => KitFiles.saveCopy(Uint8List.fromList(utf8.encode(out)), 'devfriend-formatted.json', mime: 'application/json'),
                  onReset: c.reset,
                  children: [
                    KitChoice<int>(values: const [0, 1], selected: c.view.value, label: (v) => v == 0 ? 'Text' : 'Tree', onSelected: (v) => c.view.value = v),
                    const SizedBox(height: 12),
                    if (c.view.value == 0) KitOutputText(out) else _JsonTree(controller: c),
                  ],
                ),
              ],
            );
          }),
        ],
      ),
    );
  }
}

class _TreeRow {
  _TreeRow(this.depth, this.label, this.node, this.path);
  final int depth;
  final String label;
  final JsonNode node;
  final String path;
}

class _JsonTree extends StatelessWidget {
  const _JsonTree({required this.controller});
  final JsonToolController controller;

  static const maxRows = 1500;

  List<_TreeRow> _rows(JsonNode root, Set<String> expanded, String q) {
    final rows = <_TreeRow>[];
    final query = q.trim().toLowerCase();
    void walk(JsonNode n, String label, String path, int depth) {
      if (rows.length >= maxRows) return;
      if (query.isEmpty) {
        rows.add(_TreeRow(depth, label, n, path));
        if (!n.isContainer || !expanded.contains(path)) return;
      } else {
        final hit = label.toLowerCase().contains(query) || (!n.isContainer && n.stringValue.toLowerCase().contains(query));
        if (hit) rows.add(_TreeRow(0, path, n, path));
        if (!n.isContainer) return;
      }
      if (n.kind == JsonKind.object) {
        for (final e in n.entries) {
          final k = JsonTools.unescape(e.key);
          walk(e.value, k, JsonTools.childPath(path, k), depth + 1);
        }
      } else {
        for (var i = 0; i < n.items.length; i++) {
          walk(n.items[i], '[$i]', JsonTools.childPath(path, i), depth + 1);
        }
      }
    }

    walk(root, r'$', r'$', 0);
    return rows;
  }

  String _summary(JsonNode n) => switch (n.kind) {
        JsonKind.object => '{ ${n.entries.length} ${n.entries.length == 1 ? 'key' : 'keys'} }',
        JsonKind.array => '[ ${n.items.length} ${n.items.length == 1 ? 'item' : 'items'} ]',
        _ => n.raw.length > 120 ? '${n.raw.substring(0, 120)}…' : n.raw,
      };

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          onChanged: (v) => c.treeQuery.value = v,
          decoration: const InputDecoration(hintText: 'Search keys and values', prefixIcon: Icon(Icons.search_rounded), isDense: true),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          TextButton(onPressed: c.expandAll, child: const Text('Expand all')),
          TextButton(onPressed: c.collapseAll, child: const Text('Collapse all')),
        ]),
        Obx(() {
          final rows = _rows(c.root.value!, c.expanded.toSet(), c.treeQuery.value);
          if (rows.isEmpty) return const Padding(padding: EdgeInsets.all(12), child: Text('No keys or values match.'));
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final r in rows) _row(context, r, c.expanded.contains(r.path)),
              if (rows.length >= maxRows) Padding(padding: const EdgeInsets.all(8), child: Text('Showing the first $maxRows rows. Collapse nodes or search to narrow down.', style: context.tt.bodySmall)),
            ],
          );
        }),
      ],
    );
  }

  Widget _row(BuildContext context, _TreeRow r, bool open) {
    final n = r.node;
    final mono = AppTheme.mono(context, size: 12.5);
    final indent = (r.depth * 14.0).clamp(0.0, 140.0);
    return InkWell(
      onTap: n.isContainer && controller.treeQuery.value.isEmpty ? () => controller.toggle(r.path) : null,
      onLongPress: () => DfFeedback.copy(n.isContainer ? JsonTools.format(n, JsonFormat.pretty2) : n.stringValue, what: 'Value'),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: DfTokens.minTouch),
        child: Padding(
          padding: EdgeInsets.only(left: indent),
          child: Row(
            children: [
              SizedBox(
                width: 24,
                child: n.isContainer && controller.treeQuery.value.isEmpty
                    ? Icon(open ? Icons.expand_more_rounded : Icons.chevron_right_rounded, size: 20, semanticLabel: open ? 'Collapse' : 'Expand')
                    : null,
              ),
              Expanded(
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(text: r.label, style: mono.copyWith(fontWeight: FontWeight.w600, color: context.cs.primary)),
                    TextSpan(text: ': ', style: mono),
                    TextSpan(text: _summary(n), style: mono.copyWith(color: n.isContainer ? context.df.textMuted : context.df.text)),
                  ]),
                ),
              ),
              IconButton(
                tooltip: 'Copy path ${r.path}',
                icon: Icon(Icons.copy_rounded, size: 18, color: context.df.textMuted),
                onPressed: () => DfFeedback.copy(r.path, what: 'Path'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
