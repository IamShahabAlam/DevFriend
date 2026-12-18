import 'package:devfriend/routes/app_pages.dart';
import 'package:devfriend/app/service/getx_service/hive_service.dart';
import 'package:devfriend/app/utils/custom_functions/ids.dart';
import 'package:devfriend/app/utils/custom_widgets/df_components.dart';
import 'package:devfriend/data/repositories/dev_toolkit/snippet_repository.dart';
import 'package:devfriend/domain/dev_toolkit/calc_tools.dart';
import 'package:devfriend/presentation/dev_toolkit/views/calc_view.dart';
import 'package:devfriend/presentation/dev_toolkit/views/catalog_view.dart';
import 'package:devfriend/presentation/dev_toolkit/views/json_view.dart';
import 'package:devfriend/presentation/dev_toolkit/views/uuid_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import '../../helpers/test_app.dart';

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<TestEnv> openRoute(WidgetTester tester, String route) async {
  final env = await pumpApp(tester);
  Get.toNamed(route);
  await settle(tester);
  return env;
}

Future<void> tapVisible(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await settle(tester);
}

void compactLargeText(WidgetTester tester) {
  tester.view.physicalSize = const Size(320, 700);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = 2.0;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

Finder catalogTiles() => find.descendant(of: find.byType(ToolkitCatalogView, skipOffstage: false), matching: find.byType(DfTile, skipOffstage: false));

const groups = ['Data & formatting', 'Codes, tokens & identity', 'Time & numbers', 'Network diagnostics', 'Images & text'];

void main() {
  group('Toolkit catalog (KIT-S01)', () {
    testWidgets('groups all 19 tools', (tester) async {
      final env = await openRoute(tester, PageNames.toolkit);
      expect(find.text('Dev Toolkit'), findsWidgets);
      expect(find.text('19 tools · most work offline'), findsOneWidget);
      for (final g in groups) {
        expect(find.descendant(of: find.byType(DfSectionHeader, skipOffstage: false), matching: find.text(g, skipOffstage: false)), findsOneWidget, reason: g);
      }
      expect(catalogTiles(), findsNWidgets(19));
      await tester.runAsync(env.dispose);
    });

    testWidgets('search filters, shows a helpful empty state, and clears', (tester) async {
      final env = await openRoute(tester, PageNames.toolkit);
      await tester.enterText(find.byType(TextField).first, 'jwt');
      await settle(tester);
      expect(catalogTiles(), findsOneWidget);
      expect(find.text('JWT inspector'), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'epoch');
      await settle(tester);
      expect(find.text('Date & timestamp converter'), findsOneWidget, reason: 'keywords are searched');

      await tester.enterText(find.byType(TextField).first, 'zzzz');
      await settle(tester);
      expect(find.text('No matching utility'), findsOneWidget);
      await tapVisible(tester, find.text('Clear filters'));
      expect(catalogTiles(), findsNWidgets(19));

      await tapVisible(tester, find.widgetWithText(ChoiceChip, 'Network diagnostics'));
      expect(catalogTiles(), findsNWidgets(3));
      await tester.runAsync(env.dispose);
    });

    testWidgets('opening a tool navigates to it', (tester) async {
      final env = await openRoute(tester, PageNames.toolkit);
      await tapVisible(tester, find.text('JSON formatter & validator'));
      expect(find.byType(JsonToolView), findsOneWidget);
      expect(Get.currentRoute, PageNames.kitJson);
      await tester.runAsync(env.dispose);
    });

    testWidgets('fits 320 px at 200% text', (tester) async {
      compactLargeText(tester);
      final env = await openRoute(tester, PageNames.toolkit);
      expect(tester.takeException(), isNull);
      await tester.enterText(find.byType(TextField).first, 'zzzz');
      await settle(tester);
      expect(tester.takeException(), isNull);
      await tester.runAsync(env.dispose);
    });
  });

  group('JSON tool (KIT-01)', () {
    testWidgets('formats the example and shows a tree', (tester) async {
      final env = await openRoute(tester, PageNames.kitJson);
      expect(find.text('Result appears here'), findsOneWidget);
      await tapVisible(tester, find.text('Load example'));
      await tester.tap(find.text('Format JSON'));
      await settle(tester);
      expect(find.text('Valid JSON'), findsOneWidget);
      expect(find.textContaining('"price": 19.90', skipOffstage: false), findsOneWidget);
      await tapVisible(tester, find.widgetWithText(ChoiceChip, 'Tree'));
      expect(find.textContaining('owner', skipOffstage: false), findsWidgets);
      await tester.runAsync(env.dispose);
    });

    testWidgets('invalid JSON points to line and column; empty input is a hint', (tester) async {
      final env = await openRoute(tester, PageNames.kitJson);
      await tester.tap(find.text('Format JSON'));
      await settle(tester);
      expect(find.text('Paste or type JSON first.'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, '{\n  "a": 1,\n}');
      await tester.tap(find.text('Format JSON'));
      await settle(tester);
      expect(find.text('Invalid JSON · line 3, column 1', skipOffstage: false), findsOneWidget);
      expect(find.text('Valid JSON'), findsNothing);
      await tester.runAsync(env.dispose);
    });

    testWidgets('fits 320 px at 200% text with a result', (tester) async {
      compactLargeText(tester);
      final env = await openRoute(tester, PageNames.kitJson);
      Get.find<JsonToolController>().loadExample();
      await Get.find<JsonToolController>().run();
      await settle(tester);
      expect(find.text('Valid JSON', skipOffstage: false), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.runAsync(env.dispose);
    });
  });

  group('Base64 tool (KIT-04)', () {
    testWidgets('encodes text and reports invalid input with its position', (tester) async {
      final env = await openRoute(tester, PageNames.kitBase64);
      await tester.enterText(find.byType(TextField).first, 'foobar');
      await tester.tap(find.widgetWithText(FilledButton, 'Encode'));
      await settle(tester);
      expect(find.text('Zm9vYmFy', skipOffstage: false), findsOneWidget);

      await tapVisible(tester, find.widgetWithText(ChoiceChip, 'Decode'));
      await tester.enterText(find.byType(TextField).first, 'Zm9v!');
      await tester.tap(find.widgetWithText(FilledButton, 'Decode'));
      await settle(tester);
      expect(find.text('Invalid Base64', skipOffstage: false), findsOneWidget);
      expect(find.textContaining('character 5', skipOffstage: false), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'w5xuw69jw7Zkw6kg4pyT');
      await tester.tap(find.widgetWithText(FilledButton, 'Decode'));
      await settle(tester);
      expect(find.text('Ünïcödé ✓', skipOffstage: false), findsOneWidget);
      await tester.runAsync(env.dispose);
    });
  });

  group('UUID tool (KIT-07)', () {
    testWidgets('generates a validated batch and rejects an out-of-range count', (tester) async {
      final env = await openRoute(tester, PageNames.kitUuid);
      await tester.enterText(find.byType(TextField).first, '10');
      await tester.tap(find.text('Generate UUIDs'));
      await settle(tester);
      expect(find.text('10 UUIDs v4'), findsOneWidget);
      final ids = Get.find<UuidController>().uuids;
      expect(ids.length, 10);
      expect(ids.every(Ids.isUuid), isTrue);
      expect(ids.every((u) => u[14] == '4'), isTrue);

      await tester.enterText(find.byType(TextField).first, '1001');
      await tester.tap(find.text('Generate UUIDs'));
      await settle(tester);
      expect(find.text('Enter a whole number from 1 to 1000.'), findsOneWidget);
      await tester.runAsync(env.dispose);
    });
  });

  group('Calculator (KIT-15)', () {
    testWidgets('calculates the example exactly and refuses division by zero', (tester) async {
      final env = await openRoute(tester, PageNames.kitCalc);
      await tapVisible(tester, find.text('Load example'));
      await tester.tap(find.text('Calculate'));
      await settle(tester);
      expect(find.text('1,150.00', skipOffstage: false), findsOneWidget);
      expect(find.text('150.00', skipOffstage: false), findsOneWidget);

      await Get.find<CalcController>().setOp(CalcOperation.ratio);
      await settle(tester);
      await tester.enterText(find.byKey(const ValueKey('calc.first')), '5');
      await tester.enterText(find.byKey(const ValueKey('calc.second')), '0');
      await tester.tap(find.text('Calculate'));
      await settle(tester);
      expect(find.text('B is 0, so the ratio is undefined (division by zero).', skipOffstage: false), findsOneWidget);
      await tester.runAsync(env.dispose);
    });

    testWidgets('fits 320 px at 200% text with a result', (tester) async {
      compactLargeText(tester);
      final env = await openRoute(tester, PageNames.kitCalc);
      final c = Get.find<CalcController>();
      c.first.text = '1234567.89';
      c.second.text = '19.5';
      c.run();
      await settle(tester);
      expect(find.text('Gross (net + tax)', skipOffstage: false), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.runAsync(env.dispose);
    });
  });

  group('Snippets (KIT-19, KIT-S03)', () {
    testWidgets('create from the example, mark one secret, search and delete', (tester) async {
      final env = await openRoute(tester, PageNames.kitSnippets);
      expect(find.text('No snippets'), findsOneWidget);

      await tester.tap(find.text('New snippet'));
      await settle(tester);
      await tapVisible(tester, find.text('Load example'));
      await tapVisible(tester, find.text('Save snippet'));
      await tester.pumpAndSettle();
      expect(find.text('Health check request'), findsOneWidget);
      expect(find.textContaining('curl -s https://api.example.test/health', skipOffstage: false), findsOneWidget);

      await tester.tap(find.text('New snippet'));
      await settle(tester);
      await tester.enterText(find.byKey(const ValueKey('snippet.title')), 'Staging token');
      await tester.enterText(find.descendant(of: find.byKey(const ValueKey('snippet.content')), matching: find.byType(TextField)), 'tok_SECRET_123456');
      await tapVisible(tester, find.widgetWithText(SwitchListTile, 'Secret'));
      await tapVisible(tester, find.text('Save snippet'));
      await tester.pumpAndSettle();
      expect(find.text('Staging token', skipOffstage: false), findsOneWidget);
      expect(find.textContaining('tok_SECRET_123456', skipOffstage: false), findsNothing, reason: 'secret content is masked');
      expect(find.textContaining('(hidden)', skipOffstage: false), findsOneWidget);

      // The secret value is in secure storage, not in the Hive record.
      final secret = (await tester.runAsync(() => SnippetRepository.instance.all()))!.firstWhere((s) => s.secret);
      expect(env.secure.data[SnippetRepository.secretKey(secret.id)], 'tok_SECRET_123456');
      final raw = HiveService.to.openedBox(Boxes.snippets).get(secret.id) as Map;
      expect(raw['content'], '');

      // Search never matches secret content.
      await tester.enterText(find.byType(TextField).first, 'SECRET_123');
      await settle(tester);
      expect(find.text('No matching snippet'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'example');
      await settle(tester);
      expect(find.text('Health check request'), findsOneWidget);
      expect(find.text('Staging token'), findsNothing);

      await tapVisible(tester, find.byTooltip('Delete Health check request'));
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(find.text('Health check request'), findsNothing);
      await tester.runAsync(env.dispose);
    });
  });
}
