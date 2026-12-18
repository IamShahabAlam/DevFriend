import 'dart:async';

import 'package:get/get.dart';
import 'package:hive_ce/hive.dart';

import '../../../app/service/data_events.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/service/service_handler/cache_field.dart';
import '../../../app/service/getx_service/hive_service.dart';
import '../../../app/utils/custom_functions/ids.dart';
import '../../../domain/ui_inspector/color_math.dart';

/// One unique colour in the recent-colour history (`ui_color_history`).
class ColorEntry {
  ColorEntry({required this.id, required this.hex, required this.source, required this.createdAt, required this.updatedAt});
  final String id;
  final String hex; // normalized #RRGGBB
  final String source; // screenshot / overlay / manual
  final DateTime createdAt;
  final DateTime updatedAt;

  Rgb get rgb => ColorMath.parse(hex)!;

  Map<String, dynamic> toMap() => {
        'id': id,
        'schema': 1,
        'hex': hex,
        'source': source,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
      };

  /// Validates a stored record; returns null (caller logs and skips) when corrupt.
  static ColorEntry? tryParse(Object? v) {
    if (v is! Map) return null;
    final id = v['id'], hex = v['hex'];
    if (id is! String || hex is! String) return null;
    final norm = ColorMath.normalizeHex(hex);
    final c = DateTime.tryParse('${v['createdAt']}'), u = DateTime.tryParse('${v['updatedAt']}');
    if (norm == null || c == null || u == null) return null;
    return ColorEntry(id: id, hex: norm, source: v['source'] as String? ?? 'manual', createdAt: c.toUtc(), updatedAt: u.toUtc());
  }
}

/// A named colour saved on demand to a palette (`ui_saved_assets`, type `color`).
class SavedColor {
  SavedColor({required this.id, required this.hex, required this.name, required this.palette, required this.createdAt, required this.updatedAt});
  final String id;
  final String hex;
  final String name;
  final String palette;
  final DateTime createdAt;
  final DateTime updatedAt;

  Map<String, dynamic> toMap() => {
        'id': id,
        'schema': 1,
        'type': 'color',
        'hex': hex,
        'name': name,
        'palette': palette,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
      };

  static SavedColor? tryParse(Object? v) {
    if (v is! Map || v['type'] != 'color') return null;
    final id = v['id'], hex = v['hex'], name = v['name'];
    if (id is! String || hex is! String || name is! String) return null;
    final norm = ColorMath.normalizeHex(hex);
    final c = DateTime.tryParse('${v['createdAt']}'), u = DateTime.tryParse('${v['updatedAt']}');
    if (norm == null || c == null || u == null) return null;
    return SavedColor(id: id, hex: norm, name: name, palette: v['palette'] as String? ?? UiInspectorStore.defaultPalette, createdAt: c.toUtc(), updatedAt: u.toUtc());
  }
}

/// Persisted, non-sensitive UI Inspector preferences (`ui_preferences`). Created after the box is open.
class UiPrefs {
  UiPrefs();
  static const _b = Boxes.uiPreferences;

  final lastColor = CacheField<String>('lastColor', '', boxName: _b);
  // Grid (UI-04)
  final gridMode = CacheField<String>('grid.mode', 'spacing', boxName: _b); // spacing | rowsColumns
  final gridSpacing = CacheField<double>('grid.spacingPx', 8, boxName: _b);
  final gridRows = CacheField<int>('grid.rows', 4, boxName: _b);
  final gridColumns = CacheField<int>('grid.columns', 4, boxName: _b);
  final gridOpacity = CacheField<double>('grid.opacity', 0.4, boxName: _b);
  final gridColor = CacheField<int>('grid.color', 0xFFFF4081, boxName: _b);
  final gridCenterLines = CacheField<bool>('grid.centerLines', true, boxName: _b);
  final gridSnap = CacheField<bool>('grid.snap', false, boxName: _b);
  final gridVisible = CacheField<bool>('grid.visible', false, boxName: _b);
  // Ruler (UI-02)
  final rulerRect = CacheField<bool>('ruler.rectangle', true, boxName: _b);
  final rulerScale = CacheField<double>('ruler.pxPerUnit', 0, boxName: _b); // 0 = no user scale
  final rulerUnit = CacheField<String>('ruler.unit', 'dp', boxName: _b);
  // Magnifier (UI-05)
  final magnification = CacheField<int>('magnifier.zoom', 4, boxName: _b);
  // Reference overlay (UI-07)
  final referenceOpacity = CacheField<double>('reference.opacity', 0.5, boxName: _b);
  // Floating toolbox (UI-01)
  final overlayTool = CacheField<String>('overlay.initialTool', 'ruler', boxName: _b);
}

/// Repository/service for colours, palette and preferences. Boxes open lazily on first use.
class UiInspectorStore extends GetxService {
  static UiInspectorStore get to => Get.find();

  static const maxHistory = 50; // spec §4.3
  static const defaultPalette = 'My palette';

  final history = <ColorEntry>[].obs;
  final palette = <SavedColor>[].obs;
  final lastColor = ''.obs;
  final ready = false.obs;

