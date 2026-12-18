import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart' hide OverlayState;
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import 'package:devfriend/routes/app_pages.dart';
import 'package:devfriend/domain/platform/contracts/inspector_engine.dart';
import 'package:devfriend/app/service/getx_service/session_manager.dart';
import 'package:devfriend/data/repositories/ui_inspector/ui_store.dart';
import 'package:devfriend/domain/ui_inspector/annotation_model.dart';
import 'package:devfriend/domain/ui_inspector/image_codec.dart';
import 'package:devfriend/domain/ui_inspector/measure_math.dart';
import 'package:devfriend/presentation/ui_inspector/views/annotate_view.dart';
import 'package:devfriend/presentation/ui_inspector/views/common.dart';
import 'package:devfriend/presentation/ui_inspector/views/compare_view.dart';
import 'package:devfriend/presentation/ui_inspector/views/workspace_view.dart';

import '../../helpers/fake_engines.dart';
import '../../helpers/test_app.dart';

/// 40×30 image: grey background with a known #2563EB rectangle at x 10..19, y 5..14.
RgbaImage fixture({String name = 'fixture.png', int w = 40, int h = 30}) {
  final bytes = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      final inRect = x >= 10 && x < 20 && y >= 5 && y < 15;
      bytes[i] = inRect ? 0x25 : 0xEE;
      bytes[i + 1] = inRect ? 0x63 : 0xEE;
      bytes[i + 2] = inRect ? 0xEB : 0xEE;
      bytes[i + 3] = 255;
    }
  }
  return RgbaImage(width: w, height: h, rgba: bytes, name: name, format: 'PNG');
}

RgbaImage changedPixel(RgbaImage src, int x, int y) {
  final bytes = Uint8List.fromList(src.rgba);
  final i = (y * src.width + x) * 4;
  bytes[i] = bytes[i] ^ 0xFF;
  return RgbaImage(width: src.width, height: src.height, rgba: bytes, name: 'current.png', format: 'PNG');
}

Future<ui.Image> gpu(WidgetTester tester, RgbaImage im) async => (await tester.runAsync(() => ImageInput.toUiImage(im.width, im.height, im.rgba)))!;

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<TestEnv> openRoute(WidgetTester tester, String route, {FakeEngines? engines, Object? arguments}) async {
  final env = await pumpApp(tester, engines: engines);
  Get.toNamed(route, arguments: arguments);
  await settle(tester);
  return env;
}

