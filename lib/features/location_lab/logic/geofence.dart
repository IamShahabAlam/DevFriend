import 'dart:math' as math;

import 'geo.dart';
import 'route_math.dart';

/// Geofence geometry for the tester (spec §7.3): signed distance is negative inside, positive outside,
/// and the boundary counts as inside (`distance <= radius`). This is DevFriend's own deterministic
/// calculation, not a third-party app's geofence callback.
sealed class GeofenceShape {
  const GeofenceShape();

  static const double minRadiusM = 5, maxRadiusM = 10000;

  double signedDistanceM(GeoPoint p);

  bool contains(GeoPoint p) => signedDistanceM(p) <= 0;

  /// A representative point (circle centre or polygon centroid) used for map framing.
  GeoPoint get anchor;

  List<GeoPoint> get outline;
}

class CircleFence extends GeofenceShape {
  const CircleFence(this.center, this.radiusM);
  final GeoPoint center;
  final double radiusM;

  @override
  double signedDistanceM(GeoPoint p) => Geo.distanceM(center, p) - radiusM;

  @override
  GeoPoint get anchor => center;

  @override
  List<GeoPoint> get outline => [for (var i = 0; i <= 72; i++) Geo.destination(center, i * 5.0, radiusM)];
}

class PolygonFence extends GeofenceShape {
  PolygonFence(List<GeoPoint> vertices) : vertices = List.unmodifiable(vertices) {
    if (vertices.length < 3) throw ArgumentError('A polygon needs at least 3 vertices');
  }
  final List<GeoPoint> vertices;

  @override
  GeoPoint get anchor {
    var lat = 0.0, x = 0.0, y = 0.0;
    for (final v in vertices) {
      lat += v.lat;
      x += math.cos(Geo.rad(v.lon));
      y += math.sin(Geo.rad(v.lon));
    }
    return GeoPoint(lat / vertices.length, Geo.deg(math.atan2(y, x)));
  }

  @override
  List<GeoPoint> get outline => [...vertices, vertices.first];

  /// Planar computation in a local tangent plane centred on [p] (accurate for test-sized polygons).
  @override
  double signedDistanceM(GeoPoint p) {
    final local = [for (final v in vertices) Geo.toLocal(p, v)];
    var inside = false;
    var minD = double.infinity;
    for (var i = 0, j = local.length - 1; i < local.length; j = i++) {
      final (xi, yi) = local[i];
      final (xj, yj) = local[j];
      if ((yi > 0) != (yj > 0) && 0 < (xj - xi) * (0 - yi) / (yj - yi) + xi) inside = !inside;
      minD = math.min(minD, _segDist(xi, yi, xj, yj));
    }
    if (minD < 1e-6) return 0; // on the boundary counts as inside
    return inside ? -minD : minD;
  }

  static double _segDist(double ax, double ay, double bx, double by) {
    final dx = bx - ax, dy = by - ay;
    final len2 = dx * dx + dy * dy;
    var t = len2 == 0 ? 0.0 : -(ax * dx + ay * dy) / len2;
    t = t.clamp(0.0, 1.0);
    final px = ax + t * dx, py = ay + t * dy;
    return math.sqrt(px * px + py * py);
  }
}

enum TransitionKind { initialInside, initialOutside, enter, exit, dwell }

class GeofenceTransition {
  const GeofenceTransition(this.kind, this.at, this.point, this.signedDistanceM, {this.uncertain = false, this.routeDistanceM});
  final TransitionKind kind;
  final DateTime at;
  final GeoPoint point;
  final double signedDistanceM;

  /// True when the reported accuracy circle overlaps the boundary.
  final bool uncertain;

  /// For predicted (route) transitions: distance along the route.
  final double? routeDistanceM;

  String get label => switch (kind) {
        TransitionKind.initialInside => 'Started inside',
        TransitionKind.initialOutside => 'Started outside',
        TransitionKind.enter => 'Enter',
        TransitionKind.exit => 'Exit',
        TransitionKind.dwell => 'Dwell',
      };
}

/// Computes enter/exit/dwell transitions from a stream of positions. State is initialised from the first
/// sample (logged as "Started inside/outside", not as an enter), identical consecutive points are ignored,
/// and dwell fires once per stay after [dwellAfter].
class GeofenceTracker {
  GeofenceTracker(this.shape, {this.dwellAfter = const Duration(seconds: 30)});

