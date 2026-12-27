/// OAuth 2.1 authorization for a remote MCP server, as the MCP authorization specification describes it:
/// protected resource metadata (RFC 9728) → authorization server metadata (RFC 8414 / OIDC discovery, issuer
/// checked) → dynamic client registration (RFC 7591, public native client) → authorization code with PKCE
/// S256 in the system browser, an unpredictable `state`, exact redirect and `iss` validation, and the
/// `resource` indicator (RFC 8707) on every authorization and token request. Tokens are refreshed with the
/// refresh token the server issues and revoked on disconnect.
///
/// No client secret is embedded and no password is ever requested by the app.
library;

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../platform/auth_browser.dart';
import '../../../domain/api_lab/model.dart';
import 'mcp_client.dart';
import 'oauth2.dart';
import 'postman_client.dart';
import 'tls_adapter.dart';

enum McpAuthFailure { cancelled, denied, redirectRejected, unsupported, invalidResponse, expired, network }

class McpAuthException implements Exception {
  McpAuthException(this.kind, this.message);
  final McpAuthFailure kind;
  final String message;
  @override
  String toString() => message;
}

class AuthServerMetadata {
  AuthServerMetadata({
    required this.issuer,
    required this.authorizationEndpoint,
    required this.tokenEndpoint,
    this.registrationEndpoint,
    this.revocationEndpoint,
    this.scopesSupported = const [],
    this.issParameterSupported = false,
  });
  final String issuer;
  final Uri authorizationEndpoint;
  final Uri tokenEndpoint;
  final Uri? registrationEndpoint;
  final Uri? revocationEndpoint;
  final List<String> scopesSupported;
  final bool issParameterSupported;
}

/// Stored (in secure storage only) after a browser sign-in.
class McpCredentials {
  McpCredentials({
    required this.issuer,
    required this.clientId,
    required this.resource,
    required this.tokenEndpoint,
    required this.accessToken,
    this.refreshToken,
    this.expiresAt,
    this.revocationEndpoint,
    this.scope,
  });
  final String issuer;
  final String clientId;
  final String resource;
  final String tokenEndpoint;
  final String? revocationEndpoint;
  String accessToken;
  String? refreshToken;
  DateTime? expiresAt;
  String? scope;

  bool get expired => expiresAt != null && !DateTime.now().toUtc().add(const Duration(seconds: 30)).isBefore(expiresAt!);

  Map<String, dynamic> toJson() => {
        'type': 'oauth',
        'issuer': issuer,
        'clientId': clientId,
        'resource': resource,
        'tokenEndpoint': tokenEndpoint,
        'revocationEndpoint': ?revocationEndpoint,
        'accessToken': accessToken,
        'refreshToken': ?refreshToken,
        'expiresAt': ?expiresAt?.toIso8601String(),
        'scope': ?scope,
      };

  static McpCredentials fromJson(Map<String, dynamic> m) => McpCredentials(
        issuer: str(m['issuer']),
        clientId: str(m['clientId']),
        resource: str(m['resource']),
        tokenEndpoint: str(m['tokenEndpoint']),
        revocationEndpoint: strOrNull(m['revocationEndpoint']),
        accessToken: str(m['accessToken']),
        refreshToken: strOrNull(m['refreshToken']),
        expiresAt: m['expiresAt'] is String ? DateTime.tryParse(m['expiresAt'] as String)?.toUtc() : null,
        scope: strOrNull(m['scope']),
      );
}

/// Canonical resource URI (RFC 8707 / MCP): lower-case scheme and host, no fragment, no trailing slash.
String canonicalResource(Uri u) {
  final path = u.path.endsWith('/') && u.path.length > 1 ? u.path.substring(0, u.path.length - 1) : (u.path == '/' ? '' : u.path);
  final port = u.hasPort && !((u.scheme == 'https' && u.port == 443) || (u.scheme == 'http' && u.port == 80)) ? ':${u.port}' : '';
  return '${u.scheme.toLowerCase()}://${u.host.toLowerCase()}$port$path${u.hasQuery ? '?${u.query}' : ''}';
}

