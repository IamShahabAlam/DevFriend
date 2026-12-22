/// [PostmanTransport] over Postman's remote MCP server (browser sign-in). Each typed operation maps to one
/// allow-listed tool; the tool must be advertised by `tools/list`, its input schema must accept the exact
/// arguments, and read operations refuse a tool that is not annotated read-only. The MCP access token is
/// only ever sent to the MCP server, never to the REST API.
library;

import 'dart:convert';

import '../../../domain/api_lab/model.dart';
import '../../../domain/api_lab/postman_cloud.dart';
import 'mcp_client.dart';
import 'postman_client.dart';

/// The only tools this app calls (operation → tool name).
class PostmanMcpTools {
  PostmanMcpTools._();
  static const me = 'getAuthenticatedUser';
  static const workspaces = 'getWorkspaces';
  static const collections = 'getCollections';
  static const collection = 'getCollection';
  static const environments = 'getEnvironments';
  static const environment = 'getEnvironment';
  static const globals = 'getWorkspaceGlobalVariables';
  static const request = 'getCollectionRequest';
  static const updateRequest = 'updateCollectionRequest';
  static const createRequest = 'createCollectionRequest';

  static const reads = [me, workspaces, collections, collection, environments, environment, globals, request];
  static const writes = [updateRequest, createRequest];

  /// Arguments each read operation needs the schema to accept.
  static const readArgs = <String, List<String>>{
    me: [],
    workspaces: [],
    collections: ['workspace'],
    collection: ['collectionId', 'model'],
    environments: ['workspace'],
    environment: ['environmentId'],
    globals: ['workspaceId'],
    request: ['collectionId', 'requestId'],
  };
  static const writeArgs = <String, List<String>>{
    updateRequest: ['collectionId', 'requestId', 'name', 'method', 'url', 'headerData', 'queryParams', 'dataMode', 'rawModeData', 'data', 'auth', 'events'],
    createRequest: ['collectionId', 'folder', 'name', 'method', 'url', 'headerData', 'queryParams', 'dataMode', 'rawModeData', 'data', 'auth', 'events'],
  };
}

class McpPostmanTransport implements PostmanTransport {
  McpPostmanTransport({required this.client, this.region = PostmanRegion.us});

  final McpHttpClient client;
  @override
  final PostmanRegion region;
  Map<String, McpTool> _tools = const {};
  TransportCaps _caps = const TransportCaps(missingReads: ['not inspected yet'], missingWrites: ['not inspected yet']);
  bool _opened = false;

  @override
  ConnectionMethod get method => ConnectionMethod.browser;
  @override
  TransportCaps get caps => _caps;
  @override
  RateLimitInfo? get rateLimit => null;

  Map<String, McpTool> get tools => _tools;

  @override
  Future<void> open() async {
    if (_opened) return;
    await client.initialize();
    final list = await client.listTools();
    _tools = {for (final t in list) t.name: t};
    final missingReads = <String>[];
    final missingWrites = <String>[];
    bool accepts(String tool, List<String> args) {
      final t = _tools[tool];
      if (t == null) return false;
      final props = jsonMap(t.inputSchema['properties']);
      return props.isEmpty && args.isEmpty || args.every(props.containsKey);
    }

    for (final e in PostmanMcpTools.readArgs.entries) {
      final t = _tools[e.key];
      if (t == null || !accepts(e.key, e.value) || t.readOnlyHint == false) missingReads.add(e.key);
    }
    for (final e in PostmanMcpTools.writeArgs.entries) {
      if (!accepts(e.key, e.value)) missingWrites.add(e.key);
    }
    final update = _tools[PostmanMcpTools.updateRequest]?.inputSchema ?? const <String, dynamic>{};
    _caps = TransportCaps(
      missingReads: missingReads,
      missingWrites: missingWrites,
      payload: PayloadCaps(
        nullableDescription: schemaAllowsNull(update, 'description'),
        nullableDataMode: schemaAllowsNull(update, 'dataMode'),
        nullableAuth: schemaAllowsNull(update, 'auth'),
        events: jsonMap(update['properties']).containsKey('events'),
      ),
      note: missingReads.isEmpty && missingWrites.isEmpty
          ? null
          : 'The Postman MCP server does not offer: ${[...missingReads, ...missingWrites].join(', ')}. Use an API key for the missing operations.',
    );
    _opened = true;
  }

