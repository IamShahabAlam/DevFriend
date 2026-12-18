import 'dart:math' as math;

import '../../../core/platform/contracts/location_engine.dart';
import 'geo.dart';

// ─────────────────────────────────────────────────────────────────────────────────────────────────
// SHARED PLAYBACK ALGORITHM (identical in `android/app/src/main/kotlin/com/devcatstudios/devfriend/location/
// RouteMath.kt`; change both together).
//
// 1. Plan: consecutive points closer than 0.01 m are merged (their dwell seconds are summed, capped at
//    600) so zero-length segments never divide by zero; in "original timing" mode points are kept as
//    they are because a repeated point with a later timestamp is a real stop.
//    Loop mode closes the path with a final segment back to the first point (unless last == first),
//    so a looping route never teleports.
// 2. Distance: haversine on a sphere of radius 6,371,008.8 m; cumulative distance per vertex.
// 3. Position at distance d: find segment k with cum[k] <= d < cum[k+1], fraction
//    f = (d - cum[k]) / len(k), spherical interpolation (slerp) between the two vertices.
//    Bearing = initial bearing from the interpolated point to the segment end vertex.
// 4. Time stepping (fixed-speed mode), advance(dt):
//      while budget > 0: if dwelling, consume dwell; else if speed == 0, hold (stationary, no ETA);
//      else move toward the next vertex; on reaching vertex i, start its dwell (points[i].dwellSec)
//      unless it is the final vertex of a non-loop route (then: arrived). The start point's dwell is
//      applied before departure. In loop mode, reaching the closing vertex wraps distance to 0 and
//      starts lap+1 (point 0's dwell applies again).
//    Speed changes only affect future movement. Pause = advance is not called (position held).
// 5. Original timing: requires every point to have a strictly increasing timestamp; position is
//    interpolated by time (t0 + elapsed), dwell and speed changes are ignored, loop is not allowed.
// 6. Seeded drift: mulberry32(seed); for every *published* fix draw u1, u2:
//      r = radius * sqrt(u1), theta = 2*pi*u2, north = r*cos(theta), east = r*sin(theta)
//    and offset the published fix by (north, east) metres. Progress is never drifted.
// 7. ETA = remaining distance / current speed + remaining dwell (simulated, not traffic).
// ─────────────────────────────────────────────────────────────────────────────────────────────────

/// Speed presets (spec §7.3).
enum SpeedPreset {
  walking('Walking', 5),
  cycling('Cycling', 15),
  driving('Driving', 40),
  custom('Custom', 25);

  const SpeedPreset(this.label, this.kmh);
  final String label;
  final double kmh;

  static SpeedPreset of(double kmh) => values.firstWhere((p) => p != custom && p.kmh == kmh, orElse: () => custom);
}

class RouteLimits {
  RouteLimits._();
  static const double maxSpeedKmh = 150;
  static const int minIntervalSec = 1, maxIntervalSec = 60;
  static const int maxDwellSec = 600;
  static const double minAccuracyM = 1, maxAccuracyM = 1000;
  static const double maxDriftM = 100;
  static const double duplicateThresholdM = 0.01;
}

/// Planned route with cumulative geodesic distances.
class RoutePlan {
  RoutePlan._(this.points, this.cumulative, this.closed, this.timed);

  /// Vertices in travel order (after duplicate merging). When [closed], the path continues from the
  /// last vertex back to `points[0]`; [cumulative] then has `points.length + 1` entries.
  final List<RoutePoint> points;
  final List<double> cumulative;
  final bool closed;
  final bool timed;

  factory RoutePlan.build(List<RoutePoint> input, {bool loop = false, bool useOriginalTiming = false}) {
    final pts = <RoutePoint>[];
    for (final p in input) {
      if (!Geo.isValidLat(p.lat) || !Geo.isValidLon(p.lon)) throw ArgumentError('Invalid coordinate ${p.lat}, ${p.lon}');
      if (!useOriginalTiming && pts.isNotEmpty && Geo.distanceM(_g(pts.last), _g(p)) < RouteLimits.duplicateThresholdM) {
        final last = pts.removeLast();
        pts.add(RoutePoint(last.lat, last.lon,
            dwellSec: math.min(RouteLimits.maxDwellSec, last.dwellSec + p.dwellSec), altitudeM: last.altitudeM ?? p.altitudeM, timeMs: last.timeMs));
      } else {
        pts.add(p);
      }
    }
    final closed = loop && !useOriginalTiming && pts.length >= 2 && Geo.distanceM(_g(pts.last), _g(pts.first)) >= RouteLimits.duplicateThresholdM;
    final cum = <double>[0];
    for (var i = 1; i < pts.length; i++) {
      cum.add(cum.last + Geo.distanceM(_g(pts[i - 1]), _g(pts[i])));
    }
    if (closed) cum.add(cum.last + Geo.distanceM(_g(pts.last), _g(pts.first)));
    return RoutePlan._(List.unmodifiable(pts), List.unmodifiable(cum), closed, useOriginalTiming);
  }

