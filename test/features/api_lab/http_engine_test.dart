import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:devfriend/features/api_lab/engine/cookie_jar.dart';
import 'package:devfriend/features/api_lab/engine/http_engine.dart';
import 'package:devfriend/features/api_lab/logic/http_types.dart';

/// Deterministic local fixture server on 127.0.0.1 (no internet).
class FixtureServer {
  late HttpServer server;
  int get port => server.port;
  String get base => 'http://127.0.0.1:$port';
  String get altBase => 'http://localhost:$port';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen(_handle);
  }

  Future<void> stop() => server.close(force: true);

  Future<void> _handle(HttpRequest r) async {
    final res = r.response;
    final path = r.uri.path;
    try {
      if (path == '/echo') {
        final body = await r.fold<BytesBuilder>(BytesBuilder(), (b, c) => b..add(c)).then((b) => b.takeBytes());
        final headers = <List<String>>[];
        r.headers.forEach((k, v) {
          for (final x in v) {
            headers.add([k, x]);
          }
        });
        res.headers.contentType = ContentType.json;
        res.write(
          jsonEncode({'method': r.method, 'headers': headers, 'body': base64.encode(body), 'query': r.uri.query}),
        );
      } else if (path.startsWith('/status/')) {
        res.statusCode = int.parse(path.split('/').last);
        res.write('status body');
      } else if (path.startsWith('/redirect/')) {
        res.statusCode = int.parse(path.split('/').last);
        res.headers.set('location', r.uri.queryParameters['to'] ?? '/echo');
      } else if (path == '/cross') {
        res.statusCode = 302;
        res.headers.set('location', '$altBase/echo');
      } else if (path.startsWith('/loop/')) {
        final n = int.parse(path.split('/').last);
        res.statusCode = 302;
        res.headers.set('location', '/loop/${n + 1}');
      } else if (path == '/delay') {
        await Future<void>.delayed(Duration(milliseconds: int.parse(r.uri.queryParameters['ms'] ?? '2000')));
        res.write('late');
      } else if (path == '/slowbody') {
        res.headers.contentLength = 100000;
        res.add(List.filled(1000, 65));
        await res.flush();
        await Future<void>.delayed(const Duration(seconds: 5));
        res.add(List.filled(99000, 65));
      } else if (path == '/big') {
        final n = int.parse(r.uri.queryParameters['n']!);
        res.headers.contentLength = n;
        res.headers.contentType = ContentType.binary;
        var sent = 0;
        while (sent < n) {
          final c = (n - sent).clamp(0, 8192);
          res.add(List.generate(c, (i) => (sent + i) % 251));
          sent += c;
        }
      } else if (path == '/binary') {
        res.headers.contentType = ContentType('image', 'png');
        res.headers.contentLength = 256;
        res.add(List.generate(256, (i) => i));
      } else if (path == '/gzip') {
        final data = gzip.encode(utf8.encode('hello compressed world ' * 50));
        res.headers.set('content-encoding', 'gzip');
        res.headers.contentLength = data.length;
        res.add(data);
      } else if (path == '/setcookie') {
        res.headers.add('set-cookie', 'sid=s1; Path=/');
        res.headers.add('set-cookie', 'theme=dark; Path=/');
        res.write('ok');
      } else if (path == '/cookies') {
        res.write(r.headers.value('cookie') ?? '');
      } else {
        res.statusCode = 404;
        res.write('not found');
      }
      await res.close();
    } catch (_) {
      try {
        await res.close();
      } catch (_) {}
    }
  }
}

Map<String, dynamic> echoOf(ApiResponseData r) => jsonDecode(utf8.decode(r.bodyPreview)) as Map<String, dynamic>;
String echoBody(ApiResponseData r) => utf8.decode(base64.decode(echoOf(r)['body'] as String));
List<String> echoHeader(ApiResponseData r, String name) => [
  for (final h in (echoOf(r)['headers'] as List))
    if ((h as List)[0] == name.toLowerCase()) h[1] as String,
];

