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
      // fall through
    }
    throw PostmanApiException(PostmanErrorKind.protocol, 'The Postman MCP server returned an incomplete or unreadable result for "$tool" (it may have been truncated).', ambiguous: write);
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
      final j = await _call(PostmanMcpTools.workspaces, {'limit': 100, 'cursor': ?cursor}.cast<String, dynamic>()..removeWhere((k, _) => !_accepts(PostmanMcpTools.workspaces, k)));
      out.addAll(parseWorkspaces(j));
      cursor = nextCursorOf(j);
      if (cursor == null) break;
    }
    return out;
  }

  bool _accepts(String tool, String arg) => jsonMap(_tools[tool]?.inputSchema['properties']).containsKey(arg);

  @override
  Future<List<RemoteRef>> collections(String workspaceId) async {
    const limit = 100;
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
