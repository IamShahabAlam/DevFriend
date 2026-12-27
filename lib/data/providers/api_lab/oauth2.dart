/// OAuth 2.0 for the API Lab (spec §9.6): client credentials, authorization code with PKCE through the
/// external system browser and an RFC 8252 loopback redirect, and refresh. Tokens are kept in secure
/// storage only. No client secret is embedded: every value comes from the user's configuration.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/service/getx_service/secure_store.dart';
import 'tls_adapter.dart';

class OAuthException implements Exception {
  OAuthException(this.message, {this.error});
  final String message;

  /// RFC 6749 `error` code when the provider returned one.
  final String? error;
  @override
  String toString() => message;
}

class OAuthToken {
  OAuthToken({
    required this.accessToken,
    this.tokenType = 'Bearer',
    this.refreshToken,
    this.expiresAt,
    this.scope,
    Map<String, dynamic>? raw,
  }) : raw = raw ?? {};

  final String accessToken;
  final String tokenType;
  final String? refreshToken;

  /// UTC; null when the provider did not send `expires_in`.
  final DateTime? expiresAt;
  final String? scope;

  /// The token response minus the token values (for display of extra fields).
  final Map<String, dynamic> raw;

  bool isExpired({DateTime? now, Duration skew = const Duration(seconds: 30)}) =>
      expiresAt != null && !(now ?? DateTime.now().toUtc()).add(skew).isBefore(expiresAt!);

  Map<String, dynamic> toJson() => {
    'accessToken': accessToken,
    'tokenType': tokenType,
    if (refreshToken != null) 'refreshToken': refreshToken,
    if (expiresAt != null) 'expiresAt': expiresAt!.toIso8601String(),
    if (scope != null) 'scope': scope,
    if (raw.isNotEmpty) 'raw': raw,
  };

  factory OAuthToken.fromJson(Map<String, dynamic> j) => OAuthToken(
    accessToken: j['accessToken'] as String? ?? '',
    tokenType: j['tokenType'] as String? ?? 'Bearer',
    refreshToken: j['refreshToken'] as String?,
    expiresAt: j['expiresAt'] is String ? DateTime.tryParse(j['expiresAt'] as String)?.toUtc() : null,
    scope: j['scope'] as String?,
    raw: j['raw'] is Map ? Map<String, dynamic>.from(j['raw'] as Map) : {},
  );

  /// Parses an RFC 6749 §5.1 token response.
  factory OAuthToken.fromTokenResponse(Map<String, dynamic> j, {DateTime? now, String? previousRefreshToken}) {
    final access = j['access_token'];
    if (access is! String || access.isEmpty) {
      throw OAuthException('The token response did not contain an access_token.');
    }
    final expiresIn = j['expires_in'] is num
        ? (j['expires_in'] as num).toInt()
        : int.tryParse('${j['expires_in'] ?? ''}');
    final rest = Map<String, dynamic>.from(j)
      ..removeWhere((k, _) => k == 'access_token' || k == 'refresh_token' || k == 'id_token');
    return OAuthToken(
      accessToken: access,
      tokenType: (j['token_type'] as String?) ?? 'Bearer',
      refreshToken: (j['refresh_token'] as String?) ?? previousRefreshToken,
      expiresAt: expiresIn == null ? null : (now ?? DateTime.now().toUtc()).add(Duration(seconds: expiresIn)),
      scope: j['scope'] as String?,
      raw: rest,
    );
  }
}

/// Secure-storage persistence of tokens, keyed by the owning request/folder/collection id.
class OAuthTokenStore {
  OAuthTokenStore(this.store);
  final SecureStore store;

  static String keyFor(String ownerId) => 'devfriend.secret.api.oauth-$ownerId';

  Future<OAuthToken?> read(String ownerId) async {
    try {
      final s = await store.read(keyFor(ownerId));
      if (s == null || s.isEmpty) return null;
      return OAuthToken.fromJson(Map<String, dynamic>.from(jsonDecode(s) as Map));
    } catch (e) {
      Logger.logs('OAuth token for an owner could not be read: ${e.runtimeType}', name: 'ApiLab');
      return null;
    }
  }

  Future<void> write(String ownerId, OAuthToken token) => store.write(keyFor(ownerId), jsonEncode(token.toJson()));

  Future<void> delete(String ownerId) => store.delete(keyFor(ownerId));
}

enum OAuthGrant { clientCredentials, authorizationCode, authorizationCodePkce, unsupported }

/// User configuration, read from Postman's oauth2 parameter names.
class OAuthConfig {
  OAuthConfig({
    required this.grant,
    this.grantRaw = '',
    this.accessTokenUrl = '',
    this.authUrl = '',
    this.clientId = '',
    this.clientSecret = '',
    this.scope = '',
    this.clientAuthInHeader = true,
    this.state,
    this.challengeS256 = true,
    this.headerPrefix = 'Bearer',
    this.addTokenTo = 'header',
  });

