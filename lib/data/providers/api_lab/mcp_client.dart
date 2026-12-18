/// Minimal Model Context Protocol client over Streamable HTTP, written for typed, programmatic tool calls
/// (no LLM): initialize, `tools/list` with pagination, `tools/call`. JSON and SSE responses, session ids,
/// protocol version negotiation and the authorization challenge are handled; nothing else is implemented
/// or advertised (no sampling, roots or elicitation capabilities).
library;

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../../domain/api_lab/model.dart';
import 'postman_client.dart';

/// Bearer challenge of a 401/403 (`WWW-Authenticate: Bearer resource_metadata="...", scope="..."`).
class McpAuthChallenge {
  const McpAuthChallenge({this.resourceMetadata, this.scope, this.error});
  final Uri? resourceMetadata;
  final String? scope;
  final String? error;

  static McpAuthChallenge parse(String? header) {
    if (header == null) return const McpAuthChallenge();
    String? p(String name) => RegExp('$name="([^"]*)"').firstMatch(header)?.group(1) ?? RegExp('$name=([^,\\s]+)').firstMatch(header)?.group(1);
    final rm = p('resource_metadata');
    return McpAuthChallenge(resourceMetadata: rm == null ? null : Uri.tryParse(rm), scope: p('scope'), error: p('error'));
  }
}

/// The server needs (new) authorization.
class McpAuthRequired implements Exception {
  McpAuthRequired(this.challenge, {this.insufficientScope = false});
  final McpAuthChallenge challenge;
  final bool insufficientScope;
  @override
  String toString() => insufficientScope ? 'Postman needs additional permission.' : 'Sign in to Postman again.';
}

class McpRpcException implements Exception {
  McpRpcException(this.code, this.message, [this.data]);
  final int code;
  final String message;
  final dynamic data;
  @override
  String toString() => 'MCP error $code: $message';
}

class McpTool {
  McpTool({required this.name, required this.inputSchema, this.title, this.readOnlyHint, this.destructiveHint});
  final String name;
  final Map<String, dynamic> inputSchema;
  final String? title;
  final bool? readOnlyHint;
  final bool? destructiveHint;

  static McpTool fromJson(Map<String, dynamic> m) {
    final a = jsonMap(m['annotations']);
    return McpTool(
      name: str(m['name']),
      inputSchema: jsonMap(m['inputSchema']),
      title: strOrNull(m['title']) ?? strOrNull(a['title']),
      readOnlyHint: a['readOnlyHint'] is bool ? a['readOnlyHint'] as bool : null,
      destructiveHint: a['destructiveHint'] is bool ? a['destructiveHint'] as bool : null,
    );
  }
}

class McpToolResult {
  McpToolResult({required this.isError, required this.text, this.structured});
  final bool isError;

  /// Concatenated text content.
  final String text;
  final dynamic structured;
}

// ─────────────────────────────────────────────────────────────────────────────
// Input schema checks

bool _typeMatches(dynamic t, dynamic v) {
  if (t is List) return t.any((x) => _typeMatches(x, v));
  return switch (t) {
    'string' => v is String,
    'boolean' => v is bool,
    'integer' => v is int,
    'number' => v is num,
    'object' => v is Map,
    'array' => v is List,
    'null' => v == null,
    _ => true,
  };
}

bool _schemaAccepts(Map<String, dynamic> s, dynamic v) {
  for (final k in const ['anyOf', 'oneOf']) {
    if (s[k] is List) return (s[k] as List).whereType<Map>().any((b) => _schemaAccepts(jsonMap(b), v));
  }
  if (s['enum'] is List && !(s['enum'] as List).contains(v)) return false;
  if (s.containsKey('type') && !_typeMatches(s['type'], v)) return false;
  if (s['nullable'] == true && v == null) return true;
  return true;
}

/// Checks [args] against an advertised JSON Schema: required properties present, no unknown properties,
/// basic types and enums. Returns the problems (empty = acceptable).
List<String> validateToolArgs(Map<String, dynamic> schema, Map<String, dynamic> args) {
  final problems = <String>[];
  final props = jsonMap(schema['properties']);
  for (final r in jsonList(schema['required'])) {
    if (!args.containsKey(r)) problems.add('missing required "$r"');
  }
  for (final e in args.entries) {
    final p = props[e.key];
    if (p == null) {
      if (props.isNotEmpty || schema['additionalProperties'] == false) problems.add('"${e.key}" is not accepted');
      continue;
    }
    if (p is Map && !_schemaAccepts(jsonMap(p), e.value)) problems.add('"${e.key}" has an unexpected type or value');
  }
  return problems;
}

