import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../routes/navigation.dart';
import '../../../app/config/tool_registry.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import 'tool_widgets.dart';

class SearchController extends GetxController {
  final query = ''.obs;
  final tools = <ToolDef>[].obs;
  final hits = <String, List<SearchHit>>{}.obs; // provider label -> hits
  final text = TextEditingController();
  Timer? _debounce;
  int _seq = 0;

  @override
  void onInit() {
    super.onInit();
    final initial = Get.arguments;
    if (initial is String && initial.isNotEmpty) {
      text.text = initial;
      onChanged(initial);
    }
  }

  void onChanged(String q) {
    query.value = q;
    tools.assignAll(ToolRegistry.search(q)); // registry search is instant
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 200), () => _searchProviders(q));
  }

  Future<void> _searchProviders(String q) async {
    final seq = ++_seq;
    final out = <String, List<SearchHit>>{};
    if (q.trim().length >= 2) {
      for (final p in SearchService.to.providers) {
        try {
          final r = await p.search(q);
          if (r.isNotEmpty) out[p.label] = r;
        } catch (_) {}
      }
    }
    if (seq == _seq) hits.assignAll(out); // ignore stale results
  }

  @override
  void onClose() {
    _debounce?.cancel();
    text.dispose();
    super.onClose();
  }
}

class SearchBinding implements Bindings {
  @override
  void dependencies() {
    Get.put(SearchController());
  }
}

/// APP-02 Global search: tool names, synonyms, modules plus module results (API requests, profiles…).
class SearchView extends GetView<SearchController> {
  const SearchView({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: TextField(
          controller: controller.text,
          autofocus: true,
          onChanged: controller.onChanged,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: 'Search tools, requests, profiles…',
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: Obx(() => controller.query.value.isEmpty
                ? const SizedBox.shrink()
                : IconButton(
                    tooltip: 'Clear',
                    icon: const Icon(Icons.clear_rounded),
                    onPressed: () {
                      controller.text.clear();
                      controller.onChanged('');
                    })),
          ),
        ),
        actions: const [SizedBox(width: 12)],
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: DfTokens.maxContentWidth),
          child: Obx(() {
            final q = controller.query.value.trim();
            if (q.isEmpty) return _Suggestions(onPick: _pick);
            final tools = controller.tools;
            final hits = controller.hits;
            if (tools.isEmpty && hits.isEmpty) {
              return ListView(children: [
                DfEmptyState(icon: Icons.search_off_rounded, title: 'No results for "$q"', message: 'Try one of these:'),
                _Suggestions(onPick: _pick, showTitle: false),
              ]);
            }
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                if (tools.isNotEmpty) ...[
                  const DfSectionHeader('Tools', padding: EdgeInsets.fromLTRB(0, 4, 0, 8)),
                  DfListGroup(children: [for (final t in tools) ToolTile(tool: t)]),
                ],
                for (final entry in hits.entries) ...[
                  DfSectionHeader(entry.key),
                  DfListGroup(children: [
                    for (final h in entry.value)
                      DfTile(
                        title: h.title,
                        subtitle: h.subtitle,
                        icon: h.icon,
                        module: h.module,
                        trailing: h.badge == null ? null : DfStatusChip(h.badge!, tone: DfTone.info),
                        onTap: h.onOpen,
                      ),
                  ]),
                ],
              ],
            );
          }),
        ),
      ),
    );
  }

  void _pick(String term) {
    controller.text.text = term;
    controller.onChanged(term);
  }
}

class _Suggestions extends StatelessWidget {
  const _Suggestions({required this.onPick, this.showTitle = true});
  final ValueChanged<String> onPick;
  final bool showTitle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (showTitle) Text('Try searching for', style: context.tt.titleSmall),
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [for (final s in ToolRegistry.searchSuggestions) ActionChip(label: Text(s), onPressed: () => onPick(s))]),
        ],
      ),
    );
  }
}
