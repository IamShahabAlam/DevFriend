import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:get/get.dart';
import 'package:path_provider/path_provider.dart';

import '../../../app/service/data_events.dart';
import '../../../domain/platform/contracts/location_engine.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/service/getx_service/hive_service.dart';
import '../../../app/utils/custom_functions/ids.dart';
import '../../../domain/location_lab/geo.dart';
import '../../../domain/location_lab/route_math.dart';
import 'location_models.dart';

/// Persistence for saved places, routes and geofences (boxes `location_places`, `location_routes`,
/// `location_geofences`). Keeps reactive in-memory lists, reloads on [DataEvents] (restore/reset),
/// skips and logs corrupt records instead of failing the list.
class LocationRepository extends GetxService {
  static LocationRepository get to => Get.find();

  /// Routes with more points than this keep their points in an app-private file (`fileRef`).
  static const int inlinePointLimit = 1000;
  static const String routesDir = 'location/routes';
  static const String importsDir = 'location/imports';

  final places = <SavedPlace>[].obs;
  final routes = <SavedRoute>[].obs;
  final geofences = <SavedGeofence>[].obs;
  final loaded = false.obs;
  final loadError = RxnString();
  final skipped = 0.obs;

  StreamSubscription<Set<String>>? _sub;
  Future<void>? _loading;

  static const _boxes = {Boxes.locationPlaces, Boxes.locationRoutes, Boxes.locationGeofences};

  @override
  void onInit() {
    super.onInit();
    _sub = DataEvents.changes.listen((changed) {
      if (changed.any(_boxes.contains)) {
        _loading = null;
        ensureLoaded();
      }
    });
  }

  @override
  void onClose() {
    _sub?.cancel();
    super.onClose();
  }

  Future<void> ensureLoaded() => _loading ??= _load();

  Future<void> reload() {
    _loading = null;
    return ensureLoaded();
  }

