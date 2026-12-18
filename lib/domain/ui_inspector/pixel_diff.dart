import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'image_codec.dart';

/// How two images of different sizes are brought to a common grid. The choice is always explicit and
/// is recorded in the result (spec §10.3).
enum DiffAlignment {
  exact('Same size, 1:1'),
  cropTopLeft('Crop to the common top-left area'),
  scaleToBaseline('Scale current to the baseline size');

  const DiffAlignment(this.label);
  final String label;
}

class DiffResult {
  DiffResult({
    required this.width,
    required this.height,
    required this.differing,
    required this.threshold,
    required this.alignment,
    required this.transformNote,
    required this.mask,
    required this.maxDelta,
  });

  final int width;
  final int height;
  final int differing;
  final int threshold;
  final DiffAlignment alignment;
  final String transformNote; // recorded transformation, shown and exported
  final Uint8List mask; // RGBA visualisation: differing pixels highlighted over a dimmed baseline
  final int maxDelta; // largest channel difference seen

  int get total => width * height;
  double get percent => total == 0 ? 0 : differing * 100 / total;

  String get percentLabel {
    if (differing == 0) return '0%';
    final p = percent;
    if (p < 0.01) return '< 0.01%';
    return '${p.toStringAsFixed(2)}%';
  }

  String summary({required String baseline, required String current}) => [
        'DevFriend screenshot comparison',
        'Baseline: $baseline',
        'Current: $current',
        'Alignment: ${alignment.label}. $transformNote',
        'Compared region: $width × $height px',
        'Threshold: ${threshold == 0 ? 'exact (any channel difference)' : 'channel difference > $threshold'}',
        'Differing pixels: $differing of $total ($percentLabel)',
        'Note: a pixel difference is not a structural UI regression test.',
      ].join('\n');
}

class DiffException implements Exception {
  DiffException(this.message);
  final String message;
  @override
  String toString() => message;
}

class DiffCancelled implements Exception {
  @override
  String toString() => 'Comparison cancelled';
}

/// A running comparison in a background isolate with progress (0..1) and cancel.
class DiffJob {
  DiffJob._(this.progress, this.result, this._cancel);
  final Stream<double> progress;
  final Future<DiffResult> result;
  final void Function() _cancel;
  void cancel() => _cancel();
}

class PixelDiff {
  PixelDiff._();

  /// Pure comparison (unit-tested). A pixel differs when any RGBA channel differs by more than
  /// [threshold] (0 = exact).
  static DiffResult computeSync(RgbaImage a, RgbaImage b, {DiffAlignment alignment = DiffAlignment.exact, int threshold = 0, void Function(double)? onProgress}) {
    if (threshold < 0 || threshold > 255) throw DiffException('Threshold must be between 0 and 255.');
    final sameSize = a.width == b.width && a.height == b.height;
    late final int w, h;
    late final Uint8List bBytes;
    late final int bStride;
    String note;
    switch (alignment) {
      case DiffAlignment.exact:
        if (!sameSize) {
          throw DiffException('The images have different sizes (${a.dimensions} vs ${b.dimensions}). Choose how to align them.');
        }
        w = a.width;
        h = a.height;
        bBytes = b.rgba;
        bStride = b.width;
        note = 'No transformation.';
      case DiffAlignment.cropTopLeft:
        w = math.min(a.width, b.width);
        h = math.min(a.height, b.height);
        bBytes = b.rgba;
        bStride = b.width;
        note = sameSize ? 'No transformation (same size).' : 'Both images cropped to $w × $h px from the top-left corner; pixels outside were not compared.';
      case DiffAlignment.scaleToBaseline:
        w = a.width;
        h = a.height;
        if (sameSize) {
          bBytes = b.rgba;
          note = 'No transformation (same size).';
        } else {
          bBytes = ImageCodec.resizeSync(b, w, h);
          note = 'Current scaled from ${b.dimensions} to $w × $h px (bilinear); interpolation itself can create differences.';
        }
        bStride = w;
    }
    final mask = Uint8List(w * h * 4);
    var diff = 0;
    var maxDelta = 0;
    final aBytes = a.rgba;
    final step = math.max(1, h ~/ 50);
    for (var y = 0; y < h; y++) {
      final ra = y * a.width * 4;
      final rb = y * bStride * 4;
      final rm = y * w * 4;
      for (var x = 0; x < w; x++) {
        final ia = ra + x * 4, ib = rb + x * 4, im = rm + x * 4;
        var d = (aBytes[ia] - bBytes[ib]).abs();
        final dg = (aBytes[ia + 1] - bBytes[ib + 1]).abs();
        if (dg > d) d = dg;
        final db = (aBytes[ia + 2] - bBytes[ib + 2]).abs();
        if (db > d) d = db;
        final da = (aBytes[ia + 3] - bBytes[ib + 3]).abs();
        if (da > d) d = da;
        if (d > maxDelta) maxDelta = d;
        if (d > threshold) {
          diff++;
          mask[im] = 255;
          mask[im + 1] = 0;
          mask[im + 2] = 80;
          mask[im + 3] = 255;
        } else {
          final lum = (aBytes[ia] * 54 + aBytes[ia + 1] * 183 + aBytes[ia + 2] * 19) >> 8;
          final g = 150 + (lum * 90 >> 8);
          mask[im] = g;
          mask[im + 1] = g;
          mask[im + 2] = g;
          mask[im + 3] = 255;
        }
      }
      if (onProgress != null && y % step == 0) onProgress(y / h);
    }
    onProgress?.call(1);
    return DiffResult(width: w, height: h, differing: diff, threshold: threshold, alignment: alignment, transformNote: note, mask: mask, maxDelta: maxDelta);
  }

