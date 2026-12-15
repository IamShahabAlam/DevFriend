import 'dart:isolate';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// A decoded image as straight (non-premultiplied) RGBA8888 bytes, orientation already applied.
class RgbaImage {
  RgbaImage({required this.width, required this.height, required this.rgba, this.name = '', this.hasAlpha = false, this.format = ''});

  final int width;
  final int height;
  final Uint8List rgba;
  final String name;
  final bool hasAlpha; // source had a meaningful alpha channel
  final String format; // PNG / JPEG

  int get pixelCount => width * height;

  /// ARGB of pixel (x, y). Caller guarantees bounds.
  int argbAt(int x, int y) {
    final i = (y * width + x) * 4;
    return (rgba[i + 3] << 24) | (rgba[i] << 16) | (rgba[i + 1] << 8) | rgba[i + 2];
  }

  String get dimensions => '$width × $height px';
}

class ImageCodecException implements Exception {
  ImageCodecException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Decoding/encoding for the screenshot tools. All heavy work runs in a background isolate.
class ImageCodec {
  ImageCodec._();

  /// Decoded-memory budget per image: 16 megapixels = 64 MB of RGBA. Phone screenshots are 2-4 MP.
  static const maxPixels = 16000000;

  /// Max encoded file size accepted (protects against huge files before decoding).
  static const maxFileBytes = 60 * 1024 * 1024;

  static Future<RgbaImage> decode(Uint8List bytes, {String name = '', int budget = maxPixels}) =>
      Isolate.run(() => decodeSync(bytes, name: name, budget: budget));

  /// Synchronous decode (used inside isolates and unit tests). PNG and JPEG only; EXIF orientation is
  /// baked in so the pixels match what the user sees.
  static RgbaImage decodeSync(Uint8List bytes, {String name = '', int budget = maxPixels}) {
    if (bytes.isEmpty) throw ImageCodecException('The file is empty.');
    if (bytes.length > maxFileBytes) throw ImageCodecException('The file is larger than 60 MB.');
    final format = img.findFormatForData(bytes);
    final String label;
    final img.Decoder decoder;
    switch (format) {
      case img.ImageFormat.png:
        label = 'PNG';
        decoder = img.PngDecoder();
      case img.ImageFormat.jpg:
        label = 'JPEG';
        decoder = img.JpegDecoder();
      default:
        throw ImageCodecException('Unsupported image format. Choose a PNG or JPEG file.');
    }
    final info = decoder.startDecode(bytes);
    if (info == null) throw ImageCodecException('The image could not be read (corrupt or incomplete file).');
    if (info.width * info.height > budget) {
      throw ImageCodecException('The image is ${info.width} × ${info.height} px, above the ${(budget / 1e6).toStringAsFixed(0)} MP memory limit.');
    }
    var image = decoder.decode(bytes);
    if (image == null) throw ImageCodecException('The image could not be decoded.');
    image = img.bakeOrientation(image);
    final hasAlpha = image.hasAlpha && _alphaMeaningful(image);
    final rgba8 = image.convert(format: img.Format.uint8, numChannels: 4, alpha: 255);
    final out = Uint8List.fromList(rgba8.getBytes(order: img.ChannelOrder.rgba));
    return RgbaImage(width: rgba8.width, height: rgba8.height, rgba: out, name: name, hasAlpha: hasAlpha, format: label);
  }

  static bool _alphaMeaningful(img.Image im) {
    final step = (im.width * im.height / 4096).ceil().clamp(1, 1 << 30);
    var i = 0;
    for (final p in im) {
      if (i++ % step == 0 && p.aNormalized < 1) return true;
    }
    return false;
  }

  /// Encodes RGBA bytes as PNG (no metadata chunks: a re-encode strips EXIF/text).
  static Future<Uint8List> encodePng(int width, int height, Uint8List rgba) => Isolate.run(() => encodePngSync(width, height, rgba));

  static Uint8List encodePngSync(int width, int height, Uint8List rgba) {
    final im = img.Image.fromBytes(width: width, height: height, bytes: _buf(rgba), numChannels: 4, order: img.ChannelOrder.rgba);
    return img.encodePng(im);
  }

  /// Nearest-neighbour or bilinear resize of RGBA bytes (used for an explicit "scale to baseline" choice).
  static Uint8List resizeSync(RgbaImage src, int width, int height) {
    final im = img.Image.fromBytes(width: src.width, height: src.height, bytes: _buf(src.rgba), numChannels: 4, order: img.ChannelOrder.rgba);
    final r = img.copyResize(im, width: width, height: height, interpolation: img.Interpolation.linear);
    return Uint8List.fromList(r.getBytes(order: img.ChannelOrder.rgba));
  }
}

ByteBuffer _buf(Uint8List b) =>
    b.offsetInBytes == 0 && b.lengthInBytes == b.buffer.lengthInBytes ? b.buffer : Uint8List.fromList(b).buffer;
