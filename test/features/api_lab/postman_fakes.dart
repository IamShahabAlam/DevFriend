import 'dart:async';

import 'package:devfriend/data/providers/platform/auth_browser.dart';
import 'package:devfriend/data/providers/api_lab/mcp_oauth.dart';
import 'package:devfriend/data/providers/api_lab/postman_client.dart';
import 'package:devfriend/domain/api_lab/postman_cloud.dart';

/// In-memory Postman with the request-endpoint model as the source of truth: collections are rendered from
/// it (v2.1, as `GET /collections/{id}` returns them), request reads and writes use it directly. Every call
/// is recorded; data mutations are counted apart from reads, OAuth traffic and tested APIs.
class FakePostman {
  FakePostman() {
    _seed();
  }

  static const apiKey = 'PMAK-test-0123456789abcdef';

  RemoteUser user = const RemoteUser(id: '1001', username: 'tester', fullName: 'Test User', email: 'tester@example.test');
  String validApiKey = apiKey;
  String validToken = 'tok-1';

  final workspaces = <RemoteWorkspace>[const RemoteWorkspace(id: 'ws1', name: 'Team API', type: 'team')];
  final collections = <String, FakeCollection>{};
  final environments = <String, Map<String, dynamic>>{};
  final globals = <String, List<Map<String, dynamic>>>{};

  /// Postman data mutations that reached the server (update/create request).
  int mutations = 0;

  /// Write calls received, including rejected ones.
  int writeAttempts = 0;
  int reads = 0;
  final calls = <String>[];

  /// op → error thrown by every call (`me`, `workspaces`, `collections:ws1`, `collection:c1`, `environment:e1`,
  /// `globals:ws1`, `request:r1`, `write`).
  final failAlways = <String, PostmanApiException>{};
  final failOnce = <String, PostmanApiException>{};

  /// The write is applied, then the answer is lost (timeout after sending).
  bool loseWriteResponse = false;

  /// Runs just before a write is applied (simulates a concurrent edit from the desktop app).
  void Function()? beforeWrite;
  int _clock = 1;
  String _now() => '2026-12-0${(_clock++ % 9) + 1}T10:00:00.000Z';
  int _ids = 100;

  void _seed() {
    final c = FakeCollection(id: 'c1', name: 'Orders API', workspace: 'ws1', updatedAt: _now(), variables: [
      {'key': 'baseUrl', 'value': 'https://api.example.test'},
      {'key': 'branchId', 'value': '002'},
    ]);
    c.root.add(FakeNode.folder('f1', 'Orders', [
      FakeNode.request({
        'id': 'r1',
        'name': 'List orders',
        'method': 'GET',
        'url': '{{baseUrl}}/orders?branch={{branchId}}',
        'queryParams': [
          {'key': 'branch', 'value': '{{branchId}}', 'enabled': true},
        ],
        'headerData': [
          {'key': 'Accept', 'value': 'application/json'},
        ],
        'events': [
          {
            'listen': 'test',
            'script': {
              'type': 'text/javascript',
              'exec': ["pm.test('ok', () => pm.response.to.have.status(200));"],
            },
          },
        ],
      }),
      FakeNode.request({
        'id': 'r2',
        'name': 'Create order',
        'method': 'POST',
        'url': '{{baseUrl}}/orders',
        'headerData': [
          {'key': 'Content-Type', 'value': 'application/json'},
        ],
        'dataMode': 'raw',
        'rawModeData': '{"sku": "A-1", "qty": 1}',
        'dataOptions': {
          'raw': {'language': 'json'},
        },
      }),
    ]));
    c.root.add(FakeNode.request({'id': 'r3', 'name': 'Health', 'method': 'GET', 'url': '{{baseUrl}}/health'}));
    collections[c.id] = c;
    environments['e1'] = {
      'id': 'e1',
      'name': 'Staging',
      'workspace': 'ws1',
      'updatedAt': _now(),
      'values': [
        {'key': 'branchId', 'value': '003', 'enabled': true, 'type': 'default'},
        {'key': 'zip', 'value': '001', 'enabled': true, 'type': 'default'},
        {'key': 'isLive', 'value': 'false', 'enabled': true, 'type': 'default'},
        {'key': 'empty', 'value': '', 'enabled': true, 'type': 'default'},
        {'key': 'nothing', 'value': null, 'enabled': true, 'type': 'default'},
        {'key': 'apiToken', 'value': '', 'enabled': true, 'type': 'secret'},
      ],
    };
    globals['ws1'] = [
      {'key': 'branchId', 'value': '001', 'enabled': true, 'type': 'default'},
    ];
  }

