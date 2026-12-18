import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/service/getx_service/hive_service.dart';

/// Per-tool, non-sensitive preferences in the `tool_preferences` box, keyed `kit.<tool>.<pref>`.
/// Raw inputs (payloads, tokens, text) are never stored here.
class KitPrefs {
  KitPrefs._();

  static String key(String tool, String pref) => 'kit.$tool.$pref';

  static Future<T> get<T>(String tool, String pref, T fallback) async {
    try {
      final box = await HiveService.to.box(Boxes.toolPreferences);
      final v = box.get(key(tool, pref));
      if (v == null) return fallback;
      if (T == double && v is num) return v.toDouble() as T;
      if (<T>[] is List<List<String>> && v is List) return List<String>.from(v) as T;
      return v is T ? v : fallback;
    } catch (e) {
      Logger.logs('KitPrefs.get $tool.$pref: $e');
      return fallback;
    }
  }

  static Future<void> set(String tool, String pref, Object? value) async {
    try {
      final box = await HiveService.to.box(Boxes.toolPreferences);
      value == null ? await box.delete(key(tool, pref)) : await box.put(key(tool, pref), value);
    } catch (e) {
      Logger.logs('KitPrefs.set $tool.$pref: $e');
    }
  }

  /// Removes every preference of one tool (the tool's "Reset" restores defaults).
  static Future<void> clearTool(String tool) async {
    try {
      final box = await HiveService.to.box(Boxes.toolPreferences);
      final keys = box.keys.where((k) => k is String && k.startsWith('kit.$tool.')).toList();
      await box.deleteAll(keys);
    } catch (e) {
      Logger.logs('KitPrefs.clearTool $tool: $e');
    }
  }
}
