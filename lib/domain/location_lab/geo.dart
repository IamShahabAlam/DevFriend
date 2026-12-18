import 'dart:math' as math;

/// WGS84 point in decimal degrees. Stored as doubles, never as rounded display strings (spec §7.3).
class GeoPoint {
  const GeoPoint(this.lat, this.lon);
  final double lat;
  final double lon;

  bool get isValid => Geo.isValidLat(lat) && Geo.isValidLon(lon);

  @override
  bool operator ==(Object other) => other is GeoPoint && other.lat == lat && other.lon == lon;

  @override
  int get hashCode => Object.hash(lat, lon);

  @override
  String toString() => 'GeoPoint($lat, $lon)';
}

/// Geodesic helpers on a spherical earth (mean radius). Mirrors `GeoMath` in
/// `android/.../location/RouteMath.kt`; both sides must use the same constants and formulas so the
/// Dart preview and the native playback agree.
class Geo {
  Geo._();

  /// IUGG mean earth radius in metres (used by both Dart and Kotlin).
  static const double earthRadiusM = 6371008.8;

  static bool isValidLat(double v) => v.isFinite && v >= -90 && v <= 90;
  static bool isValidLon(double v) => v.isFinite && v >= -180 && v <= 180;

  static double rad(double deg) => deg * math.pi / 180;
  static double deg(double rad) => rad * 180 / math.pi;

  /// Wraps a longitude into [-180, 180).
  static double normalizeLon(double lon) {
    final v = ((lon + 180) % 360 + 360) % 360 - 180;
    return v;
  }

  /// Great-circle (haversine) distance in metres. Handles antimeridian crossings naturally.
  static double distanceM(GeoPoint a, GeoPoint b) {
    final p1 = rad(a.lat), p2 = rad(b.lat);
    final dp = p2 - p1;
    final dl = rad(b.lon - a.lon);
    final h = math.pow(math.sin(dp / 2), 2) + math.cos(p1) * math.cos(p2) * math.pow(math.sin(dl / 2), 2);
    return 2 * earthRadiusM * math.asin(math.min(1.0, math.sqrt(h)));
  }

  /// Initial great-circle bearing from [a] to [b] in degrees [0, 360).
  static double bearingDeg(GeoPoint a, GeoPoint b) {
    final p1 = rad(a.lat), p2 = rad(b.lat);
    final dl = rad(b.lon - a.lon);
    final y = math.sin(dl) * math.cos(p2);
    final x = math.cos(p1) * math.sin(p2) - math.sin(p1) * math.cos(p2) * math.cos(dl);
    return (deg(math.atan2(y, x)) + 360) % 360;
  }

  /// Point at fraction [f] (0..1) along the great circle from [a] to [b] (spherical slerp).
  /// Very short segments fall back to a wrap-aware linear blend to avoid dividing by ~0.
  static GeoPoint interpolate(GeoPoint a, GeoPoint b, double f) {
    if (f <= 0) return a;
    if (f >= 1) return b;
    final p1 = rad(a.lat), l1 = rad(a.lon), p2 = rad(b.lat), l2 = rad(b.lon);
    final delta = distanceM(a, b) / earthRadiusM;
    if (delta < 1e-9) {
      var dLon = b.lon - a.lon;
      if (dLon > 180) dLon -= 360;
      if (dLon < -180) dLon += 360;
      return GeoPoint(a.lat + (b.lat - a.lat) * f, normalizeLon(a.lon + dLon * f));
    }
    final sd = math.sin(delta);
    final wa = math.sin((1 - f) * delta) / sd;
    final wb = math.sin(f * delta) / sd;
    final x = wa * math.cos(p1) * math.cos(l1) + wb * math.cos(p2) * math.cos(l2);
    final y = wa * math.cos(p1) * math.sin(l1) + wb * math.cos(p2) * math.sin(l2);
    final z = wa * math.sin(p1) + wb * math.sin(p2);
    final lat = deg(math.atan2(z, math.sqrt(x * x + y * y)));
    final lon = deg(math.atan2(y, x));
    return GeoPoint(lat, normalizeLon(lon));
  }

