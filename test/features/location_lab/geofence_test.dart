import 'package:flutter_test/flutter_test.dart';

import 'package:devfriend/core/platform/contracts/location_engine.dart';
import 'package:devfriend/features/location_lab/logic/geo.dart';
import 'package:devfriend/features/location_lab/logic/geofence.dart';
import 'package:devfriend/features/location_lab/logic/route_math.dart';

/// Point [m] metres east of (0, 0) along the equator.
GeoPoint east(double m) => GeoPoint(0, Geo.deg(m / Geo.earthRadiusM));

void main() {
  final t0 = DateTime.utc(2024, 1, 1);
  DateTime at(int s) => t0.add(Duration(seconds: s));

  group('Circle geometry', () {
    const center = GeoPoint(0, 0);
    const fence = CircleFence(center, 100);

    test('signed distance: negative inside, positive outside', () {
      expect(fence.signedDistanceM(center), closeTo(-100, 1e-9));
      expect(fence.signedDistanceM(east(40)), closeTo(-60, 1e-6));
      expect(fence.signedDistanceM(east(250)), closeTo(150, 1e-6));
    });

    test('boundary counts as inside (distance <= radius)', () {
      final onBoundary = east(100);
      expect(fence.signedDistanceM(onBoundary), closeTo(0, 1e-6));
      expect(const CircleFence(center, 100).contains(Geo.destination(center, 0, 100 - 1e-6)), isTrue);
      expect(fence.contains(east(100.01)), isFalse);
    });

    test('outline is closed and lies on the radius', () {
      final o = fence.outline;
      expect(o.first.lat, closeTo(o.last.lat, 1e-9));
      for (final p in o) {
        expect(Geo.distanceM(center, p), closeTo(100, 1e-6));
      }
    });
  });

  group('Polygon geometry', () {
    // ~222 m square around the origin.
    final square = PolygonFence(const [GeoPoint(-0.001, -0.001), GeoPoint(-0.001, 0.001), GeoPoint(0.001, 0.001), GeoPoint(0.001, -0.001)]);

    test('inside, outside and boundary', () {
      expect(square.signedDistanceM(const GeoPoint(0, 0)), closeTo(-111.2, 0.2));
      expect(square.contains(const GeoPoint(0, 0)), isTrue);
      expect(square.signedDistanceM(const GeoPoint(0, 0.002)), closeTo(111.2, 0.2));
      expect(square.contains(const GeoPoint(0, 0.002)), isFalse);
      expect(square.signedDistanceM(const GeoPoint(0, 0.001)), 0);
      expect(square.contains(const GeoPoint(0, 0.001)), isTrue);
    });

    test('needs at least 3 vertices', () {
      expect(() => PolygonFence(const [GeoPoint(0, 0), GeoPoint(1, 1)]), throwsArgumentError);
    });
  });

  group('Transition tracker', () {
    test('initial state is logged as Started, not as an Enter', () {
      final t = GeofenceTracker(const CircleFence(GeoPoint(0, 0), 100));
      final out = t.feed(east(10), at(0));
      expect(out.single.kind, TransitionKind.initialInside);
      expect(t.inside, isTrue);
      final t2 = GeofenceTracker(const CircleFence(GeoPoint(0, 0), 100));
      expect(t2.feed(east(500), at(0)).single.kind, TransitionKind.initialOutside);
    });

    test('enter and exit are logged once per crossing; identical points add nothing', () {
      final t = GeofenceTracker(const CircleFence(GeoPoint(0, 0), 100), dwellAfter: const Duration(hours: 1));
      t.feed(east(300), at(0));
      expect(t.feed(east(300), at(1)), isEmpty); // same point
      expect(t.feed(east(200), at(2)), isEmpty); // still outside
      expect(t.feed(east(50), at(3)).single.kind, TransitionKind.enter);
      expect(t.feed(east(50), at(4)), isEmpty);
      expect(t.feed(east(60), at(5)), isEmpty);
      expect(t.feed(east(100), at(6)), isEmpty); // boundary is inside
      expect(t.feed(east(101), at(7)).single.kind, TransitionKind.exit);
      expect(t.log.map((e) => e.kind), [TransitionKind.initialOutside, TransitionKind.enter, TransitionKind.exit]);
    });

    test('dwell fires once per stay after the configured time', () {
      final t = GeofenceTracker(const CircleFence(GeoPoint(0, 0), 100), dwellAfter: const Duration(seconds: 30));
      t.feed(east(500), at(0));
      t.feed(east(10), at(10)); // enter
      expect(t.feed(east(11), at(39)), isEmpty);
      expect(t.feed(east(12), at(40)).single.kind, TransitionKind.dwell);
      expect(t.feed(east(13), at(100)), isEmpty);
      expect(t.feed(east(13), at(200)), isEmpty);
      t.feed(east(500), at(201)); // exit
      t.feed(east(10), at(202)); // enter again
      expect(t.feed(east(10), at(232)).single.kind, TransitionKind.dwell); // dwell on an identical point
    });

    test('uncertainty when the accuracy circle overlaps the boundary', () {
      final t = GeofenceTracker(const CircleFence(GeoPoint(0, 0), 100));
      final out = t.feed(east(95), at(0), accuracyM: 20);
      expect(out.single.uncertain, isTrue);
      t.feed(east(20), at(1), accuracyM: 20);
      expect(t.lastUncertain, isFalse);
    });

    test('reset clears state and log', () {
      final t = GeofenceTracker(const CircleFence(GeoPoint(0, 0), 100));
      t.feed(east(10), at(0));
      t.reset();
      expect(t.log, isEmpty);
      expect(t.inside, isNull);
      expect(t.feed(east(10), at(1)).single.kind, TransitionKind.initialInside);
    });
  });

  group('Predicted transitions along a route', () {
    test('a straight route through a circle enters and exits at the boundary', () {
      // 0 m → 1000 m along the equator; fence of 100 m around 500 m.
      final plan = RoutePlan.build([RoutePoint(0, east(0).lon), RoutePoint(0, east(1000).lon)]);
      final fence = CircleFence(east(500), 100);
      final tr = predictTransitions(plan, fence, speedKmh: 36, start: t0); // 10 m/s
      expect(tr.map((e) => e.kind), [TransitionKind.initialOutside, TransitionKind.enter, TransitionKind.exit]);
      expect(tr[1].routeDistanceM!, closeTo(400, 0.6));
      expect(tr[2].routeDistanceM!, closeTo(600, 0.6));
      expect(tr[1].at.difference(t0).inMilliseconds / 1000, closeTo(40, 0.1));
      expect(tr[2].at.difference(t0).inMilliseconds / 1000, closeTo(60, 0.1));
    });

    test('dwell at a waypoint delays later transitions', () {
      final plan = RoutePlan.build([RoutePoint(0, east(0).lon), RoutePoint(0, east(200).lon, dwellSec: 20), RoutePoint(0, east(1000).lon)]);
      final tr = predictTransitions(plan, CircleFence(east(500), 100), speedKmh: 36, start: t0);
      expect(tr[1].at.difference(t0).inMilliseconds / 1000, closeTo(60, 0.1)); // 40 s + 20 s stop
    });

    test('route that never reaches the fence only logs the initial state', () {
      final plan = RoutePlan.build([RoutePoint(0, east(0).lon), RoutePoint(0, east(100).lon)]);
      final tr = predictTransitions(plan, CircleFence(east(5000), 50), speedKmh: 5, start: t0);
      expect(tr.single.kind, TransitionKind.initialOutside);
    });
  });
}