  void touchCollection(String id) => collections[id]!.updatedAt = _now();
  void touchEnvironment(String id) => environments[id]!['updatedAt'] = _now();

  /// Simulates an edit made in the Postman desktop app.
  void editRequest(String id, Map<String, dynamic> fields) {
    final (c, n) = find(id)!;
    n.model.addAll(fields);
    c.updatedAt = _now();
  }

  void deleteRequest(String id) {
    final (c, _) = find(id)!;
    bool remove(List<FakeNode> list) {
      for (var i = 0; i < list.length; i++) {
        if (list[i].isRequest && list[i].model['id'] == id) {
          list.removeAt(i);
          return true;
        }
        if (!list[i].isRequest && remove(list[i].children)) return true;
      }
      return false;
    }

    remove(c.root);
    c.updatedAt = _now();
  }

  (FakeCollection, FakeNode)? find(String requestId) {
    for (final c in collections.values) {
      FakeNode? walk(List<FakeNode> list) {
        for (final n in list) {
          if (n.isRequest && n.model['id'] == requestId) return n;
          if (!n.isRequest) {
            final f = walk(n.children);
            if (f != null) return f;
          }
        }
        return null;
      }

      final n = walk(c.root);
      if (n != null) return (c, n);
    }
    return null;
  }

  List<String> requestNames(String collectionId) {
    final out = <String>[];
    void walk(List<FakeNode> l) {
      for (final n in l) {
        if (n.isRequest) {
          out.add(n.model['name'] as String);
        } else {
          walk(n.children);
        }
      }
    }

    walk(collections[collectionId]!.root);
    return out;
  }

  void _check(String op) {
    calls.add(op);
    final once = failOnce.remove(op);
    if (once != null) throw once;
    final always = failAlways[op];
    if (always != null) throw always;
  }

  // ── operations (credential already checked by the transport) ─────────────

  Map<String, dynamic> collectionJson(String id) {
    final c = collections[id];
    if (c == null) throw PostmanApiException(PostmanErrorKind.notFound, 'Not found in Postman.', status: 404);
    return c.toJson();
  }

  Map<String, dynamic>? requestModel(String collectionId, String requestId) {
    final f = find(requestId);
    if (f == null || f.$1.id != collectionId) return null;
    return {...f.$2.model};
  }

  Map<String, dynamic> write(String collectionId, String? requestId, String? folderId, Map<String, dynamic> payload) {
    writeAttempts++;
    _check('write');
    beforeWrite?.call();
    final c = collections[collectionId];
    if (c == null) throw PostmanApiException(PostmanErrorKind.notFound, 'Not found in Postman.', status: 404);
    late Map<String, dynamic> model;
    if (requestId != null) {
      final f = find(requestId);
      if (f == null) throw PostmanApiException(PostmanErrorKind.notFound, 'Not found in Postman.', status: 404);
      model = f.$2.model;
      for (final e in payload.entries) {
        if (e.value == null) {
          model.remove(e.key);
        } else {
          model[e.key] = e.value;
        }
      }
    } else {
      model = {'id': 'new${_ids++}', ...payload};
      final node = FakeNode.request(model);
      if (folderId == null) {
        c.root.add(node);
      } else {
        FakeNode? folder;
        void walk(List<FakeNode> l) {
          for (final n in l) {
            if (!n.isRequest && n.id == folderId) folder = n;
            if (!n.isRequest) walk(n.children);
          }
        }

        walk(c.root);
        if (folder == null) throw PostmanApiException(PostmanErrorKind.notFound, 'Folder not found.', status: 404);
        folder!.children.add(node);
      }
    }
    mutations++;
    c.updatedAt = _now();
    if (loseWriteResponse) {
      loseWriteResponse = false;
      throw PostmanApiException(PostmanErrorKind.timeout, 'Postman did not answer in time.', ambiguous: true);
    }
    return {'id': model['id'], ...model};
  }
}

