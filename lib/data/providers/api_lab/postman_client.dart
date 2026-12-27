/// Postman data access: one typed interface ([PostmanTransport]) with a REST implementation (API key) here
/// and an MCP implementation (browser sign-in) in `postman_mcp.dart`.
///
/// The Postman clients are separate from the API testing engine: their own Dio instances, no cookie jar, no
/// interceptors shared with tested APIs and no redirects followed. Every request is pinned to one origin, so a
/// credential can never be sent anywhere else. Reads back off on rate limits and transient failures; writes
/// are never retried automatically.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../../../domain/api_lab/model.dart';
import '../../../domain/api_lab/postman_cloud.dart';
import 'tls_adapter.dart';

enum PostmanErrorKind { unauthorized, forbidden, notFound, rateLimited, quotaExhausted, offline, timeout, server, badRequest, protocol, unavailable, cancelled }

class PostmanApiException implements Exception {
  PostmanApiException(this.kind, this.message, {this.status, this.retryAfter, this.ambiguous = false});
  final PostmanErrorKind kind;

  /// User-facing, never contains a credential.
  final String message;
  final int? status;
  final Duration? retryAfter;

  /// A write whose outcome is unknown (timeout or connection lost after sending): check remote state before
  /// offering another confirmed attempt.
  final bool ambiguous;

  bool get retryable => const {PostmanErrorKind.rateLimited, PostmanErrorKind.offline, PostmanErrorKind.timeout, PostmanErrorKind.server}.contains(kind);

  @override
  String toString() => message;
}

String postmanErrorLabel(PostmanErrorKind k) => switch (k) {
      PostmanErrorKind.unauthorized => 'Not signed in or the key/session expired',
      PostmanErrorKind.forbidden => 'No permission (read-only access or role)',
      PostmanErrorKind.notFound => 'Not found in Postman',
      PostmanErrorKind.rateLimited => 'Rate limited by Postman',
      PostmanErrorKind.quotaExhausted => 'Monthly Postman API quota used up',
      PostmanErrorKind.offline => 'No connection',
      PostmanErrorKind.timeout => 'Timed out',
      PostmanErrorKind.server => 'Postman server error',
      PostmanErrorKind.badRequest => 'Rejected by Postman',
      PostmanErrorKind.protocol => 'Unexpected response',
      PostmanErrorKind.unavailable => 'Not available through this connection',
      PostmanErrorKind.cancelled => 'Cancelled',
    };

/// Rate-limit headers documented for the Postman API (`RateLimit-*` and `X-RateLimit-*`).
class RateLimitInfo {
  const RateLimitInfo({this.limit, this.remaining, this.reset, this.retryAfter, this.limitMonth, this.remainingMonth});
  final int? limit;
  final int? remaining;
  final DateTime? reset;
  final Duration? retryAfter;
  final int? limitMonth;
  final int? remainingMonth;

  static RateLimitInfo? fromHeaders(Map<String, List<String>> headers) {
    String? h(List<String> names) {
      for (final n in names) {
        for (final e in headers.entries) {
          if (e.key.toLowerCase() == n && e.value.isNotEmpty) return e.value.first;
        }
      }
      return null;
    }

    int? n(List<String> names) => int.tryParse(h(names) ?? '');
    final retry = n(['x-ratelimit-retryafter', 'retryafter', 'retry-after']);
    final reset = n(['ratelimit-reset', 'x-ratelimit-reset']);
    final info = RateLimitInfo(
      limit: n(['ratelimit-limit', 'x-ratelimit-limit']),
      remaining: n(['ratelimit-remaining', 'x-ratelimit-remaining']),
      reset: reset == null ? null : DateTime.fromMillisecondsSinceEpoch(reset * 1000, isUtc: true),
      retryAfter: retry == null ? null : Duration(seconds: retry),
      limitMonth: n(['ratelimit-limit-month', 'x-ratelimit-limit-month']),
      remainingMonth: n(['ratelimit-remaining-month', 'x-ratelimit-remaining-month']),
    );
    if (info.limit == null && info.remaining == null && info.retryAfter == null && info.remainingMonth == null && info.reset == null) return null;
    return info;
  }
}

