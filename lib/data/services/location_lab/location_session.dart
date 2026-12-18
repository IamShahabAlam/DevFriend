import 'dart:async';

import 'package:get/get.dart';

import '../../../domain/platform/capability.dart';
import '../../../domain/platform/contracts/location_engine.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/service/getx_service/session_manager.dart';
import '../../../domain/location_lab/geo.dart';
import '../../../domain/location_lab/route_math.dart';

/// `Capability.action` values sent by the Kotlin engine (LocationBridge.kt) for setup steps.
class LocActions {
  LocActions._();
  static const devOptions = 'Open developer options';
  static const grantLocation = 'Grant location permission';
}

/// Human messages for native error codes in [MockSessionEvent.error] / [Err.code].
String mockErrorText(String? code) => switch (code) {
      null => 'The mock session stopped unexpectedly.',
      'MOCK_NOT_ALLOWED' => 'DevFriend is no longer the selected mock location app. Select it again in Developer options.',
      'PROCESS_ENDED' => 'The app process ended while mocking. DevFriend removed its test providers; start again when ready.',
      'PROVIDER_REMOVED' => 'A DevFriend test provider was removed by the system or another app.',
      'SERVICE_STOPPED' => 'Android stopped the mock-location service.',
      'LOCATION_PERMISSION' => 'Location permission is needed to run the mock-location service.',
      'FOREGROUND_NOT_ALLOWED' => 'Android did not allow the mock-location service to start. Open DevFriend and try again.',
      'INVALID_ARGS' => 'The mock settings were rejected as invalid.',
      'NOT_SUPPORTED' => 'Mock location is not supported on this platform.',
      'NOT_IMPLEMENTED' => 'Mock location is not available in this build.',
      _ => 'Mock location error ($code).',
    };

/// Owns the Location Lab's view of the native mock session. The native foreground service is
/// authoritative: this mirrors its events and reports them to [SessionManager]; it never reports
/// Running from persisted data.
class LocationSessionService extends GetxService implements SessionController {
  LocationSessionService(this.engine);

  static LocationSessionService get to => Get.find();

  final LocationEngine engine;
  final event = Rx<MockSessionEvent>(MockSessionEvent.idle);
  final capability = Rxn<Capability>();
  final notice = RxnString(); // one-shot info, e.g. "Arrived: mock stopped"
  final busy = false.obs;

  /// Route most recently started from this process (for map display); null after a process restart.
  final activeRoute = Rxn<RoutePlayback>();
  RoutePlan? activePlan;

  StreamSubscription<MockSessionEvent>? _sub;
  MockState _lastLive = MockState.idle;

  @override
  SessionType get type => SessionType.location;

  MockState get state => event.value.state;

  bool get isActive => !const {MockState.idle, MockState.error}.contains(state);

  bool get isInterrupted => state == MockState.interrupted || state == MockState.error;

  /// Static session (feed-paused static sessions have no traveled distance).
  bool get isStatic => state == MockState.staticRunning || (state == MockState.feedPaused && event.value.totalM == null);

  bool get isRoute => isActive && !isInterrupted && !isStatic && state != MockState.starting && state != MockState.stopping;

  void _ensureListening() {
    _sub ??= engine.events.listen(_onEvent, onError: (Object e) => Logger.logs('Location events error: $e'));
  }

  void _onEvent(MockSessionEvent e) {
    if (e.state == MockState.idle && _lastLive == MockState.arrived && activeRoute.value?.restoreOnArrival == true) {
      notice.value = 'Arrived: mock stopped and DevFriend test providers removed.';
    }
    if (e.state != MockState.stopping) _lastLive = e.state;
    event.value = e;
    if (e.state == MockState.idle) {
      activeRoute.value = null;
      activePlan = null;
    }
    _report(e);
  }

