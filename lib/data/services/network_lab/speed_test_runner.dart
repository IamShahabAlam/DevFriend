import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../../domain/network_lab/speed_endpoints.dart';
import '../../../domain/network_lab/speed_math.dart';

enum SpeedPhase { latency, download, upload }

/// Live progress. [fraction] is the progress of the current phase (0-1), time- or byte-based,
/// whichever is further along (each direction stops at whichever cap comes first).
class SpeedProgress {
  const SpeedProgress(this.phase, this.fraction, {this.bytes = 0, this.currentBps, this.elapsed = Duration.zero});
  final SpeedPhase phase;
  final double fraction;
  final int bytes;
  final double? currentBps;
  final Duration elapsed;
}

/// Why a direction stopped before the payload completed.
enum CapReason { time, bytes }

class DirectionResult {
  const DirectionResult({required this.bytes, required this.elapsed, this.throughput, this.cap, this.skippedReason});
  const DirectionResult.skipped(String reason) : this(bytes: 0, elapsed: Duration.zero, skippedReason: reason);

  final int bytes; // actual payload bytes transferred
  final Duration elapsed; // monotonic, request start to stop
  final Throughput? throughput;
  final CapReason? cap;
  final String? skippedReason;

  double? get bps => throughput?.bitsPerSecond;
}

class SpeedTestResult {
  const SpeedTestResult({
    required this.providerName,
    required this.host,
    required this.startedAt,
    required this.latencySamplesMs,
    required this.download,
    required this.upload,
  });

  final String providerName;
  final String host;
  final DateTime startedAt; // UTC
  final List<double> latencySamplesMs; // after discarding the connection-setup sample
  final DirectionResult download;
  final DirectionResult upload;

  double? get latencyMs => SpeedMath.median(latencySamplesMs);
  double? get jitterMs => SpeedMath.jitter(latencySamplesMs);
  int get totalBytes => download.bytes + upload.bytes;
}

/// A clear, user-presentable failure (never a fabricated number).
class SpeedTestFailure implements Exception {
  const SpeedTestFailure(this.message, {this.code = 'error'});
  final String message;
  final String code; // unreachable | timeout | http | tls | cancelled | error
  bool get cancelled => code == 'cancelled';
  @override
  String toString() => message;
}

/// User cancellation shared by every request of one run.
class SpeedTestCancel {
  final _tokens = <CancelToken>{};
  final _listeners = <void Function()>[];
  bool _cancelled = false;
  bool get isCancelled => _cancelled;

  CancelToken _token() {
    final t = CancelToken();
    if (_cancelled) t.cancel('user');
    _tokens.add(t);
    return t;
  }

  void _onCancel(void Function() f) => _listeners.add(f);

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final t in _tokens) {
      if (!t.isCancelled) t.cancel('user');
    }
    for (final f in List.of(_listeners)) {
      f();
    }
  }
}

/// Measures latency, download and upload against a [SpeedTestProvider] with dio over a monotonic clock.
class SpeedTestRunner {
  SpeedTestRunner({this.limits = const SpeedTestLimits(), Dio? dio}) : _dio = dio ?? Dio();

  final SpeedTestLimits limits;
  final Dio _dio;

  static const _chunkSize = 64 * 1024;
  static final Uint8List _payload = _testBytes();

  /// Non-sensitive, incompressible test bytes (fixed-seed pseudo-random).
  static Uint8List _testBytes() {
    final r = Random(0x5eed);
    return Uint8List.fromList(List<int>.generate(_chunkSize, (_) => r.nextInt(256)));
  }

  Options _opts(ResponseType type, {Map<String, dynamic>? headers}) => Options(
        responseType: type,
        headers: {'Cache-Control': 'no-cache', ...?headers},
        followRedirects: true,
        receiveTimeout: const Duration(seconds: 15),
        sendTimeout: const Duration(seconds: 15),
        validateStatus: (s) => s != null && s >= 200 && s < 300,
      );

  Future<SpeedTestResult> run(SpeedTestProvider p, {SpeedTestCancel? cancel, void Function(SpeedProgress)? onProgress}) async {
    final c = cancel ?? SpeedTestCancel();
    final started = DateTime.now().toUtc();
    _dio.options.connectTimeout = const Duration(seconds: 10);
    try {
      final lat = await _latency(p, c, onProgress);
      final down = await _download(p, c, onProgress);
      final up = p.uploadUri == null ? const DirectionResult.skipped('Upload URL not configured') : await _upload(p, c, onProgress);
      return SpeedTestResult(providerName: p.name, host: p.host, startedAt: started, latencySamplesMs: lat, download: down, upload: up);
    } on SpeedTestFailure {
      rethrow;
    } catch (e) {
      throw _map(e, 'test', p.host, c);
    } finally {
      _dio.close(force: true);
    }
  }

