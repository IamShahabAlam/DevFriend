import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:get/get.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';

import '../../utils/custom_functions/logger.dart';
import 'secure_store.dart';

/// Stable Hive box names (spec §4.2). Never rename after release.
class Boxes {
  Boxes._();
  static const appSettings = 'app_settings';
  static const toolUsage = 'tool_usage';
  static const networkProfiles = 'network_profiles';
  static const networkHistory = 'network_history';
  static const locationPlaces = 'location_places';
  static const locationRoutes = 'location_routes';
  static const locationGeofences = 'location_geofences';
  static const apiCollections = 'api_collections';
  static const apiFolders = 'api_folders';
  static const apiRequests = 'api_requests';
  static const apiEnvironments = 'api_environments';
  static const apiGlobals = 'api_globals';
  static const apiDrafts = 'api_drafts';
  static const apiHistory = 'api_history';
  static const apiSavedResponses = 'api_saved_responses';
  static const apiRunnerRuns = 'api_runner_runs';

  /// Postman connection, per-account workspace selection, sync status and protected cloud baselines.
  static const apiPostman = 'api_postman';
  static const uiPreferences = 'ui_preferences';
  static const uiColorHistory = 'ui_color_history';
  static const uiSavedAssets = 'ui_saved_assets';
  static const toolPreferences = 'tool_preferences';
  static const snippets = 'snippets';
  static const savedArtifacts = 'saved_artifacts';

  /// Internal (not user data, not in [all]): rollback journal of an in-progress backup restore.
  static const importJournal = 'import_journal';

  /// Boxes holding potentially sensitive content: always AES-encrypted (spec §4.3).
  static const encrypted = {
    importJournal,
    apiCollections,
    apiFolders,
    apiRequests,
    apiEnvironments,
    apiGlobals,
    apiDrafts,
    apiHistory,
    apiSavedResponses,
    apiRunnerRuns,
    apiPostman,
    snippets,
  };

  static const all = [
    appSettings, toolUsage, networkProfiles, networkHistory, locationPlaces, locationRoutes, locationGeofences,
    apiCollections, apiFolders, apiRequests, apiEnvironments, apiGlobals, apiDrafts, apiHistory, apiSavedResponses,
    apiRunnerRuns, apiPostman, uiPreferences, uiColorHistory, uiSavedAssets, toolPreferences, snippets, savedArtifacts,
  ];

  /// Human-readable module grouping, used by Settings > Storage.
  static const byModule = <String, List<String>>{
    'App': [appSettings, toolUsage, toolPreferences, savedArtifacts],
    'Network Lab': [networkProfiles, networkHistory],
    'Location Lab': [locationPlaces, locationRoutes, locationGeofences],
    'API Lab': [apiCollections, apiFolders, apiRequests, apiEnvironments, apiGlobals, apiDrafts, apiHistory, apiSavedResponses, apiRunnerRuns, apiPostman],
    'UI Inspector': [uiPreferences, uiColorHistory, uiSavedAssets],
    'Dev Toolkit': [snippets],
  };
}

/// A box that could not be opened (corrupt file or missing key). Surfaced to the user instead of silently
/// erasing data (spec §4.2).
class StorageIssue {
  StorageIssue(this.box, this.error);
  final String box;
  final String error;
}

/// Owns Hive initialisation, the encryption key and box access. All feature repositories go through
/// [box]; values are JSON-compatible maps/primitives (no generated adapters), so schema evolution is
/// handled in the repositories with an explicit `schema` field.
class HiveService extends GetxService {
  HiveService({SecureStore? secureStore, this.path, this.inMemory = false}) : secure = secureStore ?? OsSecureStore();

  static HiveService get to => Get.find();

  static const _keyName = 'devfriend.hive.key.v1';

  final SecureStore secure;
  final String? path; // tests pass a temp directory
  /// Widget tests only: boxes live in memory, so writes complete without real file I/O (which never
  /// resolves inside the test framework's fake-async zone).
  final bool inMemory;
  final issues = <StorageIssue>[].obs;
  HiveAesCipher? _cipher;
  bool _keyWasCreated = false;

  Future<HiveService> init() async {
    path != null ? Hive.init(path) : await Hive.initFlutter();
    _cipher = HiveAesCipher(await _loadOrCreateKey());
    // Open small, frequently used boxes eagerly; feature boxes open lazily on first use.
    await box(Boxes.appSettings);
    await box(Boxes.toolUsage);
    return this;
  }

  Future<List<int>> _loadOrCreateKey() async {
    final existing = await secure.read(_keyName);
    if (existing != null) {
      final bytes = base64Decode(existing);
      if (bytes.length == 32) return bytes;
    }
    final rnd = Random.secure();
    final key = List<int>.generate(32, (_) => rnd.nextInt(256));
    await secure.write(_keyName, base64Encode(key));
    _keyWasCreated = true;
    return key;
  }

  /// Returns the opened box. Encrypted boxes use the OS-protected key. If opening fails, the issue is
  /// recorded and the error rethrown; callers show a recovery state rather than losing data.
  Future<Box<dynamic>> box(String name) async {
    if (Hive.isBoxOpen(name)) return Hive.box<dynamic>(name);
    try {
      final enc = Boxes.encrypted.contains(name);
      return await Hive.openBox<dynamic>(name, encryptionCipher: enc ? _cipher : null, bytes: inMemory ? Uint8List(0) : null);
    } catch (e) {
      Logger.logs('Hive box "$name" failed to open: $e');
      if (!issues.any((i) => i.box == name)) {
        final hint = _keyWasCreated && Boxes.encrypted.contains(name) ? ' (encryption key was missing and has been regenerated)' : '';
        issues.add(StorageIssue(name, '$e$hint'));
      }
      rethrow;
    }
  }

  /// Synchronous access for boxes already opened (settings, tool usage).
  Box<dynamic> openedBox(String name) => Hive.box<dynamic>(name);

  /// Approximate on-disk usage per box in bytes (for Settings > Storage).
  Future<Map<String, int>> usage() async {
    final out = <String, int>{};
    for (final name in Boxes.all) {
      try {
        final b = await box(name);
        var size = 0;
        for (final v in b.values) {
          size += utf8.encode(jsonEncode(v)).length;
        }
        out[name] = size;
      } catch (_) {
        out[name] = -1;
      }
    }
    return out;
  }

  /// Deletes one box (user-confirmed recovery or "Delete module data").
  Future<void> deleteBox(String name) async {
    if (Hive.isBoxOpen(name)) await Hive.box<dynamic>(name).close();
    await Hive.deleteBoxFromDisk(name);
    issues.removeWhere((i) => i.box == name);
  }

  /// Reset all local data: every box and the encryption key. Callers stop native sessions first.
  Future<void> resetAll() async {
    for (final name in Boxes.all) {
      try {
        await deleteBox(name);
      } catch (e) {
        Logger.logs('Reset: could not delete $name: $e');
      }
    }
    try {
      await deleteBox(Boxes.importJournal);
    } catch (e) {
      Logger.logs('Reset: could not delete import journal: $e');
    }
    await secure.deleteAll();
    _cipher = HiveAesCipher(await _loadOrCreateKey());
    await box(Boxes.appSettings);
    await box(Boxes.toolUsage);
  }
}