void narrowLargeText(WidgetTester tester) {
  tester.view.physicalSize = const Size(320, 700);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = 2.0;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

void main() {
  group('Image workspace (UI-S03)', () {
    testWidgets('picker samples the exact stored pixel and saves it as the last colour', (tester) async {
      final env = await openRoute(tester, PageNames.uiWorkspace, arguments: 'picker');
      final c = Get.find<WorkspaceController>();
      final im = fixture();
      c.setImage(im, await gpu(tester, im));
      await settle(tester);
      c.setSample(const Pt(12.4, 7.9)); // inside the blue rectangle
      await tester.runAsync(c.commitSample);
      await settle(tester);
      expect(c.samplePixel, (12, 7));
      expect(c.sampled!.hex, '#2563EB');
      expect(UiInspectorStore.to.lastColor.value, '#2563EB');
      c.changed();
      await settle(tester);
      expect(find.textContaining('#2563EB'), findsWidgets);
      c.setSample(const Pt(9.99, 7)); // one pixel left of the rectangle edge
      expect(c.sampled!.hex, '#EEEEEE');
      await tester.runAsync(env.dispose);
    });

    testWidgets('ruler measures image pixels independent of zoom', (tester) async {
      final env = await openRoute(tester, PageNames.uiWorkspace, arguments: 'ruler');
      final c = Get.find<WorkspaceController>();
      final im = fixture();
      c.setImage(im, await gpu(tester, im));
      await settle(tester);
      c.anchorA = c.snapPoint(const Pt(10.2, 5.1));
      c.anchorB = c.snapPoint(const Pt(19.8, 14.7));
      final before = c.measurement!;
      c.zoomBy(3);
      expect(c.measurement!.width, before.width);
      expect(before.width, 10);
      expect(before.height, 10);
      c.changed();
      await settle(tester);
      expect(find.text('Width'), findsOneWidget);
      await tester.runAsync(env.dispose);
    });

    testWidgets('every tool panel fits at 320 px and 200% text with an image open', (tester) async {
      narrowLargeText(tester);
      final env = await openRoute(tester, PageNames.uiWorkspace, arguments: 'ruler');
      final c = Get.find<WorkspaceController>();
      final im = fixture();
      c.setImage(im, await gpu(tester, im));
      c.anchorA = const Pt(2, 2);
      c.anchorB = const Pt(30, 20);
      c.setSample(const Pt(12, 7));
      for (final t in WsTool.values) {
        c.selectTool(t);
        await settle(tester);
        expect(tester.takeException(), isNull, reason: 'tool ${t.name}');
      }
      await tester.runAsync(env.dispose);
    });
  });

  group('Screenshot comparison (UI-S05)', () {
    testWidgets('identical images report 0 differing pixels', (tester) async {
      final env = await openRoute(tester, PageNames.uiCompare);
      final c = Get.find<CompareController>();
      final a = fixture(name: 'baseline.png'), b = fixture(name: 'current.png');
      c.setImage(isBaseline: true, img: a, gpu: await gpu(tester, a));
      c.setImage(isBaseline: false, img: b, gpu: await gpu(tester, b));
      c.mode.value = CompareMode.diff;
      await settle(tester);
      expect(find.text('Run pixel comparison'), findsOneWidget);
      await tester.runAsync(c.run);
      await settle(tester);
      expect(c.result.value!.differing, 0);
      expect(find.text('0%'), findsOneWidget);
      await tester.runAsync(env.dispose);
    });

    testWidgets('one changed pixel reports exactly 1 difference', (tester) async {
      final env = await openRoute(tester, PageNames.uiCompare);
      final c = Get.find<CompareController>();
      final a = fixture(name: 'baseline.png'), b = changedPixel(a, 3, 4);
      c.setImage(isBaseline: true, img: a, gpu: await gpu(tester, a));
      c.setImage(isBaseline: false, img: b, gpu: await gpu(tester, b));
      c.mode.value = CompareMode.diff;
      await tester.runAsync(c.run);
      await settle(tester);
      expect(c.result.value!.differing, 1);
      expect(find.text('1'), findsOneWidget);
      expect(find.text('of 1200'), findsOneWidget);
      await tester.runAsync(env.dispose);
    });

    testWidgets('a size mismatch needs an explicit alignment before comparing', (tester) async {
      final env = await openRoute(tester, PageNames.uiCompare);
      final c = Get.find<CompareController>();
      final a = fixture(name: 'baseline.png'), b = fixture(name: 'current.png', w: 30, h: 30);
      c.setImage(isBaseline: true, img: a, gpu: await gpu(tester, a));
      c.setImage(isBaseline: false, img: b, gpu: await gpu(tester, b));
      await settle(tester);
      expect(find.text('Alignment needed'), findsOneWidget);
      expect(c.effectiveAlignment, isNull);
      expect(find.text('Side by side'), findsNothing); // no comparison view until the user chooses
      await tester.tap(find.text('Crop to the common top-left area'));
      await settle(tester);
      c.mode.value = CompareMode.diff;
      await tester.runAsync(c.run);
      await settle(tester);
      expect(c.result.value!.width, 30);
      expect(c.result.value!.differing, 0);
      expect(find.textContaining('cropped to 30 × 30 px'), findsOneWidget);
      await tester.runAsync(env.dispose);
    });
  });

  group('Annotation editor (UI-S06)', () {
    testWidgets('redaction is flattened into the export and the original is untouched', (tester) async {
      final env = await openRoute(tester, PageNames.uiAnnotate);
      final c = Get.find<AnnotateController>();
      final im = fixture();
      final original = Uint8List.fromList(im.rgba);
      c.setImage(im, await gpu(tester, im));
      await settle(tester);
      c.doc!.add(const Annotation(tool: AnnotTool.redact, points: [Pt(10, 5), Pt(20, 15)], color: 0xFF000000));
      c.doc!.add(const Annotation(tool: AnnotTool.rectangle, points: [Pt(0, 0), Pt(5, 5)]));
      expect(c.doc!.items.length, 2);
      c.undo();
      expect(c.doc!.items.length, 1);
      c.redo();
      expect(c.doc!.items.length, 2);

      final png = (await tester.runAsync<Uint8List?>(c.render))!;
      final out = ImageCodec.decodeSync(png);
      expect((out.width, out.height), (40, 30));
      expect(out.argbAt(15, 10) & 0xFFFFFF, 0x000000, reason: 'redacted pixels are opaque black');
      expect(out.argbAt(30, 25) & 0xFFFFFF, 0xEEEEEE, reason: 'pixels outside marks are unchanged');
      expect(im.rgba, original, reason: 'the source image is never modified');

      c.doc!.setCrop(const CropRect(10, 5, 30, 25));
      final cropped = ImageCodec.decodeSync((await tester.runAsync<Uint8List?>(c.render))!);
      expect((cropped.width, cropped.height), (20, 20));
      expect(cropped.argbAt(0, 0) & 0xFFFFFF, 0x000000);
      await tester.runAsync(env.dispose);
    });

    testWidgets('blur shows the not-secure warning', (tester) async {
      final env = await openRoute(tester, PageNames.uiAnnotate);
      final c = Get.find<AnnotateController>();
      final im = fixture();
      c.setImage(im, await gpu(tester, im));
      c.tool.value = AnnotTool.blur;
      await settle(tester);
      expect(find.textContaining('not secure redaction'), findsOneWidget);
      await tester.runAsync(env.dispose);
    });
  });

  group('Floating inspector session (UI-01, §5)', () {
    testWidgets('picker start waits for the running overlay and then asks for capture', (tester) async {
      final fakes = FakeEngines();
      final env = await openRoute(tester, PageNames.inspector, engines: fakes);
      await tester.tap(find.text('Color picker').first);
      await tester.pump();
      await tester.ensureVisible(find.text('Launch floating toolbox'));
      await tester.tap(find.text('Launch floating toolbox'));
      await settle(tester);
      expect(fakes.inspector.state.state, OverlayState.captureActive);
      expect(find.text('Allowed for this session'), findsOneWidget);
      expect(SessionManager.to.isActive(SessionType.inspector), isTrue);
      await tester.runAsync(env.dispose);
    });

    testWidgets('Stop All removes the overlay and native interruption is reported, not hidden', (tester) async {
      final fakes = FakeEngines();
      final env = await openRoute(tester, PageNames.inspector, engines: fakes);
      await tester.runAsync(() => fakes.inspector.start(const OverlayOptions()));
      await settle(tester);
      expect(SessionManager.to.isActive(SessionType.inspector), isTrue);
      await tester.runAsync(SessionManager.to.stopAll);
      await settle(tester);
      expect(fakes.inspector.state.state, OverlayState.idle);
      expect(SessionManager.to.isActive(SessionType.inspector), isFalse);

      fakes.inspector.emit(const InspectorEvent(state: OverlayState.interrupted, error: 'OVERLAY_REVOKED'));
      await settle(tester);
      expect(SessionManager.to.sessions[SessionType.inspector]?.state, SessionState.interrupted);
      expect(find.text('Interrupted'), findsOneWidget);
      expect(find.textContaining('Display over other apps" permission was turned off'), findsOneWidget);
      await tester.runAsync(env.dispose);
    });

    testWidgets('colours picked in the overlay are merged when they arrive', (tester) async {
      final fakes = FakeEngines();
      final env = await openRoute(tester, PageNames.inspector, engines: fakes);
      await tester.runAsync(UiInspectorStore.to.ensureReady);
      fakes.inspector.pending = [0xFF112233];
      // The event handler drains the native queue itself (in the test zone): let its Hive writes complete by
      // alternating real I/O time with test-zone pumps. A second drain in another zone would deadlock dispose.
      fakes.inspector.emit(const InspectorEvent(state: OverlayState.captureActive, tool: OverlayTool.picker, pickedColor: 0xFF112233));
      for (var i = 0; i < 100 && UiInspectorStore.to.lastColor.value != '#112233'; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(UiInspectorStore.to.lastColor.value, '#112233');
      expect(UiInspectorStore.to.history.first.source, 'overlay');
      expect(fakes.inspector.pending, isEmpty, reason: 'the native queue was drained');
      await tester.runAsync(env.dispose);
    });
  });
}