/// What a connection can do. Authentication alone does not mean every operation is available.
class TransportCaps {
  const TransportCaps({this.missingReads = const [], this.missingWrites = const [], this.payload = const PayloadCaps(), this.note});
  final List<String> missingReads;
  final List<String> missingWrites;
  final PayloadCaps payload;
  final String? note;
  bool get canRead => missingReads.isEmpty;
  bool get canWrite => missingWrites.isEmpty;
}

/// Typed Postman operations. Only these are ever invoked; there is no generic call.
abstract class PostmanTransport {
  ConnectionMethod get method;
  PostmanRegion get region;
  TransportCaps get caps;
  RateLimitInfo? get rateLimit;

  /// Prepares the connection (MCP: initialize and inspect tools). Safe to call more than once.
  Future<void> open();
  Future<RemoteUser> me();
  Future<List<RemoteWorkspace>> workspaces();
  Future<List<RemoteRef>> collections(String workspaceId);

  /// Full collection in v2.1 format (`info`, `item`, `variable`...).
  Future<Map<String, dynamic>> collection(String collectionId);
  Future<List<RemoteRef>> environments(String workspaceId);

  /// `{id, name, values: [...]}`.
  Future<Map<String, dynamic>> environment(String environmentId);

  /// Global variable list of a workspace.
  Future<List<dynamic>> globals(String workspaceId);

  /// Request endpoint model, or null when the request no longer exists.
  Future<Map<String, dynamic>?> request(String collectionId, String requestId);

  /// Postman data mutations. Callers hold a consumed [PublishApproval].
  Future<Map<String, dynamic>> updateRequest(String collectionId, String requestId, Map<String, dynamic> payload);
  Future<Map<String, dynamic>> createRequest(String collectionId, String? folderId, Map<String, dynamic> payload);
  Future<void> close();
}

// ─────────────────────────────────────────────────────────────────────────────
// Response parsing shared by REST and MCP (the MCP tools return the API's JSON)

List<RemoteWorkspace> parseWorkspaces(Map<String, dynamic> j) => [for (final w in jsonList(j['workspaces'])) if (w is Map) RemoteWorkspace.fromJson(jsonMap(w))];
String? nextCursorOf(Map<String, dynamic> j) {
  final c = jsonMap(j['meta'])['nextCursor'];
  return c is String && c.isNotEmpty ? c : null;
}

List<RemoteRef> parseRefs(Map<String, dynamic> j, String key) => [for (final x in jsonList(j[key])) if (x is Map) RemoteRef.fromJson(jsonMap(x))];

Map<String, dynamic> unwrap(Map<String, dynamic> j, String key) {
  final v = j[key];
  if (v is Map) return jsonMap(v);
  throw PostmanApiException(PostmanErrorKind.protocol, 'Postman returned an unexpected response (no "$key").');
}

/// `{data, meta, model_id, revision}` of a request write → the request data with its id.
Map<String, dynamic> parseWriteResult(Map<String, dynamic> j) {
  final data = j['data'] is Map ? jsonMap(j['data']) : <String, dynamic>{};
  final id = strOrNull(data['id']) ?? strOrNull(j['model_id']);
  if (id == null || id.isEmpty) throw PostmanApiException(PostmanErrorKind.protocol, 'Postman did not return the id of the saved request.', ambiguous: true);
  return {...data, 'id': id, if (j['revision'] != null) 'revision': j['revision']};
}

/// Error body of a failed call → a user message (Postman uses `{error: {name, message}}` or problem JSON).
String postmanErrorMessage(dynamic body) {
  final m = body is Map ? jsonMap(body) : <String, dynamic>{};
  final e = m['error'];
  if (e is Map) return [str(e['name']), str(e['message'])].where((s) => s.isNotEmpty).join(': ');
  if (e is String) return [e, str(m['message'])].where((s) => s.isNotEmpty).join(': ');
  return [str(m['title']), str(m['detail'])].where((s) => s.isNotEmpty).join(': ');
}

