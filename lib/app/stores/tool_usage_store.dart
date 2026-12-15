import 'package:get/get.dart';

import '../../core/storage/cache_field.dart';
import '../../core/storage/hive_service.dart';
import '../data_events.dart';
import '../registry/tool_registry.dart';

/// Favorites (pinned, ordered), recent tools and quick actions (Hive `tool_usage` box).
class ToolUsageStore extends GetxService {
  static ToolUsageStore get to => Get.find();

  static const maxRecent = 20; // retention default (spec §4.3)
  static const quickActionCount = 4;

  final favorites = CacheField<List<String>>('favorites', const [], boxName: Boxes.toolUsage);
  final recent = CacheField<List<String>>('recent', const [], boxName: Boxes.toolUsage);
  final quickActions = CacheField<List<String>>('quickActions', ToolRegistry.defaultQuickActions, boxName: Boxes.toolUsage);

  @override
  void onInit() {
    super.onInit();
    DataEvents.changes.listen((boxes) {
      if (!boxes.contains(Boxes.toolUsage)) return;
      favorites.reload();
      recent.reload();
      quickActions.reload();
    });
  }

  bool isFavorite(String toolId) => favorites.value.contains(toolId);

  Future<void> toggleFavorite(String toolId) async {
    final list = [...favorites.value];
    list.contains(toolId) ? list.remove(toolId) : list.add(toolId);
    await favorites.save(list);
  }

  Future<void> reorderFavorites(int oldIndex, int newIndex) async {
    final list = [...favorites.value];
    if (newIndex > oldIndex) newIndex -= 1;
    final item = list.removeAt(oldIndex);
    list.insert(newIndex, item);
    await favorites.save(list);
  }

  /// Records a tool open. Most recent first, unique, bounded.
  Future<void> markUsed(String toolId) async {
    if (ToolRegistry.byId(toolId) == null) return;
    final list = [toolId, ...recent.value.where((id) => id != toolId)];
    await recent.save(list.take(maxRecent).toList());
  }

  Future<void> clearRecent() => recent.delete();

  Future<void> setQuickActions(List<String> ids) => quickActions.save(ids.take(quickActionCount).toList());

  /// Registry entries for stored ids, skipping ids that no longer exist (e.g. after an update).
  List<ToolDef> resolve(List<String> ids) => ids.map(ToolRegistry.byId).whereType<ToolDef>().toList();
}