  Future<void> _load() async {
    try {
      var bad = 0;
      List<T> read<T>(Iterable<dynamic> values, T Function(Map) parse, String what) {
        final out = <T>[];
        for (final v in values) {
          try {
            out.add(parse(v as Map));
          } catch (e) {
            bad++;
            Logger.logs('Skipping corrupt $what record: $e');
          }
        }
        return out;
      }

      final pb = await HiveService.to.box(Boxes.locationPlaces);
      final rb = await HiveService.to.box(Boxes.locationRoutes);
      final gb = await HiveService.to.box(Boxes.locationGeofences);
      places.assignAll(read(pb.values, SavedPlace.fromRecord, 'place')..sort(_byFavThenLabel));
      routes.assignAll(read(rb.values, SavedRoute.fromRecord, 'route')..sort((a, b) => b.updatedAt.compareTo(a.updatedAt)));
      geofences.assignAll(read(gb.values, SavedGeofence.fromRecord, 'geofence')..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase())));
      skipped.value = bad;
      loadError.value = null;
    } catch (e) {
      Logger.logs('Location storage failed to load: $e');
      loadError.value = 'Saved locations could not be opened. Check Settings > Storage.';
    } finally {
      loaded.value = true;
    }
  }

  static int _byFavThenLabel(SavedPlace a, SavedPlace b) {
    if (a.favorite != b.favorite) return a.favorite ? -1 : 1;
    return a.label.toLowerCase().compareTo(b.label.toLowerCase());
  }

  // ───────────── Places ─────────────

  Future<SavedPlace> savePlace({required String label, required GeoPoint point, double? accuracyM, double? altitudeM}) async {
    await ensureLoaded();
    final now = DateTime.now().toUtc();
    final p = SavedPlace(id: Ids.uuid(), label: label.trim().isEmpty ? 'Unnamed place' : label.trim(), lat: point.lat, lon: point.lon, accuracyM: accuracyM, altitudeM: altitudeM, createdAt: now, updatedAt: now);
    await (await HiveService.to.box(Boxes.locationPlaces)).put(p.id, p.toRecord());
    places.add(p);
    places.sort(_byFavThenLabel);
    return p;
  }

  Future<void> updatePlace(SavedPlace p) async {
    await (await HiveService.to.box(Boxes.locationPlaces)).put(p.id, p.toRecord());
    final i = places.indexWhere((x) => x.id == p.id);
    if (i >= 0) places[i] = p;
    places.sort(_byFavThenLabel);
  }

  Future<void> deletePlace(String id) async {
    await (await HiveService.to.box(Boxes.locationPlaces)).delete(id);
    places.removeWhere((p) => p.id == id);
  }

  SavedPlace? placeById(String id) => places.firstWhereOrNull((p) => p.id == id);

  // ───────────── Routes ─────────────

  Future<SavedRoute> saveRoute({
    required String label,
    required List<RoutePoint> points,
    required RouteSource source,
    required PlaybackSettings settings,
    String? originalFileRef,
    String? replaceId,
  }) async {
    await ensureLoaded();
    if (points.length < 2) throw ArgumentError('A route needs at least two points');
    final now = DateTime.now().toUtc();
    final old = replaceId == null ? null : routes.firstWhereOrNull((r) => r.id == replaceId);
    final id = old?.id ?? Ids.uuid();
    final plan = RoutePlan.build(points);
    String? fileRef;
    List<RoutePoint>? inline = points;
    if (points.length > inlinePointLimit) {
      fileRef = '$routesDir/$id.json';
      await _writePoints(fileRef, points);
      inline = null;
    } else if (old?.fileRef != null) {
      await _deleteRel(old!.fileRef!);
    }
    final r = SavedRoute(
      id: id,
      label: label.trim().isEmpty ? 'Unnamed route' : label.trim(),
      source: source,
      settings: settings,
      pointCount: points.length,
      distanceM: plan.totalM,
      hasTimes: points.every((p) => p.timeMs != null),
      points: inline,
      fileRef: fileRef,
      originalFileRef: originalFileRef ?? old?.originalFileRef,
      createdAt: old?.createdAt ?? now,
      updatedAt: now,
    );
    await (await HiveService.to.box(Boxes.locationRoutes)).put(r.id, r.toRecord());
    routes.removeWhere((x) => x.id == r.id);
    routes.insert(0, r);
    return r;
  }

  Future<void> updateRouteMeta(SavedRoute r) async {
    await (await HiveService.to.box(Boxes.locationRoutes)).put(r.id, r.toRecord());
    final i = routes.indexWhere((x) => x.id == r.id);
    if (i >= 0) routes[i] = r;
  }

  Future<void> deleteRoute(String id) async {
    final r = routes.firstWhereOrNull((x) => x.id == id);
    await (await HiveService.to.box(Boxes.locationRoutes)).delete(id);
    routes.removeWhere((x) => x.id == id);
    if (r?.fileRef != null) await _deleteRel(r!.fileRef!);
    if (r?.originalFileRef != null) await _deleteRel(r!.originalFileRef!);
  }

  SavedRoute? routeById(String id) => routes.firstWhereOrNull((r) => r.id == id);

  /// Points of a saved route (inline or from its private file, decoded off the UI isolate).
  Future<List<RoutePoint>> loadPoints(SavedRoute r) async {
    if (r.points != null) return r.points!;
    final f = File('${(await getApplicationDocumentsDirectory()).path}/${r.fileRef}');
    if (!await f.exists()) throw const FileSystemException('The route file is missing');
    final text = await f.readAsString();
    final raw = await Isolate.run(() => jsonDecode(text) as List);
    return raw.map(LocRecord.pointFromJson).toList();
  }

  /// Copies an imported original file into app-private storage; returns its relative path.
  Future<String> keepOriginal(List<int> bytes, String extension) async {
    final rel = '$importsDir/${Ids.uuid()}.${extension.toLowerCase()}';
    final f = File('${(await getApplicationDocumentsDirectory()).path}/$rel');
    await f.parent.create(recursive: true);
    await f.writeAsBytes(bytes, flush: true);
    return rel;
  }

  Future<void> _writePoints(String rel, List<RoutePoint> pts) async {
    final f = File('${(await getApplicationDocumentsDirectory()).path}/$rel');
    await f.parent.create(recursive: true);
    final json = pts.map(LocRecord.pointToJson).toList();
    final text = await Isolate.run(() => jsonEncode(json));
    await f.writeAsString(text, flush: true);
  }

  Future<void> _deleteRel(String rel) async {
    try {
      final f = File('${(await getApplicationDocumentsDirectory()).path}/$rel');
      if (await f.exists()) await f.delete();
    } catch (e) {
      Logger.logs('Could not delete $rel: $e');
    }
  }

  // ───────────── Geofences ─────────────

  Future<SavedGeofence> saveGeofence({required String label, required FenceKind kind, GeoPoint? center, double radiusM = 100, List<GeoPoint> vertices = const [], String? replaceId}) async {
    await ensureLoaded();
    final now = DateTime.now().toUtc();
    final old = replaceId == null ? null : geofences.firstWhereOrNull((g) => g.id == replaceId);
    final g = SavedGeofence(
      id: old?.id ?? Ids.uuid(),
      label: label.trim().isEmpty ? 'Unnamed geofence' : label.trim(),
      kind: kind,
      center: center,
      radiusM: radiusM,
      vertices: vertices,
      createdAt: old?.createdAt ?? now,
      updatedAt: now,
    );
    g.shape; // validates geometry (throws on an invalid polygon)
    await (await HiveService.to.box(Boxes.locationGeofences)).put(g.id, g.toRecord());
    geofences.removeWhere((x) => x.id == g.id);
    geofences.add(g);
    geofences.sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
    return g;
  }

  Future<void> deleteGeofence(String id) async {
    await (await HiveService.to.box(Boxes.locationGeofences)).delete(id);
    geofences.removeWhere((g) => g.id == id);
  }
}
