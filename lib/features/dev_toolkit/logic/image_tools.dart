import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// KIT-17 image resize/compress/convert with `package:image`, run off the UI isolate. The source
/// bytes are only read; the result is a new byte array (the original file is never modified).
///
/// WebP: `package:image` can decode WebP but has no WebP encoder, so WebP output is not offered.
enum ImageOutFormat {
  jpeg('JPEG', 'jpg', 'image/jpeg'),
  png('PNG', 'png', 'image/png'),
  bmp('BMP', 'bmp', 'image/bmp');

  const ImageOutFormat(this.label, this.ext, this.mime);
  final String label;
  final String ext;
  final String mime;
}

class ImageInfoResult {
  const ImageInfoResult(this.width, this.height, this.format, this.bytes, {this.hasAlpha = false, this.frames = 1});
  final int width;
  final int height;
  final String format;
  final int bytes;
  final bool hasAlpha;
  final int frames;
}

class ImageJobResult {
  const ImageJobResult(this.bytes, this.width, this.height, this.format, {this.notes = const []});
  final Uint8List bytes;
  final int width;
  final int height;
  final ImageOutFormat format;
  final List<String> notes;
}

class ImageError implements Exception {
  const ImageError(this.message);
  final String message;
  @override
  String toString() => message;
}

class ImageTools {
  ImageTools._();

  static const maxPixels = 40000000; // ~40 MP decode budget
  static const maxDimension = 10000;

  static String _formatName(img.ImageFormat f) => switch (f) {
        img.ImageFormat.jpg => 'JPEG',
        img.ImageFormat.png => 'PNG',
        img.ImageFormat.gif => 'GIF',
        img.ImageFormat.webp => 'WebP',
        img.ImageFormat.bmp => 'BMP',
        img.ImageFormat.tiff => 'TIFF',
        img.ImageFormat.tga => 'TGA',
        img.ImageFormat.ico => 'ICO',
        img.ImageFormat.psd => 'PSD',
        img.ImageFormat.exr => 'EXR',
        img.ImageFormat.pnm => 'PNM',
        img.ImageFormat.pvr => 'PVR',
        img.ImageFormat.cur => 'CUR',
        _ => 'Unknown',
      };

  /// Reads the header only (fast) to report format and dimensions.
  static ImageInfoResult probe(Uint8List bytes) {
    final decoder = img.findDecoderForData(bytes);
    if (decoder == null) throw const ImageError('This file is not an image format DevFriend can read (JPEG, PNG, GIF, WebP, BMP, TIFF...). HEIC is not supported.');
    final info = decoder.startDecode(bytes);
    if (info == null) throw const ImageError('The image header could not be read: the file may be damaged.');
    return ImageInfoResult(info.width, info.height, _formatName(decoder.format), bytes.length, frames: info.numFrames);
  }

  /// Target size keeping the aspect ratio. A null side is derived; both null keeps the original size.
  static (int, int) fitSize(int srcW, int srcH, int? w, int? h, {bool keepAspect = true}) {
    if (w == null && h == null) return (srcW, srcH);
    if (!keepAspect) return (w ?? srcW, h ?? srcH);
    if (w != null && h != null) {
      // Fit inside the box.
      final scale = (w / srcW) < (h / srcH) ? w / srcW : h / srcH;
      return ((srcW * scale).round().clamp(1, maxDimension), (srcH * scale).round().clamp(1, maxDimension));
    }
    if (w != null) return (w, (srcH * w / srcW).round().clamp(1, maxDimension));
    return ((srcW * h! / srcH).round().clamp(1, maxDimension), h);
  }