  static GeoPoint _g(RoutePoint p) => GeoPoint(p.lat, p.lon);

  double get totalM => cumulative.isEmpty ? 0 : cumulative.last;

  /// Number of vertices along the path including the closing vertex of a loop.
  int get vertexCount => cumulative.length;

  RoutePoint vertex(int i) => points[i % points.length];

  GeoPoint vertexPoint(int i) => _g(vertex(i));

  /// Dwell applied on reaching vertex [i] (the final vertex of an open route has none).
  int dwellAt(int i) {
    if (!closed && i == vertexCount - 1) return 0;
    return vertex(i).dwellSec.clamp(0, RouteLimits.maxDwellSec);
  }

  int get totalDwellSec {
    var s = 0;
    for (var i = 0; i < vertexCount; i++) {
      s += dwellAt(i);
    }
    return s;
  }

  /// Segment index k so that cumulative[k] <= d < cumulative[k+1] (clamped).
  int segmentAt(double d) {
    if (vertexCount < 2) return 0;
    if (d <= 0) return 0;
    if (d >= totalM) return vertexCount - 2;
    var lo = 0, hi = vertexCount - 1;
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (cumulative[mid] <= d) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// Position at traveled distance [d] (clamped to the route).
  GeoPoint positionAt(double d) {
    if (points.isEmpty) throw StateError('Empty route');
    if (vertexCount < 2) return vertexPoint(0);
    final dd = d.clamp(0.0, totalM);
    final k = segmentAt(dd);
    final len = cumulative[k + 1] - cumulative[k];
    final f = len <= 0 ? 0.0 : (dd - cumulative[k]) / len;
    return Geo.interpolate(vertexPoint(k), vertexPoint(k + 1), f);
  }

  /// Bearing at distance [d]: from the interpolated position toward the segment's end vertex.
  double bearingAt(double d) {
    if (vertexCount < 2) return 0;
    final k = segmentAt(d.clamp(0.0, totalM));
    final pos = positionAt(d);
    final end = vertexPoint(k + 1);
    if (Geo.distanceM(pos, end) < 0.01) return Geo.bearingDeg(vertexPoint(k), end);
    return Geo.bearingDeg(pos, end);
  }

  /// Altitude interpolated linearly when both segment ends know it.
  double? altitudeAt(double d) {
    if (vertexCount < 2) return vertex(0).altitudeM;
    final dd = d.clamp(0.0, totalM);
    final k = segmentAt(dd);
    final a = vertex(k).altitudeM, b = vertex(k + 1).altitudeM;
    if (a == null || b == null) return a ?? b;
    final len = cumulative[k + 1] - cumulative[k];
    final f = len <= 0 ? 0.0 : (dd - cumulative[k]) / len;
    return a + (b - a) * f;
  }

  /// Simulated remaining time from distance [fromM] at [speedKmh], plus the dwell of every vertex not yet
  /// reached ([nextVertex] = index of the next vertex to reach) and any [dwellLeftSec] in progress.
  /// Returns null for a stationary hold (speed 0), never an unbounded ETA.
  Duration? remaining(double fromM, double speedKmh, {int? nextVertex, double dwellLeftSec = 0}) {
    if (speedKmh <= 0) return null;
    final dist = math.max(0.0, totalM - fromM);
    final nv = nextVertex ?? (fromM <= 0 ? 0 : segmentAt(fromM) + 1);
    var dwell = dwellLeftSec;
    for (var i = nv; i < vertexCount; i++) {
      dwell += dwellAt(i);
    }
    final sec = dist / (speedKmh / 3.6) + dwell;
    return Duration(milliseconds: (sec * 1000).round());
  }

  /// Total simulated duration of one pass at [speedKmh] (including the start dwell).
  Duration? duration(double speedKmh) => remaining(0, speedKmh, nextVertex: 0);
}

/// Validates "use original track timing" (spec §7.3): every point timed and strictly increasing.
String? validateTiming(List<RoutePoint> points) {
  if (points.length < 2) return 'At least two timed points are needed.';
  for (var i = 0; i < points.length; i++) {
    final t = points[i].timeMs;
    if (t == null) return 'Point ${i + 1} has no timestamp.';
    if (i > 0 && t <= points[i - 1].timeMs!) return 'Timestamps are not strictly increasing at point ${i + 1}.';
  }
  return null;
}

/// Deterministic PRNG shared with Kotlin (mulberry32, 32-bit arithmetic).
class Mulberry32 {
  Mulberry32(int seed) : _a = seed & 0xFFFFFFFF;
  int _a;

