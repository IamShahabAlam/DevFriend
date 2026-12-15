import 'dart:io';
import 'dart:typed_data';

import 'package:devfriend/features/network_lab/logic/speed_endpoints.dart';
import 'package:devfriend/features/network_lab/service/speed_test_runner.dart';
import 'package:flutter_test/flutter_test.dart';

/// Local fixture server on 127.0.0.1 (no internet): known byte counts, slow stream, upload counter, errors.
class _Fixture {
  late HttpServer server;
  int uploadedBytes = 0;
  int latencyHits = 0;

  String get base => 'http://127.0.0.1:${server.port}';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      switch (req.uri.path) {
        case '/down':
          final n = int.parse(req.uri.queryParameters['bytes'] ?? '0');
          if (n == 0) latencyHits++;
          res.contentLength = n;
          final chunk = Uint8List(64 * 1024);
          var left = n;
          while (left > 0) {
            final k = left < chunk.length ? left : chunk.length;
            res.add(k == chunk.length ? chunk : Uint8List.sublistView(chunk, 0, k));
            left -= k;
            await res.flush();
          }
          break;
        case '/slow':
          if (req.method == 'HEAD') break;
          final chunk = Uint8List(1000);
          for (var i = 0; i < 2000; i++) {
            res.add(chunk);
            await res.flush();
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          break;
        case '/up':
          var count = 0;
          await for (final c in req) {
            count += c.length;
          }
          uploadedBytes = count;
          res.write('$count');
          break;
        case '/err':
          res.statusCode = 500;
          break;
        default:
          res.statusCode = 404;
      }
      await res.close();
    } catch (_) {
      // client went away (cap/cancel): expected
    }
  }

  Future<void> stop() => server.close(force: true);
}

void main() {
  late _Fixture fx;
  setUp(() async {
    fx = _Fixture();
    await fx.start();
  });
  tearDown(() => fx.stop());

  const fast = SpeedTestLimits(maxDuration: Duration(seconds: 5), maxBytes: 2000000, warmup: Duration.zero, latencySamples: 5);

  test('measures known download/upload payloads, HTTPS latency samples and jitter', () async {
    final p = SpeedTestProvider(downloadTemplate: '${fx.base}/down?bytes={bytes}', uploadUrl: '${fx.base}/up');
    final progress = <SpeedProgress>[];
    final r = await SpeedTestRunner(limits: const SpeedTestLimits(maxDuration: Duration(seconds: 5), maxBytes: 1500000, warmup: Duration.zero, latencySamples: 5))
        .run(p, onProgress: progress.add);
    expect(r.download.bytes, 1500000);
    expect(r.upload.bytes, 1500000);
    expect(fx.uploadedBytes, 1500000, reason: 'server received exactly the counted upload bytes');
    expect(r.download.bps, greaterThan(0));
    expect(r.upload.bps, greaterThan(0));
    // Rate equals payload bits over the measured window (no fabricated value).
    final t = r.download.throughput!;
    expect(t.bitsPerSecond, closeTo(t.bytes * 8 / (t.windowMicros / 1e6), 1e-6));
    expect(r.latencySamplesMs.length, 4, reason: 'first sample (connection setup) discarded');
    expect(fx.latencyHits, 5);
    expect(r.jitterMs, isNotNull);
    expect(r.latencyMs, greaterThan(0));
    expect(progress.map((e) => e.phase).toSet(), containsAll([SpeedPhase.latency]));
    expect(r.download.cap, CapReason.bytes, reason: 'the payload equalled the configured byte cap');
  });

  test('a static download URL is cut at the byte cap and labelled', () async {
    final p = SpeedTestProvider(downloadTemplate: '${fx.base}/down?bytes=5000000');
    final r = await SpeedTestRunner(limits: fast).run(p);
    expect(r.download.cap, CapReason.bytes);
    expect(r.download.bytes, greaterThanOrEqualTo(2000000));
    expect(r.download.bytes, lessThan(5000000));
    expect(r.upload.skippedReason, isNotNull);
    expect(r.upload.bps, isNull);
  });

  test('a slow transfer stops at the time cap and is labelled', () async {
    final p = SpeedTestProvider(downloadTemplate: '${fx.base}/slow');
    final sw = Stopwatch()..start();
    final r = await SpeedTestRunner(limits: const SpeedTestLimits(maxDuration: Duration(milliseconds: 800), maxBytes: 25000000, warmup: Duration.zero, latencySamples: 2)).run(p);
    expect(r.download.cap, CapReason.time);
    expect(r.download.bytes, greaterThan(0));
    expect(r.download.bytes, lessThan(2000 * 1000));
    expect(sw.elapsed, lessThan(const Duration(seconds: 6)));
    // ~1000 bytes per 20 ms ≈ 400 kbit/s; allow generous scheduler tolerance.
    expect(r.download.bps, inInclusiveRange(50000, 2000000));
  });

  test('cancel stops the run with a cancelled failure', () async {
    final p = SpeedTestProvider(downloadTemplate: '${fx.base}/slow');
    final cancel = SpeedTestCancel();
    final run = SpeedTestRunner(limits: const SpeedTestLimits(maxDuration: Duration(seconds: 8), latencySamples: 2)).run(p, cancel: cancel, onProgress: (e) {
      if (e.phase == SpeedPhase.download) cancel.cancel();
    });
    await expectLater(run, throwsA(isA<SpeedTestFailure>().having((f) => f.cancelled, 'cancelled', true)));
  });

  test('cancel before start never transfers data', () async {
    final p = SpeedTestProvider(downloadTemplate: '${fx.base}/down?bytes={bytes}');
    final cancel = SpeedTestCancel()..cancel();
    await expectLater(SpeedTestRunner(limits: fast).run(p, cancel: cancel), throwsA(isA<SpeedTestFailure>().having((f) => f.code, 'code', 'cancelled')));
    expect(fx.latencyHits, 0);
  });

  test('unreachable endpoint gives a clear failure, never a number', () async {
    final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = s.port;
    await s.close();
    final p = SpeedTestProvider(downloadTemplate: 'http://127.0.0.1:$port/down?bytes={bytes}');
    await expectLater(
      SpeedTestRunner(limits: fast).run(p),
      throwsA(isA<SpeedTestFailure>().having((f) => f.code, 'code', 'unreachable').having((f) => f.message, 'message', contains('Could not reach'))),
    );
  });

  test('HTTP errors are reported with the status code', () async {
    final p = SpeedTestProvider(downloadTemplate: '${fx.base}/err');
    await expectLater(SpeedTestRunner(limits: fast).run(p), throwsA(isA<SpeedTestFailure>().having((f) => f.message, 'message', contains('HTTP 500'))));
  });
}