  /// Destination from [p] after [distM] metres on initial bearing [bearing] (degrees).
  static GeoPoint destination(GeoPoint p, double bearing, double distM) {
    final d = distM / earthRadiusM;
    final b = rad(bearing);
    final p1 = rad(p.lat), l1 = rad(p.lon);
    final p2 = math.asin(math.sin(p1) * math.cos(d) + math.cos(p1) * math.sin(d) * math.cos(b));
    final l2 = l1 + math.atan2(math.sin(b) * math.sin(d) * math.cos(p1), math.cos(d) - math.sin(p1) * math.sin(p2));
    return GeoPoint(deg(p2), normalizeLon(deg(l2)));
  }

  /// Small local offset (metres north/east) used for seeded drift. Same formula in Kotlin.
  static GeoPoint offsetM(GeoPoint p, double northM, double eastM) {
    final dLat = deg(northM / earthRadiusM);
    final cosLat = math.cos(rad(p.lat)).abs().clamp(1e-6, 1.0);
    final dLon = deg(eastM / (earthRadiusM * cosLat));
    return GeoPoint((p.lat + dLat).clamp(-90.0, 90.0), normalizeLon(p.lon + dLon));
  }

  /// Local planar (east, north) metres of [p] relative to [origin] (equirectangular; for geofence-scale
  /// geometry up to tens of kilometres).
  static (double, double) toLocal(GeoPoint origin, GeoPoint p) {
    var dLon = p.lon - origin.lon;
    if (dLon > 180) dLon -= 360;
    if (dLon < -180) dLon += 360;
    final x = rad(dLon) * earthRadiusM * math.cos(rad((origin.lat + p.lat) / 2));
    final y = rad(p.lat - origin.lat) * earthRadiusM;
    return (x, y);
  }
}

/// Result of parsing user coordinate input.
class CoordParse {
  const CoordParse.ok(GeoPoint p)
      : point = p,
        error = null;
  const CoordParse.error(String e)
      : point = null,
        error = e;
  final GeoPoint? point;
  final String? error;
  bool get isOk => point != null;
}

/// Coordinate entry rules (spec §7.3): decimal degrees within ±90/±180, `latitude, longitude` paste,
/// optional DMS (`24°51'38.5"N 67°0'4"E`) or decimal with hemispheres (`24.86 N, 67.00 E`).
class CoordinateParser {
  CoordinateParser._();

  static final _number = RegExp(r'^[+-]?(\d+(\.\d*)?|\.\d+)$');
  static final _pair = RegExp(r'^\s*([+-]?(?:\d+(?:\.\d*)?|\.\d+))\s*(?:[,;]\s*|\s+)([+-]?(?:\d+(?:\.\d*)?|\.\d+))\s*$');
  static final _dmsPart = RegExp(
    r'''([NSEW])?\s*(\d+(?:\.\d+)?)\s*(?:(°|º|˚)\s*(?:(\d+(?:\.\d+)?)\s*['′’]\s*)?(?:(\d+(?:\.\d+)?)\s*(?:"|″|”|''))?)?\s*([NSEW])?''',
    caseSensitive: false,
  );

  /// Parses one decimal number strictly (no NaN/Infinity, no thousands separators).
  static double? parseDecimal(String s) {
    final t = s.trim();
    if (!_number.hasMatch(t)) return null;
    final v = double.tryParse(t);
    return v != null && v.isFinite ? v : null;
  }

  static String? latError(String s) {
    final v = parseDecimal(s);
    if (s.trim().isEmpty) return 'Enter a latitude';
    if (v == null) return 'Not a number';
    if (!Geo.isValidLat(v)) return 'Latitude must be between -90 and 90';
    return null;
  }

  static String? lonError(String s) {
    final v = parseDecimal(s);
    if (s.trim().isEmpty) return 'Enter a longitude';
    if (v == null) return 'Not a number';
    if (!Geo.isValidLon(v)) return 'Longitude must be between -180 and 180';
    return null;
  }

  static CoordParse fromFields(String lat, String lon) {
    final le = latError(lat);
    if (le != null) return CoordParse.error(le);
    final oe = lonError(lon);
    if (oe != null) return CoordParse.error(oe);
    return CoordParse.ok(GeoPoint(parseDecimal(lat)!, parseDecimal(lon)!));
  }