/// Whether property [key] of [schema] accepts JSON null.
bool schemaAllowsNull(Map<String, dynamic> schema, String key) {
  final p = jsonMap(schema['properties'])[key];
  return p is Map && _typeMatchesNull(jsonMap(p));
}

bool _typeMatchesNull(Map<String, dynamic> p) {
  if (p['nullable'] == true) return true;
  for (final k in const ['anyOf', 'oneOf']) {
    if (p[k] is List) return (p[k] as List).whereType<Map>().any((b) => _typeMatchesNull(jsonMap(b)));
  }
  final t = p['type'];
  return t == 'null' || (t is List && t.contains('null'));
}

// ─────────────────────────────────────────────────────────────────────────────
// Client

class McpHttpClient {
  McpHttpClient({required this.endpoint, required this.token, Dio? dio, this.clientName = 'DevFriend', this.clientVersion = '1.0.0'})
    : _dio = pinnedDio('${endpoint.scheme}://${endpoint.authority}', base: dio);

  final Uri endpoint;

  /// Current bearer token (null = none). Called before every request so a refreshed token is used.
  final Future<String?> Function() token;
  final String clientName;
  final String clientVersion;
  final Dio _dio;

  static const supportedVersions = ['2025-11-25', '2025-06-18', '2025-03-26'];

  /// Revision without an initialize handshake (per-request version headers and `_meta`).
  static const statelessVersion = '2026-07-28';

  String? _session;
  String? _version;
  bool _stateless = false;
  bool _initialized = false;
  Future<void>? _initializing;
  int _nextId = 0;
  Map<String, dynamic> serverInfo = const {};

  String? get protocolVersion => _version;
  bool get initialized => _initialized;

  Future<void> initialize() => _initializing ??= _initialize().whenComplete(() => _initializing = null);

  Future<void> _initialize() async {
    if (_initialized) return;
    _session = null;
    var offer = supportedVersions.first;
    for (var attempt = 0; ; attempt++) {
      try {
        await _handshake(offer);
        return;
      } on McpRpcException catch (e) {
        if (e.code == -32601) {
          // A server on the stateless revision has no initialize method: version every request instead.
          _stateless = true;
          _version = statelessVersion;
          _initialized = true;
          return;
        }
        final supported = jsonList(jsonMap(e.data)['supported']).map(str).where(supportedVersions.contains).toList();
        if (attempt == 0 && supported.isNotEmpty && supported.first != offer) {
          offer = supported.first;
          continue;
        }
        throw PostmanApiException(PostmanErrorKind.protocol, 'The Postman MCP server refused to start a session: ${e.message}');
      }
    }
  }

  Future<void> _handshake(String offer) async {
    {
      final r = await _send('initialize', {
        'protocolVersion': offer,
        'capabilities': <String, dynamic>{},
        'clientInfo': {'name': clientName, 'version': clientVersion},
      }, handshake: true);
      final result = jsonMap(r);
      final v = str(result['protocolVersion']);
      if (!supportedVersions.contains(v)) {
        throw PostmanApiException(PostmanErrorKind.protocol, 'The Postman MCP server uses protocol version "$v", which this app does not support.');
      }
      _version = v;
      serverInfo = jsonMap(result['serverInfo']);
      _initialized = true;
      await _send('notifications/initialized', const {}, notification: true);
    }
  }

  Future<dynamic> request(String method, Map<String, dynamic> params, {String? name}) async {
    await initialize();
    try {
      return await _send(method, params, name: name);
    } on _SessionExpired {
      _initialized = false;
      await initialize();
      return _send(method, params, name: name);
    }
  }

  Future<List<McpTool>> listTools() async {
    final out = <McpTool>[];
    String? cursor;
    for (var page = 0; page < 50; page++) {
      final r = jsonMap(await request('tools/list', {'cursor': ?cursor}));
      for (final t in jsonList(r['tools'])) {
        if (t is Map) out.add(McpTool.fromJson(jsonMap(t)));
      }
      final next = r['nextCursor'];
      cursor = next is String && next.isNotEmpty ? next : null;
      if (cursor == null) break;
    }
    return out;
  }

  Future<McpToolResult> callTool(String name, Map<String, dynamic> args) async {
    final r = jsonMap(await request('tools/call', {'name': name, 'arguments': args}, name: name));
    final text = [
      for (final c in jsonList(r['content']))
        if (c is Map && c['type'] == 'text') str(c['text']),
    ].join('\n');
    return McpToolResult(isError: r['isError'] == true, text: text, structured: r['structuredContent']);
  }