bool _looksLikeQuota(String text, RateLimitInfo? rl) {
  if (rl?.remainingMonth == 0) return true;
  final t = text.toLowerCase();
  return t.contains('month') || t.contains('quota') || t.contains('usage limit') || t.contains('servicelimit') || t.contains('plan limit');
}

/// Server-provided error text is shown to the user: credentials a server might echo back are removed.
String redactCredentialText(String s) {
  final out = s
      .replaceAll(RegExp(r'PMAK-[A-Za-z0-9_-]+'), 'PMAK-[redacted]')
      .replaceAllMapped(RegExp(r'(Bearer|token|key)([\s:="]+)[A-Za-z0-9._~+/=-]{12,}', caseSensitive: false), (m) => '${m[1]}${m[2]}[redacted]');
  return out.length > 300 ? '${out.substring(0, 300)}…' : out;
}

PostmanApiException errorForStatus(int status, dynamic body, {RateLimitInfo? rateLimit}) {
  final detail = redactCredentialText(postmanErrorMessage(body));
  String msg(String base) => detail.isEmpty ? base : '$base ($detail)';
  return switch (status) {
    401 => PostmanApiException(PostmanErrorKind.unauthorized, msg('Postman rejected the credentials. Reconnect or use a new API key.'), status: status),
    403 => PostmanApiException(PostmanErrorKind.forbidden, msg('Your Postman role does not allow this.'), status: status),
    404 => PostmanApiException(PostmanErrorKind.notFound, msg('Not found in Postman.'), status: status),
    429 when _looksLikeQuota(detail, rateLimit) =>
      PostmanApiException(PostmanErrorKind.quotaExhausted, msg('The monthly Postman API quota of this account is used up. Sync resumes when the quota resets.'), status: status),
    429 => PostmanApiException(PostmanErrorKind.rateLimited, msg('Postman is rate limiting requests.'), status: status, retryAfter: rateLimit?.retryAfter),
    400 || 409 || 422 => PostmanApiException(PostmanErrorKind.badRequest, msg('Postman rejected the request.'), status: status),
    >= 500 => PostmanApiException(PostmanErrorKind.server, msg('Postman had a server error ($status).'), status: status),
    _ => PostmanApiException(PostmanErrorKind.protocol, msg('Unexpected Postman response ($status).'), status: status),
  };
}

PostmanApiException errorForDio(DioException e, {required bool write}) {
  final inner = e.error;
  final lookup = inner is SocketException && (inner.message.contains('lookup') || inner.osError?.errorCode == 7 || inner.osError?.errorCode == 8);
  return switch (e.type) {
    DioExceptionType.cancel => PostmanApiException(PostmanErrorKind.cancelled, 'Cancelled.'),
    DioExceptionType.connectionTimeout => PostmanApiException(PostmanErrorKind.offline, 'Postman could not be reached (connection timed out).'),
    DioExceptionType.connectionError when lookup => PostmanApiException(PostmanErrorKind.offline, 'No connection to Postman. Check the network.'),
    DioExceptionType.connectionError => PostmanApiException(PostmanErrorKind.offline, 'The connection to Postman failed.', ambiguous: write),
    DioExceptionType.sendTimeout || DioExceptionType.receiveTimeout => PostmanApiException(PostmanErrorKind.timeout, 'Postman did not answer in time.', ambiguous: write),
    DioExceptionType.badCertificate => PostmanApiException(PostmanErrorKind.offline, 'Postman\'s TLS certificate could not be verified; nothing was sent.'),
    _ when inner is HandshakeException => PostmanApiException(PostmanErrorKind.offline, '${describeTlsFailure(inner, e.requestOptions.uri.host)} Nothing was sent.'),
    _ => PostmanApiException(PostmanErrorKind.timeout, 'The connection to Postman was interrupted.', ambiguous: write),
  };
}

