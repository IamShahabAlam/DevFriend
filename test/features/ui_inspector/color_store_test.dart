import 'package:flutter_test/flutter_test.dart';

import 'package:devfriend/app/service/data_events.dart';
import 'package:devfriend/app/service/getx_service/hive_service.dart';
import 'package:devfriend/data/repositories/ui_inspector/ui_store.dart';
import 'package:devfriend/data/services/ui_inspector/inspector_session.dart';
import 'package:devfriend/domain/ui_inspector/color_math.dart';

import '../../helpers/test_app.dart';

void main() {
  late TestEnv env;
  setUp(() async => env = await TestEnv.bootServices());
  tearDown(() async => env.dispose());

  test('dedupes by normalized value, newest first, and keeps the last colour', () async {
    final s = UiInspectorStore.to;
    await s.addColor(ColorMath.parse('#2563eb')!);
    await s.addColor(ColorMath.parse('#ff0000')!);
    await s.addColor(ColorMath.parse('rgb(37, 99, 235)')!); // same as #2563EB
    expect(s.history.map((e) => e.hex), ['#2563EB', '#FF0000']);
    expect(s.lastColor.value, '#2563EB');
  });

  test('history is bounded to 50 unique colours', () async {
    final s = UiInspectorStore.to;
    for (var i = 0; i < 60; i++) {
      await s.addColor(Rgb(i, 0, 0));
    }
    expect(s.history.length, UiInspectorStore.maxHistory);
    expect(s.history.first.hex, const Rgb(59, 0, 0).hex);
    expect(s.history.last.hex, const Rgb(10, 0, 0).hex);
    final box = await HiveService.to.box(Boxes.uiColorHistory);
    expect(box.length, UiInspectorStore.maxHistory);
  });

  test('history, last colour, palette and preferences survive restart; corrupt records are skipped', () async {
    final s = UiInspectorStore.to;
    await s.addColor(const Rgb(1, 2, 3));
    await s.addColor(const Rgb(4, 5, 6));
    await s.saveToPalette('#123456', name: 'Brand', palette: 'Design');
    await s.prefs.gridSpacing.save(12);
    final box = await HiveService.to.box(Boxes.uiColorHistory);
    await box.put('broken', {'id': 'broken', 'hex': 'nope'});

    env = await env.restart();
    final s2 = UiInspectorStore.to;
    await s2.ensureReady();
    expect(s2.lastColor.value, '#040506');
    expect(s2.history.map((e) => e.hex), ['#040506', '#010203']);
    expect(s2.palette.single.name, 'Brand');
    expect(s2.palette.single.palette, 'Design');
    expect(s2.prefs.gridSpacing.value, 12);
    final rec = (await HiveService.to.box(Boxes.uiColorHistory)).get(s2.history.first.id) as Map;
    expect(rec['schema'], 1);
    expect(rec['id'], s2.history.first.id);
  });

  test('clear history keeps the last colour; delete removes one entry', () async {
    final s = UiInspectorStore.to;
    await s.addColor(const Rgb(1, 2, 3));
    await s.addColor(const Rgb(9, 9, 9));
    await s.deleteColor(s.history.last.id);
    expect(s.history.length, 1);
    await s.clearHistory();
    expect(s.history, isEmpty);
    expect(s.lastColor.value, '#090909');
  });

  test('colours drained from the native overlay are merged into history', () async {
    await UiInspectorStore.to.ensureReady();
    env.engines.inspector.pending = [0xFF00FF00, 0xFF0000FF];
    final n = await InspectorSessionController.to.drainColors();
    expect(n, 2);
    expect(UiInspectorStore.to.history.map((e) => e.hex), ['#0000FF', '#00FF00']);
    expect(UiInspectorStore.to.lastColor.value, '#0000FF');
    expect(await InspectorSessionController.to.drainColors(), 0);
  });

  test('reloads after a data change event (restore/reset)', () async {
    final s = UiInspectorStore.to;
    await s.addColor(const Rgb(1, 2, 3));
    await HiveService.to.deleteBox(Boxes.uiColorHistory);
    DataEvents.notify([Boxes.uiColorHistory]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await s.ensureReady();
    expect(s.history, isEmpty);
  });
}