  Future<Map<String, dynamic>> _call(String tool, Map<String, dynamic> args, {bool write = false}) async {
    await open();
    final t = _tools[tool];
    if (t == null) throw PostmanApiException(PostmanErrorKind.unavailable, 'The Postman MCP server does not offer "$tool". Use an API key for this.');
    if (!write && t.readOnlyHint == false) throw PostmanApiException(PostmanErrorKind.unavailable, 'The tool "$tool" is not marked read-only, so it is not used for reading.');
    final problems = validateToolArgs(t.inputSchema, args);
    if (problems.isNotEmpty) {
      throw PostmanApiException(PostmanErrorKind.unavailable, 'The Postman MCP tool "$tool" does not accept this request (${problems.take(3).join('; ')}). Use an API key for this.');
    }
    final McpToolResult r;
    try {
      r = await client.callTool(tool, args);
    } on McpRpcException catch (e) {
      throw PostmanApiException(PostmanErrorKind.protocol, 'The Postman MCP server reported an error: ${e.message}', ambiguous: write);
    }
    if (r.isError) throw _toolError(r.text);
    final structured = r.structured;
    if (structured is Map) return jsonMap(structured);
    try {
      final d = jsonDecode(r.text);
      if (d is Map) return jsonMap(d);
      if (d is List) return {'items': d};
    } on FormatException {
      // Not JSON: some list tools answer with a rendered Markdown table instead.
    }
    final table = parseMcpMarkdownTable(r.text);
    if (table != null) return table;
    throw PostmanApiException(PostmanErrorKind.protocol, 'The Postman MCP server returned an incomplete or unreadable result for "$tool" (it may have been truncated).', ambiguous: write);
  }

  /// [preferred], capped by the `maximum` the tool's `limit` argument advertises (getCollections allows 99).
  int _limit(String tool, int preferred) {
    final max = jsonMap(jsonMap(_tools[tool]?.inputSchema['properties'])['limit'])['maximum'];
    return max is num && max >= 1 && max < preferred ? max.toInt() : preferred;
  }

  static PostmanApiException _toolError(String text) {
    final t = text.length > 300 ? '${text.substring(0, 300)}…' : text;
    final m = RegExp(r'\b(400|401|403|404|409|422|429|5\d\d)\b').firstMatch(text);
    final code = m == null ? null : int.parse(m.group(1)!);
    if (code != null) {
      final e = errorForStatus(code, {'error': t});
      return PostmanApiException(e.kind, e.message, status: code);
    }
    final l = text.toLowerCase();
    if (l.contains('unauthor')) return PostmanApiException(PostmanErrorKind.unauthorized, 'Postman rejected the sign-in. Sign in again.');
    if (l.contains('forbidden') || l.contains('permission')) return PostmanApiException(PostmanErrorKind.forbidden, 'Your Postman role does not allow this ($t).');
    if (l.contains('not found')) return PostmanApiException(PostmanErrorKind.notFound, 'Not found in Postman.');
    return PostmanApiException(PostmanErrorKind.badRequest, 'The Postman MCP tool failed: $t');
  }

  @override
  Future<RemoteUser> me() async {
    try {
      return RemoteUser.fromMe(await _call(PostmanMcpTools.me, {}));
    } on FormatException catch (e) {
      throw PostmanApiException(PostmanErrorKind.protocol, e.message);
    }
  }

  @override
  Future<List<RemoteWorkspace>> workspaces() async {
    final out = <RemoteWorkspace>[];
    String? cursor;
    for (var page = 0; page < 100; page++) {
      final j = await _call(PostmanMcpTools.workspaces, {'limit': _limit(PostmanMcpTools.workspaces, 100), 'cursor': ?cursor}.cast<String, dynamic>()..removeWhere((k, _) => !_accepts(PostmanMcpTools.workspaces, k)));
      out.addAll(parseWorkspaces(j));
      cursor = nextCursorOf(j);
      if (cursor == null) break;
    }
    return out;
  }

  bool _accepts(String tool, String arg) => jsonMap(_tools[tool]?.inputSchema['properties']).containsKey(arg);

  @override
  Future<List<RemoteRef>> collections(String workspaceId) async {
    final limit = _limit(PostmanMcpTools.collections, 100);
    final paged = _accepts(PostmanMcpTools.collections, 'limit') && _accepts(PostmanMcpTools.collections, 'offset');
    final out = <RemoteRef>[];
    for (var offset = 0; offset < 100 * limit; offset += limit) {
      final j = await _call(PostmanMcpTools.collections, {'workspace': workspaceId, if (paged) 'limit': limit, if (paged) 'offset': offset});
      final page = parseRefs(j, 'collections');
      out.addAll(page);
      final total = jsonMap(j['meta'])['total'];
      if (!paged || page.length < limit || (total is num && out.length >= total)) break;
    }
    return out;
  }

  @override
  Future<Map<String, dynamic>> collection(String collectionId) async => unwrap(await _call(PostmanMcpTools.collection, {'collectionId': collectionId, 'model': 'full'}), 'collection');

  @override
  Future<List<RemoteRef>> environments(String workspaceId) async => parseRefs(await _call(PostmanMcpTools.environments, {'workspace': workspaceId}), 'environments');

  @override
  Future<Map<String, dynamic>> environment(String environmentId) async => unwrap(await _call(PostmanMcpTools.environment, {'environmentId': environmentId}), 'environment');

  @override
  Future<List<dynamic>> globals(String workspaceId) async => jsonList((await _call(PostmanMcpTools.globals, {'workspaceId': workspaceId}))['values']);

