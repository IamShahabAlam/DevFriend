import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:devfriend/data/providers/platform/auth_browser.dart';
import 'package:devfriend/data/providers/api_lab/mcp_client.dart';
import 'package:devfriend/data/providers/api_lab/mcp_oauth.dart';
import 'package:devfriend/data/providers/api_lab/postman_client.dart';
import 'package:devfriend/data/providers/api_lab/postman_mcp.dart';
import 'package:devfriend/domain/api_lab/postman_cloud.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

/// One recorded call to the network boundary.
class Call {
  Call(this.method, this.uri, this.headers, this.body);
  final String method;
  final Uri uri;
  final Map<String, dynamic> headers;
  final String body;
  String? header(String k) => headers.entries.where((e) => e.key.toLowerCase() == k.toLowerCase()).map((e) => e.value?.toString()).firstOrNull;
}

typedef Reply = ({int status, Object body, Map<String, List<String>> headers});

Reply json(Object body, {int status = 200, Map<String, List<String>> headers = const {}}) =>
    (status: status, body: jsonEncode(body), headers: {'content-type': ['application/json'], ...headers});

/// A Dio adapter that records every request and answers from [handler]. Nothing reaches a network.
class RecordingAdapter implements HttpClientAdapter {
  RecordingAdapter(this.handler);
  final Reply Function(Call c) handler;
  final calls = <Call>[];
  final followRedirects = <bool>[];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final bytes = <int>[];
    if (requestStream != null) {
      await for (final b in requestStream) {
        bytes.addAll(b);
      }
    }
    final c = Call(o.method, o.uri, o.headers, utf8.decode(bytes));
    calls.add(c);
    followRedirects.add(o.followRedirects);
    final r = handler(c);
    return ResponseBody.fromString(r.body is String ? r.body as String : jsonEncode(r.body), r.status, headers: r.headers);
  }

  @override
  void close({bool force = false}) {}
}

Dio dioWith(RecordingAdapter a) => Dio()..httpClientAdapter = a;

class ScriptedBrowser implements AuthBrowser {
  ScriptedBrowser(this.answer);
  final Uri? Function(Uri url) answer;
  Uri? opened;
  @override
  Future<Uri?> authorize(Uri url, {required String callbackScheme}) async {
    opened = url;
    expect(callbackScheme, McpOAuth.callbackScheme);
    return answer(url);
  }
}

const _key = 'PMAK-unit-secret-key';

