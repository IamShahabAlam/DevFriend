import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:devfriend/data/providers/api_lab/http_engine.dart';
import 'package:devfriend/data/providers/api_lab/oauth2.dart';
import 'package:devfriend/data/providers/api_lab/postman_client.dart';
import 'package:devfriend/data/providers/api_lab/tls_adapter.dart';
import 'package:devfriend/data/providers/platform/tls_trust.dart';
import 'package:devfriend/domain/api_lab/http_types.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _fixtures = 'test/features/api_lab/fixtures/tls';

Uint8List _der(String name) => base64.decode(File('$_fixtures/$name.pem').readAsLinesSync().where((l) => l.isNotEmpty && !l.startsWith('---')).join());

/// Stands in for the operating system's answer.
class FakeTrust implements TlsTrust {
  FakeTrust(this.answer);
  TlsTrustResult? answer;
  final asked = <String>[];
  @override
  Future<TlsTrustResult?> check(String host, int port) async {
    asked.add('$host:$port');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return answer;
  }
}

class _ProxyOverrides extends HttpOverrides {
  _ProxyOverrides(this.proxy);
  final String proxy;
  @override
  String findProxyFromEnvironment(Uri url, Map<String, String>? environment) => proxy;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final issuers = TlsTrustResult.trusted([_der('intermediate'), _der('root')]);
  final received = <String>[];
  late Directory tmp;

