import 'package:devfriend/routes/app_pages.dart';
import 'package:devfriend/app/service/service_handler/settings_store.dart';
import 'package:devfriend/domain/platform/capability.dart';
import 'package:devfriend/domain/platform/contracts/network_engine.dart';
import 'package:devfriend/app/service/getx_service/session_manager.dart';
import 'package:devfriend/app/service/getx_service/hive_service.dart';
import 'package:devfriend/data/repositories/network_lab/net_repositories.dart';
import 'package:devfriend/domain/network_lab/net_draft.dart';
import 'package:devfriend/domain/network_lab/speed_endpoints.dart';
import 'package:devfriend/data/services/network_lab/network_lab_service.dart';
import 'package:devfriend/data/services/network_lab/network_session_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import '../../helpers/fake_engines.dart';
import '../../helpers/test_app.dart';

Future<void> _open(WidgetTester tester, String route) async {
  Get.toNamed<void>(route);
  await tester.pumpAndSettle();
}

/// Scrolls [f] into view (above the bottom action bar) and taps it.
Future<void> _tapVisible(WidgetTester tester, Finder f) async {
  ScaffoldMessenger.of(tester.element(f)).clearSnackBars(); // a toast may cover the bottom of the list
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
}

/// Draft with one selected app (the default scope requires at least one).
Future<void> _selectTargetApp(WidgetTester tester) async {
  await _open(tester, PageNames.netScope);
  await tester.tap(find.byKey(const ValueKey('app-com.example.target')));
  await tester.pumpAndSettle();
  expect(NetworkLabService.to.draft.value.packages, ['com.example.target']);
  Get.back<void>();
  await tester.pumpAndSettle();
}

Future<void> _finish(WidgetTester tester, TestEnv env) async {
  // Leave the app so GetX disposes screen controllers (and their timers), then flush debounced saves.
  try {
    Get.until((r) => r.isFirst);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
  } catch (_) {
    // the test already failed; still dispose below so later tests start clean
  }
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 2));
  await tester.runAsync(env.dispose);
}

/// Boots the app with fresh fakes and always disposes it, even when the body fails.
void _netTest(String name, Future<void> Function(WidgetTester tester, FakeEngines engines) body) {
  testWidgets(name, (tester) async {
    final engines = FakeEngines();
    final env = await pumpApp(tester, engines: engines);
    try {
      await body(tester, engines);
    } finally {
      await _finish(tester, env);
    }
  });
}

