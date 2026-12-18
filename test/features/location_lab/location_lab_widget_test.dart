import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import 'package:devfriend/routes/navigation.dart';
import 'package:devfriend/routes/app_pages.dart';
import 'package:devfriend/app/service/service_handler/settings_store.dart';
import 'package:devfriend/domain/platform/capability.dart';
import 'package:devfriend/domain/platform/contracts/location_engine.dart';
import 'package:devfriend/app/service/getx_service/session_manager.dart';
import 'package:devfriend/data/repositories/location_lab/location_models.dart';
import 'package:devfriend/data/repositories/location_lab/location_prefs.dart';
import 'package:devfriend/data/repositories/location_lab/location_repository.dart';
import 'package:devfriend/domain/location_lab/geo.dart';
import 'package:devfriend/data/services/location_lab/actual_location.dart';
import 'package:devfriend/data/services/location_lab/location_session.dart';

import '../../helpers/fake_engines.dart';
import '../../helpers/test_app.dart';

/// Device-location fake: never touches geolocator / permission_handler.
class FakeActualLocation implements ActualLocationSource {
  ActualLocStatus st = ActualLocStatus.ready;
  final ctrl = StreamController<ActualFix>.broadcast();

  @override
  Future<ActualLocStatus> status() async => st;
  @override
  Future<ActualLocStatus> request() async => st;
  @override
  Future<ActualFix?> current() async => ActualFix(point: const GeoPoint(1, 2), accuracyM: 5, time: DateTime.utc(2024));
  @override
  Stream<ActualFix> watch() => ctrl.stream;
  @override
  Future<bool> openAppSettings() async => true;
  @override
  Future<bool> openLocationSettings() async => true;
  @override
  Future<bool> requestNotifications() async => true;
}

Future<void> _open(WidgetTester tester, String route) async {
  Get.toNamed<void>(route);
  await tester.pumpAndSettle();
}

Future<void> _tapVisible(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

Future<void> _finish(WidgetTester tester, TestEnv env) async {
  try {
    Get.until((r) => r.isFirst);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  } catch (_) {
    // the test already failed; still dispose below
  }
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 2));
  await tester.runAsync(env.dispose);
}

void _locTest(String name, Future<void> Function(WidgetTester tester, FakeEngines engines) body, {void Function(FakeEngines e)? setup}) {
  testWidgets(name, (tester) async {
    final engines = FakeEngines();
    setup?.call(engines);
    final env = await pumpApp(tester, engines: engines);
    Get.delete<ActualLocationSource>(force: true);
    Get.put<ActualLocationSource>(FakeActualLocation(), permanent: true);
    try {
      await body(tester, engines);
    } finally {
      await _finish(tester, env);
    }
  });
}

/// Types coordinates into the LOC-S01 entry field and applies them.
Future<void> _typeCoords(WidgetTester tester, String text) async {
  await tester.ensureVisible(find.byKey(const Key('loc.coords')));
  await tester.enterText(find.byKey(const Key('loc.coords')), text);
  await tester.testTextInput.receiveAction(TextInputAction.done); // onSubmitted == the check button
  await tester.pumpAndSettle();
}