  UiPrefs? _prefs;
  Future<void>? _opening;
  StreamSubscription<Set<String>>? _dataSub;

  UiPrefs get prefs => _prefs!;

  static const _boxes = {Boxes.uiPreferences, Boxes.uiColorHistory, Boxes.uiSavedAssets};

  @override
  void onInit() {
    super.onInit();
    _dataSub = DataEvents.changes.listen((boxes) {
      if (boxes.any(_boxes.contains)) reload();
    });
  }

  @override
  void onClose() {
    _dataSub?.cancel();
    super.onClose();
  }

  /// Opens the module boxes and loads colours (idempotent).
  Future<void> ensureReady() => _opening ??= _open();

  Future<void> _open() async {
    try {
      await HiveService.to.box(Boxes.uiPreferences);
      await HiveService.to.box(Boxes.uiColorHistory);
      await HiveService.to.box(Boxes.uiSavedAssets);
      _prefs = UiPrefs();
      _load();
      ready.value = true;
    } catch (e) {
      _opening = null; // allow a retry
      rethrow;
    }
  }

  /// Backup restore / delete module data / reset: re-open and reload everything.
  Future<void> reload() async {
    ready.value = false;
    _opening = null;
    _prefs = null;
    try {
      await ensureReady();
    } catch (e) {
      Logger.logs('UI Inspector reload failed: $e');
    }
  }

  Box<dynamic> get _historyBox => HiveService.to.openedBox(Boxes.uiColorHistory);
  Box<dynamic> get _assetsBox => HiveService.to.openedBox(Boxes.uiSavedAssets);

  void _load() {
    final h = <ColorEntry>[];
    for (final key in _historyBox.keys) {
      final e = ColorEntry.tryParse(_historyBox.get(key));
      if (e == null) {
        Logger.logs('Skipping corrupt colour history record $key');
        continue;
      }
      h.add(e);
    }
    h.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    history.assignAll(h);
    final p = <SavedColor>[];
    for (final key in _assetsBox.keys) {
      final raw = _assetsBox.get(key);
      if (raw is Map && raw['type'] != 'color') continue; // other asset kinds
      final s = SavedColor.tryParse(raw);
      if (s == null) {
        Logger.logs('Skipping corrupt saved colour record $key');
        continue;
      }
      p.add(s);
    }
    p.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    palette.assignAll(p);
    lastColor.value = ColorMath.normalizeHex(prefs.lastColor.value) ?? '';
  }

  /// Adds a picked/entered colour: becomes the last colour and moves to the top of the history,
  /// deduplicated by normalized `#RRGGBB`; the history keeps the 50 most recent unique colours.
  Future<void> addColor(Rgb color, {String source = 'manual'}) async {
    await ensureReady();
    final hex = color.hex;
    final now = DateTime.now().toUtc();
    final existing = history.firstWhereOrNull((e) => e.hex == hex);
    final entry = existing == null
        ? ColorEntry(id: Ids.uuid(), hex: hex, source: source, createdAt: now, updatedAt: now)
        : ColorEntry(id: existing.id, hex: hex, source: source, createdAt: existing.createdAt, updatedAt: now);
    await _historyBox.put(entry.id, entry.toMap());
    final list = [entry, ...history.where((e) => e.hex != hex)];
    final overflow = list.length > maxHistory ? list.sublist(maxHistory) : const <ColorEntry>[];
    for (final o in overflow) {
      await _historyBox.delete(o.id);
    }
    history.assignAll(list.take(maxHistory));
    await prefs.lastColor.save(hex);
    lastColor.value = hex;
  }

  /// Merges colours picked in the floating toolbox (oldest first so the newest ends up on top).
  Future<int> mergePicked(List<int> argbColors) async {
    for (final c in argbColors) {
      await addColor(Rgb.fromArgb(c).opaque, source: 'overlay');
    }
    return argbColors.length;
  }

  Future<void> deleteColor(String id) async {
    await ensureReady();
    await _historyBox.delete(id);
    history.removeWhere((e) => e.id == id);
  }

  /// Clears the recent list; the last picked colour is kept (it is a separate preference).
  Future<void> clearHistory() async {
    await ensureReady();
    await _historyBox.clear();
    history.clear();
  }

  Future<SavedColor> saveToPalette(String hex, {required String name, String palette = defaultPalette}) async {
    await ensureReady();
    final norm = ColorMath.normalizeHex(hex);
    if (norm == null) throw ArgumentError('Invalid colour $hex');
    final now = DateTime.now().toUtc();
    final s = SavedColor(id: Ids.uuid(), hex: norm, name: name.trim().isEmpty ? norm : name.trim(), palette: palette.trim().isEmpty ? defaultPalette : palette.trim(), createdAt: now, updatedAt: now);
    await _assetsBox.put(s.id, s.toMap());
    this.palette.add(s);
    return s;
  }

  Future<void> deletePaletteColor(String id) async {
    await ensureReady();
    await _assetsBox.delete(id);
    palette.removeWhere((e) => e.id == id);
  }

  List<String> get paletteNames => palette.map((e) => e.palette).toSet().toList()..sort();
}