  void _report(MockSessionEvent e) {
    final mgr = SessionManager.to;
    if (e.state == MockState.idle) {
      mgr.clear(SessionType.location);
      return;
    }
    final st = switch (e.state) {
      MockState.starting => SessionState.starting,
      MockState.paused => SessionState.paused,
      MockState.stopping => SessionState.stopping,
      MockState.interrupted || MockState.error => SessionState.interrupted,
      _ => SessionState.running,
    };
    final pos = e.position == null ? '' : CoordinateParser.format(GeoPoint(e.position!.lat, e.position!.lon), precision: 5);
    final summary = switch (e.state) {
      MockState.staticRunning => 'Static · $pos · ±${e.position?.accuracyM.toStringAsFixed(0) ?? '?'} m',
      MockState.feedPaused => 'Mock feed paused (real GPS is not disabled)',
      MockState.arrived => 'Arrived - holding location · $pos',
      MockState.interrupted || MockState.error => 'Interrupted',
      _ => 'Route · ${e.speedKmh?.toStringAsFixed(0) ?? '?'} km/h · ${formatDistance(e.traveledM ?? 0)} of ${formatDistance(e.totalM ?? 0)}',
    };
    mgr.report(SessionInfo(
      type: SessionType.location,
      state: st,
      title: 'Mock location',
      summary: summary,
      startedAt: e.startedAtMs == null ? DateTime.now() : DateTime.fromMillisecondsSinceEpoch(e.startedAtMs!),
      error: st == SessionState.interrupted ? mockErrorText(e.error) : null,
    ));
  }

  Future<Capability> refreshCapability() async {
    try {
      final c = await engine.capability();
      capability.value = c;
      return c;
    } catch (e) {
      Logger.logs('Location capability failed: $e');
      const c = Capability(CapabilityStatus.notSupported, reason: 'Mock location status could not be read.');
      capability.value = c;
      return c;
    }
  }

  @override
  Future<void> reconcile() async {
    _ensureListening();
    try {
      _onEvent(await engine.currentState());
    } catch (e) {
      Logger.logs('Location reconcile failed: $e');
    }
    await refreshCapability();
  }

  Future<Result<void>> _start(Future<Result<void>> Function() call) async {
    _ensureListening();
    busy.value = true;
    try {
      final r = await call();
      await reconcile();
      return r;
    } catch (e) {
      Logger.logs('Mock start failed: $e');
      return Err('Could not start the mock location.', details: '$e');
    } finally {
      busy.value = false;
    }
  }

  Future<Result<void>> startStatic(MockFix fix, {required int intervalSec}) => _start(() {
        activeRoute.value = null;
        activePlan = null;
        return engine.startStatic(fix, intervalSec: intervalSec);
      });

  Future<Result<void>> updateStatic(MockFix fix) => _start(() => engine.updateStatic(fix));

  Future<Result<void>> startRoute(RoutePlayback playback) => _start(() async {
        final r = await engine.startRoute(playback);
        if (r is Ok) {
          activeRoute.value = playback;
          activePlan = RoutePlan.build(playback.points, loop: playback.loop, useOriginalTiming: playback.useOriginalTiming);
        }
        return r;
      });

  Future<void> _cmd(Future<void> Function() call, String what) async {
    try {
      await call();
      _onEvent(await engine.currentState());
    } catch (e) {
      Logger.logs('Mock $what failed: $e');
      rethrow;
    }
  }

  Future<void> pause() => _cmd(engine.pause, 'pause');
  Future<void> resume() => _cmd(engine.resume, 'resume');
  Future<void> setSpeed(double kmh) => _cmd(() => engine.setSpeed(kmh), 'setSpeed');
  Future<void> pauseFeed(int seconds) => _cmd(() => engine.pauseFeed(seconds), 'pauseFeed');
  Future<void> jumpTo(GeoPoint p) => _cmd(() => engine.jumpTo(p.lat, p.lon), 'jumpTo');

  /// Idempotent; also clears an Interrupted state.
  @override
  Future<void> stop() async {
    _ensureListening();
    busy.value = true;
    try {
      await engine.stop();
      _onEvent(await engine.currentState());
      await refreshCapability(); // an Interrupted capability clears once the engine has cleaned up
    } finally {
      busy.value = false;
    }
  }

  @override
  void onClose() {
    _sub?.cancel();
    super.onClose();
  }
}