  /// Several small HTTPS requests; the first (connection + TLS setup) is discarded.
  Future<List<double>> _latency(SpeedTestProvider p, SpeedTestCancel c, void Function(SpeedProgress)? onProgress) async {
    final out = <double>[];
    var useHead = p.latencyUsesHead;
    final n = max(2, limits.latencySamples);
    for (var i = 0; i < n; i++) {
      if (c.isCancelled) throw const SpeedTestFailure('Speed test cancelled', code: 'cancelled');
      final token = c._token();
      final sw = Stopwatch()..start();
      try {
        if (useHead) {
          await _dio.headUri<void>(p.latencyUri, options: _opts(ResponseType.plain), cancelToken: token);
          sw.stop();
        } else {
          final r = await _dio.getUri<ResponseBody>(p.latencyUri, options: _opts(ResponseType.stream), cancelToken: token);
          sw.stop();
          var drained = 0;
          await for (final chunk in r.data!.stream) {
            drained += chunk.length;
            if (drained > 64 * 1024) break; // not a tiny response: stop reading (connection is dropped)
          }
        }
      } on DioException catch (e) {
        if (useHead && e.type == DioExceptionType.badResponse && (e.response?.statusCode == 405 || e.response?.statusCode == 501)) {
          useHead = false; // server does not support HEAD: retry this sample with GET
          i--;
          continue;
        }
        throw _map(e, 'latency', p.host, c);
      }
      if (i > 0) out.add(sw.elapsedMicroseconds / 1000);
      onProgress?.call(SpeedProgress(SpeedPhase.latency, (i + 1) / n));
    }
    return out;
  }

  Future<DirectionResult> _download(SpeedTestProvider p, SpeedTestCancel c, void Function(SpeedProgress)? onProgress) async {
    final sw = Stopwatch()..start();
    final token = c._token();
    final samples = <TransferSample>[];
    var bytes = 0;
    var capFired = false;
    final capTimer = Timer(limits.maxDuration, () {
      capFired = true;
      if (!token.isCancelled) token.cancel('cap');
    });
    try {
      final Response<ResponseBody> r;
      try {
        r = await _dio.getUri<ResponseBody>(p.downloadUri(limits.maxBytes), options: _opts(ResponseType.stream), cancelToken: token);
      } on DioException catch (e) {
        if (capFired && e.type == DioExceptionType.cancel) throw SpeedTestFailure('No download data within ${limits.maxDuration.inSeconds} s from ${p.host}.', code: 'timeout');
        rethrow;
      }
      final done = Completer<CapReason?>();
      late final StreamSubscription<Uint8List> sub;
      var lastReport = 0;
      void finish(CapReason? reason) {
        if (done.isCompleted) return;
        sub.cancel();
        done.complete(reason);
      }

      sub = r.data!.stream.listen(
        (chunk) {
          bytes += chunk.length;
          final t = sw.elapsedMicroseconds;
          samples.add(TransferSample(t, bytes));
          if (onProgress != null && t - lastReport > 100000) {
            lastReport = t;
            onProgress(SpeedProgress(SpeedPhase.download, _fraction(bytes, sw.elapsed), bytes: bytes, currentBps: SpeedMath.throughput(samples, warmup: Duration.zero)?.bitsPerSecond, elapsed: sw.elapsed));
          }
          if (bytes >= limits.maxBytes) finish(CapReason.bytes);
        },
        onError: (Object e, StackTrace st) {
          if (done.isCompleted) return;
          if (capFired) {
            finish(CapReason.time);
          } else {
            done.completeError(e, st);
          }
        },
        onDone: () => finish(null),
        cancelOnError: true,
      );
      capTimer.cancel();
      final remaining = limits.maxDuration - sw.elapsed;
      final timer = Timer(remaining.isNegative ? Duration.zero : remaining, () => finish(CapReason.time));
      c._onCancel(() {
        if (!done.isCompleted) {
          sub.cancel();
          done.completeError(const SpeedTestFailure('Speed test cancelled', code: 'cancelled'));
        }
      });
      final CapReason? cap;
      try {
        cap = await done.future;
      } finally {
        timer.cancel();
      }
      sw.stop();
      if (bytes == 0) throw SpeedTestFailure('The download endpoint returned no data (${p.host}).', code: 'http');
      return DirectionResult(bytes: bytes, elapsed: sw.elapsed, throughput: SpeedMath.throughput(samples, warmup: limits.warmup), cap: cap);
    } catch (e) {
      throw _map(e, 'download', p.host, c);
    } finally {
      capTimer.cancel();
    }
  }

