import '../capability.dart';

/// Contract between Location Lab (Dart) and the Android mock-location service (Kotlin).
/// Channel: MethodChannel `devfriend/location`, EventChannel `devfriend/location/events`.
///
/// Dart owns planning (route building, geodesic math, GPX/KML, geofence); the native foreground
/// service owns playback so it continues with the screen locked (spec §5, §7.4).

class MockFix {
  const MockFix({required this.lat, required this.lon, this.accuracyM = 10, this.altitudeM, this.bearingDeg, this.speedMps});
  final double lat;
  final double lon;
  final double accuracyM; // 1-1000
  final double? altitudeM;
  final double? bearingDeg;
  final double? speedMps;

  Map<String, dynamic> toMap() => {'lat': lat, 'lon': lon, 'accuracyM': accuracyM, 'altitudeM': altitudeM, 'bearingDeg': bearingDeg, 'speedMps': speedMps};
  factory MockFix.fromMap(Map m) => MockFix(
        lat: (m['lat'] as num).toDouble(),
        lon: (m['lon'] as num).toDouble(),
        accuracyM: (m['accuracyM'] as num? ?? 10).toDouble(),
        altitudeM: (m['altitudeM'] as num?)?.toDouble(),
        bearingDeg: (m['bearingDeg'] as num?)?.toDouble(),
        speedMps: (m['speedMps'] as num?)?.toDouble(),
      );
}

class RoutePoint {
  const RoutePoint(this.lat, this.lon, {this.dwellSec = 0, this.altitudeM, this.timeMs});
  final double lat;
  final double lon;
  final int dwellSec; // stop at this point (0-600)
  final double? altitudeM;
  final int? timeMs; // original track time (epoch ms) when "use original timing"

  Map<String, dynamic> toMap() => {'lat': lat, 'lon': lon, 'dwellSec': dwellSec, 'altitudeM': altitudeM, 'timeMs': timeMs};
  factory RoutePoint.fromMap(Map m) => RoutePoint((m['lat'] as num).toDouble(), (m['lon'] as num).toDouble(),
      dwellSec: m['dwellSec'] as int? ?? 0, altitudeM: (m['altitudeM'] as num?)?.toDouble(), timeMs: m['timeMs'] as int?);
}

class RoutePlayback {
  const RoutePlayback({
    required this.points,
    required this.speedKmh,
    this.intervalSec = 1,
    this.loop = false,
    this.accuracyM = 10,
    this.restoreOnArrival = false,
    this.useOriginalTiming = false,
    this.driftRadiusM = 0,
    this.driftSeed = 42,
  });
  final List<RoutePoint> points;
  final double speedKmh; // 0-150; 0 = stationary hold
  final int intervalSec; // 1-60
  final bool loop;
  final double accuracyM;
  final bool restoreOnArrival; // stop mock at arrival instead of holding final position
  final bool useOriginalTiming;
  final double driftRadiusM; // 0-100, seeded drift
  final int driftSeed;

  Map<String, dynamic> toMap() => {
        'points': points.map((p) => p.toMap()).toList(),
        'speedKmh': speedKmh,
        'intervalSec': intervalSec,
        'loop': loop,
        'accuracyM': accuracyM,
        'restoreOnArrival': restoreOnArrival,
        'useOriginalTiming': useOriginalTiming,
        'driftRadiusM': driftRadiusM,
        'driftSeed': driftSeed,
      };
}

enum MockState { idle, starting, staticRunning, moving, dwelling, paused, feedPaused, arrived, stopping, interrupted, error }

class MockSessionEvent {
  const MockSessionEvent({
    required this.state,
    this.sessionId,
    this.position,
    this.traveledM,
    this.totalM,
    this.elapsedMs,
    this.speedKmh,
    this.waypointIndex,
    this.observedIntervalMs,
    this.updatesSent = 0,
    this.error,
    this.startedAtMs,
  });

  final MockState state;
  final String? sessionId;
  final MockFix? position; // last published mock fix
  final double? traveledM;
  final double? totalM;
  final int? elapsedMs; // monotonic movement time
  final double? speedKmh;
  final int? waypointIndex;
  final int? observedIntervalMs;
  final int updatesSent;
  final String? error; // MOCK_NOT_ALLOWED, PERMISSION_REVOKED, ...
  final int? startedAtMs;

  factory MockSessionEvent.fromMap(Map m) => MockSessionEvent(
        state: MockState.values.byName(m['state'] as String),
        sessionId: m['sessionId'] as String?,
        position: m['position'] == null ? null : MockFix.fromMap(m['position'] as Map),
        traveledM: (m['traveledM'] as num?)?.toDouble(),
        totalM: (m['totalM'] as num?)?.toDouble(),
        elapsedMs: m['elapsedMs'] as int?,
        speedKmh: (m['speedKmh'] as num?)?.toDouble(),
        waypointIndex: m['waypointIndex'] as int?,
        observedIntervalMs: m['observedIntervalMs'] as int?,
        updatesSent: m['updatesSent'] as int? ?? 0,
        error: m['error'] as String?,
        startedAtMs: m['startedAtMs'] as int?,
      );

  static const idle = MockSessionEvent(state: MockState.idle);
}

abstract class LocationEngine {
  /// available | setupRequired (developer options / "Select mock location app" not set) | notSupported (iOS).
  Future<Capability> capability();

  Future<bool> openDeveloperOptions();

  Future<Result<void>> startStatic(MockFix fix, {int intervalSec = 1});

  /// Moves a static session to a new fix ("Apply").
  Future<Result<void>> updateStatic(MockFix fix);

  Future<Result<void>> startRoute(RoutePlayback playback);

  Future<void> pause();

  Future<void> resume();

  Future<void> setSpeed(double speedKmh);

  /// Pauses mock emissions for [seconds] ("Mock feed paused" – never claims real GPS is off).
  Future<void> pauseFeed(int seconds);

  /// Explicit jump of the mock position (LOC-09).
  Future<void> jumpTo(double lat, double lon);

  /// Idempotent. Removes DevFriend's test providers.
  Future<void> stop();

  Future<MockSessionEvent> currentState();

  Stream<MockSessionEvent> get events;
}