  setUpAll(() => HttpOverrides.global = null); // the test binding answers every request with a mocked 400
  setUp(() {
    received.clear();
    tmp = Directory.systemTemp.createTempSync('api_tls');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  /// An HTTPS server that, like a badly configured one, sends only its own certificate.
  Future<HttpServer> serve(String cert, [int port = 0]) async {
    final ctx = SecurityContext(withTrustedRoots: false)
      ..useCertificateChain('$_fixtures/$cert.pem')
      ..usePrivateKey('$_fixtures/leaf.key');
    final server = await HttpServer.bindSecure('localhost', port, ctx);
    addTearDown(() => server.close(force: true));
    server.listen((r) async {
      final body = await utf8.decodeStream(r);
      received.add('${r.method} ${r.uri.path}');
      if (r.uri.path == '/redirect') {
        r.response.statusCode = 307;
        r.response.headers.set('location', '/echo');
      } else {
        r.response.write(jsonEncode({'method': r.method, 'auth': r.headers.value('authorization'), 'x': r.headers.value('x-test'), 'body': body}));
      }
      await r.response.close();
    }, onError: (_) {});
    return server;
  }

  DioHttpEngine engineWith(TlsTrust trust, {Duration maxAge = const Duration(minutes: 30)}) =>
      DioHttpEngine(dio: Dio()..httpClientAdapter = TlsTrustAdapter(trust: trust, maxAge: maxAge), bodyDir: () async => tmp);

  PreparedRequest get(HttpServer s, [String path = '/echo']) => PreparedRequest(method: 'GET', url: 'https://localhost:${s.port}$path', timeout: const Duration(seconds: 10));
  Map<String, dynamic> json(ApiResponseData r) => jsonDecode(utf8.decode(r.bodyPreview)) as Map<String, dynamic>;

  test('a server that omits its intermediate works once the system vouches for the chain', () async {
    final s = await serve('leaf');
    final trust = FakeTrust(issuers);
    final e = engineWith(trust);
    final r = await e.send(get(s));
    expect(r.errorMessage, isNull);
    expect(r.status, 200);
    expect(trust.asked, ['localhost:${s.port}']);
    for (var i = 0; i < 5; i++) {
      expect((await e.send(get(s))).status, 200);
    }
    expect(trust.asked, hasLength(1), reason: 'the answer is reused for the origin');
  });

  test('every body kind, headers and authorization arrive once and intact', () async {
    final s = await serve('leaf');
    final file = File('${tmp.path}/up.txt')..writeAsStringSync('file-content');
    final bodies = <String, PreparedBody>{
      '{"a":1}': const PreparedBody.text('{"a":1}'),
      'a=1&b=x+y': const PreparedBody.urlencoded([MapEntry('a', '1'), MapEntry('b', 'x y')]),
      'file-content': PreparedBody.file(file.path),
      'name="field"': PreparedBody.multipart(const [MapEntry('field', 'v')], [PreparedFilePart(field: 'f', path: file.path)]),
    };
    for (final method in ['POST', 'PUT', 'PATCH', 'DELETE']) {
      for (final b in bodies.entries) {
        received.clear();
        // A new engine each time, so every body goes through the failed handshake first.
        final r = await engineWith(FakeTrust(issuers)).send(
          PreparedRequest(method: method, url: 'https://localhost:${s.port}/echo', headers: const [MapEntry('Authorization', 'Bearer t'), MapEntry('X-Test', 'yes')], body: b.value),
        );
        expect(r.status, 200, reason: '$method ${b.key}: ${r.errorMessage}');
        final j = json(r);
        expect((j['method'], j['auth'], j['x']), (method, 'Bearer t', 'yes'));
        expect(j['body'], contains(b.key));
        expect(received, ['$method /echo']);
      }
    }
  });

  test('redirects and parallel first requests work', () async {
    final s = await serve('leaf');
    final trust = FakeTrust(issuers);
    final e = engineWith(trust);
    final all = await Future.wait([for (var i = 0; i < 8; i++) e.send(get(s, i.isEven ? '/echo' : '/redirect'))]);
    expect(all.map((r) => r.errorMessage).nonNulls, isEmpty);
    expect(all.map((r) => r.status).toSet(), {200});
    expect(trust.asked, hasLength(1));
  });

  test('requests work again after the server was unreachable', () async {
    final s = await serve('leaf');
    final trust = FakeTrust(issuers);
    final e = engineWith(trust);
    expect((await e.send(get(s))).status, 200);
    final port = s.port;
    await s.close(force: true);
    final url = 'https://localhost:$port/echo';
    final down = await e.send(PreparedRequest(method: 'GET', url: url, timeout: const Duration(seconds: 10)));
    expect(down.errorKind, TransportErrorKind.connect, reason: down.errorMessage);
    await serve('leaf', port);
    expect((await e.send(PreparedRequest(method: 'GET', url: url))).status, 200);
    expect(trust.asked, hasLength(1));
  });

  test('the system is asked again when its answer is too old', () async {
    final s = await serve('leaf');
    final trust = FakeTrust(issuers);
    final e = engineWith(trust, maxAge: Duration.zero);
    expect((await e.send(get(s))).status, 200);
    trust.answer = const TlsTrustResult.rejected();
    expect((await e.send(get(s))).errorKind, TransportErrorKind.tls);
  });

  group('validation stays strict', () {
    for (final (cert, text) in [('expired', 'has expired'), ('wrong_host', 'another host name'), ('self_signed', 'self-signed')]) {
      test('$cert is rejected even if the system vouched for its issuers', () async {
        final s = await serve(cert);
        final r = await engineWith(FakeTrust(issuers)).send(PreparedRequest(method: 'POST', url: 'https://localhost:${s.port}/echo', body: const PreparedBody.text('secret')));
        expect(r.status, isNull);
        expect(r.errorKind, TransportErrorKind.tls);
        expect(r.errorMessage, contains(text));
        expect(r.requestMayHaveBeenSent, isFalse);
        expect(received, isEmpty);
      });
    }

    for (final (name, answer) in [('rejects', const TlsTrustResult.rejected()), ('cannot be asked', null)]) {
      test('an unknown issuer is refused when the system $name', () async {
        final s = await serve('leaf');
        final r = await engineWith(FakeTrust(answer)).send(get(s));
        expect(r.errorKind, TransportErrorKind.tls);
        expect(r.errorMessage, contains('not issued by an authority this phone trusts'));
        expect(received, isEmpty);
      });
    }

    test('unrelated issuers do not help', () async {
      final s = await serve('leaf');
      final r = await engineWith(FakeTrust(TlsTrustResult.trusted([_der('self_signed')]))).send(get(s));
      expect(r.errorKind, TransportErrorKind.tls);
    });

    test('trust for one origin is not used for another', () async {
      final a = await serve('leaf');
      final b = await serve('leaf');
      final trust = FakeTrust(issuers);
      final e = engineWith(trust);
      expect((await e.send(get(a))).status, 200);
      trust.answer = const TlsTrustResult.rejected();
      expect((await e.send(get(b))).errorKind, TransportErrorKind.tls);
      expect((await e.send(get(a))).status, 200);
    });
  });

  test('plain HTTP never asks the system; HTTPS to a plain HTTP port is explained', () async {
    final s = await HttpServer.bind('localhost', 0);
    addTearDown(() => s.close(force: true));
    s.listen((r) => r.response..write('ok')..close());
    final trust = FakeTrust(issuers);
    final e = engineWith(trust);
    expect((await e.send(PreparedRequest(method: 'GET', url: 'http://localhost:${s.port}/'))).status, 200);
    final r = await e.send(get(s));
    expect(r.errorKind, TransportErrorKind.tls);
    expect(r.errorMessage, contains('http://'));
    expect(trust.asked, isEmpty);
  });

  test('cancelling while the system is being asked sends nothing', () async {
    final s = await serve('leaf');
    final cancel = CancelToken();
    final trust = FakeTrust(issuers);
    final f = engineWith(trust).send(get(s), cancel: cancel);
    while (trust.asked.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    cancel.cancel();
    expect((await f).errorKind, TransportErrorKind.cancelled);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(received, isEmpty);
  });

  test('OAuth and Postman report a rejected certificate as such', () async {
    final s = await serve('self_signed');
    final dio = Dio()..httpClientAdapter = TlsTrustAdapter(trust: FakeTrust(null));
    try {
      await dio.post<String>('https://localhost:${s.port}/');
      fail('accepted a self-signed certificate');
    } on DioException catch (e) {
      final err = errorForDio(e, write: true);
      expect((err.kind, err.ambiguous), (PostmanErrorKind.offline, false));
      expect(err.message, contains('self-signed'));
    }
    await expectLater(
      OAuth2Client(dio: dio).clientCredentials(OAuthConfig(grant: OAuthGrant.clientCredentials, accessTokenUrl: 'https://localhost:${s.port}/token', clientId: 'id', clientSecret: 'secret')),
      throwsA(isA<OAuthException>().having((e) => e.message, 'message', contains('self-signed'))),
    );
    expect(received, isEmpty);
  });

  group('host names with an underscore', () {
    // The server is reached through a local CONNECT proxy, so any host name can be used with a real handshake.
    Future<void> viaProxy(HttpServer target) async {
      final proxy = await ServerSocket.bind('localhost', 0);
      proxy.listen((client) async {
        final upstream = await Socket.connect('localhost', target.port);
        var connected = false;
        final head = BytesBuilder();
        client.listen((data) {
          if (connected) return upstream.add(data);
          head.add(data);
          if (!latin1.decode(head.toBytes()).endsWith('\r\n\r\n')) return;
          connected = true;
          client.write('HTTP/1.1 200 OK\r\n\r\n');
        }, onDone: upstream.destroy, onError: (_) => upstream.destroy());
        upstream.listen(client.add, onDone: client.destroy, onError: (_) => client.destroy());
      });
      HttpOverrides.global = _ProxyOverrides('PROXY localhost:${proxy.port}');
      addTearDown(() {
        HttpOverrides.global = null;
        return proxy.close();
      });
    }

    TlsTrustResult vouch(String cert, List<String> names) => TlsTrustResult.trusted([_der('intermediate'), _der('root')], certificate: _der(cert), dnsNames: names);
    PreparedRequest to(String host) => PreparedRequest(method: 'POST', url: 'https://$host/echo', headers: const [MapEntry('Authorization', 'Basic abc')], body: const PreparedBody.text('hi'), timeout: const Duration(seconds: 10));

    test('match a wildcard certificate the system validated', () async {
      await viaProxy(await serve('wildcard'));
      final trust = FakeTrust(vouch('wildcard', ['*.example.test']));
      final e = engineWith(trust);
      for (var i = 0; i < 3; i++) {
        final r = await e.send(to('api_shop.example.test'));
        expect(r.status, 200, reason: r.errorMessage);
        expect((json(r)['auth'], json(r)['body']), ('Basic abc', 'hi'));
      }
      expect(trust.asked, ['api_shop.example.test:443']);
    });

    test('are refused when the name does not match, the chain is untrusted or the system is unavailable', () async {
      await viaProxy(await serve('wildcard'));
      for (final (host, answer) in [
        ('a_b.other.test', vouch('wildcard', ['*.example.test'])),
        ('a.b_c.example.test', vouch('wildcard', ['*.example.test'])),
        ('a_b.example.test', const TlsTrustResult.rejected()),
        ('a_b.example.test', null),
      ]) {
        final r = await engineWith(FakeTrust(answer)).send(to(host));
        expect(r.errorKind, TransportErrorKind.tls, reason: host);
      }
      expect(received, isEmpty);
    });

    test('accept only the validated certificate, and only while it is valid', () async {
      final wildcard = await serve('wildcard');
      await viaProxy(wildcard);
      // The connection presents another certificate than the one that was validated.
      final swapped = await engineWith(FakeTrust(vouch('leaf', ['*.example.test']))).send(to('a_b.example.test'));
      expect(swapped.errorKind, TransportErrorKind.tls);
      await viaProxy(await serve('expired'));
      final expired = await engineWith(FakeTrust(vouch('expired', ['*.example.test']))).send(to('a_b.example.test'));
      expect(expired.errorKind, TransportErrorKind.tls);
      expect(received, isEmpty);
    });

    test('other hosts keep the strict check of the TLS library', () async {
      await viaProxy(await serve('wildcard'));
      final trust = FakeTrust(vouch('wildcard', ['*.example.test', 'plain.other.test']));
      expect((await engineWith(trust).send(to('plain.other.test'))).errorKind, TransportErrorKind.tls);
      expect((await engineWith(trust).send(to('plain.example.test'))).status, 200);
    });

    test('name matching rules', () {
      for (final (p, h, ok) in [
        ('*.example.com', 'my_api.example.com', true),
        ('*.EXAMPLE.com', 'My_Api.Example.com', true),
        ('my_api.example.com', 'my_api.example.com', true),
        ('*.example.com', 'example.com', false),
        ('*.example.com', 'a.my_api.example.com', false),
        ('*.example.com', 'my_api.example.com.evil.test', false),
        ('*.example.com', 'my_api.evilexample.com', false),
        ('*.example.com', '.example.com', false),
        ('*.com', 'my_api.com', false),
        ('*', 'my_api', false),
        ('*.*.com', 'my_api.*.com', false),
        ('my*.example.com', 'my_api.example.com', false),
      ]) {
        expect(certificateNameMatches(p, h), ok, reason: '$p / $h');
      }
    });
  });

  group('ChannelTlsTrust', () {
    const channel = MethodChannel('devfriend/tls_trust');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('downloads a missing issuer and trusts it only after the system validated the chain', () async {
      final extras = <int>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'presented') return [_der('leaf')];
        final extra = (call.arguments as Map)['extra'] as List;
        extras.add(extra.length);
        return extra.isEmpty ? {'trusted': false, 'issuerUrl': 'http://ca.example.test/i.cer'} : {'trusted': true, 'issuers': [_der('intermediate')], 'dnsNames': ['localhost']};
      });
      final urls = <Uri>[];
      final r = await ChannelTlsTrust(download: (u) async {
        urls.add(u);
        return _der('intermediate');
      }).check('localhost', 443);
      expect(r!.trusted, isTrue);
      expect(r.issuers.single, _der('intermediate'));
      expect(r.certificate, _der('leaf'));
      expect(r.dnsNames, ['localhost']);
      expect(extras, [0, 1]);
      expect(urls.single.host, 'ca.example.test');
    });

    test('stops after a few downloads, a failed one or a missing address', () async {
      var url = 'http://ca.example.test/i.cer' as String?;
      messenger.setMockMethodCallHandler(channel, (call) async => call.method == 'presented' ? [_der('leaf')] : {'trusted': false, 'issuerUrl': url});
      var n = 0;
      expect((await ChannelTlsTrust(download: (_) async { n++; return Uint8List(1); }).check('h', 443))!.trusted, isFalse);
      expect(n, 3);
      expect((await ChannelTlsTrust(download: (_) async => null).check('h', 443))!.trusted, isFalse);
      url = null;
      expect((await const ChannelTlsTrust().check('h', 443))!.trusted, isFalse);
    });

    test('is unavailable without a native side', () async {
      expect(await const ChannelTlsTrust().check('h', 443), isNull);
    });

    test('downloads only from public addresses over http port 80', () async {
      for (final u in ['http://127.0.0.1/a', 'http://localhost/a', 'http://192.168.1.1/a', 'http://example.com:8080/a', 'https://example.com/a', 'http://u:p@example.com/a']) {
        expect(await ChannelTlsTrust.downloadIssuer(Uri.parse(u)), isNull, reason: u);
      }
      bool ok(String a) => ChannelTlsTrust.isPublicAddress(InternetAddress(a));
      for (final a in ['10.0.0.1', '172.20.0.1', '169.254.1.1', '100.64.0.1', '0.0.0.0', '224.0.0.1', '::1', 'fe80::1', 'fd00::1', '::ffff:10.0.0.1', '64:ff9b::a00:1']) {
        expect(ok(a), isFalse, reason: a);
      }
      for (final a in ['93.184.216.34', '172.15.0.1', '2606:4700::1111', '::ffff:93.184.216.34', '64:ff9b::5db8:d822']) {
        expect(ok(a), isTrue, reason: a);
      }
    });
  });
}