  Future<DirectionResult> _upload(SpeedTestProvider p, SpeedTestCancel c, void Function(SpeedProgress)? onProgress) async {
    final total = limits.maxBytes;
    final sw = Stopwatch()..start();
    final token = c._token();
    final samples = <TransferSample>[];
    var sent = 0;
    var capFired = false;
    var lastReport = 0;
    final capTimer = Timer(limits.maxDuration, () {
      capFired = true;
      if (!token.isCancelled) token.cancel('cap');
    });

    // Bytes are counted when the HTTP client pulls the next chunk, i.e. after the previous one was accepted
    // by the socket (back-pressure). A time-capped run may therefore include up to one socket buffer of data.
    Stream<List<int>> body() async* {
      while (sent < total && !token.isCancelled) {
        final n = min(_chunkSize, total - sent);
        yield n == _chunkSize ? _payload : Uint8List.sublistView(_payload, 0, n);
        sent += n;
        final t = sw.elapsedMicroseconds;
        samples.add(TransferSample(t, sent));
        if (onProgress != null && t - lastReport > 100000) {
          lastReport = t;
          onProgress(SpeedProgress(SpeedPhase.upload, _fraction(sent, sw.elapsed), bytes: sent, currentBps: SpeedMath.throughput(samples, warmup: Duration.zero)?.bitsPerSecond, elapsed: sw.elapsed));
        }
      }
    }

    try {
      await _dio.postUri<String>(
        p.uploadUri!,
        data: body(),
        options: _opts(ResponseType.plain, headers: {Headers.contentLengthHeader: total, Headers.contentTypeHeader: 'application/octet-stream'}),
        cancelToken: token,
      );
      sw.stop();
      samples.add(TransferSample(sw.elapsedMicroseconds, sent)); // server acknowledged the full body
      return DirectionResult(bytes: sent, elapsed: sw.elapsed, throughput: SpeedMath.throughput(samples, warmup: limits.warmup), cap: sent >= limits.maxBytes ? CapReason.bytes : null);
    } on DioException catch (e) {
      sw.stop();
      if (capFired && e.type == DioExceptionType.cancel && !c.isCancelled) {
        if (sent == 0) throw SpeedTestFailure('The upload did not start within ${limits.maxDuration.inSeconds} s (${p.host}).', code: 'timeout');
        return DirectionResult(bytes: sent, elapsed: sw.elapsed, throughput: SpeedMath.throughput(samples, warmup: limits.warmup), cap: CapReason.time);
      }
      throw _map(e, 'upload', p.host, c);
    } catch (e) {
      throw _map(e, 'upload', p.host, c);
    } finally {
      capTimer.cancel();
    }
  }

  double _fraction(int bytes, Duration elapsed) =>
      max(bytes / limits.maxBytes, elapsed.inMicroseconds / max(1, limits.maxDuration.inMicroseconds)).clamp(0.0, 1.0).toDouble();

  SpeedTestFailure _map(Object e, String what, String host, SpeedTestCancel c) {
    if (e is SpeedTestFailure) return e;
    if (c.isCancelled) return const SpeedTestFailure('Speed test cancelled', code: 'cancelled');
    if (e is DioException) {
      switch (e.type) {
        case DioExceptionType.cancel:
          return const SpeedTestFailure('Speed test cancelled', code: 'cancelled');
        case DioExceptionType.connectionTimeout:
          return SpeedTestFailure('Timed out connecting to $host. You may be offline or the endpoint is unreachable.', code: 'timeout');
        case DioExceptionType.receiveTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.transformTimeout:
          return SpeedTestFailure('The $what stalled: no data moved for 15 s ($host).', code: 'timeout');
        case DioExceptionType.badResponse:
          return SpeedTestFailure('The $what endpoint responded with HTTP ${e.response?.statusCode} ($host).', code: 'http');
        case DioExceptionType.badCertificate:
          return SpeedTestFailure('The TLS certificate of $host was rejected. DevFriend never bypasses certificate checks.', code: 'tls');
        case DioExceptionType.connectionError:
        case DioExceptionType.unknown:
          if (e.error is HandshakeException) return SpeedTestFailure('Secure connection to $host failed (TLS handshake).', code: 'tls');
          return SpeedTestFailure('Could not reach $host. You may be offline or the endpoint is unreachable.', code: 'unreachable');
      }
    }
    if (e is SocketException) return SpeedTestFailure('Could not reach $host. You may be offline or the endpoint is unreachable.', code: 'unreachable');
    return SpeedTestFailure('The $what failed: $e', code: 'error');
  }
}
