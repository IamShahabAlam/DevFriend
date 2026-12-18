import 'package:get/get.dart';

import '../../../domain/platform/contracts/location_engine.dart';
import '../../../app/service/service_handler/cache_field.dart';
import '../../../app/service/getx_service/hive_service.dart';
import '../../../domain/location_lab/geo.dart';
import 'location_models.dart';

/// Last useful, non-sensitive Location Lab inputs (spec §3.4 "retain the last useful value") in the
/// `tool_preferences` box. A remembered configuration never starts or implies a running session.
class LocationPrefs extends GetxService {
  static LocationPrefs get to => Get.find();

  /// The box must already be open (done in `registerLocationLabServices`).
  static Future<void> openBox() => HiveService.to.box(Boxes.toolPreferences);

  final mode = CacheField<String>('loc.mode', 'static', boxName: Boxes.toolPreferences);
  final staticDraft = CacheField<Map<String, dynamic>>('loc.static', const {}, boxName: Boxes.toolPreferences);
  final routeDraft = CacheField<Map<String, dynamic>>('loc.route', const {}, boxName: Boxes.toolPreferences);
  final geofenceDraft = CacheField<Map<String, dynamic>>('loc.geofence', const {}, boxName: Boxes.toolPreferences);

  /// Route drafts larger than this are not persisted point-by-point (only the saved route id).
  static const int maxDraftPoints = 2000;

  // ── Static draft ──
  GeoPoint? get staticPoint {
    final m = staticDraft.value;
    final lat = LocRecord.dbl(m['lat']), lon = LocRecord.dbl(m['lon']);
    if (lat == null || lon == null) return null;
    final p = GeoPoint(lat, lon);
    return p.isValid ? p : null;
  }

  double get staticAccuracy => (LocRecord.dbl(staticDraft.value['accuracyM']) ?? 10).clamp(1, 1000).toDouble();
  int get staticInterval => (LocRecord.dbl(staticDraft.value['intervalSec']) ?? 1).clamp(1, 60).round();
  double? get staticAltitude => LocRecord.dbl(staticDraft.value['altitudeM']);
  double? get staticBearing => LocRecord.dbl(staticDraft.value['bearingDeg']);

  Future<void> saveStatic({GeoPoint? point, required double accuracyM, required int intervalSec, double? altitudeM, double? bearingDeg}) => staticDraft.save({
        if (point != null) 'lat': point.lat,
        if (point != null) 'lon': point.lon,
        'accuracyM': accuracyM,
        'intervalSec': intervalSec,
        'altitudeM': ?altitudeM,
        'bearingDeg': ?bearingDeg,
      });

  // ── Route draft ──
  List<RoutePoint> get routePoints {
    final raw = routeDraft.value['points'];
    if (raw is! List) return const [];
    final out = <RoutePoint>[];
    for (final p in raw) {
      try {
        out.add(LocRecord.pointFromJson(p));
      } catch (_) {}
    }
    return out;
  }

  PlaybackSettings get routeSettings => PlaybackSettings.fromJson(routeDraft.value['settings'] as Map?);
  RouteSource get routeSource => RouteSource.parse(routeDraft.value['source']);
  String? get routeLabel => routeDraft.value['label'] as String?;
  String? get routeId => routeDraft.value['routeId'] as String?;

  Future<void> saveRoute({required List<RoutePoint> points, required PlaybackSettings settings, required RouteSource source, String? label, String? routeId}) => routeDraft.save({
        if (points.length <= maxDraftPoints) 'points': points.map(LocRecord.pointToJson).toList(),
        'settings': settings.toJson(),
        'source': source.name,
        'label': ?label,
        'routeId': ?routeId,
      });
}
