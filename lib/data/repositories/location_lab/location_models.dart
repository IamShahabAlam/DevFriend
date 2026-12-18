import '../../../domain/platform/contracts/location_engine.dart';
import '../../../domain/location_lab/geo.dart';
import '../../../domain/location_lab/geofence.dart';

/// Hive record helpers shared by the Location Lab records (brief: `schema`, ISO-8601 UTC timestamps,
/// box key == `id`).
class LocRecord {
  LocRecord._();
  static const int schema = 1;

  static String now() => DateTime.now().toUtc().toIso8601String();

  static DateTime time(dynamic v) => (v is String ? DateTime.tryParse(v) : null)?.toUtc() ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

  static double? dbl(dynamic v) {
    if (v is num && v.isFinite) return v.toDouble();
    return null;
  }

  static double reqDbl(dynamic v, String field) => dbl(v) ?? (throw FormatException('Missing or invalid "$field"'));

  static String reqStr(dynamic v, String field) => v is String && v.isNotEmpty ? v : (throw FormatException('Missing "$field"'));

  static Map<String, dynamic> pointToJson(RoutePoint p) => {
        'lat': p.lat,
        'lon': p.lon,
        if (p.dwellSec > 0) 'dwellSec': p.dwellSec,
        if (p.altitudeM != null) 'altitudeM': p.altitudeM,
        if (p.timeMs != null) 'timeMs': p.timeMs,
      };

  static RoutePoint pointFromJson(dynamic m) {
    if (m is! Map) throw const FormatException('Route point is not an object');
    final lat = reqDbl(m['lat'], 'lat'), lon = reqDbl(m['lon'], 'lon');
    if (!Geo.isValidLat(lat) || !Geo.isValidLon(lon)) throw const FormatException('Route point out of range');
    final dw = m['dwellSec'];
    final t = m['timeMs'];
    return RoutePoint(lat, lon, dwellSec: dw is num ? dw.toInt().clamp(0, 600) : 0, altitudeM: dbl(m['altitudeM']), timeMs: t is num ? t.toInt() : null);
  }
}

/// `location_places` record.
class SavedPlace {
  SavedPlace({required this.id, required this.label, required this.lat, required this.lon, this.accuracyM, this.favorite = false, this.altitudeM, required this.createdAt, required this.updatedAt});

  final String id;
  final String label;
  final double lat;
  final double lon;
  final double? accuracyM;
  final double? altitudeM;
  final bool favorite;
  final DateTime createdAt;
  final DateTime updatedAt;

  GeoPoint get point => GeoPoint(lat, lon);

  Map<String, dynamic> toRecord() => {
        'id': id,
        'schema': LocRecord.schema,
        'label': label,
        'lat': lat,
        'lon': lon,
        if (accuracyM != null) 'accuracyM': accuracyM,
        if (altitudeM != null) 'altitudeM': altitudeM,
        'favorite': favorite,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory SavedPlace.fromRecord(Map m) {
    final lat = LocRecord.reqDbl(m['lat'], 'lat'), lon = LocRecord.reqDbl(m['lon'], 'lon');
    if (!Geo.isValidLat(lat) || !Geo.isValidLon(lon)) throw const FormatException('Coordinates out of range');
    return SavedPlace(
      id: LocRecord.reqStr(m['id'], 'id'),
      label: (m['label'] as String?)?.trim().isNotEmpty == true ? m['label'] as String : 'Unnamed place',
      lat: lat,
      lon: lon,
      accuracyM: LocRecord.dbl(m['accuracyM']),
      altitudeM: LocRecord.dbl(m['altitudeM']),
      favorite: m['favorite'] == true,
      createdAt: LocRecord.time(m['createdAt']),
      updatedAt: LocRecord.time(m['updatedAt']),
    );
  }

  SavedPlace copyWith({String? label, bool? favorite}) =>
      SavedPlace(id: id, label: label ?? this.label, lat: lat, lon: lon, accuracyM: accuracyM, altitudeM: altitudeM, favorite: favorite ?? this.favorite, createdAt: createdAt, updatedAt: DateTime.now().toUtc());
}

/// Playback settings stored with a route and in the route draft.
class PlaybackSettings {
  const PlaybackSettings({
    this.speedKmh = 25,
    this.intervalSec = 1,
    this.loop = false,
    this.restoreOnArrival = false,
    this.useOriginalTiming = false,
    this.accuracyM = 10,
    this.driftRadiusM = 0,
    this.driftSeed = 42,
  });

