import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../routes/navigation.dart';
import '../../../app/config/tool_registry.dart';
import '../../../app/service/service_handler/tool_usage_store.dart';
import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_components.dart';
import '../../../app/utils/custom_widgets/df_page.dart';

/// KIT-S01: all 19 Dev Toolkit tools grouped by [ToolDef.group], with search, a group / favorites
/// filter and a favorite star per tool.
class ToolkitCatalogController extends GetxController {
  final query = ''.obs;
  final group = RxnString(); // null = all groups
  final favoritesOnly = false.obs;
  final search = TextEditingController();

  List<ToolDef> get tools => ToolRegistry.ofModule('KIT');

  List<String> get groups {
    final out = <String>[];
    for (final t in tools) {
      final g = t.group ?? 'Other';
      if (!out.contains(g)) out.add(g);
    }
    return out;
  }

  bool _matches(ToolDef t, String q) {
    if (q.isEmpty) return true;
    final hay = [t.title, t.subtitle, t.group ?? '', ...t.keywords, ...t.features].join(' ').toLowerCase();
    return q.toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).every(hay.contains);
  }

  /// Visible tools per group, in registry order.
  Map<String, List<ToolDef>> visible(List<String> favorites) {
    final q = query.value.trim();
    final out = <String, List<ToolDef>>{};
    for (final t in tools) {
      final g = t.group ?? 'Other';
      if (group.value != null && group.value != g) continue;
      if (favoritesOnly.value && !favorites.contains(t.id)) continue;
      if (!_matches(t, q)) continue;
      (out[g] ??= []).add(t);
    }
    return out;
  }

  void clearFilters() {
    search.clear();
    query.value = '';
    group.value = null;
    favoritesOnly.value = false;
  }

  @override
  void onClose() {
    search.dispose();
    super.onClose();
  }
}

class ToolkitCatalogBinding implements Bindings {
  @override
  void dependencies() => Get.lazyPut(ToolkitCatalogController.new);
}

class ToolkitCatalogView extends GetView<ToolkitCatalogController> {
  const ToolkitCatalogView({super.key});

  @override
  Widget build(BuildContext context) {
    final usage = ToolUsageStore.to;
    return DfPage(
      title: 'Dev Toolkit',
      subtitle: 'Dev Toolkit · ${GetPlatform.isIOS ? 'iOS' : 'Android'}',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: controller.search,
            onChanged: (v) => controller.query.value = v,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: 'Find a utility…',
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: Obx(() => controller.query.value.isEmpty
                  ? const SizedBox.shrink()
                  : IconButton(
                      tooltip: 'Clear search',
                      icon: const Icon(Icons.clear_rounded),
                      onPressed: () {
                        controller.search.clear();
                        controller.query.value = '';
                      },
                    )),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              Text('${controller.tools.length} tools · most work offline', style: context.tt.bodySmall),
              const DfStatusChip('Local first', tone: DfTone.success),
            ],
          ),
          const SizedBox(height: 12),
          // One row of filter chips that scrolls sideways, instead of wrapping onto several lines.
          Obx(() => SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  spacing: 8,
                  children: [
                  FilterChip(
                    label: const Text('Favorites'),
                    avatar: Icon(controller.favoritesOnly.value ? Icons.star_rounded : Icons.star_outline_rounded, size: 18),
                    selected: controller.favoritesOnly.value,
                    showCheckmark: false,
                    onSelected: (v) => controller.favoritesOnly.value = v,
                  ),
                  ChoiceChip(label: const Text('All groups'), selected: controller.group.value == null, onSelected: (_) => controller.group.value = null),
                  for (final g in controller.groups) ChoiceChip(label: Text(g), selected: controller.group.value == g, onSelected: (_) => controller.group.value = g),
                ],
                ),
              )),
          Obx(() {
            final favs = usage.favorites.value;
            final groups = controller.visible(favs);
            if (groups.isEmpty) {
              return DfEmptyState(
                icon: controller.favoritesOnly.value ? Icons.star_outline_rounded : Icons.search_off_rounded,
                title: controller.favoritesOnly.value && controller.query.value.isEmpty ? 'No favorite utilities yet' : 'No matching utility',
                message: controller.favoritesOnly.value && controller.query.value.isEmpty
                    ? 'Tap the star next to a tool to pin it here and in Favorites.'
                    : 'Try "json", "jwt", "timestamp", "barcode", "hash" or "dns".',
                action: 'Clear filters',
                onAction: controller.clearFilters,
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final e in groups.entries) ...[
                  DfSectionHeader(e.key),
                  DfListGroup(children: [for (final t in e.value) _CatalogTile(tool: t, favorite: favs.contains(t.id))]),
                ],
              ],
            );
          }),
        ],
      ),
    );
  }
}

class _CatalogTile extends StatelessWidget {
  const _CatalogTile({required this.tool, required this.favorite});
  final ToolDef tool;
  final bool favorite;

  @override
  Widget build(BuildContext context) {
    return DfTile(
      title: tool.title,
      subtitle: tool.subtitle,
      icon: tool.icon,
      module: 'KIT',
      onTap: () => AppNav.openTool(tool),
      trailing: IconButton(
        tooltip: favorite ? 'Remove ${tool.title} from favorites' : 'Add ${tool.title} to favorites',
        icon: Icon(favorite ? Icons.star_rounded : Icons.star_outline_rounded, color: favorite ? context.df.warning : context.df.textMuted),
        onPressed: () => ToolUsageStore.to.toggleFavorite(tool.id),
      ),
    );
  }
}