/// A Dio instance for Postman traffic only: no cookies, no redirects, every request pinned to [origin].
Dio pinnedDio(String origin, {Dio? base}) {
  final dio = base ?? apiLabDio();
  final pinned = Uri.parse(origin);
  dio.options
    ..baseUrl = origin
    ..followRedirects = false
    ..maxRedirects = 0
    ..validateStatus = ((_) => true)
    ..responseType = ResponseType.plain
    ..connectTimeout = const Duration(seconds: 15)
    ..sendTimeout = const Duration(seconds: 30)
    ..receiveTimeout = const Duration(seconds: 60);
  dio.interceptors.add(InterceptorsWrapper(onRequest: (o, h) {
    final u = o.uri;
    if (u.scheme != pinned.scheme || u.host != pinned.host || u.port != pinned.port) {
      h.reject(DioException(requestOptions: o, type: DioExceptionType.cancel, error: 'Blocked a request outside ${pinned.host}'));
      return;
    }
    h.next(o);
  }));
  return dio;
}

dynamic decodeBody(Object? data) {
  if (data == null) return null;
  if (data is Map || data is List) return deepJson(data);
  final s = data.toString();
  if (s.trim().isEmpty) return null;
  try {
    return jsonDecode(s);
  } on FormatException {
    return s;
  }
}

typedef Sleeper = Future<void> Function(Duration);
Future<void> _defaultSleep(Duration d) => Future<void>.delayed(d);

// ─────────────────────────────────────────────────────────────────────────────
// REST (API key)

class RestPostmanTransport implements PostmanTransport {
  RestPostmanTransport({required String apiKey, required this.region, Dio? dio, Sleeper? sleep, this.maxReadAttempts = 4})
      : _key = apiKey,
        _sleep = sleep ?? _sleepDefault,
        _dio = pinnedDio(region.restOrigin, base: dio);

  static Future<void> _sleepDefault(Duration d) => _defaultSleep(d);

  final String _key;
  final Dio _dio;
  final Sleeper _sleep;
  final int maxReadAttempts;
  RateLimitInfo? _rl;

  @override
  final PostmanRegion region;
  @override
  ConnectionMethod get method => ConnectionMethod.apiKey;
  @override
  TransportCaps get caps => const TransportCaps(payload: PayloadCaps(nullableDescription: true));
  @override
  RateLimitInfo? get rateLimit => _rl;

  Options get _opts => Options(headers: {'X-API-Key': _key, 'Accept': 'application/json'});

  @override
  Future<void> open() async {}

  Future<Map<String, dynamic>> _read(String path, {Map<String, dynamic>? query}) async {
    var attempt = 0;
    while (true) {
      attempt++;
      try {
        final r = await _dio.get<Object?>(path, queryParameters: query, options: _opts);
        _rl = RateLimitInfo.fromHeaders(r.headers.map) ?? _rl;
        final body = decodeBody(r.data);
        final status = r.statusCode ?? 0;
        if (status >= 200 && status < 300) {
          if (body is Map) return jsonMap(body);
          throw PostmanApiException(PostmanErrorKind.protocol, 'Postman returned a response that is not JSON.');
        }
        final err = errorForStatus(status, body, rateLimit: _rl);
        if (!err.retryable || attempt >= maxReadAttempts) throw err;
        await _sleep(_backoff(err, attempt));
      } on DioException catch (e) {
        final err = errorForDio(e, write: false);
        if (!err.retryable || attempt >= maxReadAttempts) throw err;
        await _sleep(_backoff(err, attempt));
      }
    }
  }