  static int _imul(int a, int b) => (a * b) & 0xFFFFFFFF;

  /// Uniform double in [0, 1).
  double next() {
    _a = (_a + 0x6D2B79F5) & 0xFFFFFFFF;
    var t = _a;
    t = _imul(t ^ (t >> 15), t | 1);
    t = (t ^ (t + _imul(t ^ (t >> 7), t | 61))) & 0xFFFFFFFF;
    return ((t ^ (t >> 14)) & 0xFFFFFFFF) / 4294967296.0;
  }
}

/// Seeded drift offsets (metres north, east); one draw per published fix.
class SeededDrift {
  SeededDrift(this.seed, this.radiusM) : _rng = Mulberry32(seed);
  final int seed;
  final double radiusM;
  final Mulberry32 _rng;

  (double, double) next() {
    final u1 = _rng.next(), u2 = _rng.next();
    if (radiusM <= 0) return (0, 0);
    final r = radiusM * math.sqrt(u1);
    final th = 2 * math.pi * u2;
    return (r * math.cos(th), r * math.sin(th));
  }

  GeoPoint apply(GeoPoint p) {
    final (n, e) = next();
    return radiusM <= 0 ? p : Geo.offsetM(p, n, e);
  }

  /// First [count] drifted copies of [p] (UI preview / tests).
  static List<GeoPoint> preview(GeoPoint p, {required int seed, required double radiusM, int count = 20}) {
    final d = SeededDrift(seed, radiusM);
    return [for (var i = 0; i < count; i++) d.apply(p)];
  }
}

enum SimPhase { moving, dwelling, arrived, holding }

/// One simulated sample.
class SimFix {
  const SimFix({required this.point, required this.bearingDeg, required this.speedMps, this.altitudeM});
  final GeoPoint point;
  final double bearingDeg;
  final double speedMps;
  final double? altitudeM;
}

/// Dart mirror of the native playback state machine. Used for the route preview (iOS and Android),
/// ETA display and unit tests that pin the math the Kotlin engine implements.
class RouteSimulator {
  RouteSimulator(this.plan, {required double speedKmh}) : _speedKmh = speedKmh.clamp(0, RouteLimits.maxSpeedKmh).toDouble() {
    if (plan.timed) {
      final err = validateTiming(plan.points);
      if (err != null) throw ArgumentError(err);
      _t0 = plan.points.first.timeMs!;
    } else {
      _dwellLeftMs = plan.dwellAt(0) * 1000.0;
      _nextVertex = 1;
    }
    if (plan.vertexCount < 2) _phase = SimPhase.arrived;
  }

  final RoutePlan plan;
  double _speedKmh;
  double _traveled = 0; // within the current lap
  int _nextVertex = 1;
  double _dwellLeftMs = 0;
  int _lap = 0;
  int _elapsedMs = 0;
  int _t0 = 0;
  int _seg = 0; // current time segment in original-timing mode
  SimPhase _phase = SimPhase.moving;

  double get speedKmh => _speedKmh;
  double get traveledM => _traveled;
  int get lap => _lap;
  int get elapsedMs => _elapsedMs;
  int get nextVertex => _nextVertex;
  double get dwellLeftSec => _dwellLeftMs / 1000;
  bool get arrived => _phase == SimPhase.arrived;
  SimPhase get phase {
    if (_phase == SimPhase.arrived) return SimPhase.arrived;
    if (_dwellLeftMs > 0) return SimPhase.dwelling;
    if (!plan.timed && _speedKmh <= 0) return SimPhase.holding;
    return SimPhase.moving;
  }

