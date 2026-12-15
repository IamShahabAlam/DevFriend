import 'dart:typed_data';

import 'package:devfriend/features/dev_toolkit/logic/image_tools.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  group('Image utilities (KIT-17)', () {
    final src = img.encodePng(img.Image(width: 400, height: 300, numChannels: 4)..clear(img.ColorRgba8(10, 20, 30, 128)));

    test('probe reads format and dimensions; non-images are rejected', () {
      final i = ImageTools.probe(src);
      expect((i.width, i.height, i.format), (400, 300, 'PNG'));
      expect(() => ImageTools.probe(Uint8List.fromList([1, 2, 3, 4, 5])), throwsA(isA<ImageError>()));
    });

    test('fitSize keeps the aspect ratio by default', () {
      expect(ImageTools.fitSize(400, 300, 200, null), (200, 150));
      expect(ImageTools.fitSize(400, 300, null, 150), (200, 150));
      expect(ImageTools.fitSize(400, 300, 100, 100), (100, 75));
      expect(ImageTools.fitSize(400, 300, 100, 100, keepAspect: false), (100, 100));
      expect(ImageTools.fitSize(400, 300, null, null), (400, 300));
    });

    test('resize + convert keeps the aspect ratio and leaves the source bytes unchanged', () async {
      final before = Uint8List.fromList(src);
      final r = await ImageTools.processInBackground(src, width: 200, format: ImageOutFormat.jpeg, quality: 70);
      expect((r.width, r.height), (200, 150));
      expect(img.decodeJpg(r.bytes)!.width, 200);
      expect(r.notes.join(), contains('transparency'));
      expect(src, before);
      final png = ImageTools.process(src, width: 100, format: ImageOutFormat.png);
      expect(img.decodePng(png.bytes)!.height, 75);
      expect(ImageTools.process(src, format: ImageOutFormat.bmp).bytes.sublist(0, 2), [0x42, 0x4d]);
    });

    test('invalid sizes are rejected', () {
      expect(() => ImageTools.process(src, width: 0), throwsA(isA<ImageError>()));
      expect(() => ImageTools.process(src, width: ImageTools.maxDimension + 1), throwsA(isA<ImageError>()));
    });

    test('generated samples are real, decodable images', () {
      final photo = img.decodeJpg(SampleImages.photoSample())!;
      expect((photo.width, photo.height), (1600, 1000));
      final ocr = img.decodePng(SampleImages.ocrSample())!;
      expect(ocr.width, greaterThan(1000));
      // Dark text pixels exist on the white page.
      var dark = 0;
      for (var y = 0; y < ocr.height; y += 3) {
        for (var x = 0; x < ocr.width; x += 3) {
          if (ocr.getPixel(x, y).r < 100) dark++;
        }
      }
      expect(dark, greaterThan(200));
      expect(SampleImages.ocrLines, isNotEmpty);
    });
  });
}