void main() {
  _netTest('start → live session → stop, and navigating away does not stop it', (tester, engines) async {
    await _open(tester, PageNames.network);
    await _selectTargetApp(tester);

    await tester.tap(find.text('Slow'));
    await tester.pumpAndSettle();
    expect(engines.network.lastConfig, isNull, reason: 'a preset edits the draft only');

    await tester.tap(find.byKey(const ValueKey('net-start')));
    await tester.pumpAndSettle();
    final cfg = engines.network.lastConfig!;
    expect([cfg.downKbps, cfg.upKbps, cfg.latencyMs, cfg.lossPercent], [1500, 500, 150, 1.0]);
    expect(cfg.packages, ['com.example.target']);
    expect(find.text('Network session'), findsOneWidget);
    expect(find.text('Running'), findsOneWidget);
    expect(find.text('Slow network'), findsOneWidget);
    final info = SessionManager.to.sessions[SessionType.network]!;
    expect(info.state, SessionState.running);
    expect(info.summary, 'Slow · 1.5/0.5 Mbps · +150 ms · 1 app');

    // Observed values come from engine events, separate from targets.
    engines.network.emit(NetworkSessionEvent(state: NetworkEngineState.running, sessionId: 's1', config: cfg, startedAtMs: engines.network.state.startedAtMs, observedDownKbps: 1420, bytesDown: 2500000, packetsDropped: 7));
    await tester.pump(); // delivers the broadcast event (async stream)
    await tester.pump(); // rebuilds the Obx that observes it
    expect(find.text('1.42 Mbps', findRichText: true), findsOneWidget, reason: 'observed rate from the engine event (DfStatTile renders value + unit as one rich text)');
    expect(find.text('7', findRichText: true), findsOneWidget);

    // Leaving the screen keeps the session.
    Get.back<void>();
    await tester.pumpAndSettle();
    expect(SessionManager.to.isActive(SessionType.network), isTrue);
    expect(find.text('View session'), findsWidgets);

    await _open(tester, PageNames.netSession);
    await tester.tap(find.byKey(const ValueKey('net-stop')));
    await tester.pumpAndSettle();
    expect(engines.network.state.state, NetworkEngineState.idle);
    expect(SessionManager.to.isActive(SessionType.network), isFalse);
    expect(find.text('No simulation running'), findsOneWidget);
  });

  _netTest('VPN consent denied: honest message, no session, engine not started', (tester, engines) async {
    engines.network.consent = false;
    await _open(tester, PageNames.network);
    await _selectTargetApp(tester);
    await tester.tap(find.byKey(const ValueKey('net-start')));
    await tester.pumpAndSettle();
    expect(find.textContaining('VPN permission was not granted'), findsOneWidget);
    expect(engines.network.lastConfig, isNull);
    expect(SessionManager.to.isActive(SessionType.network), isFalse);
  });

  _netTest('engine start error (existing VPN conflict) is shown, never Running', (tester, engines) async {
    engines.network.startResult = const Err('Another VPN owns the interface', code: 'VPN_CONFLICT');
    await _open(tester, PageNames.network);
    await _selectTargetApp(tester);
    await tester.tap(find.byKey(const ValueKey('net-start')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Another VPN is active'), findsOneWidget);
    expect(SessionManager.to.isActive(SessionType.network), isFalse);
  });

  _netTest('start without a selected app is blocked with a reason', (tester, engines) async {
    await _open(tester, PageNames.network);
    await tester.tap(find.byKey(const ValueKey('net-start')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Select at least one target app'), findsOneWidget);
    expect(engines.network.lastConfig, isNull);
  });

  _netTest('unsupported capabilities are disabled with the engine reason', (tester, engines) async {
    engines.network.supportValue = const NetworkEngineSupport(
      vpn: Capability.available,
      offline: Capability.available,
      shaping: Capability.available,
      latencyLossJitter: Capability(CapabilityStatus.notSupported, reason: 'Delay queue unavailable on this engine build.'),
      domainBlocking: Capability(CapabilityStatus.limited, reason: 'Encrypted DNS cannot be matched.'),
      dnsFailure: Capability.available,
      intermittent: Capability.available,
    );
    await _open(tester, PageNames.network);
    await _open(tester, PageNames.netAdvanced);
    expect(find.text('Delay queue unavailable on this engine build.'), findsOneWidget);
    expect(find.text('Encrypted DNS cannot be matched.'), findsOneWidget);
    expect(find.text('Not supported'), findsOneWidget);
    expect(find.text('Limited'), findsOneWidget);

    final latency = find.byKey(const ValueKey('latency'));
    await tester.ensureVisible(latency);
    await tester.pumpAndSettle();
    await tester.drag(find.descendant(of: latency, matching: find.byType(Slider)), const Offset(200, 0), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(NetworkLabService.to.draft.value.latencyMs, 0, reason: 'disabled control must not change the draft');

    // Slow uses latency/loss, so Start is refused with the reason (never sent to the engine).
    Get.back<void>();
    await tester.pumpAndSettle();
    await _selectTargetApp(tester);
    await tester.tap(find.text('Slow'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('net-start')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Delay queue unavailable'), findsWidgets);
    expect(engines.network.lastConfig, isNull);
  });

  _netTest('iOS-style unsupported engine: Start disabled, Not supported shown, profiles still work', (tester, engines) async {
    engines.network.supportValue = NetworkEngineSupport.unsupported;
    await _open(tester, PageNames.network);
    expect(find.textContaining('Network simulation: Not supported'), findsOneWidget);
    expect(find.textContaining('Android only'), findsOneWidget);
    final start = tester.widget<FilledButton>(find.ancestor(of: find.text('Start simulation'), matching: find.byWidgetPredicate((w) => w is FilledButton)));
    expect(start.onPressed, isNull);
  });

  _netTest('reconcile shows Interrupted when a started session is no longer running', (tester, engines) async {
    await tester.runAsync(() async {
      final prefs = await NetPrefs.open();
      await prefs.saveSessionMarker({'startedAt': DateTime.now().toUtc().toIso8601String(), 'summary': 'Slow · 1.5/0.5 Mbps · 1 app'});
    });
    // Engine reports idle (process was killed / VPN revoked while DevFriend was away).
    await NetworkSessionController.to.reconcile();
    await tester.pump();
    final info = SessionManager.to.sessions[SessionType.network]!;
    expect(info.state, SessionState.interrupted);
    expect(info.summary, 'Slow · 1.5/0.5 Mbps · 1 app');

    await _open(tester, PageNames.netSession);
    expect(find.textContaining('Interrupted'), findsWidgets);
    expect(find.text('Running'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('net-stop'))); // "Clean up"
    await tester.pumpAndSettle();
    expect(SessionManager.to.isActive(SessionType.network), isFalse);

    // An engine-reported interruption (VPN revoked) is shown with a human reason.
    engines.network.emit(const NetworkSessionEvent(state: NetworkEngineState.interrupted, error: 'VPN_REVOKED: another VPN started'));
    await tester.pumpAndSettle();
    expect(find.textContaining('VPN permission was revoked'), findsOneWidget);
    expect(SessionManager.to.sessions[SessionType.network]!.state, SessionState.interrupted);
  });

  _netTest('profile CRUD round-trip; loading a profile never starts a session', (tester, engines) async {
    await _open(tester, PageNames.network);
    await tester.tap(find.text('Very slow'));
    await tester.pumpAndSettle();
    await _open(tester, PageNames.netProfiles);
    expect(find.text('No saved profiles'), findsOneWidget);

    // Create
    await tester.tap(find.byKey(const ValueKey('profile-new')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('profile-name')), '');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Enter a profile name'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('profile-name')), 'Train commute');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Train commute'), findsOneWidget);

    // Stored record follows the backup convention.
    final box = HiveService.to.openedBox(Boxes.networkProfiles);
    final key = box.keys.single as String;
    final rec = box.get(key) as Map;
    expect(rec['id'], key);
    expect(rec['schema'], 1);
    expect(DateTime.parse(rec['createdAt'] as String).isUtc, isTrue);
    expect((rec['draft'] as Map)['latencyMs'], 400);

    // Duplicate
    await _tapVisible(tester, find.byTooltip('Profile actions for Train commute'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Duplicate'));
    await tester.pumpAndSettle();
    expect(find.text('Train commute copy'), findsOneWidget);

    // Rename
    await _tapVisible(tester, find.byTooltip('Profile actions for Train commute copy'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('profile-name')), 'Basement');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Basement'), findsOneWidget);

    // Delete (confirmed)
    await _tapVisible(tester, find.byTooltip('Profile actions for Basement'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Basement'), findsNothing);
    expect(box.length, 1);

    // Use: draft changes, nothing starts.
    NetworkLabService.to.setDraft(NetworkLabService.to.draft.value.withPreset(NetPreset.normal));
    await _tapVisible(tester, find.byTooltip('Profile actions for Train commute'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Use profile (does not start)'));
    await tester.pumpAndSettle();
    expect(NetworkLabService.to.draft.value.latencyMs, 400);
    expect(NetworkLabService.to.draft.value.label, 'Train commute');
    expect(engines.network.lastConfig, isNull);
    expect(SessionManager.to.isActive(SessionType.network), isFalse);
  });

  _netTest('speed test: first run shows the setup card; choosing Cloudflare only saves settings', (tester, engines) async {
    await _open(tester, PageNames.netSpeedTest);
    expect(find.text('Choose a speed-test endpoint'), findsOneWidget);
    expect(find.textContaining('external third-party service'), findsOneWidget);
    expect(find.byKey(const ValueKey('speed-run')), findsNothing);

    // Custom URL validation
    await tester.enterText(find.byKey(const ValueKey('custom-down')), 'http://example.com/file');
    await tester.ensureVisible(find.text('Save custom endpoints'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save custom endpoints'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Use https://'), findsOneWidget);
    expect(SettingsStore.to.speedTestDownloadUrl.value, '');

    await tester.ensureVisible(find.byKey(const ValueKey('use-cloudflare')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('use-cloudflare')));
    await tester.pumpAndSettle();
    expect(SettingsStore.to.speedTestDownloadUrl.value, SpeedTestProvider.cloudflareDownload);
    expect(SettingsStore.to.speedTestUploadUrl.value, SpeedTestProvider.cloudflareUpload);
    expect(find.text('Cloudflare speed test (speed.cloudflare.com)'), findsOneWidget);
    expect(find.byKey(const ValueKey('speed-run')), findsOneWidget);
    expect(NetworkLabService.to.history, isEmpty, reason: 'no test runs without the user pressing Run');
  });

  _netTest('main screen fits 320 px at 200% text scale', (tester, engines) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final r in [PageNames.network, PageNames.netAdvanced, PageNames.netMonitor, PageNames.netScope, PageNames.netProfiles, PageNames.netSpeedTest, PageNames.netSession]) {
      await _open(tester, r);
      expect(tester.takeException(), isNull, reason: r);
    }
    // Advanced with every section expanded (percentage mode, intermittent, rules).
    final svc = NetworkLabService.to;
    svc.setDraft(svc.draft.value.copyWith(bandwidthMode: BandwidthMode.percentage, downPercent: () => 25, upPercent: () => 50, intermittentEnabled: true, repeat: () => 3, rulesText: 'bad/rule\nexample.com'));
    await _open(tester, PageNames.netAdvanced);
    expect(tester.takeException(), isNull, reason: 'advanced, expanded');
    // Running session screen with an intermittent config.
    final cfg = svc.draft.value.copyWith(rulesText: 'example.com', bandwidthMode: BandwidthMode.absolute, downKbps: () => 256, upKbps: () => 128).withScope(packages: ['com.example.target']).toConfig(null);
    engines.network.emit(NetworkSessionEvent(state: NetworkEngineState.running, config: cfg, startedAtMs: 0, phase: 'blocked', phaseRemainingSec: 12, cycle: 2, observedDownKbps: 250, observedUpKbps: 1200, bytesDown: 123456789, bytesUp: 4567, packetsDropped: 12345));
    await _open(tester, PageNames.netSession);
    expect(tester.takeException(), isNull, reason: 'running session');
  });
}