void main() {
  _locTest('setup required: Start opens the setup guide and never starts the engine', (tester, engines) async {
    await _open(tester, PageNames.location);
    expect(find.textContaining('Setup required'), findsWidgets);
    await _typeCoords(tester, '24.8607, 67.0011');
    await tester.tap(find.text('Start mock location'));
    await tester.pumpAndSettle();
    expect(engines.location.lastFix, isNull);
    expect(find.text('Mock location setup'), findsWidgets);
    expect(find.text('Open developer options'), findsWidgets);
    expect(find.textContaining('Select DevFriend as mock location app'), findsOneWidget);
    expect(SessionManager.to.isActive(SessionType.location), isFalse);
  }, setup: (e) {
    e.location.cap = const Capability(CapabilityStatus.setupRequired,
        reason: 'Developer options are off. Enable them, then choose DevFriend under "Select mock location app".', action: 'Open developer options');
  });

  _locTest('static: coordinate validation, start, running state from the engine, stop', (tester, engines) async {
    await _open(tester, PageNames.location);
    await tester.tap(find.text('Static'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.byKey(const Key('loc.coords.apply')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('loc.coords')), '95, 10');
    await tester.tap(find.byKey(const Key('loc.coords.apply')));
    await tester.pumpAndSettle();
    expect(find.text('Latitude must be between -90 and 90'), findsOneWidget);
    await _typeCoords(tester, 'NaN, 1');
    expect(find.text('Unrecognised coordinate format'), findsOneWidget); // NaN is never accepted as a number
    await _typeCoords(tester, '24°51\'38.52"N 67°0\'3.96"E');
    expect(find.text('24.860700, 67.001100'), findsOneWidget);
    expect(engines.location.lastFix, isNull, reason: 'choosing a point does not start anything');

    await tester.tap(find.text('Start mock location'));
    await tester.pumpAndSettle();
    final fix = engines.location.lastFix!;
    expect(fix.lat, closeTo(24.8607, 1e-6));
    expect(fix.lon, closeTo(67.0011, 1e-6));
    expect(fix.accuracyM, 10);
    expect(find.text('Running · static'), findsOneWidget);
    expect(SessionManager.to.sessions[SessionType.location]!.state, SessionState.running);

    // A new draft while running needs Apply.
    await _typeCoords(tester, '25, 67');
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();
    expect(engines.location.lastFix!.lat, 25);

    await tester.tap(find.text('Stop'));
    await tester.pumpAndSettle();
    expect(engines.location.state.state, MockState.idle);
    expect(find.text('Start mock location'), findsOneWidget);
    expect(SessionManager.to.isActive(SessionType.location), isFalse);
  });

  _locTest('route: start, pause/resume, arrived hold, stop', (tester, engines) async {
    await LocationPrefs.to.saveRoute(
      points: const [RoutePoint(0, 0), RoutePoint(0, 0.01, dwellSec: 5), RoutePoint(0.01, 0.01)],
      settings: const PlaybackSettings(speedKmh: 40, intervalSec: 2),
      source: RouteSource.manual,
    );
    await _open(tester, PageNames.locRoute);
    expect(find.textContaining('not a road route'), findsOneWidget);
    await tester.tap(find.text('Start route'));
    await tester.pumpAndSettle();
    final pb = engines.location.lastRoute!;
    expect(pb.points, hasLength(3));
    expect(pb.speedKmh, 40);
    expect(pb.intervalSec, 2);
    expect(pb.loop, isFalse);
    expect(find.text('Route playback'), findsWidgets);

    await tester.tap(find.text('Pause'));
    await tester.pumpAndSettle();
    expect(engines.location.state.state, MockState.paused);
    expect(find.text('Paused · holding position'), findsOneWidget);
    expect(SessionManager.to.sessions[SessionType.location]!.state, SessionState.paused);
    await tester.tap(find.text('Resume'));
    await tester.pumpAndSettle();
    expect(engines.location.state.state, MockState.moving);

    engines.location.emit(MockSessionEvent(
      state: MockState.arrived,
      sessionId: 'l2',
      traveledM: 2224,
      totalM: 2224,
      speedKmh: 40,
      position: const MockFix(lat: 0.01, lon: 0.01),
      startedAtMs: DateTime.now().millisecondsSinceEpoch,
    ));
    await tester.pumpAndSettle();
    expect(find.text('Arrived - holding location'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(find.ancestor(of: find.text('Pause'), matching: find.byWidgetPredicate((w) => w is OutlinedButton))).onPressed, isNull);

    await tester.tap(find.text('Stop'));
    await tester.pumpAndSettle();
    expect(engines.location.state.state, MockState.idle);
    expect(find.text('Start route'), findsOneWidget);
  });

  _locTest('interrupted native state is reconciled and shown, never as Running', (tester, engines) async {
    await _open(tester, PageNames.location);
    expect(find.text('Mock location: Interrupted'), findsOneWidget);
    expect(find.textContaining('no longer the selected mock location app'), findsOneWidget);
    expect(find.textContaining('Running'), findsNothing);
    expect(SessionManager.to.sessions[SessionType.location]!.state, SessionState.interrupted);

    engines.location.cap = Capability.available; // the engine cleans up on stop
    await _tapVisible(tester, find.text('Clean up & dismiss'));
    expect(find.text('Mock location: Interrupted'), findsNothing);
    expect(SessionManager.to.isActive(SessionType.location), isFalse);
    expect(LocationSessionService.to.capability.value?.status, CapabilityStatus.available);
  }, setup: (e) {
    e.location.state = const MockSessionEvent(state: MockState.interrupted, sessionId: 'old', error: 'MOCK_NOT_ALLOWED', startedAtMs: 1);
    e.location.cap = const Capability(CapabilityStatus.interrupted, reason: 'The last mock session was interrupted (MOCK_NOT_ALLOWED).');
  });

  _locTest('not supported (iOS): honest state, preview and export remain', (tester, engines) async {
    await _open(tester, PageNames.location);
    expect(find.text('Mock location: Not supported'), findsOneWidget);
    final start = find.ancestor(of: find.text('Mock GPS not supported'), matching: find.byWidgetPredicate((w) => w is ButtonStyleButton));
    expect(tester.widget<ButtonStyleButton>(start).onPressed, isNull);

    await LocationPrefs.to.saveRoute(points: const [RoutePoint(0, 0), RoutePoint(0, 0.01)], settings: const PlaybackSettings(), source: RouteSource.manual);
    await _open(tester, PageNames.locRoute);
    expect(find.text('Start route'), findsNothing);
    expect(find.text('Preview'), findsOneWidget);
    expect(find.textContaining('Preview mode only'), findsOneWidget);
    await tester.tap(find.text('Preview'));
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Preview only: DevFriend is not changing the device location.'), findsOneWidget);
    expect(engines.location.lastRoute, isNull);
    await tester.tap(find.text('Stop preview'));
    await tester.pumpAndSettle();

    await _open(tester, PageNames.locSetup);
    expect(find.textContaining('Simulate Location'), findsOneWidget);
  }, setup: (e) {
    e.location.cap = const Capability(CapabilityStatus.notSupported, reason: 'iOS does not allow apps to change the system location.');
  });

  _locTest('saved places are searchable and open the static mode', (tester, engines) async {
    await LocationRepository.to.savePlace(label: 'Office Gate', point: const GeoPoint(24.8607, 67.0011), accuracyM: 15);
    final provider = SearchService.to.providers.firstWhere((p) => p.label == 'Places & routes');
    final hits = await provider.search('office');
    expect(hits.single.title, 'Office Gate');
    hits.single.onOpen();
    await tester.pumpAndSettle();
    expect(find.text('24.860700, 67.001100'), findsOneWidget);
    await _open(tester, PageNames.locSaved);
    expect(find.text('Office Gate'), findsOneWidget);
  });

  _locTest('every Location Lab screen fits 320 px at 200% text, light and dark', (tester, engines) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await LocationPrefs.to.saveRoute(points: const [RoutePoint(0, 0), RoutePoint(0, 0.01, dwellSec: 30), RoutePoint(0.01, 0.01)], settings: const PlaybackSettings(), source: RouteSource.manual);
    await LocationRepository.to.savePlace(label: 'A place with a fairly long name for wrapping', point: const GeoPoint(-33.8688, 151.2093));
    for (final theme in ['light', 'dark']) {
      await SettingsStore.to.themeMode.save(theme);
      await tester.pumpAndSettle();
      for (final r in [PageNames.location, PageNames.locRoute, PageNames.locGeofence, PageNames.locSaved, PageNames.locPicker, PageNames.locSetup]) {
        await _open(tester, r);
        expect(tester.takeException(), isNull, reason: '$r ($theme)');
      }
      Get.until((r) => r.isFirst);
      await tester.pumpAndSettle();
    }
    // Running static session card and route playback card.
    await _open(tester, PageNames.location);
    await _typeCoords(tester, '24.8607, 67.0011');
    await tester.tap(find.text('Start mock location'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Stop'));
    await tester.pumpAndSettle();
    await _open(tester, PageNames.locRoute);
    await tester.tap(find.text('Start route'));
    await tester.pumpAndSettle();
    engines.location.emit(const MockSessionEvent(state: MockState.moving, sessionId: 'l2', traveledM: 500, totalM: 2224, speedKmh: 25, position: MockFix(lat: 0, lon: 0.004, bearingDeg: 90, speedMps: 6.9), observedIntervalMs: 1000, updatesSent: 12, elapsedMs: 72000));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.textContaining('22.5%'), findsOneWidget);
  });
}