  /// Speed changes affect future progress only (spec §7.2). Ignored in original-timing mode.
  void setSpeed(double kmh) => _speedKmh = kmh.clamp(0, RouteLimits.maxSpeedKmh).toDouble();

  Duration? get remaining => plan.timed
      ? Duration(milliseconds: math.max(0, plan.points.last.timeMs! - (_t0 + _elapsedMs)))
      : (_phase == SimPhase.arrived ? Duration.zero : plan.remaining(_traveled, _speedKmh, nextVertex: _nextVertex, dwellLeftSec: dwellLeftSec));

  void advance(int dtMs) {
    if (dtMs <= 0 || _phase == SimPhase.arrived) return;
    _elapsedMs += dtMs;
    if (plan.timed) {
      if (_t0 + _elapsedMs >= plan.points.last.timeMs!) {
        _traveled = plan.totalM;
        _phase = SimPhase.arrived;
      } else {
        _traveled = _timedDistance(_t0 + _elapsedMs);
      }
      return;
    }
    var budget = dtMs.toDouble();
    var guard = 0;
    while (budget > 0 && _phase != SimPhase.arrived && guard++ < 100000) {
      if (_dwellLeftMs > 0) {
        final use = math.min(budget, _dwellLeftMs);
        _dwellLeftMs -= use;
        budget -= use;
        continue;
      }
      final mps = _speedKmh / 3.6;
      if (mps <= 0) break; // stationary hold
      final toNext = plan.cumulative[_nextVertex] - _traveled;
      final need = toNext / mps * 1000;
      if (budget >= need) {
        budget -= need;
        _arriveAt(_nextVertex);
      } else {
        _traveled += mps * budget / 1000;
        budget = 0;
      }
    }
  }

  void _arriveAt(int v) {
    _traveled = plan.cumulative[v];
    final last = plan.vertexCount - 1;
    if (v == last) {
      if (plan.closed) {
        _lap++;
        _traveled = 0;
        _nextVertex = 1;
        _dwellLeftMs = plan.dwellAt(0) * 1000.0;
      } else {
        _phase = SimPhase.arrived;
      }
      return;
    }
    _nextVertex = v + 1;
    _dwellLeftMs = plan.dwellAt(v) * 1000.0;
  }

  double _timedDistance(int t) {
    final pts = plan.points;
    var k = 0;
    while (k < pts.length - 2 && pts[k + 1].timeMs! <= t) {
      k++;
    }
    final t0 = pts[k].timeMs!, t1 = pts[k + 1].timeMs!;
    final f = ((t - t0) / (t1 - t0)).clamp(0.0, 1.0);
    _nextVertex = k + 1;
    _seg = k;
    return plan.cumulative[k] + (plan.cumulative[k + 1] - plan.cumulative[k]) * f;
  }

  SimFix current() {
    final p = plan.positionAt(_traveled);
    double speed;
    if (plan.timed) {
      final k = _seg;
      final dt = (plan.points[k + 1].timeMs! - plan.points[k].timeMs!) / 1000;
      speed = _phase == SimPhase.arrived || dt <= 0 ? 0 : (plan.cumulative[k + 1] - plan.cumulative[k]) / dt;
    } else {
      speed = phase == SimPhase.moving ? _speedKmh / 3.6 : 0;
    }
    return SimFix(point: p, bearingDeg: plan.bearingAt(_traveled), speedMps: speed, altitudeM: plan.altitudeAt(_traveled));
  }
}

/// Human formatting of a simulated duration (e.g. `19 min 12 s`).
String formatSimDuration(Duration? d) {
  if (d == null) return 'Holding (speed 0)';
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  if (h > 0) return '$h h $m min';
  if (m > 0) return '$m min $s s';
  return '$s s';
}

String formatDistance(double m, {bool miles = false}) {
  if (miles) {
    final mi = m / 1609.344;
    return mi < 0.1 ? '${(m * 3.28084).toStringAsFixed(0)} ft' : '${mi.toStringAsFixed(2)} mi';
  }
  return m < 1000 ? '${m.toStringAsFixed(m < 10 ? 1 : 0)} m' : '${(m / 1000).toStringAsFixed(2)} km';
}
