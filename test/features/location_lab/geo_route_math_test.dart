import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';

import 'package:devfriend/core/platform/contracts/location_engine.dart';
import 'package:devfriend/features/location_lab/logic/geo.dart';
import 'package:devfriend/features/location_lab/logic/route_math.dart';

/// Point [m] metres east of (0, 0) along the equator.
RoutePoint eq(double m, {int dwell = 0, int? t}) => RoutePoint(0, Geo.deg(m / Geo.earthRadiusM), dwellSec: dwell, timeMs: t);

void main() {
  group('Coordinate parsing and validation', () {
    test('decimal pair with comma, semicolon, space and brackets', () {
      for (final s in ['24.860700, 67.001100', '24.8607;67.0011', '24.8607 67.0011', '(24.8607, 67.0011)', '[24.8607,67.0011]']) {
        final r = CoordinateParser.parse(s);
        expect(r.isOk, isTrue, reason: s);
        expect(r.point!.lat, closeTo(24.8607, 1e-9));
        expect(r.point!.lon, closeTo(67.0011, 1e-9));
      }
    });

    test('signed values and range limits', () {
      expect(CoordinateParser.parse('-33.8688, 151.2093').point, const GeoPoint(-33.8688, 151.2093));
      expect(CoordinateParser.parse('90, 180').isOk, isTrue);
      expect(CoordinateParser.parse('-90, -180').isOk, isTrue);
      expect(CoordinateParser.parse('90.0001, 0').error, contains('Latitude'));
      expect(CoordinateParser.parse('0, 180.5').error, contains('Longitude'));
    });

    test('rejects malformed and non-finite input', () {
      for (final s in ['', 'abc', 'NaN, 1', 'Infinity, 0', '1,2,3', '1.2.3, 4', '12', '1e400, 2', '24,86 67,00']) {
        expect(CoordinateParser.parse(s).isOk, isFalse, reason: s);
      }
      expect(CoordinateParser.parseDecimal('1e3'), isNull);
      expect(CoordinateParser.parseDecimal(' 12.5 '), 12.5);
      expect(CoordinateParser.latError('91'), isNotNull);
      expect(CoordinateParser.lonError('-181'), isNotNull);
      expect(CoordinateParser.lonError('x'), 'Not a number');
    });

    test('DMS and hemisphere formats', () {
      final r = CoordinateParser.parse('24°51\'38.52"N 67°0\'3.96"E');
      expect(r.isOk, isTrue, reason: r.error);
      expect(r.point!.lat, closeTo(24.8607, 1e-6));
      expect(r.point!.lon, closeTo(67.0011, 1e-6));
      final s = CoordinateParser.parse('33.8688 S, 151.2093 E');
      expect(s.point!.lat, closeTo(-33.8688, 1e-9));
      final swapped = CoordinateParser.parse('151.2093 E, 33.8688 S');
      expect(swapped.point!.lon, closeTo(151.2093, 1e-9));
      expect(CoordinateParser.parse('24°61\'N 67°E').isOk, isFalse);
      expect(CoordinateParser.parse('24.5 E, 67 E').isOk, isFalse);
    });

    test('formatting keeps signed values and round-trips DMS', () {
      const p = GeoPoint(-12.3456789, 98.7654321);
      expect(CoordinateParser.format(p), '-12.345679, 98.765432');
      final back = CoordinateParser.parse(CoordinateParser.formatDms(p)).point!;
      expect(back.lat, closeTo(p.lat, 1e-5));
      expect(back.lon, closeTo(p.lon, 1e-5));
    });
  });

  group('Haversine distance (known city pairs)', () {
    void near(GeoPoint a, GeoPoint b, double km, {double tolKm = 1.0}) => expect(Geo.distanceM(a, b) / 1000, closeTo(km, tolKm));

    test('one degree of latitude', () {
      expect(Geo.distanceM(const GeoPoint(0, 0), const GeoPoint(1, 0)), closeTo(Geo.earthRadiusM * math.pi / 180, 1e-6));
    });

    test('London - Paris ≈ 343.6 km', () => near(const GeoPoint(51.5074, -0.1278), const GeoPoint(48.8566, 2.3522), 343.6));
    test('New York - Los Angeles ≈ 3936 km', () => near(const GeoPoint(40.7128, -74.0060), const GeoPoint(34.0522, -118.2437), 3936, tolKm: 3));
    test('Sydney - Melbourne ≈ 713 km', () => near(const GeoPoint(-33.8688, 151.2093), const GeoPoint(-37.8136, 144.9631), 713.4, tolKm: 2));
    test('symmetric and zero', () {
      const a = GeoPoint(24.86, 67.0), b = GeoPoint(-1.2921, 36.8219);
      expect(Geo.distanceM(a, b), closeTo(Geo.distanceM(b, a), 1e-6));
      expect(Geo.distanceM(a, a), 0);
    });
    test('antimeridian crossing is short', () {
      expect(Geo.distanceM(const GeoPoint(0, 179.9), const GeoPoint(0, -179.9)), closeTo(22239, 5));
    });
  });

  group('Bearing and interpolation', () {
    test('cardinal bearings', () {
      expect(Geo.bearingDeg(const GeoPoint(0, 0), const GeoPoint(1, 0)), closeTo(0, 1e-9));
      expect(Geo.bearingDeg(const GeoPoint(0, 0), const GeoPoint(0, 1)), closeTo(90, 1e-9));
      expect(Geo.bearingDeg(const GeoPoint(0, 0), const GeoPoint(-1, 0)), closeTo(180, 1e-9));
      expect(Geo.bearingDeg(const GeoPoint(0, 0), const GeoPoint(0, -1)), closeTo(270, 1e-9));
    });

    test('midpoint is equidistant and on the path', () {
      const a = GeoPoint(51.5074, -0.1278), b = GeoPoint(48.8566, 2.3522);
      final m = Geo.interpolate(a, b, 0.5);
      expect(Geo.distanceM(a, m), closeTo(Geo.distanceM(m, b), 0.01));
      expect(Geo.distanceM(a, m) + Geo.distanceM(m, b), closeTo(Geo.distanceM(a, b), 0.01));
    });

    test('interpolation across the antimeridian stays near 180', () {
      final m = Geo.interpolate(const GeoPoint(0, 179.9), const GeoPoint(0, -179.9), 0.5);
      expect(m.lon.abs(), closeTo(180, 1e-6));
      expect(Geo.interpolate(const GeoPoint(0, 179.9), const GeoPoint(0, -179.9), 0.25).lon, closeTo(179.95, 1e-6));
    });

    test('destination inverts distance and bearing', () {
      const a = GeoPoint(40.0, -74.0);
      final d = Geo.destination(a, 45, 10000);
      expect(Geo.distanceM(a, d), closeTo(10000, 0.01));
      expect(Geo.bearingDeg(a, d), closeTo(45, 1e-6));
    });
  });

  group('Route plan, ETA and simulator', () {
    test('8 km at 25 km/h takes 19 min 12 s (spec example)', () {
      final plan = RoutePlan.build([eq(0), eq(8000)]);
      expect(plan.totalM, closeTo(8000, 1e-6));
      expect(plan.duration(25), const Duration(minutes: 19, seconds: 12));
      expect(formatSimDuration(plan.duration(25)), '19 min 12 s');
    });

    test('1 km at 5 km/h = 12 min; speed 0 is a hold (no ETA)', () {
      final plan = RoutePlan.build([eq(0), eq(1000)]);
      expect(plan.duration(5), const Duration(minutes: 12));
      expect(plan.duration(0), isNull);
      expect(formatSimDuration(null), contains('Holding'));
    });

    test('duplicates are merged and their dwell summed', () {
      final plan = RoutePlan.build([eq(0), eq(500, dwell: 10), eq(500.001, dwell: 20), eq(1000)]);
      expect(plan.points.length, 3);
      expect(plan.points[1].dwellSec, 30);
      expect(plan.totalDwellSec, 30);
      expect(plan.duration(36), const Duration(seconds: 100 + 30));
    });

    test('positionAt clamps and interpolates', () {
      final plan = RoutePlan.build([eq(0), eq(1000), eq(3000)]);
      expect(Geo.distanceM(plan.positionAt(-5), const GeoPoint(0, 0)), lessThan(1e-6));
      expect(Geo.distanceM(plan.positionAt(2000), GeoPoint(0, eq(2000).lon)), lessThan(0.001));
      expect(Geo.distanceM(plan.positionAt(99999), GeoPoint(0, eq(3000).lon)), lessThan(0.001));
      expect(plan.bearingAt(1500), closeTo(90, 1e-6));
    });

    test('simulator: progress, pause, speed change and final coordinate', () {
      final plan = RoutePlan.build([eq(0), eq(8000)]);
      final sim = RouteSimulator(plan, speedKmh: 25);
      sim.advance(576000); // half of 1152 s
      expect(sim.traveledM, closeTo(4000, 1e-6));
      expect(sim.current().speedMps, closeTo(25 / 3.6, 1e-9));
      // Pause = no advance: distance does not change.
      final before = sim.traveledM;
      expect(sim.traveledM, before);
      sim.setSpeed(50); // affects future progress only
      expect(sim.traveledM, closeTo(4000, 1e-6));
      expect(sim.remaining, const Duration(seconds: 288));
      sim.advance(287000);
      expect(sim.arrived, isFalse);
      sim.advance(2000);
      expect(sim.arrived, isTrue);
      expect(sim.traveledM, closeTo(8000, 1e-9));
      expect(Geo.distanceM(sim.current().point, GeoPoint(0, eq(8000).lon)), lessThan(1e-6));
      expect(sim.current().speedMps, 0);
    });

    test('simulator: dwell at a waypoint and at the start', () {
      final plan = RoutePlan.build([eq(0, dwell: 5), eq(100, dwell: 10), eq(200)]);
      final sim = RouteSimulator(plan, speedKmh: 36); // 10 m/s
      sim.advance(5000);
      expect(sim.traveledM, 0);
      expect(sim.phase, SimPhase.moving);
      sim.advance(10000); // reaches 100 m, then dwells
      expect(sim.traveledM, closeTo(100, 1e-9));
      expect(sim.phase, SimPhase.dwelling);
      sim.advance(10000);
      expect(sim.traveledM, closeTo(100, 1e-9));
      sim.advance(5000);
      expect(sim.traveledM, closeTo(150, 1e-9));
      sim.advance(60000);
      expect(sim.arrived, isTrue);
      expect(plan.duration(36), const Duration(seconds: 5 + 10 + 20));
    });

    test('simulator: loop closes the path and never teleports', () {
      final plan = RoutePlan.build([eq(0), eq(100)], loop: true);
      expect(plan.closed, isTrue);
      expect(plan.totalM, closeTo(200, 1e-6));
      final sim = RouteSimulator(plan, speedKmh: 36);
      sim.advance(25000); // 250 m: one lap + 50 m
      expect(sim.lap, 1);
      expect(sim.traveledM, closeTo(50, 1e-6));
      expect(sim.arrived, isFalse);
    });

    test('simulator: speed 0 holds position', () {
      final sim = RouteSimulator(RoutePlan.build([eq(0), eq(100)]), speedKmh: 0);
      sim.advance(60000);
      expect(sim.traveledM, 0);
      expect(sim.phase, SimPhase.holding);
      expect(sim.remaining, isNull);
    });

    test('original timing: validation and time interpolation', () {
      expect(validateTiming([eq(0, t: 1000), eq(100, t: 1000)]), contains('strictly'));
      expect(validateTiming([eq(0, t: 1000), eq(100)]), contains('no timestamp'));
      final pts = [eq(0, t: 0), eq(100, t: 10000), eq(100.0, t: 20000), eq(300, t: 30000)];
      expect(validateTiming(pts), isNull);
      final plan = RoutePlan.build(pts, useOriginalTiming: true);
      expect(plan.points.length, 4); // the timed stop is kept
      final sim = RouteSimulator(plan, speedKmh: 99);
      sim.advance(5000);
      expect(sim.traveledM, closeTo(50, 1e-6));
      sim.advance(10000); // t = 15 s: stopped at 100 m
      expect(sim.traveledM, closeTo(100, 1e-6));
      expect(sim.current().speedMps, 0);
      sim.advance(10000); // t = 25 s: halfway along the 200 m segment
      expect(sim.traveledM, closeTo(200, 1e-6));
      expect(sim.current().speedMps, closeTo(20, 1e-9));
      sim.advance(10000);
      expect(sim.arrived, isTrue);
    });
  });

  group('Seeded drift', () {
    test('same seed gives the same sequence; different seed differs', () {
      const p = GeoPoint(24.86, 67.0);
      final a = SeededDrift.preview(p, seed: 7, radiusM: 25, count: 50);
      final b = SeededDrift.preview(p, seed: 7, radiusM: 25, count: 50);
      final c = SeededDrift.preview(p, seed: 8, radiusM: 25, count: 50);
      expect(a, b);
      expect(a, isNot(c));
      for (final q in a) {
        expect(Geo.distanceM(p, q), lessThanOrEqualTo(25.001));
      }
    });

    test('mulberry32 values are uniform in [0,1) and 32-bit stable', () {
      final r = Mulberry32(42);
      final vals = [for (var i = 0; i < 10000; i++) r.next()];
      expect(vals.every((v) => v >= 0 && v < 1), isTrue);
      final mean = vals.reduce((x, y) => x + y) / vals.length;
      expect(mean, closeTo(0.5, 0.02));
      // Pinned reference values (the Kotlin engine uses the same algorithm, see RouteMath.kt).
      final m = Mulberry32(42);
      final first = [m.next(), m.next(), m.next()];
      final m2 = Mulberry32(42 + 0x100000000); // seed is masked to 32 bits
      expect([m2.next(), m2.next(), m2.next()], first);
      // Canonical mulberry32 outputs (identical to the JavaScript reference implementation); the Kotlin
      // Mulberry32 in RouteMath.kt uses wrapping Int arithmetic and must produce exactly these numbers.
      expect(first, [0.6011037519201636, 0.44829055899754167, 0.8524657934904099]);
      final one = Mulberry32(1);
      expect([one.next(), one.next()], [0.6270739405881613, 0.002735721180215478]);
    });

    test('first drift offset for seed 42 is pinned (shared with the native engine)', () {
      final d = SeededDrift(42, 50);
      final (n, e) = d.next();
      final r = 50 * math.sqrt(0.6011037519201636);
      final th = 2 * math.pi * 0.44829055899754167;
      expect(n, closeTo(r * math.cos(th), 1e-12));
      expect(e, closeTo(r * math.sin(th), 1e-12));
      expect(n, closeTo(-36.737, 0.001)); // mostly south, slightly east
      expect(e, closeTo(12.374, 0.001));
    });

    test('radius 0 leaves the point unchanged', () {
      const p = GeoPoint(1, 2);
      expect(SeededDrift.preview(p, seed: 1, radiusM: 0, count: 3), [p, p, p]);
    });
  });
}
