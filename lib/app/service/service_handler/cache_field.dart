import 'package:get/get.dart';

import '../getx_service/hive_service.dart';

/// One persisted, reactive value (baseline pattern, now backed by the Hive `app_settings` box or any
/// other already-opened box).
///
/// ```dart
/// final themeMode = CacheField<String>('themeMode', 'system');
/// themeMode.value;          // read (reactive inside Obx)
/// await themeMode.save('dark');
/// await themeMode.delete(); // back to default
/// ```
/// Values must be JSON-compatible (String, num, bool, List, Map). The default is never null.
class CacheField<T> {
  CacheField(this.key, this.defaultValue, {this.boxName = Boxes.appSettings}) : _rx = Rx<T>(defaultValue) {
    final stored = HiveService.to.openedBox(boxName).get(key);
    if (stored != null) _rx.value = _cast(stored);
  }

  final String key;
  final T defaultValue;
  final String boxName;
  final Rx<T> _rx;

  T get value => _rx.value;
  Rx<T> get rx => _rx;

  Future<void> save(T value) async {
    _rx.value = value;
    await HiveService.to.openedBox(boxName).put(key, value);
  }

  /// Re-reads the stored value (after a restore or reset replaced the box contents).
  void reload() {
    final stored = HiveService.to.openedBox(boxName).get(key);
    _rx.value = stored == null ? defaultValue : _cast(stored);
  }

  Future<void> delete() async {
    _rx.value = defaultValue;
    await HiveService.to.openedBox(boxName).delete(key);
  }

  T _cast(dynamic v) {
    try {
      if (T == Map<String, dynamic>) return Map<String, dynamic>.from(v as Map) as T;
      if (T == List<String>) return List<String>.from(v as List) as T;
      if (T == double && v is num) return v.toDouble() as T;
      return v as T;
    } catch (_) {
      return defaultValue; // unexpected stored type: fall back to the default, never crash
    }
  }
}