  /// Parses a pasted pair. Order is always latitude first unless hemisphere letters say otherwise.
  static CoordParse parse(String input) {
    var t = input.trim();
    if (t.isEmpty) return const CoordParse.error('Enter coordinates as "latitude, longitude"');
    if (t.length > 120) return const CoordParse.error('Input is too long to be a coordinate');
    if ((t.startsWith('(') && t.endsWith(')')) || (t.startsWith('[') && t.endsWith(']'))) t = t.substring(1, t.length - 1).trim();
    final m = _pair.firstMatch(t);
    if (m != null) return _validate(double.tryParse(m.group(1)!), double.tryParse(m.group(2)!));
    return _parseDms(t);
  }

  static CoordParse _validate(double? lat, double? lon) {
    if (lat == null || lon == null || !lat.isFinite || !lon.isFinite) return const CoordParse.error('Coordinates must be finite numbers');
    if (!Geo.isValidLat(lat)) return const CoordParse.error('Latitude must be between -90 and 90');
    if (!Geo.isValidLon(lon)) return const CoordParse.error('Longitude must be between -180 and 180');
    return CoordParse.ok(GeoPoint(lat, lon));
  }

  static CoordParse _parseDms(String t) {
    final parts = <(double, String?)>[];
    var residue = t;
    for (final m in _dmsPart.allMatches(t)) {
      if (m.group(0)!.trim().isEmpty) continue;
      final h1 = m.group(1)?.toUpperCase();
      final h2 = m.group(6)?.toUpperCase();
      if (h1 != null && h2 != null) return const CoordParse.error('Use one hemisphere letter per coordinate');
      final hemi = h1 ?? h2;
      final hasDeg = m.group(3) != null;
      if (!hasDeg && hemi == null) return const CoordParse.error('Unrecognised coordinate format');
      final d = double.parse(m.group(2)!);
      final mi = m.group(4) == null ? 0.0 : double.parse(m.group(4)!);
      final se = m.group(5) == null ? 0.0 : double.parse(m.group(5)!);
      if (mi >= 60 || se >= 60) return const CoordParse.error('Minutes and seconds must be below 60');
      if ((mi > 0 || se > 0) && d != d.truncateToDouble()) return const CoordParse.error('Degrees must be whole when minutes are given');
      var v = d + mi / 60 + se / 3600;
      if (hemi == 'S' || hemi == 'W') v = -v;
      parts.add((v, hemi));
      residue = residue.replaceFirst(m.group(0)!, ' ');
    }
    if (residue.replaceAll(RegExp(r'[\s,;]'), '').isNotEmpty) return const CoordParse.error('Unrecognised coordinate format');
    if (parts.length != 2) return const CoordParse.error('Enter exactly two coordinates: latitude, longitude');
    var (a, ha) = parts[0];
    var (b, hb) = parts[1];
    final aIsLon = ha == 'E' || ha == 'W';
    final bIsLat = hb == 'N' || hb == 'S';
    if (aIsLon && bIsLat) {
      final tmp = a;
      a = b;
      b = tmp;
      final th = ha;
      ha = hb;
      hb = th;
    } else if (aIsLon || bIsLat) {
      return const CoordParse.error('Hemisphere letters do not match latitude/longitude order');
    }
    return _validate(a, b);
  }

  /// Signed decimal display with configurable precision.
  static String format(GeoPoint p, {int precision = 6}) => '${p.lat.toStringAsFixed(precision)}, ${p.lon.toStringAsFixed(precision)}';

  /// Degrees-minutes-seconds display (e.g. `24°51'38.52"N 67°0'3.96"E`).
  static String formatDms(GeoPoint p) => '${_dms(p.lat, 'N', 'S')} ${_dms(p.lon, 'E', 'W')}';

  static String _dms(double v, String pos, String neg) {
    final a = v.abs();
    var d = a.floor();
    var m = ((a - d) * 60).floor();
    var s = ((a - d) * 3600 - m * 60);
    if (double.parse(s.toStringAsFixed(2)) >= 60) {
      s = 0;
      m += 1;
    }
    if (m >= 60) {
      m = 0;
      d += 1;
    }
    return '$d°$m\'${s.toStringAsFixed(2)}"${v < 0 ? neg : pos}';
  }
}