class FakeCollection {
  FakeCollection({required this.id, required this.name, required this.workspace, required this.updatedAt, this.variables = const []});
  final String id;
  String name;
  final String workspace;
  String updatedAt;
  List<Map<String, dynamic>> variables;
  final root = <FakeNode>[];

  Map<String, dynamic> toJson() => {
        'info': {'_postman_id': id, 'name': name, 'schema': 'https://schema.getpostman.com/json/collection/v2.1.0/collection.json', 'updatedAt': updatedAt},
        'item': [for (final n in root) n.toItem()],
        'variable': variables,
      };
}

class FakeNode {
  FakeNode.folder(this.id, this.name, this.children) : model = const {};
  FakeNode.request(this.model)
      : id = model['id'] as String,
        name = model['name'] as String,
        children = const [];

  final String id;
  final String name;
  final List<FakeNode> children;
  final Map<String, dynamic> model;
  bool get isRequest => model.isNotEmpty;

  /// Collection v2.1 item rendered from the request model.
  Map<String, dynamic> toItem() {
    if (!isRequest) return {'id': id, 'name': name, 'item': [for (final c in children) c.toItem()]};
    final m = model;
    final rows = (m['queryParams'] as List?) ?? const [];
    final mode = m['dataMode'];
    return {
      'id': m['id'],
      'name': m['name'],
      if (m['events'] != null) 'event': m['events'],
      'request': {
        'method': m['method'],
        if (m['description'] != null) 'description': m['description'],
        'header': [
          for (final h in (m['headerData'] as List?) ?? const []) {'key': h['key'], 'value': h['value'], if (h['enabled'] == false) 'disabled': true},
        ],
        'url': {
          'raw': m['url'],
          if (rows.isNotEmpty) 'query': [for (final q in rows) {'key': q['key'], 'value': q['value'], if (q['enabled'] == false) 'disabled': true}],
        },
        if (mode == 'raw') 'body': {'mode': 'raw', 'raw': m['rawModeData'], 'options': m['dataOptions'] ?? {}},
        if (mode == 'urlencoded') 'body': {'mode': 'urlencoded', 'urlencoded': m['data']},
        if (m['auth'] != null) 'auth': m['auth'],
      },
    };
  }
}

/// Transport over [FakePostman]. API key: [credential]; browser: the bearer token from [token].
class FakePostmanTransport implements PostmanTransport {
  FakePostmanTransport(this.server, {this.apiKey, this.token, this.method = ConnectionMethod.apiKey, TransportCaps? caps, this.region = PostmanRegion.us})
      : caps = caps ?? const TransportCaps();

  final FakePostman server;
  final String? apiKey;
  final Future<String?> Function()? token;
  @override
  final ConnectionMethod method;
  @override
  final PostmanRegion region;
  @override
  TransportCaps caps;
  bool closed = false;

  @override
  RateLimitInfo? get rateLimit => const RateLimitInfo(remainingMonth: 900, limitMonth: 1000);

  Future<void> _auth(String op, {bool write = false}) async {
    if (closed) throw PostmanApiException(PostmanErrorKind.cancelled, 'Cancelled.');
    await Future<void>.delayed(Duration.zero);
    if (method == ConnectionMethod.apiKey) {
      if (apiKey != server.validApiKey) throw PostmanApiException(PostmanErrorKind.unauthorized, 'Postman rejected the credentials.', status: 401);
    } else {
      final t = await token!();
      if (t != server.validToken) throw PostmanApiException(PostmanErrorKind.unauthorized, 'Postman rejected the credentials.', status: 401);
    }
    if (!write) {
      server.reads++;
      server._check(op);
    }
  }

  @override
  Future<void> open() async {}

  @override
  Future<RemoteUser> me() async {
    await _auth('me');
    return server.user;
  }