  factory OAuthConfig.fromValues(Map<String, String> v) {
    final g = (v['grant_type'] ?? 'authorization_code').trim();
    return OAuthConfig(
      grant: switch (g) {
        'client_credentials' => OAuthGrant.clientCredentials,
        'authorization_code' => OAuthGrant.authorizationCode,
        'authorization_code_with_pkce' => OAuthGrant.authorizationCodePkce,
        _ => OAuthGrant.unsupported,
      },
      grantRaw: g,
      accessTokenUrl: (v['accessTokenUrl'] ?? '').trim(),
      authUrl: (v['authUrl'] ?? '').trim(),
      clientId: v['clientId'] ?? '',
      clientSecret: v['clientSecret'] ?? '',
      scope: v['scope'] ?? '',
      clientAuthInHeader: (v['client_authentication'] ?? 'header') != 'body',
      state: (v['state'] ?? '').isEmpty ? null : v['state'],
      challengeS256: (v['challengeAlgorithm'] ?? 'S256').toUpperCase() != 'PLAIN',
      headerPrefix: (v['headerPrefix'] ?? '').isEmpty ? 'Bearer' : v['headerPrefix']!,
      addTokenTo: (v['addTokenTo'] ?? 'header') == 'queryParams' ? 'queryParams' : 'header',
    );
  }

  final OAuthGrant grant;
  final String grantRaw;
  final String accessTokenUrl;
  final String authUrl;
  final String clientId;
  final String clientSecret;
  final String scope;

  /// Send client credentials as HTTP Basic (true) or in the form body (false).
  final bool clientAuthInHeader;

  /// Fixed state from the configuration; a random one is generated when null.
  final String? state;
  final bool challengeS256;
  final String headerPrefix;

  /// `header` or `queryParams`.
  final String addTokenTo;
}

/// PKCE helpers (RFC 7636).
class Pkce {
  Pkce._();
  static const _chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~';

  static String randomString(int length, {Random? random}) {
    final r = random ?? Random.secure();
    return List.generate(length, (_) => _chars[r.nextInt(_chars.length)]).join();
  }

  static String challengeS256(String verifier) =>
      base64Url.encode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', '');
}

class OAuth2Client {
  OAuth2Client({Dio? dio}) : _dio = dio ?? apiLabDio();
  final Dio _dio;

  static void _checkEndpoint(String url, String what) {
    final u = Uri.tryParse(url);
    if (u == null || u.host.isEmpty) throw OAuthException('The $what URL is missing or invalid.');
    final loopback = u.host == 'localhost' || u.host == '127.0.0.1' || u.host == '::1' || u.host == '[::1]';
    if (u.scheme == 'https') return;
    if (u.scheme == 'http' && loopback) return;
    throw OAuthException('The $what URL must use https (plain http is only allowed for localhost).');
  }

  Future<OAuthToken> clientCredentials(OAuthConfig c, {CancelToken? cancel}) {
    if (c.clientId.isEmpty) throw OAuthException('Client ID is required.');
    return _tokenRequest(c, {
      'grant_type': 'client_credentials',
      if (c.scope.isNotEmpty) 'scope': c.scope,
    }, cancel: cancel);
  }

  Future<OAuthToken> refresh(OAuthConfig c, String refreshToken, {CancelToken? cancel}) => _tokenRequest(
    c,
    {'grant_type': 'refresh_token', 'refresh_token': refreshToken, if (c.scope.isNotEmpty) 'scope': c.scope},
    cancel: cancel,
    previousRefresh: refreshToken,
  );