  final double speedKmh;
  final int intervalSec;
  final bool loop;
  final bool restoreOnArrival;
  final bool useOriginalTiming;
  final double accuracyM;
  final double driftRadiusM;
  final int driftSeed;

  Map<String, dynamic> toJson() => {
        'speedKmh': speedKmh,
        'intervalSec': intervalSec,
        'loop': loop,
        'restoreOnArrival': restoreOnArrival,
        'useOriginalTiming': useOriginalTiming,
        'accuracyM': accuracyM,
        'driftRadiusM': driftRadiusM,
        'driftSeed': driftSeed,
      };

  factory PlaybackSettings.fromJson(Map? m) {
    if (m == null) return const PlaybackSettings();
    double d(String k, double def, double lo, double hi) => (LocRecord.dbl(m[k]) ?? def).clamp(lo, hi).toDouble();
    return PlaybackSettings(
      speedKmh: d('speedKmh', 25, 0, 150),
      intervalSec: d('intervalSec', 1, 1, 60).round(),
      loop: m['loop'] == true,
      restoreOnArrival: m['restoreOnArrival'] == true,
      useOriginalTiming: m['useOriginalTiming'] == true,
      accuracyM: d('accuracyM', 10, 1, 1000),
      driftRadiusM: d('driftRadiusM', 0, 0, 100),
      driftSeed: (m['driftSeed'] is num ? (m['driftSeed'] as num).toInt() : 42) & 0x7FFFFFFF,
    );
  }

  PlaybackSettings copyWith({double? speedKmh, int? intervalSec, bool? loop, bool? restoreOnArrival, bool? useOriginalTiming, double? accuracyM, double? driftRadiusM, int? driftSeed}) =>
      PlaybackSettings(
        speedKmh: speedKmh ?? this.speedKmh,
        intervalSec: intervalSec ?? this.intervalSec,
        loop: loop ?? this.loop,
        restoreOnArrival: restoreOnArrival ?? this.restoreOnArrival,
        useOriginalTiming: useOriginalTiming ?? this.useOriginalTiming,
        accuracyM: accuracyM ?? this.accuracyM,
        driftRadiusM: driftRadiusM ?? this.driftRadiusM,
        driftSeed: driftSeed ?? this.driftSeed,
      );
}

/// Where a route came from. Manual routes are straight geodesic segments, never a road route.
enum RouteSource {
  manual('Manual straight-line segments'),
  gpx('Imported GPX'),
  kml('Imported KML'),
  recorded('Recorded actual journey');

  const RouteSource(this.label);
  final String label;

