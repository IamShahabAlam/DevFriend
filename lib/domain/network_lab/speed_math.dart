/// Speed-test math (spec §6.5). Pure functions, unit-tested.
library;

/// One observation during a transfer: monotonic time since the request started, cumulative payload bytes.
class TransferSample {
  const TransferSample(this.micros, this.bytes);
  final int micros;
  final int bytes;
}

/// Throughput computed from actual payload bytes over monotonic time.
class Throughput {
  const Throughput({required this.bitsPerSecond, required this.bytes, required this.windowMicros, required this.warmupExcluded});
  final double bitsPerSecond;
  final int bytes; // bytes inside the measured window
  final int windowMicros;
  final bool warmupExcluded; // true when the warm-up period was left out of the rate
}

class SpeedMath {
  SpeedMath._();

  /// Shortest window (after warm-up) that is used on its own; otherwise the whole transfer is used.
  static const minSteadyWindow = Duration(milliseconds: 500);

  /// Mean absolute difference of consecutive latency samples (the jitter definition shown in the UI).
  /// Returns `null` with fewer than two samples.
  static double? jitter(List<double> samples) {
    if (samples.length < 2) return null;
    var sum = 0.0;
    for (var i = 1; i < samples.length; i++) {
      sum += (samples[i] - samples[i - 1]).abs();
    }
    return sum / (samples.length - 1);
  }

  static double? median(List<double> samples) {
    if (samples.isEmpty) return null;
    final s = List<double>.of(samples)..sort();
    final mid = s.length ~/ 2;
    return s.length.isOdd ? s[mid] : (s[mid - 1] + s[mid]) / 2;
  }

  /// Throughput from transfer samples (times measured from the request start).
  ///
  /// Warm-up: samples in the first [warmup] after the first payload byte are excluded (TCP slow start,
  /// connection setup) when at least [minSteadyWindow] of data remains after it. Otherwise the whole
  /// transfer from request start is used (which includes request latency, so it errs on the low side).
  /// Returns `null` when nothing measurable was transferred.
  static Throughput? throughput(List<TransferSample> samples, {Duration warmup = const Duration(seconds: 1)}) {
    if (samples.isEmpty) return null;
    final last = samples.last;
    if (last.bytes <= 0) return null;
    final first = samples.firstWhere((s) => s.bytes > 0);
    final warmEnd = first.micros + warmup.inMicroseconds;
    if (warmup > Duration.zero) {
      final idx = samples.indexWhere((s) => s.micros >= warmEnd);
      if (idx >= 0) {
        final w = samples[idx];
        final window = last.micros - w.micros;
        final bytes = last.bytes - w.bytes;
        if (window >= minSteadyWindow.inMicroseconds && bytes > 0) {
          return Throughput(bitsPerSecond: bytes * 8 / (window / 1e6), bytes: bytes, windowMicros: window, warmupExcluded: true);
        }
      }
    }
    if (last.micros <= 0) return null;
    return Throughput(bitsPerSecond: last.bytes * 8 / (last.micros / 1e6), bytes: last.bytes, windowMicros: last.micros, warmupExcluded: false);
  }

  /// bits/s → whole kbps (decimal), used when saving a measurement as the baseline.
  static int bpsToKbps(double bps) => (bps / 1000).round();
}
