import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import 'package:devfriend/routes/app_pages.dart';
import 'package:devfriend/domain/platform/capability.dart';
import 'package:devfriend/domain/platform/contracts/inspector_engine.dart';
import 'package:devfriend/app/service/getx_service/session_manager.dart';
import 'package:devfriend/data/repositories/ui_inspector/ui_store.dart';

import '../../helpers/fake_engines.dart';
import '../../helpers/test_app.dart';

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<TestEnv> openRoute(WidgetTester tester, String route, {FakeEngines? engines, Object? arguments}) async {
  final env = await pumpApp(tester, engines: engines);
  Get.toNamed(route, arguments: arguments);
  await settle(tester);
  await tester.pumpAndSettle();
  return env;
}

void main() {
  group('Inspector home (UI-S01/S02)', () {
    testWidgets('shows the permission-needed state with a settings action', (tester) async {
      final fakes = FakeEngines();
      fakes.inspector.supportValue = const InspectorSupport(
        overlay: Capability(CapabilityStatus.setupRequired, reason: 'Allow "Display over other apps" for DevFriend.', action: 'Open settings'),
        capture: Capability(CapabilityStatus.setupRequired),
      );
      final env = await openRoute(tester, PageNames.inspector, engines: fakes);
      expect(find.text('Floating toolbox'), findsOneWidget);
      expect(find.text('Setup required'), findsOneWidget);
      expect(find.text('Allow display over other apps'), findsOneWidget);
      expect(find.text('Launch floating toolbox'), findsNothing);
      expect(find.text('Open screenshot'), findsWidgets);
      await tester.runAsync(env.dispose);
    });

    testWidgets('shows an honest Not supported state (iOS) and keeps screenshot tools', (tester) async {
      final fakes = FakeEngines();
      fakes.inspector.supportValue = InspectorSupport.unsupported;
      final env = await openRoute(tester, PageNames.inspector, engines: fakes);
      expect(find.text('Floating toolbox: Not supported'), findsOneWidget);
      expect(find.textContaining('iOS does not allow floating tools'), findsOneWidget);
      expect(find.text('Launch floating toolbox'), findsNothing);
      expect(find.text('Open screenshot'), findsWidgets);
      await tester.scrollUntilVisible(find.text('Compare screenshots'), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text('Compare screenshots'), findsOneWidget);
      await tester.runAsync(env.dispose);
    });

    testWidgets('start shows Running from the engine and Stop clears the session', (tester) async {
      final fakes = FakeEngines();
      final env = await openRoute(tester, PageNames.inspector, engines: fakes);
      expect(find.text('Available'), findsOneWidget);
      await tester.tap(find.text('Grid').first);
      await tester.pump();
      await tester.ensureVisible(find.text('Launch floating toolbox'));
      await tester.tap(find.text('Launch floating toolbox'));
      await settle(tester);
      expect(find.text('Running'), findsOneWidget);
      expect(SessionManager.to.isActive(SessionType.inspector), isTrue);
      expect(fakes.inspector.state.tool, OverlayTool.grid);
      await tester.ensureVisible(find.text('Stop toolbox'));
      await tester.tap(find.text('Stop toolbox'));
      await settle(tester);
      expect(SessionManager.to.isActive(SessionType.inspector), isFalse);
      expect(find.text('Launch floating toolbox'), findsOneWidget);
      await tester.runAsync(env.dispose);
    });

    testWidgets('no overflow at 320 px and 200% text', (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final env = await openRoute(tester, PageNames.inspector);
      expect(tester.takeException(), isNull);
      await tester.runAsync(env.dispose);
    });
  });

  group('Contrast checker (UI-06)', () {
    testWidgets('black on white shows 21:1 with all checks passing', (tester) async {
      final env = await openRoute(tester, PageNames.uiContrast);
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), '#000000');
      await tester.enterText(fields.at(1), '#ffffff');
      await tester.pump();
      expect(find.text('21:1'), findsOneWidget);
      expect(find.text('AA normal text (4.5:1): Pass'), findsOneWidget);
      expect(find.text('AAA normal text (7:1): Pass'), findsOneWidget);
      expect(find.text('Non-text UI (3:1): Pass'), findsOneWidget);
      expect(find.textContaining('not a full audit'), findsOneWidget);
      await tester.runAsync(env.dispose);
    });

    testWidgets('a failing pair and invalid input are reported', (tester) async {
      final env = await openRoute(tester, PageNames.uiContrast);
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), '#777777');
      await tester.enterText(fields.at(1), '#FFFFFF');
      await tester.pump();
      expect(find.text('4.47:1'), findsOneWidget); // truncated, never rounded up
      expect(find.text('AA normal text (4.5:1): Fail'), findsOneWidget);
      expect(find.text('AA large text (3:1): Pass'), findsOneWidget);
      await tester.enterText(fields.at(0), 'zz');
      await tester.pump();
      expect(find.text('Not a valid colour'), findsOneWidget);
      expect(find.text('4.47:1'), findsOneWidget); // last valid value kept, no misleading result
      await tester.runAsync(env.dispose);
    });

    testWidgets('no overflow at 320 px and 200% text', (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final env = await openRoute(tester, PageNames.uiContrast);
      expect(tester.takeException(), isNull);
      await tester.runAsync(env.dispose);
    });
  });

  group('Colours & palettes (UI-S04)', () {
    testWidgets('empty state, adding a colour, and merging overlay picks', (tester) async {
      final fakes = FakeEngines();
      fakes.inspector.pending = [0xFF16805E];
      final env = await openRoute(tester, PageNames.uiColors, engines: fakes);
      // The overlay colour was drained on open and became the last colour.
      expect(find.text('#16805E'), findsWidgets);
      expect(find.text('Recent colours (1/50)'), findsOneWidget);

      await tester.enterText(find.widgetWithText(TextField, 'Colour value'), 'rgb(37, 99, 235)');
      await tester.tap(find.text('Add'));
      await settle(tester);
      expect(find.text('#2563EB'), findsWidgets);
      expect(find.text('Recent colours (2/50)'), findsOneWidget);
      expect(UiInspectorStore.to.lastColor.value, '#2563EB');

      await tester.enterText(find.widgetWithText(TextField, 'Colour value'), 'nope');
      await tester.tap(find.text('Add'));
      await tester.pump();
      expect(find.textContaining('Use #RRGGBB'), findsOneWidget);
      await tester.runAsync(env.dispose);
    });

    testWidgets('shows the empty state without colours', (tester) async {
      final env = await openRoute(tester, PageNames.uiColors);
      expect(find.text('No colour picked yet'), findsOneWidget);
      expect(find.text('Recent colours (0/50)'), findsOneWidget);
      await tester.runAsync(env.dispose);
    });
  });

  testWidgets('workspace opens with an Open screenshot empty state for each tool', (tester) async {
    final env = await openRoute(tester, PageNames.uiWorkspace, arguments: 'picker');
    expect(find.text('Open a screenshot'), findsOneWidget);
    expect(find.text('Color picker'), findsWidgets);
    await tester.runAsync(env.dispose);
  });

  testWidgets('compare and annotate show their empty states', (tester) async {
    final env = await openRoute(tester, PageNames.uiCompare);
    expect(find.text('Two images needed'), findsOneWidget);
    Get.toNamed(PageNames.uiAnnotate);
    await settle(tester);
    expect(find.text('Annotate a screenshot'), findsOneWidget);
    await tester.runAsync(env.dispose);
  });
}