  @override
  Future<List<RemoteWorkspace>> workspaces() async {
    await _auth('workspaces');
    return [...server.workspaces];
  }

  @override
  Future<List<RemoteRef>> collections(String workspaceId) async {
    await _auth('collections:$workspaceId');
    return [
      for (final c in server.collections.values)
        if (c.workspace == workspaceId) RemoteRef(id: c.id, name: c.name, updatedAt: c.updatedAt),
    ];
  }

  @override
  Future<Map<String, dynamic>> collection(String collectionId) async {
    await _auth('collection:$collectionId');
    return server.collectionJson(collectionId);
  }

  @override
  Future<List<RemoteRef>> environments(String workspaceId) async {
    await _auth('environments:$workspaceId');
    return [
      for (final e in server.environments.values)
        if (e['workspace'] == workspaceId) RemoteRef(id: e['id'] as String, name: e['name'] as String, updatedAt: e['updatedAt'] as String),
    ];
  }

  @override
  Future<Map<String, dynamic>> environment(String environmentId) async {
    await _auth('environment:$environmentId');
    final e = server.environments[environmentId];
    if (e == null) throw PostmanApiException(PostmanErrorKind.notFound, 'Not found in Postman.', status: 404);
    return {'id': e['id'], 'name': e['name'], 'values': [for (final v in e['values'] as List) {...v as Map<String, dynamic>}]};
  }

  @override
  Future<List<dynamic>> globals(String workspaceId) async {
    await _auth('globals:$workspaceId');
    return [for (final v in server.globals[workspaceId] ?? const <Map<String, dynamic>>[]) {...v}];
  }

  @override
  Future<Map<String, dynamic>?> request(String collectionId, String requestId) async {
    await _auth('request:$requestId');
    return server.requestModel(collectionId, requestId);
  }

  @override
  Future<Map<String, dynamic>> updateRequest(String collectionId, String requestId, Map<String, dynamic> payload) async {
    await _auth('write', write: true);
    return server.write(collectionId, requestId, null, payload);
  }

  @override
  Future<Map<String, dynamic>> createRequest(String collectionId, String? folderId, Map<String, dynamic> payload) async {
    await _auth('write', write: true);
    return server.write(collectionId, null, folderId, payload);
  }

  @override
  Future<void> close() async => closed = true;
}

/// Browser sign-in without a browser: hands out tokens of [server]; [cancel] simulates closing the browser.
class FakeOAuth extends McpOAuth {
  FakeOAuth(this.server) : super(browser: _NoBrowser());
  final FakePostman server;
  bool cancel = false;
  bool deny = false;
  int signIns = 0;
  int refreshes = 0;
  int revokes = 0;
  DateTime expiresAt = DateTime.now().toUtc().add(const Duration(hours: 1));

  @override
  Future<McpCredentials> signIn(Uri mcpUrl, {challenge, String? clientId}) async {
    signIns++;
    if (cancel) throw McpAuthException(McpAuthFailure.cancelled, 'Sign-in was cancelled. Nothing was connected.');
    if (deny) throw McpAuthException(McpAuthFailure.denied, 'Access was denied in Postman. Nothing was connected.');
    return McpCredentials(
      issuer: 'https://auth.example.test',
      clientId: clientId ?? 'client-1',
      resource: 'https://mcp.postman.com/mcp',
      tokenEndpoint: 'https://auth.example.test/token',
      accessToken: server.validToken,
      refreshToken: 'refresh-1',
      expiresAt: expiresAt,
    );
  }

  @override
  Future<McpCredentials> refresh(McpCredentials c) async {
    refreshes++;
    return c
      ..accessToken = server.validToken
      ..expiresAt = DateTime.now().toUtc().add(const Duration(hours: 1));
  }

  @override
  Future<void> revoke(McpCredentials c) async => revokes++;
}

class _NoBrowser implements AuthBrowser {
  @override
  Future<Uri?> authorize(Uri url, {required String callbackScheme}) async => null;
}

/// Same scenarios through both connection methods.
const bothMethods = [ConnectionMethod.apiKey, ConnectionMethod.browser];

FutureOr<void> noop() {}
