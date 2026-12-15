import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../core/storage/cache_field.dart';
import '../../core/storage/hive_service.dart';
import '../data_events.dart';

/// App-wide preferences persisted in the Hive `app_settings` box.
class SettingsStore extends GetxService {
  static SettingsStore get to => Get.find();

  final themeMode = CacheField<String>('themeMode', 'system'); // system | light | dark
  final speedUnit = CacheField<String>('speedUnit', 'Mbps'); // Mbps | Kbps
  final distanceUnit = CacheField<String>('distanceUnit', 'km'); // km | mi
  final storageUnit = CacheField<String>('storageUnit', 'decimal'); // decimal (GB) | binary (GiB)
  final schemaVersion = CacheField<int>('schemaVersion', 1);
  final mapTileUrl = CacheField<String>('mapTileUrl', ''); // user-configured tile provider; '' = offline editor only
  final mapAttribution = CacheField<String>('mapAttribution', '');
  final speedTestDownloadUrl = CacheField<String>('speedTestDownloadUrl', '');
  final speedTestUploadUrl = CacheField<String>('speedTestUploadUrl', '');

  List<CacheField<Object?>> get _fields => [themeMode, speedUnit, distanceUnit, storageUnit, schemaVersion, mapTileUrl, mapAttribution, speedTestDownloadUrl, speedTestUploadUrl];

  @override
  void onInit() {
    super.onInit();
    DataEvents.changes.listen((boxes) {
      if (!boxes.contains(Boxes.appSettings)) return;
      for (final f in _fields) {
        f.reload();
      }
      Get.changeThemeMode(flutterThemeMode);
    });
  }

  ThemeMode get flutterThemeMode => switch (themeMode.value) {
        'light' => ThemeMode.light,
        'dark' => ThemeMode.dark,
        _ => ThemeMode.system,
      };

  Future<void> setTheme(String mode) async {
    // Apply immediately; persisting is independent of the visual change.
    themeMode.rx.value = mode;
    Get.changeThemeMode(flutterThemeMode);
    await themeMode.save(mode);
  }
}