  final GeofenceShape shape;
  final Duration dwellAfter;
  final List<GeofenceTransition> log = [];
  bool? _inside;
  GeoPoint? _last;
  DateTime? _enteredAt;
  bool _dwellFired = false;
  double? lastSignedM;
  bool lastUncertain = false;

  bool? get inside => _inside;

  List<GeofenceTransition> feed(GeoPoint p, DateTime at, {double? accuracyM, double? routeDistanceM}) {
    final out = <GeofenceTransition>[];
    if (_last == p && _inside != null) {
      out.addAll(_checkDwell(p, at, routeDistanceM));
      log.addAll(out);
      return out;
    }
    _last = p;
    final d = shape.signedDistanceM(p);
    lastSignedM = d;
    lastUncertain = accuracyM != null && accuracyM > 0 && d.abs() < accuracyM;
    final ins = d <= 0;
    if (_inside == null) {
      out.add(GeofenceTransition(ins ? TransitionKind.initialInside : TransitionKind.initialOutside, at, p, d, uncertain: lastUncertain, routeDistanceM: routeDistanceM));
      _inside = ins;
      _enteredAt = ins ? at : null;
      _dwellFired = false;
    } else if (ins != _inside) {
      out.add(GeofenceTransition(ins ? TransitionKind.enter : TransitionKind.exit, at, p, d, uncertain: lastUncertain, routeDistanceM: routeDistanceM));
      _inside = ins;
      _enteredAt = ins ? at : null;
      _dwellFired = false;
    } else {
      out.addAll(_checkDwell(p, at, routeDistanceM));
    }
    log.addAll(out);
    return out;
  }

  List<GeofenceTransition> _checkDwell(GeoPoint p, DateTime at, double? routeDistanceM) {
    if (_inside == true && !_dwellFired && _enteredAt != null && at.difference(_enteredAt!) >= dwellAfter) {
      _dwellFired = true;
      return [GeofenceTransition(TransitionKind.dwell, at, p, lastSignedM ?? 0, routeDistanceM: routeDistanceM)];
    }
    return const [];
  }

  void reset() {
    log.clear();
    _inside = null;
    _last = null;
    _enteredAt = null;
    _dwellFired = false;
    lastSignedM = null;
  }
}

/// Predicted transitions along a planned route at a fixed speed: samples the path, then refines every
/// boundary crossing by bisection to ~0.5 m. Times are relative to [start] using simulated travel time
/// (movement only, plus the dwell of vertices passed).
List<GeofenceTransition> predictTransitions(RoutePlan plan, GeofenceShape shape, {required double speedKmh, DateTime? start, Duration dwellAfter = const Duration(seconds: 30)}) {
  final t0 = start ?? DateTime.utc(2000);
  if (plan.vertexCount < 2) return const [];
  final total = plan.totalM;
  final step = math.max(1.0, math.min(25.0, total / 4000));
  final mps = speedKmh <= 0 ? 0.0 : speedKmh / 3.6;

  DateTime timeAt(double d) {
    if (mps == 0) return t0;
    var dwell = plan.dwellAt(0).toDouble();
    for (var i = 1; i < plan.vertexCount && plan.cumulative[i] <= d; i++) {
      if (plan.cumulative[i] < d) dwell += plan.dwellAt(i);
    }
    return t0.add(Duration(milliseconds: ((d / mps + dwell) * 1000).round()));
  }

  final tracker = GeofenceTracker(shape, dwellAfter: dwellAfter);
  var prevD = 0.0;
  var prevIn = shape.contains(plan.positionAt(0));
  tracker.feed(plan.positionAt(0), timeAt(0), routeDistanceM: 0);
  for (var d = step; d < total + step; d += step) {
    final dd = math.min(d, total);
    final p = plan.positionAt(dd);
    final ins = shape.contains(p);
    if (ins != prevIn) {
      var lo = prevD, hi = dd;
      while (hi - lo > 0.5) {
        final mid = (lo + hi) / 2;
        if (shape.contains(plan.positionAt(mid)) == prevIn) {
          lo = mid;
        } else {
          hi = mid;
        }
      }
      tracker.feed(plan.positionAt(hi), timeAt(hi), routeDistanceM: hi);
    }
    prevIn = ins;
    prevD = dd;
    if (dd >= total) break;
  }
  return List.unmodifiable(tracker.log);
}