  Future<dynamic> _send(String method, Map<String, dynamic> params, {bool notification = false, bool handshake = false, String? name}) async {
    final id = notification ? null : ++_nextId;
    final p = Map<String, dynamic>.from(params);
    if (_stateless) {
      p['_meta'] = {
        ...jsonMap(p['_meta']),
        'io.modelcontextprotocol/protocolVersion': statelessVersion,
        'io.modelcontextprotocol/clientInfo': {'name': clientName, 'version': clientVersion},
        'io.modelcontextprotocol/clientCapabilities': <String, dynamic>{},
      };
    }
    final body = {'jsonrpc': '2.0', 'id': ?id, 'method': method, if (p.isNotEmpty || !notification) 'params': p};
    final t = await token();
    final headers = <String, dynamic>{
      'Accept': 'application/json, text/event-stream',
      'Authorization': ?(t == null ? null : 'Bearer $t'),
      'Mcp-Session-Id': ?_session,
      if (!handshake && _version != null) 'MCP-Protocol-Version': _version,
      if (_stateless) 'Mcp-Method': method,
      if (_stateless && name != null) 'Mcp-Name': name,
    };
    final Response<Object?> res;
    try {
      res = await _dio.postUri<Object?>(
        endpoint,
        data: jsonEncode(body),
        options: Options(headers: headers, contentType: 'application/json'),
      );
    } on DioException catch (e) {
      throw errorForDio(e, write: method == 'tools/call');
    }
    final status = res.statusCode ?? 0;
    final wwwAuth = res.headers.value('www-authenticate');
    if (status == 401) throw McpAuthRequired(McpAuthChallenge.parse(wwwAuth));
    if (status == 403 && (wwwAuth?.contains('insufficient_scope') ?? false)) throw McpAuthRequired(McpAuthChallenge.parse(wwwAuth), insufficientScope: true);
    if (status == 404 && _session != null && !handshake) throw _SessionExpired();
    final sid = res.headers.value('mcp-session-id');
    if (handshake && sid != null && sid.isNotEmpty) _session = sid;
    if (notification) {
      if (status >= 200 && status < 300) return null;
      throw errorForStatus(status, decodeBody(res.data));
    }
    final ct = res.headers.value('content-type') ?? '';
    // Dio may already have decoded a JSON body (a Map or List, even with ResponseType.plain); SSE stays text.
    final data = res.data;
    Map<String, dynamic>? msg;
    if (ct.contains('text/event-stream')) {
      msg = _fromSse(data is String ? data : (data == null ? '' : jsonEncode(data)), id!);
    } else {
      final d = decodeBody(data);
      if (d is Map) msg = jsonMap(d);
      if (d is List) msg = d.whereType<Map>().map(jsonMap).firstWhere((m) => m['id'] == id, orElse: () => <String, dynamic>{});
    }
    if (msg == null || msg.isEmpty) {
      if (status >= 200 && status < 300) throw PostmanApiException(PostmanErrorKind.protocol, 'The Postman MCP server sent no answer for "$method".', ambiguous: method == 'tools/call');
      throw errorForStatus(status, decodeBody(data));
    }
    final err = msg['error'];
    if (err is Map) throw McpRpcException((err['code'] as num?)?.toInt() ?? 0, str(err['message']), err['data']);
    if (status < 200 || status >= 300) throw errorForStatus(status, msg);
    return msg['result'];
  }

  /// Picks the JSON-RPC response with [id] out of an SSE stream (notifications and progress are ignored).
  static Map<String, dynamic>? _fromSse(String raw, int id) {
    for (final block in raw.replaceAll('\r\n', '\n').split('\n\n')) {
      final data = [
        for (final line in block.split('\n'))
          if (line.startsWith('data:')) line.substring(5).trimLeft(),
      ].join('\n');
      if (data.isEmpty) continue;
      try {
        final m = jsonDecode(data);
        if (m is Map && m['id'] == id && (m.containsKey('result') || m.containsKey('error'))) return jsonMap(m);
      } on FormatException {
        continue;
      }
    }
    return null;
  }

  /// Ends the session (best effort; servers without sessions answer 405).
  Future<void> close() async {
    final s = _session;
    _session = null;
    _initialized = false;
    if (s != null) {
      try {
        final t = await token();
        await _dio.deleteUri<Object?>(endpoint, options: Options(headers: {'Mcp-Session-Id': s, 'Authorization': ?(t == null ? null : 'Bearer $t')}));
      } catch (_) {}
    }
    _dio.close(force: true);
  }
}

class _SessionExpired implements Exception {}
