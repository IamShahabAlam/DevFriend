import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'package:devfriend/features/ui_inspector/logic/annotation_model.dart';
import 'package:devfriend/features/ui_inspector/logic/image_codec.dart';
import 'package:devfriend/features/ui_inspector/logic/measure_math.dart';
import 'package:devfriend/features/ui_inspector/logic/pixel_diff.dart';

RgbaImage solid(int w, int h, {int r = 10, int g = 20, int b = 30, String name = 'x'}) {
  final bytes = Uint8List(w * h * 4);
  for (var i = 0; i < w * h; i++) {
    bytes[i * 4] = r;
    bytes[i * 4 + 1] = g;
    bytes[i * 4 + 2] = b;
    bytes[i * 4 + 3] = 255;
  }
  return RgbaImage(width: w, height: h, rgba: bytes, name: name);
}

RgbaImage withPixel(RgbaImage src, int x, int y, List<int> rgba) {
  final bytes = Uint8List.fromList(src.rgba);
  final i = (y * src.width + x) * 4;
  bytes.setRange(i, i + 4, rgba);
  return RgbaImage(width: src.width, height: src.height, rgba: bytes, name: src.name);
}

void main() {
  group('Ruler maths with zoom', () {
    test('view <-> image mapping is inverse', () {
      final t = ViewTransform(scale: 2.5, offset: const Pt(13, -7));
      const p = Pt(123.25, 45.5);
      final back = t.toImage(t.toView(p));
      expect(back.x, closeTo(p.x, 1e-9));
      expect(back.y, closeTo(p.y, 1e-9));
    });

    test('zoom and pan never change a measured image distance', () {
      final t = ViewTransform();
      t.fit(1080, 2400, 360, 700);
      final a = PixelGrid.snapToEdge(t.toImage(const Pt(50, 100)), 1080, 2400);
      final b = PixelGrid.snapToEdge(t.toImage(const Pt(150, 160)), 1080, 2400);
      final before = Measurement(a, b);
      t.zoomAt(const Pt(180, 350), 6.3);
      t.panBy(const Pt(-40, 25));
      // The anchors are stored in image space: re-project to the view and back after zooming.
      final a2 = t.toImage(t.toView(a)), b2 = t.toImage(t.toView(b));
      final after = Measurement(a2, b2);
      expect(after.width, closeTo(before.width, 1e-9));
      expect(after.height, closeTo(before.height, 1e-9));
    });

    test('the same view drag measures fewer image px when zoomed in', () {
      final t = ViewTransform(scale: 1);
      final m1 = Measurement(t.toImage(const Pt(0, 0)), t.toImage(const Pt(100, 0)));
      t.zoomAt(const Pt(0, 0), 4);
      final m4 = Measurement(t.toImage(const Pt(0, 0)), t.toImage(const Pt(100, 0)));
      expect(m1.dx, 100);
      expect(m4.dx, 25);
    });

    test('zoom keeps the focal image point fixed', () {
      final t = ViewTransform(scale: 1.3, offset: const Pt(5, 9));
      final before = t.toImage(const Pt(200, 300));
      t.zoomAt(const Pt(200, 300), 3);
      final after = t.toImage(const Pt(200, 300));
      expect(after.x, closeTo(before.x, 1e-9));
      expect(after.y, closeTo(before.y, 1e-9));
    });

    test('rectangle dims, diagonal, snapping and estimated units', () {
      final m = Measurement(const Pt(10, 10), const Pt(40, 50));
      expect(m.width, 30);
      expect(m.height, 40);
      expect(m.diagonal, 50);
      expect(PixelGrid.snapToEdge(const Pt(10.4, 9.6), 100, 100), const Pt(10, 10));
      expect(PixelGrid.snapToEdge(const Pt(-5, 250), 100, 100), const Pt(0, 100));
      expect(PixelGrid.pixelAt(const Pt(9.99, 0), 10, 10), (9, 0));
      expect(PixelGrid.pixelAt(const Pt(10, 0), 10, 10), isNull);
      final s = m.summary(rectangle: true, scale: const UserScale(2));
      expect(s, contains('W 30 × H 40 px'));
      expect(s, contains('15 × 20 dp (estimated)'));
      expect(m.summary(rectangle: true), isNot(contains('dp')));
    });

    test('grid lines and snapping', () {
      const g = GridSpec(spacingPx: 8);
      expect(g.verticalLines(32), [8, 16, 24]);
      expect(g.snap(15, 32, vertical: true, tolerance: 2), 16);
      expect(g.snap(12, 32, vertical: true, tolerance: 2), 12);
      const rc = GridSpec(mode: GridMode.rowsColumns, rows: 3, columns: 4);
      expect(rc.verticalLines(100), [25, 50, 75]);
      expect(rc.horizontalLines(90), [30, 60]);
    });
  });

  group('Pixel diff', () {
    test('identical images have 0 differences', () {
      final r = PixelDiff.computeSync(solid(40, 30), solid(40, 30));
      expect(r.differing, 0);
      expect(r.total, 1200);
      expect(r.percentLabel, '0%');
    });

    test('one changed pixel produces exactly 1 difference', () {
      final a = solid(40, 30);
      final b = withPixel(a, 7, 11, [11, 20, 30, 255]);
      final r = PixelDiff.computeSync(a, b);
      expect(r.differing, 1);
      expect(r.maxDelta, 1);
      final i = (11 * 40 + 7) * 4;
      expect(r.mask.sublist(i, i + 4), [255, 0, 80, 255]);
      // threshold 1 ignores a 1-level difference
      expect(PixelDiff.computeSync(a, b, threshold: 1).differing, 0);
    });

    test('alpha-only change counts', () {
      final a = solid(4, 4);
      final b = withPixel(a, 0, 0, [10, 20, 30, 254]);
      expect(PixelDiff.computeSync(a, b).differing, 1);
    });

    test('different sizes require an explicit alignment, which is recorded', () {
      final a = solid(40, 30), b = solid(50, 20);
      expect(() => PixelDiff.computeSync(a, b), throwsA(isA<DiffException>()));
      final crop = PixelDiff.computeSync(a, b, alignment: DiffAlignment.cropTopLeft);
      expect(crop.width, 40);
      expect(crop.height, 20);
      expect(crop.differing, 0);
      expect(crop.transformNote, contains('40 × 20'));
      final scaled = PixelDiff.computeSync(a, solid(80, 60), alignment: DiffAlignment.scaleToBaseline);
      expect(scaled.width, 40);
      expect(scaled.differing, 0);
      expect(scaled.transformNote, contains('scaled'));
    });

    test('background isolate job reports progress and the same result; cancel works', () async {
      final a = solid(300, 200);
      final b = withPixel(a, 299, 199, [0, 0, 0, 255]);
      final job = PixelDiff.start(a, b);
      final progress = <double>[];
      job.progress.listen(progress.add);
      final r = await job.result;
      expect(r.differing, 1);
      expect(progress, isNotEmpty);

      final job2 = PixelDiff.start(solid(2000, 2000), solid(2000, 2000));
      job2.cancel();
      await expectLater(job2.result, throwsA(isA<DiffCancelled>()));
    });
  });

  group('Image codec', () {
    test('decodes PNG and JPEG, rejects other formats and enforces the memory budget', () {
      final im = img.Image(width: 3, height: 2);
      im.setPixelRgb(1, 0, 255, 0, 0);
      final png = img.encodePng(im);
      final d = ImageCodec.decodeSync(png, name: 'a.png');
      expect(d.width, 3);
      expect(d.height, 2);
      expect(d.format, 'PNG');
      expect(d.argbAt(1, 0), 0xFFFF0000);
      final jpg = img.encodeJpg(img.Image(width: 8, height: 8), quality: 90);
      expect(ImageCodec.decodeSync(jpg).format, 'JPEG');
      expect(() => ImageCodec.decodeSync(Uint8List.fromList([1, 2, 3, 4])), throwsA(isA<ImageCodecException>()));
      expect(() => ImageCodec.decodeSync(png, budget: 5), throwsA(isA<ImageCodecException>()));
    });

    test('EXIF orientation is applied', () {
      final im = img.Image(width: 4, height: 2);
      im.exif.imageIfd.orientation = 6; // rotate 90° clockwise
      final jpg = img.encodeJpg(im);
      final d = ImageCodec.decodeSync(jpg);
      expect(d.width, 2);
      expect(d.height, 4);
    });

    test('PNG re-encode round-trips pixels', () {
      final src = withPixel(solid(5, 5), 2, 2, [1, 2, 3, 255]);
      final png = ImageCodec.encodePngSync(5, 5, src.rgba);
      final back = ImageCodec.decodeSync(png);
      expect(back.rgba, src.rgba);
    });
  });

  group('Annotation model', () {
    Annotation box(double x) => Annotation(tool: AnnotTool.rectangle, points: [Pt(x, 0), Pt(x + 10, 10)]);

    test('undo/redo restores marks in order and a new mark clears redo', () {
      final d = AnnotationDoc(100, 100);
      d.add(box(1));
      d.add(box(2));
      expect(d.items.length, 2);
      d.undo();
      expect(d.items.length, 1);
      expect(d.canRedo, isTrue);
      d.redo();
      expect(d.items.length, 2);
      d.undo();
      d.add(box(3));
      expect(d.canRedo, isFalse);
      expect(d.items.map((a) => a.start.x), [1, 3]);
    });

    test('crop is undoable and clamps to the image; clear is undoable', () {
      final d = AnnotationDoc(100, 50);
      d.add(const Annotation(tool: AnnotTool.crop, points: [Pt(-10, 5), Pt(60.4, 80)]));
      expect(d.crop, const CropRect(0, 5, 60, 50));
      expect(d.outputSize, (60, 45));
      d.add(box(1));
      d.clear();
      expect(d.isEmpty, isTrue);
      d.undo();
      expect(d.items.length, 1);
      expect(d.crop, isNotNull);
      d.undo();
      d.undo();
      expect(d.crop, isNull);
      expect(d.outputSize, (100, 50));
      expect(d.canUndo, isFalse);
    });

    test('tiny crops are ignored and history is bounded', () {
      final d = AnnotationDoc(10, 10);
      d.add(const Annotation(tool: AnnotTool.crop, points: [Pt(1, 1), Pt(2, 2)]));
      expect(d.crop, isNull);
      for (var i = 0; i < AnnotationDoc.maxHistory + 20; i++) {
        d.add(box(i.toDouble()));
      }
      var undos = 0;
      while (d.canUndo) {
        d.undo();
        undos++;
      }
      expect(undos, AnnotationDoc.maxHistory);
    });

    test('blur is flagged so export can warn', () {
      final d = AnnotationDoc(10, 10);
      expect(d.hasBlur, isFalse);
      d.add(const Annotation(tool: AnnotTool.blur, points: [Pt(0, 0), Pt(5, 5)]));
      expect(d.hasBlur, isTrue);
    });
  });
}