void main() {
  group('REST transport (API key)', () {
    test('sends X-API-Key only to the regional origin and never follows redirects', () async {
      final a = RecordingAdapter((c) => switch (c.uri.path) {
            '/me' => json({
                'user': {'id': 77, 'fullName': 'Ana', 'teamName': 'Team'},
                'operations': [
                  {'name': 'api_usage', 'limit': 1000, 'usage': 10},
                ],
              }, headers: {
                'ratelimit-remaining': ['299'],
              }),
            '/workspaces' => (status: 302, body: '', headers: {'location': ['https://elsewhere.example/steal']}),
            _ => json({}, status: 404),
          });
      final t = RestPostmanTransport(apiKey: _key, region: PostmanRegion.eu, dio: dioWith(a), sleep: (_) async {});
      final me = await t.me();
      expect(me.id, '77');
      expect(a.calls.single.uri.origin, 'https://api.eu.postman.com');
      expect(a.calls.single.header('X-API-Key'), _key);
      expect(a.calls.single.header('Authorization'), isNull);

      await expectLater(t.workspaces(), throwsA(isA<PostmanApiException>()));
      expect(a.calls.where((c) => c.uri.host == 'elsewhere.example'), isEmpty, reason: 'redirect not followed');
      expect(a.followRedirects, everyElement(isFalse));
    });

    test('a request outside the pinned origin is blocked before it leaves the app', () async {
      final a = RecordingAdapter((c) => json({}));
      final dio = pinnedDio('https://api.postman.com', base: dioWith(a));
      await expectLater(
        dio.get<Object?>('https://evil.example/collect', options: Options(headers: {'X-API-Key': _key})),
        throwsA(isA<DioException>()),
      );
      await expectLater(dio.get<Object?>('http://api.postman.com/me'), throwsA(isA<DioException>()), reason: 'scheme pinned too');
      expect(a.calls, isEmpty);
    });

    test('reads back off on 429 and 5xx; writes are sent once and never retried', () async {
      var n = 0;
      final sleeps = <Duration>[];
      final a = RecordingAdapter((c) {
        if (c.method == 'GET') {
          return ++n < 3 ? json({'error': {'name': 'rateLimited'}}, status: 429, headers: {'retry-after': ['1']}) : json({'workspaces': []});
        }
        return json({'error': {'name': 'serverError'}}, status: 503);
      });
      final t = RestPostmanTransport(apiKey: _key, region: PostmanRegion.us, dio: dioWith(a), sleep: (d) async => sleeps.add(d));
      expect(await t.workspaces(), isEmpty);
      expect(a.calls.where((c) => c.method == 'GET'), hasLength(3));
      expect(sleeps, hasLength(2));

      await expectLater(t.updateRequest('c1', 'r1', {'name': 'x'}), throwsA(isA<PostmanApiException>()));
      expect(a.calls.where((c) => c.method != 'GET'), hasLength(1));
    });

    test('status codes map to clear, non-secret errors', () {
      expect(errorForStatus(401, null).kind, PostmanErrorKind.unauthorized);
      expect(errorForStatus(403, null).kind, PostmanErrorKind.forbidden);
      expect(errorForStatus(404, null).kind, PostmanErrorKind.notFound);
      expect(errorForStatus(429, null).retryable, isTrue);
      expect(errorForStatus(500, null).retryable, isTrue);
      for (final s in [400, 401, 403, 404, 429, 500]) {
        expect(errorForStatus(s, {'error': {'message': 'key $_key'}}).message, isNot(contains(_key)));
      }
    });
  });

  group('MCP client', () {
    Reply initOk(Call c, {String version = '2025-06-18'}) => json(
          {
            'jsonrpc': '2.0',
            'id': jsonDecode(c.body)['id'],
            'result': {'protocolVersion': version, 'capabilities': {}, 'serverInfo': {'name': 'postman'}},
          },
          headers: {'mcp-session-id': ['sess-1']},
        );

    test('initialize, session header, version header, paginated tools/list and SSE answers', () async {
      final a = RecordingAdapter((c) {
        final m = jsonDecode(c.body) as Map;
        switch (m['method']) {
          case 'initialize':
            return initOk(c);
          case 'notifications/initialized':
            return (status: 202, body: '', headers: const {});
          case 'tools/list':
            final cursor = (m['params'] as Map)['cursor'];
            if (cursor == null) {
              return json({'jsonrpc': '2.0', 'id': m['id'], 'result': {'tools': [{'name': 'getWorkspaces', 'inputSchema': {'type': 'object'}, 'annotations': {'readOnlyHint': true}}], 'nextCursor': 'p2'}});
            }
            final sse = 'event: message\ndata: {"jsonrpc":"2.0","method":"notifications/progress","params":{}}\n\n'
                'event: message\ndata: ${jsonEncode({'jsonrpc': '2.0', 'id': m['id'], 'result': {'tools': [{'name': 'getCollection', 'inputSchema': {'type': 'object'}}]}})}\n\n';
            return (status: 200, body: sse, headers: {'content-type': ['text/event-stream']});
        }
        return json({}, status: 400);
      });
      final client = McpHttpClient(endpoint: Uri.parse('https://mcp.postman.com/mcp'), token: () async => 'tok', dio: dioWith(a));
      final tools = await client.listTools();
      expect(tools.map((t) => t.name), ['getWorkspaces', 'getCollection']);
      expect(tools.first.readOnlyHint, isTrue);
      expect(client.protocolVersion, '2025-06-18');
      expect(a.calls.first.header('Authorization'), 'Bearer tok');
      expect(a.calls.first.header('Mcp-Session-Id'), isNull);
      final later = a.calls.skip(1);
      expect(later.every((c) => c.header('Mcp-Session-Id') == 'sess-1'), isTrue);
      expect(later.every((c) => c.header('MCP-Protocol-Version') == '2025-06-18'), isTrue);
      expect(a.calls.every((c) => c.uri.toString() == 'https://mcp.postman.com/mcp'), isTrue);
    });

    test('401 surfaces the bearer challenge; an expired session is re-initialised once', () async {
      var unauthorized = true;
      var expiredOnce = true;
      final a = RecordingAdapter((c) {
        final m = jsonDecode(c.body) as Map;
        if (unauthorized) {
          return (status: 401, body: '', headers: {'www-authenticate': ['Bearer resource_metadata="https://mcp.postman.com/.well-known/oauth-protected-resource/mcp", scope="read"']});
        }
        if (m['method'] == 'initialize') return initOk(c);
        if (m['method'] == 'notifications/initialized') return (status: 202, body: '', headers: const {});
        if (expiredOnce) {
          expiredOnce = false;
          return (status: 404, body: '', headers: const {});
        }
        return json({'jsonrpc': '2.0', 'id': m['id'], 'result': {'content': [{'type': 'text', 'text': 'ok'}]}});
      });
      final client = McpHttpClient(endpoint: Uri.parse('https://mcp.postman.com/mcp'), token: () async => 'tok', dio: dioWith(a));
      try {
        await client.listTools();
        fail('expected McpAuthRequired');
      } on McpAuthRequired catch (e) {
        expect(e.challenge.resourceMetadata.toString(), 'https://mcp.postman.com/.well-known/oauth-protected-resource/mcp');
        expect(e.challenge.scope, 'read');
      }
      unauthorized = false;
      final r = await client.callTool('getWorkspaces', const {});
      expect(r.text, 'ok');
      expect(a.calls.where((c) => (jsonDecode(c.body) as Map)['method'] == 'initialize'), hasLength(3), reason: '401, first session, renewed session');
    });

    test('tool arguments are checked against the advertised schema', () {
      final schema = {
        'type': 'object',
        'required': ['collectionId'],
        'properties': {
          'collectionId': {'type': 'string'},
          'description': {'type': ['string', 'null']},
          'method': {'enum': ['GET', 'POST']},
        },
      };
      expect(validateToolArgs(schema, {'collectionId': 'c1'}), isEmpty);
      expect(validateToolArgs(schema, {}), contains('missing required "collectionId"'));
      expect(validateToolArgs(schema, {'collectionId': 'c1', 'extra': 1}), contains('"extra" is not accepted'));
      expect(validateToolArgs(schema, {'collectionId': 1}), isNotEmpty);
      expect(validateToolArgs(schema, {'collectionId': 'c1', 'method': 'TRACE'}), isNotEmpty);
      expect(schemaAllowsNull(schema, 'description'), isTrue);
      expect(schemaAllowsNull(schema, 'collectionId'), isFalse);
    });
  });

  group('MCP Postman transport', () {
    // Exactly what Postman's MCP server renders (views/getWorkspaces.njk, views/getCollections.njk, autoescaped).
    String workspacesMd(String cursor, List<List<String>> rows) => '# Workspaces\n\n## Meta\n\n- **nextCursor**: $cursor\n\n'
        '| id | name | type | visibility | createdBy | about | createdAt | updatedAt | scim |\n|---|---|---|---|---|---|---|---|---|\n'
        '${rows.map((r) => '| ${r[0]} | ${r[1]} | personal | personal | 123 | ${r.length > 2 ? r[2] : ''} | 2024-01-01T00:00:00.000Z | 2024-02-01T00:00:00.000Z | null |\n').join()}';

    String collectionsMd(int total, int offset, List<String> ids) => '# Collections\n\n## Meta\n\n- **total**: $total\n- **offset**: $offset\n- **limit**: 99\n\n'
        '| id | name | owner | createdAt | updatedAt | uid | fork | isPublic |\n|---|---|---|---|---|---|---|---|\n'
        '${ids.map((id) => '| $id | Col &amp; $id | 123 | 2024-01-01T00:00:00.000Z | 2024-03-01T00:00:00.000Z | 123-$id | null | false |\n').join()}';

    test('reads the Markdown tables Postman renders for workspaces and collections', () async {
      final calls = <String, List<Map>>{};
      final a = RecordingAdapter((c) {
        final m = jsonDecode(c.body) as Map;
        Reply result(Object r) => json({'jsonrpc': '2.0', 'id': m['id'], 'result': r});
        Reply text(String t) => result({'content': [{'type': 'text', 'text': t}]});
        switch (m['method']) {
          case 'initialize':
            return json({'jsonrpc': '2.0', 'id': m['id'], 'result': {'protocolVersion': '2025-06-18', 'capabilities': {}, 'serverInfo': {'name': 'postman'}}});
          case 'notifications/initialized':
            return (status: 202, body: '', headers: const {});
          case 'tools/list':
            Map tool(String name, Map<String, dynamic> props) => {'name': name, 'inputSchema': {'type': 'object', 'properties': props}, 'annotations': {'readOnlyHint': true}};
            return result({
              'tools': [
                tool('getAuthenticatedUser', {}),
                tool('getWorkspaces', {'limit': {'type': 'integer', 'minimum': 1, 'maximum': 100}, 'cursor': {'type': 'string'}}),
                tool('getCollections', {'workspace': {'type': 'string'}, 'limit': {'type': 'integer', 'minimum': 1, 'maximum': 99}, 'offset': {'type': 'integer'}}),
              ],
            });
          case 'tools/call':
            final p = m['params'] as Map;
            final args = p['arguments'] as Map;
            (calls[p['name'] as String] ??= []).add(args);
            if (p['name'] == 'getAuthenticatedUser') return text(jsonEncode({'user': {'id': 123, 'username': 'ana'}}));
            if (p['name'] == 'getWorkspaces') {
              return text(args['cursor'] == null
                  ? workspacesMd('next-1', [
                      ['ws-1', 'Team &amp; &#39;Ops&#39;', 'line one\nline two'],
                      ['ws-2', 'A|B'],
                    ])
                  : workspacesMd('', [
                      ['ws-3', 'Last'],
                    ]));
            }
            if (p['name'] == 'getCollections') {
              final offset = args['offset'] as int;
              return text(collectionsMd(100, offset, offset == 0 ? [for (var i = 0; i < 99; i++) 'c$i'] : ['c99']));
            }
        }
        return json({}, status: 400);
      });
      final client = McpHttpClient(endpoint: Uri.parse('https://mcp.postman.com/mcp'), token: () async => 'tok', dio: dioWith(a));
      final t = McpPostmanTransport(client: client);
      await t.open();
      expect(t.caps.missingReads, containsAll(['getCollection']), reason: 'only the tools offered above');
      expect((await t.me()).id, '123');

      final ws = await t.workspaces();
      expect(ws.map((w) => w.id), ['ws-1', 'ws-2', 'ws-3'], reason: 'follows meta.nextCursor; a line break in a value does not split the row');
      expect(ws.first.name, "Team & 'Ops'", reason: 'HTML escaping is undone');
      expect(ws[1].name, 'A|B', reason: 'an unescaped | stays in the name');
      expect(ws.first.type, 'personal');
      expect(calls['getWorkspaces']!.map((x) => x['cursor']), [null, 'next-1']);

      final cols = await t.collections('ws-1');
      expect(cols, hasLength(100));
      expect(cols.first.id, 'c0');
      expect(cols.first.name, 'Col & c0');
      expect(cols.first.uid, '123-c0');
      expect(cols.first.updatedAt, '2024-03-01T00:00:00.000Z');
      expect(calls['getCollections']!.map((x) => x['limit']), everyElement(99), reason: 'the advertised maximum is respected');
      expect(calls['getCollections']!.map((x) => x['offset']), [0, 99]);
    });

    test('Markdown without a table is still reported as unreadable', () {
      expect(parseMcpMarkdownTable('Something went wrong'), isNull);
      expect(parseMcpMarkdownTable('# Workspaces\n\nNo workspaces.'), isNull);
      final empty = parseMcpMarkdownTable('# Workspaces\n\n## Meta\n\n- **nextCursor**: \n\n| id | name |\n|---|---|\n')!;
      expect(empty['workspaces'], isEmpty);
      expect((empty['meta'] as Map)['nextCursor'], isNull);
    });
  });

  group('MCP OAuth', () {
    const mcp = 'https://mcp.postman.com/mcp';
    const issuer = 'https://auth.postman.example';

    RecordingAdapter authServer({bool pkce = true, bool registration = true, String? prmResource}) => RecordingAdapter((c) {
          final u = c.uri.toString();
          if (u == 'https://mcp.postman.com/.well-known/oauth-protected-resource/mcp') {
            return json({'resource': prmResource ?? mcp, 'authorization_servers': [issuer], 'scopes_supported': ['mcp']});
          }
          if (u == '$issuer/.well-known/oauth-authorization-server') {
            return json({
              'issuer': issuer,
              'authorization_endpoint': '$issuer/authorize',
              'token_endpoint': '$issuer/token',
              'registration_endpoint': ?(registration ? '$issuer/register' : null),
              'revocation_endpoint': '$issuer/revoke',
              'code_challenge_methods_supported': pkce ? ['S256'] : ['plain'],
            });
          }
          if (u == '$issuer/register') return json({'client_id': 'client-1', 'redirect_uris': [McpOAuth.redirectUri]}, status: 201);
          if (u == '$issuer/token') return json({'access_token': 'at-1', 'refresh_token': 'rt-1', 'token_type': 'Bearer', 'expires_in': 3600});
          return json({}, status: 404);
        });

    test('discovery, registration, PKCE S256, state and resource; the verifier matches the challenge', () async {
      final a = authServer();
      final browser = ScriptedBrowser((url) => Uri.parse('${McpOAuth.redirectUri}?code=code-1&state=${url.queryParameters['state']}'));
      final o = McpOAuth(browser: browser, dio: dioWith(a));
      final creds = await o.signIn(Uri.parse(mcp));
      expect(creds.accessToken, 'at-1');
      expect(creds.clientId, 'client-1');
      expect(creds.resource, mcp);

      final q = browser.opened!.queryParameters;
      expect(browser.opened!.toString(), startsWith('$issuer/authorize?'));
      expect(q['response_type'], 'code');
      expect(q['code_challenge_method'], 'S256');
      expect(q['redirect_uri'], McpOAuth.redirectUri);
      expect(q['resource'], mcp);
      expect(q['state'], hasLength(greaterThanOrEqualTo(32)));
      expect(q.containsKey('client_secret'), isFalse);

      final tokenCall = a.calls.singleWhere((c) => c.uri.path == '/token');
      final form = Uri.splitQueryString(tokenCall.body);
      expect(form['grant_type'], 'authorization_code');
      expect(form['resource'], mcp);
      expect(form.containsKey('client_secret'), isFalse);
      final challenge = base64Url.encode(sha256.convert(ascii.encode(form['code_verifier']!)).bytes).replaceAll('=', '');
      expect(q['code_challenge'], challenge);
      final reg = jsonDecode(a.calls.singleWhere((c) => c.uri.path == '/register').body) as Map;
      expect(reg['token_endpoint_auth_method'], 'none');
      expect(reg['redirect_uris'], [McpOAuth.redirectUri]);
    });

    test('cancel, denial and a forged state never reach the token endpoint', () async {
      for (final (answer, failure) in <(Uri? Function(Uri), McpAuthFailure)>[
        ((_) => null, McpAuthFailure.cancelled),
        ((u) => Uri.parse('${McpOAuth.redirectUri}?error=access_denied&state=${u.queryParameters['state']}'), McpAuthFailure.denied),
        ((_) => Uri.parse('${McpOAuth.redirectUri}?code=stolen&state=forged'), McpAuthFailure.invalidResponse),
      ]) {
        final a = authServer();
        final o = McpOAuth(browser: ScriptedBrowser(answer), dio: dioWith(a));
        await expectLater(o.signIn(Uri.parse(mcp)), throwsA(isA<McpAuthException>().having((e) => e.kind, 'kind', failure)));
        expect(a.calls.where((c) => c.uri.path == '/token'), isEmpty);
      }
    });

    test('no PKCE S256, no registration endpoint or a foreign resource stops sign-in before the browser opens', () async {
      for (final a in [authServer(pkce: false), authServer(registration: false), authServer(prmResource: 'https://other.example/mcp')]) {
        final browser = ScriptedBrowser((_) => fail('browser must not open'));
        await expectLater(McpOAuth(browser: browser, dio: dioWith(a)).signIn(Uri.parse(mcp)), throwsA(isA<McpAuthException>()));
        expect(browser.opened, isNull);
      }
    });

    test('the redirect must match exactly', () {
      String v(String u, {bool iss = false}) => McpOAuth.validateRedirect(Uri.parse(u), state: 's1', issuer: issuer, issRequired: iss);
      expect(v('${McpOAuth.redirectUri}?code=c&state=s1'), 'c');
      expect(v('${McpOAuth.redirectUri}?code=c&state=s1&iss=${Uri.encodeComponent(issuer)}', iss: true), 'c');
      for (final bad in [
        'com.example.other:/oauth2redirect/postman?code=c&state=s1',
        '${McpOAuth.callbackScheme}:/oauth2redirect/other?code=c&state=s1',
        '${McpOAuth.callbackScheme}://evil/oauth2redirect/postman?code=c&state=s1',
        '${McpOAuth.redirectUri}?code=c&state=s2',
        '${McpOAuth.redirectUri}?code=c&state=s1&iss=https%3A%2F%2Fevil.example',
        '${McpOAuth.redirectUri}?state=s1',
      ]) {
        expect(() => v(bad), throwsA(isA<McpAuthException>()), reason: bad);
      }
      expect(() => v('${McpOAuth.redirectUri}?code=c&state=s1', iss: true), throwsA(isA<McpAuthException>()), reason: 'iss required');
    });
  });
}