  static RouteSource parse(dynamic v) => values.firstWhere((s) => s.name == v, orElse: () => manual);
}

/// `location_routes` record. Large routes keep their points in an app-private JSON file referenced by
/// `fileRef` (relative to the documents directory); small ones store points inline.
class SavedRoute {
  SavedRoute({
    required this.id,
    required this.label,
    required this.source,
    required this.settings,
    required this.pointCount,
    required this.distanceM,
    required this.hasTimes,
    this.points,
    this.fileRef,
    this.originalFileRef,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String label;
  final RouteSource source;
  final PlaybackSettings settings;
  final int pointCount;
  final double distanceM;
  final bool hasTimes;
  final List<RoutePoint>? points; // null when stored in [fileRef]
  final String? fileRef;
  final String? originalFileRef; // preserved original import file (relative path), when requested
  final DateTime createdAt;
  final DateTime updatedAt;

  Map<String, dynamic> toRecord() => {
        'id': id,
        'schema': LocRecord.schema,
        'label': label,
        'source': source.name,
        'mode': settings.useOriginalTiming ? 'originalTiming' : 'fixedSpeed',
        'units': 'metric',
        'settings': settings.toJson(),
        'pointCount': pointCount,
        'distanceM': distanceM,
        'hasTimes': hasTimes,
        if (points != null) 'points': points!.map(LocRecord.pointToJson).toList(),
        if (fileRef != null) 'fileRef': fileRef,
        // Nested under the shared `fileRef` key so backup/restore includes and remaps the original file too.
        if (originalFileRef != null) 'original': {'fileRef': originalFileRef},
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory SavedRoute.fromRecord(Map m) {
    final rawPts = m['points'];
    final pts = rawPts is List ? rawPts.map(LocRecord.pointFromJson).toList() : null;
    final fileRef = m['fileRef'] as String?;
    if (pts == null && fileRef == null) throw const FormatException('Route has neither points nor a file reference');
    return SavedRoute(
      id: LocRecord.reqStr(m['id'], 'id'),
      label: (m['label'] as String?)?.trim().isNotEmpty == true ? m['label'] as String : 'Unnamed route',
      source: RouteSource.parse(m['source']),
      settings: PlaybackSettings.fromJson(m['settings'] as Map?),
      pointCount: (m['pointCount'] as num?)?.toInt() ?? pts?.length ?? 0,
      distanceM: LocRecord.dbl(m['distanceM']) ?? 0,
      hasTimes: m['hasTimes'] == true,
      points: pts,
      fileRef: fileRef,
      originalFileRef: (m['original'] is Map ? (m['original'] as Map)['fileRef'] : null) as String? ?? m['originalFileRef'] as String?,
      createdAt: LocRecord.time(m['createdAt']),
      updatedAt: LocRecord.time(m['updatedAt']),
    );
  }

  SavedRoute copyWith({String? label, PlaybackSettings? settings}) => SavedRoute(
        id: id,
        label: label ?? this.label,
        source: source,
        settings: settings ?? this.settings,
        pointCount: pointCount,
        distanceM: distanceM,
        hasTimes: hasTimes,
        points: points,
        fileRef: fileRef,
        originalFileRef: originalFileRef,
        createdAt: createdAt,
        updatedAt: DateTime.now().toUtc(),
      );
}

enum FenceKind { circle, polygon }

/// `location_geofences` record.
class SavedGeofence {
  SavedGeofence({required this.id, required this.label, required this.kind, this.center, this.radiusM = 100, this.vertices = const [], required this.createdAt, required this.updatedAt});

  final String id;
  final String label;
  final FenceKind kind;
  final GeoPoint? center;
  final double radiusM;
  final List<GeoPoint> vertices;
  final DateTime createdAt;
  final DateTime updatedAt;

  GeofenceShape get shape => kind == FenceKind.circle ? CircleFence(center!, radiusM) : PolygonFence(vertices);

  Map<String, dynamic> toRecord() => {
        'id': id,
        'schema': LocRecord.schema,
        'label': label,
        'kind': kind.name,
        if (center != null) 'lat': center!.lat,
        if (center != null) 'lon': center!.lon,
        'radiusM': radiusM,
        'vertices': [for (final v in vertices) [v.lat, v.lon]],
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
      };

  factory SavedGeofence.fromRecord(Map m) {
    final kind = m['kind'] == 'polygon' ? FenceKind.polygon : FenceKind.circle;
    GeoPoint? center;
    final verts = <GeoPoint>[];
    if (kind == FenceKind.circle) {
      center = GeoPoint(LocRecord.reqDbl(m['lat'], 'lat'), LocRecord.reqDbl(m['lon'], 'lon'));
      if (!center.isValid) throw const FormatException('Centre out of range');
    } else {
      for (final v in (m['vertices'] as List? ?? const [])) {
        final p = GeoPoint(LocRecord.reqDbl((v as List)[0], 'lat'), LocRecord.reqDbl(v[1], 'lon'));
        if (!p.isValid) throw const FormatException('Vertex out of range');
        verts.add(p);
      }
      if (verts.length < 3) throw const FormatException('Polygon needs 3 vertices');
    }
    return SavedGeofence(
      id: LocRecord.reqStr(m['id'], 'id'),
      label: (m['label'] as String?)?.trim().isNotEmpty == true ? m['label'] as String : 'Unnamed geofence',
      kind: kind,
      center: center,
      radiusM: (LocRecord.dbl(m['radiusM']) ?? 100).clamp(GeofenceShape.minRadiusM, GeofenceShape.maxRadiusM).toDouble(),
      vertices: verts,
      createdAt: LocRecord.time(m['createdAt']),
      updatedAt: LocRecord.time(m['updatedAt']),
    );
  }
}
