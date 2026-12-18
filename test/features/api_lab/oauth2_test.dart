import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:devfriend/app/service/getx_service/secure_store.dart';
import 'package:devfriend/data/providers/api_lab/oauth2.dart';

/// Controlled fake OAuth provider on 127.0.0.1 (no real secrets, no internet).
class FakeProvider {
  late HttpServer server;
  String get base => 'http://127.0.0.1:${server.port}';
  final requests = <Map<String, String>>[];
  final authHeaders = <String?>[];
  String? expectedChallenge;
  bool fail = false;

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((r) async {
      final body = await utf8.decodeStream(r);
      final form = Uri.splitQueryString(body);
      requests.add(form);
      authHeaders.add(r.headers.value('authorization'));
      r.response.headers.contentType = ContentType.json;
      if (fail) {
        r.response.statusCode = 400;
        r.response.write(jsonEncode({'error': 'invalid_client', 'error_description': 'Client authentication failed'}));
      } else if (form['grant_type'] == 'authorization_code') {
        final verifier = form['code_verifier'] ?? '';
        if (form['code'] != 'the-code' || Pkce.challengeS256(verifier) != expectedChallenge) {
          r.response.statusCode = 400;
          r.response.write(jsonEncode({'error': 'invalid_grant'}));
        } else {
          r.response.write(
            jsonEncode({
              'access_token': 'pkce-access',
              'token_type': 'Bearer',
              'expires_in': 3600,
              'refresh_token': 'pkce-refresh',
            }),
          );
        }
      } else if (form['grant_type'] == 'refresh_token') {
        r.response.write(jsonEncode({'access_token': 'refreshed-access', 'expires_in': 60}));
      } else {
        r.response.write(
          jsonEncode({'access_token': 'cc-access', 'token_type': 'Bearer', 'expires_in': 120, 'scope': form['scope']}),
        );
      }
      await r.response.close();
    });
  }
}