void main() {
  final fx = FixtureServer();
  late Directory tmp;
  late DioHttpEngine engine;

  setUpAll(() async => fx.start());
  tearDownAll(() async => fx.stop());
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('api_engine');
    engine = DioHttpEngine(bodyDir: () async => tmp);
  });
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  PreparedRequest req(
    String method,
    String path, {
    List<MapEntry<String, String>> headers = const [],
    PreparedBody body = const PreparedBody.none(),
    Duration timeout = const Duration(seconds: 10),
    bool follow = true,
    int maxRedirects = 10,
    bool cookies = false,
    String scope = 'default',
  }) => PreparedRequest(
    method: method,
    url: path.startsWith('http') ? path : '${fx.base}$path',
    headers: headers,
    body: body,
    timeout: timeout,
    followRedirects: follow,
    maxRedirects: maxRedirects,
    useCookies: cookies,
    cookieScope: scope,
  );

  group('methods and bodies', () {
    for (final m in ['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'OPTIONS', 'PURGE']) {
      test('$m reaches the server', () async {
        final r = await engine.send(req(m, '/echo'));
        expect(r.isHttp, isTrue, reason: r.errorMessage);
        expect(r.status, 200);
        expect(echoOf(r)['method'], m);
      });
    }

    test('HEAD returns headers without a body', () async {
      final r = await engine.send(req('HEAD', '/echo'));
      expect(r.status, 200);
      expect(r.bodyBytes, 0);
    });

    test('raw text body with explicit content type', () async {
      final r = await engine.send(
        req(
          'POST',
          '/echo',
          headers: const [MapEntry('Content-Type', 'application/json')],
          body: const PreparedBody.text('{"name":"Ada","emoji":"✓"}'),
        ),
      );
      expect(echoBody(r), '{"name":"Ada","emoji":"✓"}');
      expect(echoHeader(r, 'content-type'), ['application/json']);
      expect(echoHeader(r, 'content-length'), [utf8.encode('{"name":"Ada","emoji":"✓"}').length.toString()]);
    });

    test('urlencoded body keeps order and duplicates', () async {
      final r = await engine.send(
        req(
          'POST',
          '/echo',
          headers: const [MapEntry('Content-Type', 'application/x-www-form-urlencoded')],
          body: const PreparedBody.urlencoded([MapEntry('a', '1 2'), MapEntry('b', 'x&y'), MapEntry('a', '3')]),
        ),
      );
      expect(echoBody(r), 'a=1+2&b=x%26y&a=3');
    });

    test('multipart body with a file; manual Content-Type and Content-Length are dropped', () async {
      final f = File('${tmp.path}/upload.txt')..writeAsStringSync('file-content');
      final r = await engine.send(
        req(
          'POST',
          '/echo',
          headers: const [MapEntry('Content-Type', 'multipart/form-data'), MapEntry('Content-Length', '5')],
          body: PreparedBody.multipart(
            const [MapEntry('field', 'value')],
            [PreparedFilePart(field: 'doc', path: f.path, fileName: 'upload.txt', contentType: 'text/plain')],
          ),
        ),
      );
      final ct = echoHeader(r, 'content-type').single;
      expect(ct, startsWith('multipart/form-data; boundary='));
      final body = echoBody(r);
      expect(body, contains('name="field"'));
      expect(body, contains('value'));
      expect(body, contains('filename="upload.txt"'));
      expect(body, contains('file-content'));
      expect(r.warnings.join(' '), contains('Content-Length'));
      expect(r.warnings.join(' '), contains('boundary'));
    });

    test('binary file body is streamed with its length', () async {
      final bytes = Uint8List.fromList(List.generate(5000, (i) => i % 256));
      final f = File('${tmp.path}/blob.bin')..writeAsBytesSync(bytes);
      final r = await engine.send(
        req(
          'PUT',
          '/echo',
          headers: const [MapEntry('Content-Type', 'application/octet-stream')],
          body: PreparedBody.file(f.path),
        ),
      );
      expect(base64.decode(echoOf(r)['body'] as String), bytes);
      expect(echoHeader(r, 'content-length'), ['5000']);
    });

    test('missing body file is a file-access error and nothing is sent', () async {
      final r = await engine.send(req('POST', '/echo', body: PreparedBody.file('${tmp.path}/missing.bin')));
      expect(r.errorKind, TransportErrorKind.fileAccess);
      expect(r.status, isNull);
    });

    test('repeated headers are combined and reported', () async {
      final r = await engine.send(
        req('GET', '/echo', headers: const [MapEntry('X-Dup', 'a'), MapEntry('x-dup', 'b'), MapEntry('X-One', '1')]),
      );
      expect(echoHeader(r, 'x-dup').join(', '), 'a, b');
      expect(r.warnings.join(' '), contains('X-Dup'));
    });
  });

  group('responses', () {
    for (final s in [201, 404, 500]) {
      test('HTTP $s is a response, not a transport error', () async {
        final r = await engine.send(req('GET', '/status/$s'));
        expect(r.isHttp, isTrue);
        expect(r.status, s);
        expect(utf8.decode(r.bodyPreview), 'status body');
        expect(r.elapsed, greaterThan(Duration.zero));
      });
    }

    test('binary content is exact', () async {
      final r = await engine.send(req('GET', '/binary'));
      expect(r.bodyPreview, List.generate(256, (i) => i));
      expect(r.contentType, 'image/png');
      expect(r.wireBytes, 256);
    });

    test('gzip response is decompressed; wire size unavailable', () async {
      final r = await engine.send(req('GET', '/gzip'));
      expect(utf8.decode(r.bodyPreview), 'hello compressed world ' * 50);
      expect(r.wireBytes, isNull);
      expect(r.bodyBytes, ('hello compressed world ' * 50).length);
    });

    test('large body beyond the preview cap is file-backed and complete', () async {
      final small = DioHttpEngine(bodyDir: () async => tmp, previewCap: 10000, diskCap: 200000);
      var progressCalls = 0;
      final r = await small.send(
        req('GET', '/big?n=50000'),
        onProgress: (_, total) {
          progressCalls++;
          expect(total, 50000);
        },
      );
      expect(r.status, 200);
      expect(r.bodyBytes, 50000);
      expect(r.bodyPreview.length, 10000);
      expect(r.previewTruncated, isTrue);
      expect(r.limitExceeded, isFalse);
      final file = File(r.bodyFilePath!).readAsBytesSync();
      expect(file.length, 50000);
      expect(file.sublist(49990), List.generate(10, (i) => (49990 + i) % 251));
      expect(progressCalls, greaterThan(0));
    });

    test('body beyond the disk cap stops the download honestly', () async {
      final small = DioHttpEngine(bodyDir: () async => tmp, previewCap: 1000, diskCap: 20000);
      final r = await small.send(req('GET', '/big?n=100000'));
      expect(r.status, 200);
      expect(r.limitExceeded, isTrue);
      expect(r.bodyBytes, 20000);
      expect(File(r.bodyFilePath!).lengthSync(), 20000);
      expect(r.warnings.join(' '), contains('stopped'));
    });
  });

  group('redirects', () {
    test('301 after POST becomes GET without body', () async {
      final r = await engine.send(
        req(
          'POST',
          '/redirect/301',
          body: const PreparedBody.text('payload'),
          headers: const [MapEntry('Content-Type', 'text/plain')],
        ),
      );
      expect(r.status, 200);
      expect(echoOf(r)['method'], 'GET');
      expect(echoBody(r), '');
      expect(echoHeader(r, 'content-type'), isEmpty);
      expect(r.redirects.single.status, 301);
      expect(r.finalUrl, '${fx.base}/echo');
    });

    test('307 keeps method and body', () async {
      final r = await engine.send(req('POST', '/redirect/307', body: const PreparedBody.text('payload')));
      expect(echoOf(r)['method'], 'POST');
      expect(echoBody(r), 'payload');
    });

    test('303 turns PUT into GET', () async {
      final r = await engine.send(req('PUT', '/redirect/303', body: const PreparedBody.text('x')));
      expect(echoOf(r)['method'], 'GET');
    });

    test('cross-origin redirect strips Authorization and Cookie', () async {
      final r = await engine.send(
        req(
          'GET',
          '/cross',
          headers: const [
            MapEntry('Authorization', 'Bearer secret'),
            MapEntry('Cookie', 'a=1'),
            MapEntry('X-Keep', 'yes'),
          ],
        ),
      );
      expect(r.status, 200);
      expect(echoHeader(r, 'authorization'), isEmpty);
      expect(echoHeader(r, 'cookie'), isEmpty);
      expect(echoHeader(r, 'x-keep'), ['yes']);
      expect(r.redirects.single.crossOrigin, isTrue);
      expect(r.redirects.single.strippedCredentials, isTrue);
      expect(r.warnings.join(' '), contains('another origin'));
    });

    test('same-origin redirect keeps Authorization', () async {
      final r = await engine.send(req('GET', '/redirect/302', headers: const [MapEntry('Authorization', 'Bearer t')]));
      expect(echoHeader(r, 'authorization'), ['Bearer t']);
    });

    test('redirect loop stops at the limit with the last 3xx', () async {
      final r = await engine.send(req('GET', '/loop/0', maxRedirects: 3));
      expect(r.status, 302);
      expect(r.redirects.length, 3);
      expect(r.warnings.join(' '), contains('Stopped after 3 redirects'));
    });

    test('followRedirects=false returns the 3xx', () async {
      final r = await engine.send(req('GET', '/redirect/302', follow: false));
      expect(r.status, 302);
      expect(r.header('location'), '/echo');
      expect(r.redirects, isEmpty);
    });

    test('redirect to a non-http scheme is not followed', () async {
      final r = await engine.send(req('GET', '/redirect/302?to=file:///etc/passwd'));
      expect(r.status, 302);
      expect(r.warnings.join(' '), contains('not followed'));
    });
  });

  group('failures', () {
    test('timeout', () async {
      final r = await engine.send(req('GET', '/delay?ms=3000', timeout: const Duration(milliseconds: 400)));
      expect(r.errorKind, TransportErrorKind.timeout);
      expect(r.status, isNull);
      expect(r.elapsed, lessThan(const Duration(seconds: 3)));
    });

    test('cancel mid-download reports cancelled, never success', () async {
      final cancel = CancelToken();
      final f = engine.send(req('GET', '/slowbody'), cancel: cancel);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      cancel.cancel();
      final r = await f;
      expect(r.errorKind, TransportErrorKind.cancelled);
      expect(r.status, isNull);
      expect(r.requestMayHaveBeenSent, isTrue);
    });

    test('already-cancelled token sends nothing', () async {
      final cancel = CancelToken()..cancel();
      final r = await engine.send(req('GET', '/echo'), cancel: cancel);
      expect(r.errorKind, TransportErrorKind.cancelled);
      expect(r.requestMayHaveBeenSent, isFalse);
    });

    test('invalid URLs are rejected without network', () async {
      for (final u in ['ftp://example.test/x', 'file:///etc/hosts', 'not a url', 'http://']) {
        final r = await engine.send(PreparedRequest(method: 'GET', url: u));
        expect(r.errorKind, TransportErrorKind.invalidUrl, reason: u);
      }
    });

    test('CR/LF header injection and invalid names are blocked', () async {
      final a = await engine.send(req('GET', '/echo', headers: const [MapEntry('X-A', 'v\r\nInjected: 1')]));
      expect(a.errorKind, TransportErrorKind.blocked);
      final b = await engine.send(req('GET', '/echo', headers: const [MapEntry('Bad Name', 'v')]));
      expect(b.errorKind, TransportErrorKind.blocked);
      final c = await engine.send(req('GE T', '/echo'));
      expect(c.errorKind, TransportErrorKind.blocked);
    });

    test('connection refused is a connect error', () async {
      final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = s.port;
      await s.close();
      final r = await engine.send(PreparedRequest(method: 'GET', url: 'http://127.0.0.1:$port/'));
      expect(r.errorKind, TransportErrorKind.connect);
      expect(r.requestMayHaveBeenSent, isFalse);
    });

    test('unknown host is not a success (DNS)', () async {
      final r = await engine.send(
        PreparedRequest(method: 'GET', url: 'http://nonexistent.invalid/', timeout: const Duration(seconds: 10)),
      );
      expect(r.isHttp, isFalse);
      expect(r.errorKind, anyOf(TransportErrorKind.dns, TransportErrorKind.connect, TransportErrorKind.timeout));
    });

    test('https to a plain-HTTP server fails as TLS', () async {
      final r = await engine.send(PreparedRequest(method: 'GET', url: 'https://127.0.0.1:${fx.port}/echo'));
      expect(r.isHttp, isFalse);
      expect(r.errorKind, anyOf(TransportErrorKind.tls, TransportErrorKind.connect));
    });
  });

  group('cookies', () {
    test('stored from responses, sent on later requests, isolated per scope', () async {
      final jars = CookieJars();
      final e = DioHttpEngine(bodyDir: () async => tmp, cookies: jars);
      await e.send(req('GET', '/setcookie', cookies: true, scope: 'env-a'));
      final a = await e.send(
        req('GET', '/cookies', cookies: true, scope: 'env-a', headers: const [MapEntry('Cookie', 'manual=1')]),
      );
      expect(utf8.decode(a.bodyPreview), 'manual=1; sid=s1; theme=dark');
      final b = await e.send(req('GET', '/cookies', cookies: true, scope: 'env-b'));
      expect(utf8.decode(b.bodyPreview), '');
      final off = await e.send(req('GET', '/cookies', scope: 'env-a'));
      expect(utf8.decode(off.bodyPreview), '', reason: 'jar is off unless requested');
      expect(jars.forScope('env-a').all().map((c) => c.name), containsAll(['sid', 'theme']));
    });

    test('Set-Cookie headers stay separate in the response', () async {
      final r = await engine.send(req('GET', '/setcookie'));
      expect(r.headerAll('set-cookie'), ['sid=s1; Path=/', 'theme=dark; Path=/']);
    });
  });
}