  @override
  Future<Map<String, dynamic>?> request(String collectionId, String requestId) async {
    try {
      return unwrap(await _call(PostmanMcpTools.request, {'collectionId': collectionId, 'requestId': requestId}), 'data');
    } on PostmanApiException catch (e) {
      if (e.kind == PostmanErrorKind.notFound) return null;
      rethrow;
    }
  }

  @override
  Future<Map<String, dynamic>> updateRequest(String collectionId, String requestId, Map<String, dynamic> payload) async =>
      parseWriteResult(await _call(PostmanMcpTools.updateRequest, {'collectionId': collectionId, 'requestId': requestId, ...payload}, write: true));

  @override
  Future<Map<String, dynamic>> createRequest(String collectionId, String? folderId, Map<String, dynamic> payload) async =>
      parseWriteResult(await _call(PostmanMcpTools.createRequest, {'collectionId': collectionId, 'folder': ?folderId, ...payload}, write: true));

  @override
  Future<void> close() => client.close();
}

// ─────────────────────────────────────────────────────────────────────────────
// Markdown results

final _metaLine = RegExp(r'^[-*]\s+\*\*([^*]+)\*\*:\s*(.*)$');
final _separatorRow = RegExp(r'^\|?(\s*:?-{3,}:?\s*\|)+\s*:?-*:?\s*$');
final _entity = RegExp(r'&(#x[0-9a-fA-F]+|#\d+|amp|lt|gt|quot|apos);');

/// Undoes the HTML escaping (Nunjucks autoescape) applied to every value of a rendered table.
String _unescapeHtml(String s) => s.replaceAllMapped(_entity, (m) {
      final e = m.group(1)!;
      return switch (e) {
        'amp' => '&',
        'lt' => '<',
        'gt' => '>',
        'quot' => '"',
        'apos' => "'",
        _ => String.fromCharCode(e.startsWith('#x') ? int.parse(e.substring(2), radix: 16) : int.parse(e.substring(1))),
      };
    });

List<String> _cells(String row) {
  var s = row.trim();
  if (s.startsWith('|')) s = s.substring(1);
  if (s.endsWith('|')) s = s.substring(0, s.length - 1);
  return s.split('|');
}

/// Reads the Markdown that Postman's MCP server renders for some list tools (getWorkspaces, getCollections)
/// in place of the API's JSON:
///
/// ```
/// # Workspaces
/// ## Meta
/// - **nextCursor**: abc
/// | id | name | type | ... |
/// |---|---|---|---|
/// | 1f0e... | My Workspace | personal | ... |
/// ```
///
/// Returns the shape of the API response it was rendered from: `{workspaces: [{id, name, ...}], meta:
/// {nextCursor}}`, keyed by the lower-cased title. Values are strings; empty cells are left out. The renderer
/// does not escape `|` in values, so a row with extra cells gives the surplus to the second column (the name).
/// Returns null when [text] holds no titled table.
Map<String, dynamic>? parseMcpMarkdownTable(String text) {
  String? title;
  List<String>? header;
  var separated = false;
  String? pending;
  final meta = <String, dynamic>{};
  final rows = <Map<String, dynamic>>[];

  void addRow(String line) {
    final h = header!;
    var cells = _cells(line);
    if (cells.length > h.length && h.length >= 2) {
      final extra = cells.length - h.length;
      cells = [cells.first, cells.sublist(1, 2 + extra).join('|'), ...cells.sublist(2 + extra)];
    }
    final row = <String, dynamic>{};
    for (var i = 0; i < h.length && i < cells.length; i++) {
      final v = _unescapeHtml(cells[i].trim());
      if (v.isNotEmpty) row[h[i]] = v;
    }
    if (row.isNotEmpty) rows.add(row);
  }

  for (final raw in text.replaceAll('\r\n', '\n').split('\n')) {
    final line = raw.trim();
    if (pending != null) {
      // A value with a line break splits a row over several lines.
      pending = '$pending\n$line';
      if (line.endsWith('|')) {
        addRow(pending);
        pending = null;
      }
      continue;
    }
    if (line.startsWith('# ')) {
      title ??= line.substring(2).trim();
      continue;
    }
    if (header == null) {
      final m = _metaLine.firstMatch(line);
      if (m != null) {
        final v = _unescapeHtml(m.group(2)!.trim());
        meta[m.group(1)!.trim()] = v.isEmpty ? null : (int.tryParse(v) ?? v);
        continue;
      }
    }
    if (!line.startsWith('|')) continue;
    if (header == null) {
      header = [for (final c in _cells(line)) c.trim()];
      continue;
    }
    if (!separated && _separatorRow.hasMatch(line)) {
      separated = true;
      continue;
    }
    if (line.length > 1 && line.endsWith('|')) {
      addRow(line);
    } else {
      pending = line;
    }
  }
  if (pending != null) addRow(pending);
  if (title == null || header == null || !separated) return null;
  return {title.toLowerCase(): rows, 'meta': meta};
}