void main() {
  final p = FakeProvider();
  setUpAll(() async => p.start());
  tearDownAll(() async => p.server.close(force: true));
  setUp(() {
    p.requests.clear();
    p.authHeaders.clear();
    p.fail = false;
  });

  OAuthConfig cfg({String grant = 'client_credentials', String clientAuth = 'header', String? state}) =>
      OAuthConfig.fromValues({
        'grant_type': grant,
        'accessTokenUrl': '${p.base}/token',
        'authUrl': '${p.base}/authorize',
        'clientId': 'demo-client',
        'clientSecret': 'demo-secret',
        'scope': 'read write',
        'client_authentication': clientAuth,
        'state': ?state,
      });

  test('client credentials with HTTP Basic client authentication', () async {
    final t = await OAuth2Client().clientCredentials(cfg());
    expect(t.accessToken, 'cc-access');
    expect(t.scope, 'read write');
    expect(t.expiresAt, isNotNull);
    expect(t.isExpired(), isFalse);
    expect(p.authHeaders.single, 'Basic ${base64.encode(utf8.encode('demo-client:demo-secret'))}');
    expect(p.requests.single['client_secret'], isNull);
  });

  test('client credentials with credentials in the body', () async {
    await OAuth2Client().clientCredentials(cfg(clientAuth: 'body'));
    expect(p.authHeaders.single, isNull);
    expect(p.requests.single['client_id'], 'demo-client');
    expect(p.requests.single['client_secret'], 'demo-secret');
  });

  test('token endpoint error is reported with the RFC 6749 error code', () async {
    p.fail = true;
    expect(
      () => OAuth2Client().clientCredentials(cfg()),
      throwsA(
        isA<OAuthException>()
            .having((e) => e.error, 'error', 'invalid_client')
            .having((e) => e.message, 'message', contains('Client authentication failed')),
      ),
    );
  });

  test('refresh keeps the previous refresh token when none is returned', () async {
    final t = await OAuth2Client().refresh(cfg(), 'old-refresh');
    expect(t.accessToken, 'refreshed-access');
    expect(t.refreshToken, 'old-refresh');
    expect(p.requests.single['refresh_token'], 'old-refresh');
  });

  test('non-https endpoints other than localhost are refused', () async {
    final c = OAuthConfig.fromValues({
      'grant_type': 'client_credentials',
      'accessTokenUrl': 'http://auth.example.test/token',
      'clientId': 'x',
    });
    expect(() => OAuth2Client().clientCredentials(c), throwsA(isA<OAuthException>()));
  });

  test('authorization code + PKCE via loopback redirect with verified state', () async {
    Uri? opened;
    String? browserPage;
    final t = await OAuth2Client().authorizationCodePkce(
      cfg(grant: 'authorization_code_with_pkce'),
      openBrowser: (u) async {
        opened = u;
        expect(u.queryParameters['code_challenge_method'], 'S256');
        p.expectedChallenge = u.queryParameters['code_challenge'];
        final redirect = Uri.parse(u.queryParameters['redirect_uri']!);
        expect(redirect.host, '127.0.0.1');
        final cb = redirect.replace(queryParameters: {'code': 'the-code', 'state': u.queryParameters['state']!});
        final c = HttpClient();
        final res = await (await c.getUrl(cb)).close();
        browserPage = await utf8.decodeStream(res);
        c.close();
        return true;
      },
    );
    expect(opened, isNotNull);
    expect(opened!.queryParameters['client_id'], 'demo-client');
    expect(t.accessToken, 'pkce-access');
    expect(t.refreshToken, 'pkce-refresh');
    expect(browserPage, contains('Authorization received'));
    final verifier = p.requests.single['code_verifier']!;
    expect(verifier.length, 64);
    expect(Pkce.challengeS256(verifier), p.expectedChallenge);
  });

  test('a callback with the wrong state is rejected and no token is requested', () async {
    await expectLater(
      OAuth2Client().authorizationCodePkce(
        cfg(grant: 'authorization_code_with_pkce'),
        openBrowser: (u) async {
          final redirect = Uri.parse(u.queryParameters['redirect_uri']!);
          final c = HttpClient();
          final res = await (await c.getUrl(
            redirect.replace(queryParameters: {'code': 'the-code', 'state': 'forged'}),
          )).close();
          await res.drain<void>();
          c.close();
          return true;
        },
      ),
      throwsA(isA<OAuthException>().having((e) => e.message, 'message', contains('state'))),
    );
    expect(p.requests, isEmpty);
  });

  test('provider error in the callback is surfaced', () async {
    await expectLater(
      OAuth2Client().authorizationCodePkce(
        cfg(grant: 'authorization_code', state: 'fixed-state'),
        openBrowser: (u) async {
          expect(u.queryParameters['state'], 'fixed-state');
          final redirect = Uri.parse(u.queryParameters['redirect_uri']!);
          final c = HttpClient();
          final res = await (await c.getUrl(
            redirect.replace(queryParameters: {'error': 'access_denied', 'state': 'fixed-state'}),
          )).close();
          await res.drain<void>();
          c.close();
          return true;
        },
      ),
      throwsA(isA<OAuthException>().having((e) => e.error, 'error', 'access_denied')),
    );
  });

  test('browser that cannot open fails cleanly', () async {
    await expectLater(
      OAuth2Client().authorizationCodePkce(cfg(grant: 'authorization_code_with_pkce'), openBrowser: (_) async => false),
      throwsA(isA<OAuthException>()),
    );
  });

  test('token store keeps tokens in secure storage only', () async {
    final s = MemorySecureStore();
    final store = OAuthTokenStore(s);
    await store.write('owner-1', OAuthToken(accessToken: 'abc', refreshToken: 'r', expiresAt: DateTime.utc(2030)));
    expect(s.data.keys.single, 'devfriend.secret.api.oauth-owner-1');
    final back = await store.read('owner-1');
    expect(back!.accessToken, 'abc');
    expect(back.expiresAt, DateTime.utc(2030));
    await store.delete('owner-1');
    expect(await store.read('owner-1'), isNull);
  });

  test('config maps Postman parameter names', () {
    final c = OAuthConfig.fromValues({
      'grant_type': 'implicit',
      'addTokenTo': 'queryParams',
      'headerPrefix': 'Token',
      'challengeAlgorithm': 'plain',
    });
    expect(c.grant, OAuthGrant.unsupported);
    expect(c.addTokenTo, 'queryParams');
    expect(c.headerPrefix, 'Token');
    expect(c.challengeS256, isFalse);
  });
}