  Future<Map<String, dynamic>> _write(String method, String path, Map<String, dynamic> body, {Map<String, dynamic>? query}) async {
    try {
      final r = await _dio.request<Object?>(path,
          data: jsonEncode(body), queryParameters: query, options: _opts.copyWith(method: method, contentType: 'application/json', headers: {'X-API-Key': _key, 'Accept': 'application/json'}));
      _rl = RateLimitInfo.fromHeaders(r.headers.map) ?? _rl;
      final decoded = decodeBody(r.data);
      final status = r.statusCode ?? 0;
      if (status >= 200 && status < 300) {
        if (decoded is Map) return parseWriteResult(jsonMap(decoded));
        throw PostmanApiException(PostmanErrorKind.protocol, 'Postman accepted the save but its answer could not be read.', ambiguous: true);
      }
      throw errorForStatus(status, decoded, rateLimit: _rl);
    } on DioException catch (e) {
      throw errorForDio(e, write: true);
    }
  }

  @override
  Future<RemoteUser> me() async {
    try {
      return RemoteUser.fromMe(await _read('/me'));
    } on FormatException catch (e) {
      throw PostmanApiException(PostmanErrorKind.protocol, e.message);
    }
  }

  @override
  Future<List<RemoteWorkspace>> workspaces() async {
    final out = <RemoteWorkspace>[];
    String? cursor;
    for (var page = 0; page < 100; page++) {
      final j = await _read('/workspaces', query: {'limit': 100, 'cursor': ?cursor});
      out.addAll(parseWorkspaces(j));
      cursor = nextCursorOf(j);
      if (cursor == null) break;
    }
    return out;
  }

  @override
  Future<List<RemoteRef>> collections(String workspaceId) async {
    const limit = 100;
    final out = <RemoteRef>[];
    for (var offset = 0; offset < 100 * limit; offset += limit) {
      final j = await _read('/collections', query: {'workspace': workspaceId, 'limit': limit, 'offset': offset});
      final page = parseRefs(j, 'collections');
      out.addAll(page);
      final total = jsonMap(j['meta'])['total'];
      if (page.length < limit || (total is num && out.length >= total)) break;
    }
    return out;
  }

  @override
  Future<Map<String, dynamic>> collection(String collectionId) async => unwrap(await _read('/collections/${Uri.encodeComponent(collectionId)}'), 'collection');

  @override
  Future<List<RemoteRef>> environments(String workspaceId) async => parseRefs(await _read('/environments', query: {'workspace': workspaceId}), 'environments');

  @override
  Future<Map<String, dynamic>> environment(String environmentId) async => unwrap(await _read('/environments/${Uri.encodeComponent(environmentId)}'), 'environment');

  @override
  Future<List<dynamic>> globals(String workspaceId) async => jsonList((await _read('/workspaces/${Uri.encodeComponent(workspaceId)}/global-variables'))['values']);

  @override
  Future<Map<String, dynamic>?> request(String collectionId, String requestId) async {
    try {
      final j = await _read('/collections/${Uri.encodeComponent(collectionId)}/requests/${Uri.encodeComponent(requestId)}');
      return unwrap(j, 'data');
    } on PostmanApiException catch (e) {
      if (e.kind == PostmanErrorKind.notFound) return null;
      rethrow;
    }
  }

  @override
  Future<Map<String, dynamic>> updateRequest(String collectionId, String requestId, Map<String, dynamic> payload) =>
      _write('PUT', '/collections/${Uri.encodeComponent(collectionId)}/requests/${Uri.encodeComponent(requestId)}', payload);

  @override
  Future<Map<String, dynamic>> createRequest(String collectionId, String? folderId, Map<String, dynamic> payload) =>
      _write('POST', '/collections/${Uri.encodeComponent(collectionId)}/requests', payload, query: {'folder': ?folderId});

  @override
  Future<void> close() async => _dio.close(force: true);
}

/// Bounded exponential backoff for reads; honours Postman's retry-after.
Duration _backoff(PostmanApiException e, int attempt) {
  final hinted = e.retryAfter;
  if (hinted != null) return hinted > const Duration(seconds: 60) ? const Duration(seconds: 60) : hinted;
  final ms = 500 * (1 << (attempt - 1));
  return Duration(milliseconds: ms > 8000 ? 8000 : ms);
}

Duration readBackoff(PostmanApiException e, int attempt) => _backoff(e, attempt);
