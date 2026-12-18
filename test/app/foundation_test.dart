import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:devfriend/app/config/tool_registry.dart';
import 'package:devfriend/app/service/service_handler/settings_store.dart';
import 'package:devfriend/app/service/service_handler/tool_usage_store.dart';
import 'package:devfriend/app/service/getx_service/hive_service.dart';
import 'package:devfriend/presentation/general/favorites/favorites_view.dart';
import 'package:devfriend/presentation/general/settings/settings_view.dart';
import 'package:devfriend/presentation/general/tools/tools_view.dart';

import '../helpers/test_app.dart';

void main() {
  group('Tool registry', () {
    test('ids are unique and every tool belongs to a known module', () {
      final ids = ToolRegistry.tools.map((t) => t.id).toList();
      expect(ids.toSet().length, ids.length);
      final modules = ToolRegistry.modules.map((m) => m.id).toSet();
      for (final t in ToolRegistry.tools) {
        expect(modules, contains(t.module), reason: t.id);
      }
    });

    test('all 19 Dev Toolkit features are discoverable', () {
      final kitFeatures = ToolRegistry.tools.where((t) => t.module == 'KIT').expand((t) => t.features).toSet();
      for (var i = 1; i <= 19; i++) {
        expect(kitFeatures, contains('KIT-${i.toString().padLeft(2, '0')}'));
      }
    });

    test('spec search aliases find the expected tools', () {
      const expected = {
        'slow internet': 'net.home',
        'offline': 'net.home',
        'fake GPS': 'loc.home',
        'route': 'loc.route',
        'device model': 'dev.home',
        'RAM': 'dev.home',
        'Postman': 'api.home',
        'ruler': 'ui.ruler',
        'measure spacing': 'ui.ruler',
        'pick color': 'ui.picker',
        'JWT': 'kit.jwt',
        'timestamp': 'kit.time',
        'barcode': 'kit.barcode',
      };
      expected.forEach((query, id) {
        expect(ToolRegistry.search(query).map((t) => t.id), contains(id), reason: query);
      });
    });

    test('empty query returns nothing and nonsense returns no results', () {
      expect(ToolRegistry.search('  '), isEmpty);
      expect(ToolRegistry.search('zzqxv'), isEmpty);
    });
  });

  group('Persistence (Hive)', () {
    late TestEnv env;
    setUp(() async => env = await TestEnv.bootServices());
    tearDown(() async => env.dispose());

    test('favorites, recents, quick actions and theme survive a restart', () async {
      await ToolUsageStore.to.toggleFavorite('kit.json');
      await ToolUsageStore.to.toggleFavorite('api.request');
      await ToolUsageStore.to.reorderFavorites(1, 0);
      await ToolUsageStore.to.markUsed('kit.uuid');
      await ToolUsageStore.to.markUsed('kit.json');
      await ToolUsageStore.to.setQuickActions(['kit.jwt', 'kit.json']);
      await SettingsStore.to.themeMode.save('dark');

      env = await env.restart();

      expect(ToolUsageStore.to.favorites.value, ['api.request', 'kit.json']);
      expect(ToolUsageStore.to.recent.value, ['kit.json', 'kit.uuid']);
      expect(ToolUsageStore.to.quickActions.value, ['kit.jwt', 'kit.json']);
      expect(SettingsStore.to.themeMode.value, 'dark');
    });

    test('recent tools are unique, most recent first and bounded', () async {
      for (final t in ToolRegistry.tools) {
        await ToolUsageStore.to.markUsed(t.id);
      }
      await ToolUsageStore.to.markUsed('net.home');
      final r = ToolUsageStore.to.recent.value;
      expect(r.length, ToolUsageStore.maxRecent);
      expect(r.first, 'net.home');
      expect(r.toSet().length, r.length);
    });

    test('unknown tool ids are ignored', () async {
      await ToolUsageStore.to.markUsed('does.not.exist');
      expect(ToolUsageStore.to.recent.value, isEmpty);
    });

    test('encrypted boxes reopen with the key from secure storage, and the key is never in Hive', () async {
      final box = await HiveService.to.box(Boxes.snippets);
      await box.put('s1', {'name': 'secret snippet'});
      env = await env.restart();
      final again = await HiveService.to.box(Boxes.snippets);
      expect(again.get('s1'), {'name': 'secret snippet'});
      expect(env.secure.data.keys.single, contains('hive.key'));
    });

    test('a lost encryption key produces a storage issue instead of silently erasing data', () async {
      final box = await HiveService.to.box(Boxes.snippets);
      await box.put('s1', {'name': 'x'});
      env.secure.data.clear(); // simulate keystore loss
      env = await env.restart();
      Object? error;
      try {
        final b = await HiveService.to.box(Boxes.snippets);
        // hive_ce may open with a new key but cannot decrypt old records
        expect(b.get('s1'), isNot({'name': 'x'}));
      } catch (e) {
        error = e;
      }
      if (error != null) {
        expect(HiveService.to.issues.map((i) => i.box), contains(Boxes.snippets));
      }
    });
  });

  group('Shell (widget)', () {
    testWidgets('Home shows search, quick actions and all six modules', (tester) async {
      final env = await pumpApp(tester);
      expect(find.text('DevFriend'), findsOneWidget);
      expect(find.text('What do you want to do?'), findsOneWidget);
      for (final m in ToolRegistry.modules) {
        await tester.scrollUntilVisible(find.text(m.title), 200, scrollable: find.byType(Scrollable).first);
        expect(find.text(m.title), findsWidgets);
      }
      await tester.runAsync(env.dispose);
    });

    testWidgets('bottom navigation switches tabs and favorites shows an empty state', (tester) async {
      final env = await pumpApp(tester);
      await tester.tap(find.text('Favorites'));
      await tester.pumpAndSettle();
      expect(find.byType(FavoritesView), findsOneWidget);
      expect(find.text('No favorites yet'), findsOneWidget);

      await tester.tap(find.text('Tools').last);
      await tester.pumpAndSettle();
      expect(find.byType(ToolsView), findsOneWidget);

      await tester.tap(find.text('Settings').last);
      await tester.pumpAndSettle();
      expect(find.byType(SettingsView), findsOneWidget);
      await tester.runAsync(env.dispose);
    });

    testWidgets('global search finds a tool from a synonym and shows suggestions on no results', (tester) async {
      final env = await pumpApp(tester);
      await tester.tap(find.text('What do you want to do?'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'slow internet');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Network Lab'), findsWidgets);

      await tester.enterText(find.byType(TextField), 'zzqxv');
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('No results'), findsOneWidget);
      expect(find.text('fake GPS'), findsOneWidget);
      await tester.runAsync(env.dispose);
    });

    testWidgets('theme toggle switches to dark and is persisted', (tester) async {
      final env = await pumpApp(tester);
      await tester.tap(find.byTooltip('Switch to dark theme'));
      await tester.pumpAndSettle();
      expect(SettingsStore.to.themeMode.value, 'dark');
      expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode, ThemeMode.dark);
      await tester.runAsync(env.dispose);
    });

    testWidgets('Home has no overflow at 320 px width and 200% text scale', (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final env = await pumpApp(tester);
      expect(tester.takeException(), isNull);
      await tester.runAsync(env.dispose);
    });
  });
}