  /// Authorization code + PKCE through the system browser (RFC 8252 loopback redirect). PKCE is always used,
  /// also for the plain `authorization_code` grant. The returned future completes when the provider redirects
  /// back, the user cancels, or [timeout] passes.
  Future<OAuthToken> authorizationCodePkce(
    OAuthConfig c, {
    required Future<bool> Function(Uri authUrl) openBrowser,
    Duration timeout = const Duration(minutes: 5),
    CancelToken? cancel,
  }) async {
    _checkEndpoint(c.authUrl, 'authorization');
    _checkEndpoint(c.accessTokenUrl, 'access token');
    if (c.clientId.isEmpty) throw OAuthException('Client ID is required.');
    final verifier = Pkce.randomString(64);
    final challenge = c.challengeS256 ? Pkce.challengeS256(verifier) : verifier;
    final state = c.state ?? Pkce.randomString(32);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final redirectUri = 'http://127.0.0.1:${server.port}/callback';
    final done = Completer<String>();
    // The callback may fail before the future is awaited (while the browser call is pending): mark handled.
    unawaited(done.future.then<void>((_) {}, onError: (Object _) {}));
    StreamSubscription<void>? cancelSub;
    try {
      server.listen((HttpRequest r) async {
        try {
          if (r.uri.path != '/callback') {
            r.response.statusCode = HttpStatus.notFound;
            await r.response.close();
            return;
          }
          final q = r.uri.queryParameters;
          String page;
          if (done.isCompleted) {
            page = 'This authorization request was already handled. You can return to DevFriend.';
          } else if (q['state'] != state) {
            page = 'Authorization failed: the state did not match. Return to DevFriend and try again.';
            done.completeError(
              OAuthException('The authorization response state did not match; the response was rejected.'),
            );
          } else if (q['error'] != null) {
            page = 'Authorization was not granted. You can return to DevFriend.';
            done.completeError(
              OAuthException(
                'Authorization failed: ${q['error']}${q['error_description'] == null ? '' : ' (${q['error_description']})'}.',
                error: q['error'],
              ),
            );
          } else if ((q['code'] ?? '').isEmpty) {
            page = 'Authorization failed: no code was returned. Return to DevFriend and try again.';
            done.completeError(OAuthException('The provider redirected back without an authorization code.'));
          } else {
            page = 'Authorization received. You can return to DevFriend.';
            done.complete(q['code']!);
          }
          r.response.headers.contentType = ContentType('text', 'plain', charset: 'utf-8');
          r.response.write(page);
          await r.response.close();
        } catch (e) {
          Logger.logs('OAuth loopback handler error: ${e.runtimeType}', name: 'ApiLab');
        }
      });
      if (cancel != null) {
        cancelSub = cancel.whenCancel.asStream().listen((_) {
          if (!done.isCompleted) done.completeError(OAuthException('Authorization was cancelled.', error: 'cancelled'));
        });
      }
      final auth = Uri.parse(c.authUrl);
      final authUri = auth.replace(
        queryParameters: {
          ...auth.queryParameters,
          'response_type': 'code',
          'client_id': c.clientId,
          'redirect_uri': redirectUri,
          if (c.scope.isNotEmpty) 'scope': c.scope,
          'state': state,
          'code_challenge': challenge,
          'code_challenge_method': c.challengeS256 ? 'S256' : 'plain',
        },
      );
      final opened = await openBrowser(authUri);
      if (!opened) throw OAuthException('The system browser could not be opened.');
      final code = await done.future.timeout(
        timeout,
        onTimeout: () =>
            throw OAuthException('Authorization timed out after ${timeout.inMinutes} min.', error: 'timeout'),
      );
      return await _tokenRequest(c, {
        'grant_type': 'authorization_code',
        'code': code,
        'redirect_uri': redirectUri,
        'code_verifier': verifier,
      }, cancel: cancel);
    } finally {
      await cancelSub?.cancel();
      await server.close(force: true);
    }
  }

  Future<OAuthToken> _tokenRequest(
    OAuthConfig c,
    Map<String, String> form, {
    CancelToken? cancel,
    String? previousRefresh,
  }) async {
    _checkEndpoint(c.accessTokenUrl, 'access token');
    final headers = <String, String>{'Accept': 'application/json'};
    final body = Map<String, String>.from(form);
    if (c.clientAuthInHeader && c.clientSecret.isNotEmpty) {
      headers['Authorization'] =
          'Basic ${base64.encode(utf8.encode('${Uri.encodeQueryComponent(c.clientId)}:${Uri.encodeQueryComponent(c.clientSecret)}'))}';
    } else {
      body['client_id'] = c.clientId;
      if (c.clientSecret.isNotEmpty) body['client_secret'] = c.clientSecret;
    }
    final Response<String> r;
    try {
      r = await _dio.post<String>(
        c.accessTokenUrl,
        data: body.entries
            .map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
            .join('&'),
        cancelToken: cancel,
        options: Options(
          headers: headers,
          contentType: Headers.formUrlEncodedContentType,
          responseType: ResponseType.plain,
          validateStatus: (_) => true,
          followRedirects: false,
          sendTimeout: const Duration(seconds: 30),
          receiveTimeout: const Duration(seconds: 30),
        ),
      );
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) throw OAuthException('Token request cancelled.', error: 'cancelled');
      final inner = e.error;
      if (inner is TlsException) throw OAuthException('Could not reach the token endpoint. ${describeTlsFailure(inner, e.requestOptions.uri.host)}');
      throw OAuthException('Could not reach the token endpoint (${e.type.name}).');
    }
    Map<String, dynamic>? json;
    try {
      final d = jsonDecode(r.data ?? '');
      if (d is Map) json = Map<String, dynamic>.from(d);
    } catch (_) {
      // Some providers answer application/x-www-form-urlencoded.
      try {
        final q = Uri.splitQueryString(r.data ?? '');
        if (q.isNotEmpty) json = q;
      } catch (_) {}
    }
    final status = r.statusCode ?? 0;
    if (status < 200 || status >= 300 || json == null || json['error'] != null) {
      final err = json?['error']?.toString();
      final desc = json?['error_description']?.toString();
      throw OAuthException(
        err != null
            ? 'Token endpoint error: $err${desc == null ? '' : ' ($desc)'}.'
            : 'Token endpoint returned HTTP $status without a token.',
        error: err,
      );
    }
    return OAuthToken.fromTokenResponse(json, previousRefreshToken: previousRefresh);
  }
}