  static ImageJobResult process(Uint8List src, {int? width, int? height, bool keepAspect = true, ImageOutFormat format = ImageOutFormat.jpeg, int quality = 85, int pngLevel = 6}) {
    final info = probe(src);
    if (info.width * info.height > maxPixels) throw ImageError('The image is ${info.width}×${info.height}; images above ${maxPixels ~/ 1000000} megapixels are not processed to avoid running out of memory.');
    if ((width != null && (width < 1 || width > maxDimension)) || (height != null && (height < 1 || height > maxDimension))) {
      throw const ImageError('Width and height must be between 1 and $maxDimension px.');
    }
    final decoded = img.decodeImage(src);
    if (decoded == null) throw const ImageError('The image could not be decoded: the file may be damaged.');
    final notes = <String>[];
    var image = img.bakeOrientation(decoded); // apply EXIF rotation so the output looks like the preview
    if (info.frames > 1) notes.add('Only the first frame of the animated image is kept.');
    final (tw, th) = fitSize(image.width, image.height, width, height, keepAspect: keepAspect);
    if (tw != image.width || th != image.height) {
      image = img.copyResize(image, width: tw, height: th, interpolation: img.Interpolation.average);
    }
    Uint8List out;
    switch (format) {
      case ImageOutFormat.jpeg:
        if (image.hasAlpha) {
          notes.add('JPEG has no transparency: transparent areas were filled with white.');
          final bg = img.Image(width: image.width, height: image.height, numChannels: 3);
          img.fill(bg, color: img.ColorRgb8(255, 255, 255));
          image = img.compositeImage(bg, image);
        }
        out = img.encodeJpg(image, quality: quality.clamp(1, 100));
      case ImageOutFormat.png:
        out = img.encodePng(image, level: pngLevel.clamp(0, 9));
      case ImageOutFormat.bmp:
        out = img.encodeBmp(image);
    }
    notes.add('EXIF and other metadata are not copied to the output.');
    return ImageJobResult(out, image.width, image.height, format, notes: notes);
  }

  /// [process] in a background isolate.
  static Future<ImageJobResult> processInBackground(Uint8List src, {int? width, int? height, bool keepAspect = true, ImageOutFormat format = ImageOutFormat.jpeg, int quality = 85, int pngLevel = 6}) =>
      Isolate.run(() => process(src, width: width, height: height, keepAspect: keepAspect, format: format, quality: quality, pngLevel: pngLevel));
}

/// Fictional sample inputs generated on the device (no bundled photos, nothing downloaded). Pure Dart,
/// safe to call in an isolate.
class SampleImages {
  SampleImages._();

  /// The text drawn by [ocrSample], so the user can compare it with what the OCR model returns.
  static const ocrLines = ['DEVFRIEND SAMPLE', 'Order 2026-0042', 'Total 128.50', 'Ada Example'];

  /// A landscape JPEG (gradient, shapes and a label) for trying resize/compress/convert.
  static Uint8List photoSample({int width = 1600, int height = 1000}) {
    final image = img.Image(width: width, height: height, numChannels: 3);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final r = (40 + 180 * x / width).round();
        final g = (90 + 100 * y / height).round();
        final b = (200 - 120 * x / width).round();
        image.setPixelRgb(x, y, r, g, b);
      }
    }
    img.fillCircle(image, x: width ~/ 3, y: height ~/ 2, radius: height ~/ 4, color: img.ColorRgb8(250, 204, 21));
    img.fillRect(image, x1: width * 3 ~/ 5, y1: height ~/ 4, x2: width * 9 ~/ 10, y2: height * 3 ~/ 4, color: img.ColorRgb8(255, 255, 255));
    img.drawString(image, 'DevFriend sample', font: img.arial48, x: width * 3 ~/ 5 + 24, y: height ~/ 2 - 24, color: img.ColorRgb8(20, 32, 51));
    return img.encodeJpg(image, quality: 90);
  }

  /// A clean, high-contrast PNG with [ocrLines] in a large font: a "clear" OCR test input.
  static Uint8List ocrSample() {
    const lineHeight = 90;
    final image = img.Image(width: 1100, height: 80 + ocrLines.length * lineHeight, numChannels: 3);
    img.fill(image, color: img.ColorRgb8(255, 255, 255));
    for (var i = 0; i < ocrLines.length; i++) {
      img.drawString(image, ocrLines[i], font: img.arial48, x: 60, y: 50 + i * lineHeight, color: img.ColorRgb8(0, 0, 0));
    }
    // Upscale 1.5x so glyph strokes are thick enough for reliable recognition.
    final big = img.copyResize(image, width: (image.width * 1.5).round(), interpolation: img.Interpolation.cubic);
    return img.encodePng(big);
  }
}