String _b64url(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

class McpOAuth {
  McpOAuth({required this.browser, Dio? dio, Random? random})
      : _dio = dio ?? apiLabDio(),
        _random = random ?? Random.secure() {
    _dio.options
      ..followRedirects = false
      ..validateStatus = ((_) => true)
      ..responseType = ResponseType.plain
      ..connectTimeout = const Duration(seconds: 15)
      ..receiveTimeout = const Duration(seconds: 30);
  }

  /// Private-use URI scheme redirect (RFC 8252 §7.1) in reverse-domain form of the app id.
  static const callbackScheme = 'com.devcatstudios.devfriend';
  static const redirectPath = '/oauth2redirect/postman';
  static const redirectUri = '$callbackScheme:$redirectPath';
  static const clientName = 'DevFriend';

  final AuthBrowser browser;
  final Dio _dio;
  final Random _random;

  /// Counts OAuth endpoint calls (tests keep them apart from Postman data mutations).
  int calls = 0;

  Future<Map<String, dynamic>?> _getJson(Uri u) async {
    if (u.scheme != 'https') return null;
    calls++;
    try {
      final r = await _dio.getUri<Object?>(u, options: Options(headers: {'Accept': 'application/json'}));
      if ((r.statusCode ?? 0) != 200) return null;
      final d = decodeBody(r.data);
      return d is Map ? jsonMap(d) : null;
    } on DioException catch (e) {
      throw McpAuthException(McpAuthFailure.network, errorForDio(e, write: false).message);
    }
  }

  /// Resource metadata (from the 401 challenge, else the well-known locations) and its authorization server.
  Future<({String resource, AuthServerMetadata server, String? scope})> discover(Uri mcpUrl, {McpAuthChallenge? challenge}) async {
    final origin = '${mcpUrl.scheme}://${mcpUrl.authority}';
    final candidates = <Uri>[
      ?challenge?.resourceMetadata,
      if (mcpUrl.path.isNotEmpty && mcpUrl.path != '/') Uri.parse('$origin/.well-known/oauth-protected-resource${mcpUrl.path}'),
      Uri.parse('$origin/.well-known/oauth-protected-resource'),
    ];
    Map<String, dynamic>? prm;
    for (final u in candidates) {
      if (u.host != mcpUrl.host) continue; // metadata for this resource is served by its own host
      prm = await _getJson(u);
      if (prm != null && prm['authorization_servers'] is List) break;
      prm = null;
    }
    if (prm == null) throw McpAuthException(McpAuthFailure.unsupported, 'Postman did not publish sign-in metadata for its MCP server. Use an API key instead.');
    final expected = canonicalResource(mcpUrl);
    final declared = prm['resource'] == null ? expected : canonicalResource(Uri.parse(str(prm['resource'])));
    if (declared != expected && !expected.startsWith('$declared/')) {
      throw McpAuthException(McpAuthFailure.invalidResponse, 'The sign-in metadata names a different resource ($declared); sign-in was stopped.');
    }
    final issuers = jsonList(prm['authorization_servers']).map(str).where((s) => s.startsWith('https://')).toList();
    if (issuers.isEmpty) throw McpAuthException(McpAuthFailure.unsupported, 'No authorization server is published for the Postman MCP server.');
    final server = await discoverServer(issuers.first);
    final scopes = jsonList(prm['scopes_supported']).map(str).toList();
    final scope = challenge?.scope ?? (scopes.isEmpty ? null : scopes.join(' '));
    return (resource: expected, server: server, scope: scope);
  }

  /// RFC 8414 then OpenID discovery, with path insertion; the document must name the same issuer.
  Future<AuthServerMetadata> discoverServer(String issuer) async {
    final u = Uri.parse(issuer);
    final origin = '${u.scheme}://${u.authority}';
    final path = u.path == '/' ? '' : u.path;
    final urls = path.isEmpty
        ? ['$origin/.well-known/oauth-authorization-server', '$origin/.well-known/openid-configuration']
        : ['$origin/.well-known/oauth-authorization-server$path', '$origin/.well-known/openid-configuration$path', '$origin$path/.well-known/openid-configuration'];
    for (final url in urls) {
      final m = await _getJson(Uri.parse(url));
      if (m == null) continue;
      if (str(m['issuer']) != issuer) {
        throw McpAuthException(McpAuthFailure.invalidResponse, 'The authorization server metadata names another issuer; sign-in was stopped.');
      }
      final methods = jsonList(m['code_challenge_methods_supported']).map(str).toList();
      if (!methods.contains('S256')) throw McpAuthException(McpAuthFailure.unsupported, 'Postman\'s sign-in does not advertise PKCE S256, so the app will not use it. Use an API key instead.');
      Uri? https(dynamic v) {
        final x = v is String ? Uri.tryParse(v) : null;
        return x != null && x.scheme == 'https' ? x : null;
      }

      final auth = https(m['authorization_endpoint']);
      final token = https(m['token_endpoint']);
      if (auth == null || token == null) throw McpAuthException(McpAuthFailure.invalidResponse, 'The authorization server metadata is incomplete.');
      return AuthServerMetadata(
        issuer: issuer,
        authorizationEndpoint: auth,
        tokenEndpoint: token,
        registrationEndpoint: https(m['registration_endpoint']),
        revocationEndpoint: https(m['revocation_endpoint']),
        scopesSupported: jsonList(m['scopes_supported']).map(str).toList(),
        issParameterSupported: m['authorization_response_iss_parameter_supported'] == true,
      );
    }
    throw McpAuthException(McpAuthFailure.unsupported, 'Postman\'s authorization server metadata could not be found. Use an API key instead.');
  }

  /// Dynamic client registration of this app as a public native client.
  Future<String> register(AuthServerMetadata as) async {
    final ep = as.registrationEndpoint;
    if (ep == null) {
      throw McpAuthException(McpAuthFailure.unsupported, 'Postman\'s sign-in requires a pre-registered or hosted client, which this app does not have. Use an API key instead.');
    }
    calls++;
    final Response<Object?> r;
    try {
      r = await _dio.postUri<Object?>(ep,
          data: jsonEncode({
            'client_name': clientName,
            'redirect_uris': [redirectUri],
            'grant_types': ['authorization_code', 'refresh_token'],
            'response_types': ['code'],
            'token_endpoint_auth_method': 'none',
            'application_type': 'native',
          }),
          options: Options(contentType: 'application/json', headers: {'Accept': 'application/json'}));
    } on DioException catch (e) {
      throw McpAuthException(McpAuthFailure.network, errorForDio(e, write: false).message);
    }
    final body = decodeBody(r.data);
    final m = body is Map ? jsonMap(body) : <String, dynamic>{};
    final status = r.statusCode ?? 0;
    if (status >= 200 && status < 300 && str(m['client_id']).isNotEmpty) {
      final uris = jsonList(m['redirect_uris']).map(str).toList();
      if (uris.isNotEmpty && !uris.contains(redirectUri)) {
        throw McpAuthException(McpAuthFailure.redirectRejected, 'Postman registered the app without its sign-in return address. Use an API key instead.');
      }
      return str(m['client_id']);
    }
    final err = str(m['error']);
    if (err == 'invalid_redirect_uri' || err == 'invalid_client_metadata' || str(m['error_description']).toLowerCase().contains('redirect')) {
      throw McpAuthException(McpAuthFailure.redirectRejected, 'Postman does not accept this app\'s sign-in return address ($redirectUri). Use an API key instead.');
    }
    throw McpAuthException(McpAuthFailure.invalidResponse, 'Postman refused to register the app for sign-in${err.isEmpty ? ' ($status)' : ': $err'}. Use an API key instead.');
  }

  String _random32() => _b64url(List<int>.generate(32, (_) => _random.nextInt(256)));

  /// Full browser sign-in. [clientId] reuses an earlier registration with the same issuer.
  Future<McpCredentials> signIn(Uri mcpUrl, {McpAuthChallenge? challenge, String? clientId}) async {
    final d = await discover(mcpUrl, challenge: challenge);
    final as = d.server;
    final cid = clientId ?? await register(as);
    final verifier = _random32() + _random32();
    final challengeS256 = _b64url(sha256.convert(ascii.encode(verifier)).bytes);
    final state = _random32();
    final url = as.authorizationEndpoint.replace(queryParameters: {
      ...as.authorizationEndpoint.queryParameters,
      'response_type': 'code',
      'client_id': cid,
      'redirect_uri': redirectUri,
      'code_challenge': challengeS256,
      'code_challenge_method': 'S256',
      'state': state,
      'resource': d.resource,
      'scope': ?d.scope,
    });
    final Uri? back;
    try {
      back = await browser.authorize(url, callbackScheme: callbackScheme);
    } on AuthBrowserException catch (e) {
      throw McpAuthException(McpAuthFailure.unsupported, e.message);
    }
    if (back == null) throw McpAuthException(McpAuthFailure.cancelled, 'Sign-in was cancelled. Nothing was connected.');
    final code = validateRedirect(back, state: state, issuer: as.issuer, issRequired: as.issParameterSupported);
    final token = await _token(as.tokenEndpoint, {
      'grant_type': 'authorization_code',
      'code': code,
      'redirect_uri': redirectUri,
      'client_id': cid,
      'code_verifier': verifier,
      'resource': d.resource,
    });
    return McpCredentials(
      issuer: as.issuer,
      clientId: cid,
      resource: d.resource,
      tokenEndpoint: as.tokenEndpoint.toString(),
      revocationEndpoint: as.revocationEndpoint?.toString(),
      accessToken: token.accessToken,
      refreshToken: token.refreshToken,
      expiresAt: token.expiresAt,
      scope: token.scope,
    );
  }

  /// Returns the authorization code of a redirect after checking the exact return address, `state` and
  /// `iss`. Errors (denied, mismatched state) never act on the redirect.
  static String validateRedirect(Uri back, {required String state, required String issuer, bool issRequired = false}) {
    if (back.scheme != callbackScheme || back.path != redirectPath || back.hasAuthority && back.host.isNotEmpty) {
      throw McpAuthException(McpAuthFailure.invalidResponse, 'The sign-in returned to an unexpected address; it was ignored.');
    }
    final q = back.queryParameters;
    final iss = q['iss'];
    if (iss != null ? iss != issuer : issRequired) {
      throw McpAuthException(McpAuthFailure.invalidResponse, 'The sign-in response came from an unexpected issuer; it was ignored.');
    }
    if (q['state'] != state) throw McpAuthException(McpAuthFailure.invalidResponse, 'The sign-in response did not match this request (state); it was ignored.');
    final err = q['error'];
    if (err != null) {
      if (err == 'access_denied') throw McpAuthException(McpAuthFailure.denied, 'Access was denied in Postman. Nothing was connected.');
      throw McpAuthException(McpAuthFailure.invalidResponse, 'Postman sign-in failed: $err.');
    }
    final code = q['code'];
    if (code == null || code.isEmpty) throw McpAuthException(McpAuthFailure.invalidResponse, 'Postman returned without an authorization code.');
    return code;
  }

  Future<OAuthToken> _token(Uri endpoint, Map<String, String> form, {String? previousRefresh}) async {
    calls++;
    final Response<Object?> r;
    try {
      r = await _dio.postUri<Object?>(endpoint, data: form, options: Options(contentType: Headers.formUrlEncodedContentType, headers: {'Accept': 'application/json'}));
    } on DioException catch (e) {
      throw McpAuthException(McpAuthFailure.network, errorForDio(e, write: false).message);
    }
    final body = decodeBody(r.data);
    final m = body is Map ? jsonMap(body) : <String, dynamic>{};
    if ((r.statusCode ?? 0) == 200) {
      try {
        return OAuthToken.fromTokenResponse(m, previousRefreshToken: previousRefresh);
      } on OAuthException catch (e) {
        throw McpAuthException(McpAuthFailure.invalidResponse, e.message);
      }
    }
    final err = str(m['error']);
    if (err == 'invalid_grant') throw McpAuthException(McpAuthFailure.expired, 'The Postman sign-in has expired. Sign in again.');
    throw McpAuthException(McpAuthFailure.invalidResponse, 'Postman did not issue a token${err.isEmpty ? ' (${r.statusCode})' : ': $err'}.');
  }

  /// Uses the refresh token. Throws [McpAuthFailure.expired] when the session cannot be renewed.
  Future<McpCredentials> refresh(McpCredentials c) async {
    final rt = c.refreshToken;
    if (rt == null) throw McpAuthException(McpAuthFailure.expired, 'The Postman sign-in has expired. Sign in again.');
    final t = await _token(Uri.parse(c.tokenEndpoint), {'grant_type': 'refresh_token', 'refresh_token': rt, 'client_id': c.clientId, 'resource': c.resource}, previousRefresh: rt);
    return c
      ..accessToken = t.accessToken
      ..refreshToken = t.refreshToken
      ..expiresAt = t.expiresAt
      ..scope = t.scope ?? c.scope;
  }

  /// Best-effort revocation on disconnect (the local credentials are removed regardless).
  Future<void> revoke(McpCredentials c) async {
    final ep = c.revocationEndpoint;
    if (ep == null) return;
    for (final (token, hint) in [(c.refreshToken, 'refresh_token'), (c.accessToken, 'access_token')]) {
      if (token == null) continue;
      try {
        calls++;
        await _dio.postUri<Object?>(Uri.parse(ep), data: {'token': token, 'token_type_hint': hint, 'client_id': c.clientId}, options: Options(contentType: Headers.formUrlEncodedContentType));
      } catch (_) {}
    }
  }
}