  /// Runs [computeSync] in a background isolate. Cancelling kills the isolate immediately.
  static DiffJob start(RgbaImage a, RgbaImage b, {DiffAlignment alignment = DiffAlignment.exact, int threshold = 0}) {
    final progress = StreamController<double>.broadcast();
    final completer = Completer<DiffResult>();
    final port = ReceivePort();
    final errors = ReceivePort(); // uncaught isolate errors (e.g. out of memory) must not leave the job hanging
    Isolate? isolate;
    var done = false;

    void finish() {
      done = true;
      port.close();
      errors.close();
      if (!progress.isClosed) progress.close();
    }

    port.listen((msg) {
      if (msg is double) {
        if (!progress.isClosed) progress.add(msg);
      } else if (msg is DiffResult) {
        if (!completer.isCompleted) completer.complete(msg);
        finish();
      } else if (msg is List && msg.isNotEmpty && msg.first == 'error') {
        if (!completer.isCompleted) completer.completeError(DiffException(msg[1] as String));
        finish();
      }
    });

    errors.listen((msg) {
      if (!completer.isCompleted) completer.completeError(DiffException('The comparison stopped unexpectedly. Try smaller images.'));
      finish();
    });

    final req = _DiffRequest(port.sendPort, a, b, alignment, threshold);
    Isolate.spawn(_entry, req, errorsAreFatal: true, onError: errors.sendPort).then((i) {
      isolate = i;
      if (done) i.kill(priority: Isolate.immediate);
    }, onError: (Object e) {
      if (!completer.isCompleted) completer.completeError(DiffException('Could not start the comparison: $e'));
      finish();
    });

    void cancel() {
      if (done) return;
      isolate?.kill(priority: Isolate.immediate);
      if (!completer.isCompleted) completer.completeError(DiffCancelled());
      finish();
    }

    return DiffJob._(progress.stream, completer.future, cancel);
  }

  static void _entry(_DiffRequest r) {
    try {
      final res = computeSync(r.a, r.b, alignment: r.alignment, threshold: r.threshold, onProgress: r.port.send);
      Isolate.exit(r.port, res);
    } catch (e) {
      r.port.send(['error', e is DiffException ? e.message : 'Comparison failed: $e']);
    }
  }
}

class _DiffRequest {
  _DiffRequest(this.port, this.a, this.b, this.alignment, this.threshold);
  final SendPort port;
  final RgbaImage a;
  final RgbaImage b;
  final DiffAlignment alignment;
  final int threshold;
}
