import 'dart:convert';
import 'dart:io';

import 'package:devfriend/app/service/getx_service/hive_service.dart';
import 'package:devfriend/data/repositories/api_lab/api_workspace.dart';
import 'package:devfriend/data/providers/api_lab/postman_client.dart';
import 'package:devfriend/domain/api_lab/import_sources.dart';
import 'package:devfriend/domain/api_lab/model.dart';
import 'package:devfriend/domain/api_lab/postman.dart';
import 'package:devfriend/domain/api_lab/postman_cloud.dart';
import 'package:devfriend/data/services/api_lab/api_lab_service.dart';
import 'package:devfriend/data/services/api_lab/postman_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import '../../helpers/test_app.dart';
import 'postman_fakes.dart';

/// One booted app (file-backed Hive, in-memory keystore) wired to a [FakePostman].
class Harness {
  Harness(this.method);
  final ConnectionMethod method;
  late TestEnv env;
  final server = FakePostman();
  late FakeOAuth oauth;
  late PostmanService svc;
  TransportCaps? mcpCaps;

  ApiWorkspace get ws => ApiWorkspace.to;

  Future<void> boot() async {
    env = await TestEnv.bootServices();
    _install();
  }

  Future<void> restart() async {
    env = await env.restart();
    _install();
  }

  void _install() {
    oauth = FakeOAuth(server);
    Get.delete<PostmanService>(force: true);
    svc = Get.put(
      PostmanService(
        rest: (key, region) => FakePostmanTransport(server, apiKey: key, region: region),
        mcp: (endpoint, token, region) => FakePostmanTransport(server, token: token, method: ConnectionMethod.browser, caps: mcpCaps),
        oauth: oauth,
      ),
      permanent: true,
    );
  }

  Future<ConnectOutcome> connect() => method == ConnectionMethod.apiKey ? svc.connectWithKey(FakePostman.apiKey) : svc.connectWithBrowser();

  Future<SyncSummary> connectAndSync() async {
    await connect();
    return svc.sync();
  }

  ApiRequest local(String remoteId) => ws.allRequests.firstWhere((r) => r.cloud?.remoteId == remoteId);

  Future<ApiRequest> hydrated(String remoteId) async => (await ws.hydratedRequest(local(remoteId).id))!;

  Future<void> dispose() => env.dispose();
}

String _snapshot(FakePostman s) => jsonEncode({
      'collections': {for (final c in s.collections.values) c.id: c.toJson()..['info'].remove('updatedAt')},
      'environments': s.environments.map((k, v) => MapEntry(k, {...v}..remove('updatedAt'))),
      'globals': s.globals,
    });

void main() {
  for (final method in bothMethods) {
    final label = method == ConnectionMethod.apiKey ? 'API key' : 'browser sign-in';

    group('Postman via $label', () {
      late Harness h;
      setUp(() async {
        h = Harness(method);
        await h.boot();
      });
      tearDown(() => h.dispose());

      test('connecting pulls collections, nested requests, environments and globals with exact values', () async {
        final o = await h.connect();
        expect(o.needsSelection, isFalse, reason: 'the only workspace is selected automatically');
        final s = await h.svc.sync();
        expect(s.ok, isTrue, reason: s.failures.map((f) => f.reason).join('; '));
        expect(s.byKind['collections']!.imported, 1);
        expect(s.byKind['requests']!.imported, 3);
        expect(s.byKind['environments']!.imported, 1);
        expect(s.byKind['globals']!.imported, 1);

        final ws = h.ws;
        final col = ws.collections.single;
        expect(col.name, 'Orders API');
        expect(col.cloud!.remoteId, 'c1');
        expect(col.cloud!.accountId, h.server.user.id);
        final r1 = h.local('r1');
        expect(ws.folder(r1.folderId)!.name, 'Orders', reason: 'folder nesting kept');
        expect(r1.rawUrl, '{{baseUrl}}/orders?branch={{branchId}}', reason: 'templates are stored, not expanded');
        expect(r1.events.single.source, contains('pm.test'), reason: 'scripts kept');
        expect(r1.cloud!.state, CloudState.synced);
        expect(r1.cloud!.hasLocalChanges, isFalse);

        final env = ws.environments.single;
        VariableEntry v(String k) => env.variables.firstWhere((x) => x.key == k);
        expect(v('zip').value, '001');
        expect(v('zip').valueKind, ValueKind.string);
        expect(v('isLive').value, 'false');
        expect(v('isLive').valueKind, ValueKind.string);
        expect(v('empty').value, '');
        expect(v('empty').valueKind, ValueKind.string);
        expect(v('nothing').valueKind, ValueKind.nullValue, reason: 'null is not turned into ""');
        expect(v('apiToken').secretMissing, isTrue);
        expect(s.missingValues, greaterThanOrEqualTo(2));
        expect(ws.cloudGlobals.single.variables.single.value, '001');

        expect(h.server.mutations, 0);
        expect(h.svc.dataMutations, 0);
        expect(h.svc.account.value!.lastSyncAt, isNotNull);
      });

      test('value parity: narrowest scope wins, a local override survives refresh, templates stay intact', () async {
        await h.connectAndSync();
        final ws = h.ws;
        final api = ApiLabService.to;
        final env = ws.environments.single;
        await ws.setActiveEnvironment(env.id);

        Future<String> resolved() async => (await api.plan(await h.hydrated('r1'))).preflight.resolvedUrl;
        expect(await resolved(), 'https://api.example.test/orders?branch=003', reason: 'environment beats collection and globals');

        final branch = env.variables.firstWhere((v) => v.key == 'branchId');
        await ws.setLocalValue(environmentId: env.id, variableId: branch.id, value: '004');
        expect(await resolved(), 'https://api.example.test/orders?branch=004');

        // Postman changes another value of the same environment; the refresh keeps the local value.
        (h.server.environments['e1']!['values'] as List).firstWhere((x) => x['key'] == 'zip')['value'] = '009';
        h.server.touchEnvironment('e1');
        final s = await h.svc.sync();
        expect(s.byKind['environments']!.updated, 1);
        final after = ws.environment(env.id)!;
        expect(after.variables.firstWhere((v) => v.key == 'zip').value, '009');
        final b2 = after.variables.firstWhere((v) => v.key == 'branchId');
        expect(b2.value, '003', reason: 'shared value unchanged underneath');
        expect(b2.localValue, '004');
        expect(await resolved(), 'https://api.example.test/orders?branch=004');
        expect(h.local('r1').rawUrl, '{{baseUrl}}/orders?branch={{branchId}}');
        expect(h.server.environments['e1']!['values'].firstWhere((x) => x['key'] == 'branchId')['value'], '003', reason: 'nothing uploaded');

        // Switching environments changes the preview immediately; the saved request is unchanged.
        await ws.setActiveEnvironment(null);
        expect(await resolved(), 'https://api.example.test/orders?branch=002', reason: 'collection beats globals');
        ws.globals.variables.add(VariableEntry(key: 'branchId', value: 'phone'));
        h.server.collections['c1']!.variables = [
          {'key': 'baseUrl', 'value': 'https://api.example.test'},
        ];
        h.server.touchCollection('c1');
        await h.svc.sync();
        expect(await resolved(), 'https://api.example.test/orders?branch=001', reason: 'Postman workspace globals, not the phone globals');
        expect(h.server.mutations, 0);
      });

      test('local save survives restart, reconnect and refresh with zero cloud mutations', () async {
        await h.connectAndSync();
        final d = await h.hydrated('r1');
        d.name = 'List orders (phone)';
        d.headers.first.value = 'text/plain';
        await h.ws.saveRequest(d);
        expect(h.local('r1').cloud!.hasLocalChanges, isTrue, reason: 'Local changes');

        await h.restart();
        await h.svc.restore();
        expect(h.svc.connected, isTrue, reason: 'the connection is remembered');
        await h.connect();
        final s = await h.svc.sync();
        expect(s.ok, isTrue);
        final r = h.local('r1');
        expect(r.name, 'List orders (phone)');
        expect(r.headers.first.value, 'text/plain');
        expect(r.cloud!.hasLocalChanges, isTrue);
        expect(h.server.find('r1')!.$2.model['name'], 'List orders');
        expect(h.server.mutations, 0);
      });

      test('publishing: cancel writes nothing, a double tap writes once, an edit needs a new confirmation', () async {
        await h.connectAndSync();
        final before = _snapshot(h.server);
        final draft = await h.hydrated('r1');
        draft.headers.first.value = 'application/xml';

        final check = await h.svc.preparePublish(draft);
        expect(check.kind, PublishCheckKind.ready, reason: check.message);
        final review = check.review!;
        expect(review.isCreate, isFalse);
        expect(review.plan.payload.keys, ['headerData'], reason: 'only the changed field is sent');
        expect(review.plan.changes.single.field, 'Headers');
        // Cancel: the review is simply dropped.
        expect(h.server.mutations, 0);

        final results = await Future.wait([h.svc.confirmPublish(review, draft), h.svc.confirmPublish(review, draft)]);
        expect(results.where((r) => r.ok), hasLength(1));
        expect(h.server.mutations, 1);
        final again = await h.svc.confirmPublish(review, draft);
        expect(again.ok, isFalse);
        expect(h.server.mutations, 1, reason: 'an approval is used once');

        final model = h.server.find('r1')!.$2.model;
        expect(model['headerData'].first['value'], 'application/xml');
        expect(model['events'], isNotNull, reason: 'scripts untouched');
        final after = jsonDecode(_snapshot(h.server)) as Map<String, dynamic>;
        final was = jsonDecode(before) as Map<String, dynamic>;
        expect(after['environments'], was['environments']);
        expect(after['globals'], was['globals']);
        expect(jsonEncode(after['collections']['c1']['variable']), jsonEncode(was['collections']['c1']['variable']));
        final items = (after['collections']['c1']['item'] as List);
        final wasItems = (was['collections']['c1']['item'] as List);
        expect(jsonEncode(items[1]), jsonEncode(wasItems[1]), reason: 'sibling request unchanged');
        expect(jsonEncode((items[0]['item'] as List)[1]), jsonEncode((wasItems[0]['item'] as List)[1]));

        final linked = h.local('r1');
        expect(linked.cloud!.state, CloudState.synced);
        expect(linked.cloud!.hasLocalChanges, isFalse);
        expect(linked.headers.first.value, 'application/xml');

        final edited = await h.hydrated('r1');
        edited.headers.first.value = 'text/csv';
        final stale = await h.svc.confirmPublish(review, edited);
        expect(stale.ok, isFalse);
        final fresh = await h.svc.preparePublish(edited);
        expect(fresh.review!.approval.id, isNot(review.approval.id));
        expect(h.server.mutations, 1);
      });

      test('conflicts: a concurrent desktop edit is never overwritten', () async {
        await h.connectAndSync();
        final d = await h.hydrated('r1');
        d.name = 'Phone name';
        await h.ws.saveRequest(d);
        h.server.editRequest('r1', {'name': 'Desktop name'});

        final c = await h.svc.preparePublish(await h.hydrated('r1'));
        expect(c.kind, PublishCheckKind.conflict);
        expect(c.rows.map((r) => r.field), contains('Name'));
        expect(h.local('r1').cloud!.state, CloudState.conflict);
        expect(h.server.mutations, 0);

        // Keep local copy, then a fresh confirmation publishes it.
        await h.ws.keepLocalCopy(h.local('r1').id);
        final ready = await h.svc.preparePublish(await h.hydrated('r1'));
        expect(ready.kind, PublishCheckKind.ready);
        // The desktop edits again between the review and the confirmation.
        h.server.editRequest('r1', {'name': 'Desktop name 2'});
        final raced = await h.svc.confirmPublish(ready.review!, await h.hydrated('r1'));
        expect(raced.ok, isFalse);
        expect(raced.conflict, isTrue);
        expect(h.server.mutations, 0);
        expect(h.server.find('r1')!.$2.model['name'], 'Desktop name 2');

        // Use Postman version replaces the phone copy only after the explicit choice.
        expect(await h.ws.usePendingRemote(h.local('r1').id), isTrue);
        expect(h.local('r1').name, 'Desktop name 2');
        expect(h.local('r1').cloud!.hasLocalChanges, isFalse);
      });

      test('a refresh with changes on both sides marks a conflict and keeps the phone copy', () async {
        await h.connectAndSync();
        final d = await h.hydrated('r3');
        d.url = '{{baseUrl}}/healthz';
        await h.ws.saveRequest(d);
        h.server.editRequest('r3', {'url': '{{baseUrl}}/status'});
        final s = await h.svc.sync();
        expect(s.conflicts, 1);
        final r3 = h.local('r3');
        expect(r3.url, '{{baseUrl}}/healthz');
        expect(r3.cloud!.state, CloudState.conflict);
        expect(h.ws.pendingRemoteOf(r3.id)!.url, '{{baseUrl}}/status');
        expect(h.server.mutations, 0);
      });

      test('remote deletion never erases local work; the request can be created again', () async {
        await h.connectAndSync();
        final d = await h.hydrated('r2');
        d.body.raw = '{"sku": "B-2", "qty": 2}';
        await h.ws.saveRequest(d);
        h.server.deleteRequest('r2');
        final s = await h.svc.sync();
        expect(s.removedRemotely, 1);
        final r2 = h.local('r2');
        expect(r2.cloud!.state, CloudState.remoteDeleted);
        expect(r2.body.raw, contains('B-2'));

        final c = await h.svc.preparePublish(await h.hydrated('r2'));
        expect(c.kind, PublishCheckKind.remoteDeleted);
        final again = await h.svc.preparePublish(await h.hydrated('r2'), asNew: true);
        expect(again.kind, PublishCheckKind.ready, reason: again.message);
        expect(again.review!.isCreate, isTrue);
        final r = await h.svc.confirmPublish(again.review!, await h.hydrated('r2'));
        expect(r.ok, isTrue, reason: r.message);
        expect(h.server.mutations, 1);
        expect(h.server.requestNames('c1').where((n) => n == 'Create order'), hasLength(1));
        expect(h.ws.request(r2.id)!.cloud!.remoteId, startsWith('new'));
      });

      test('offline, 401, 403, 429 and quota: no retry, no lost draft', () async {
        await h.connectAndSync();
        final draft = await h.hydrated('r1');
        draft.name = 'Changed';
        await h.ws.saveRequest(draft);

        h.server.failOnce['me'] = PostmanApiException(PostmanErrorKind.offline, 'No connection to Postman.');
        final offline = await h.svc.preparePublish(draft);
        expect(offline.kind, PublishCheckKind.unavailable);
        expect(offline.message, contains('offline'));

        for (final e in [
          PostmanApiException(PostmanErrorKind.forbidden, 'Your Postman role does not allow this.', status: 403),
          PostmanApiException(PostmanErrorKind.rateLimited, 'Postman is rate limiting requests.', status: 429),
          PostmanApiException(PostmanErrorKind.quotaExhausted, 'The monthly Postman API quota of this account is used up.', status: 429),
          PostmanApiException(PostmanErrorKind.unauthorized, 'Postman rejected the credentials.', status: 401),
        ]) {
          final attempts = h.server.writeAttempts;
          final c = await h.svc.preparePublish(draft);
          expect(c.kind, PublishCheckKind.ready, reason: '${e.kind}: ${c.message}');
          h.server.failOnce['write'] = e;
          final r = await h.svc.confirmPublish(c.review!, draft);
          expect(r.ok, isFalse, reason: '${e.kind}');
          expect(r.message, contains('draft is kept'));
          expect(h.server.writeAttempts, attempts + 1, reason: 'never retried automatically');
          expect(h.local('r1').name, 'Changed');
          expect(h.local('r1').cloud!.hasLocalChanges, isTrue);
        }
        expect(h.svc.needsReconnect.value, isTrue, reason: '401 asks to reconnect');
        expect((await h.svc.preparePublish(draft)).kind, PublishCheckKind.unavailable);
        expect(h.server.mutations, 0);
      });

      test('a lost answer to a create or an update is checked; nothing is duplicated', () async {
        await h.connectAndSync();
        final col = h.ws.collections.single;
        final fresh = ApiRequest(name: 'Ping', collectionId: col.id)..setRawUrl('{{baseUrl}}/ping');
        final c = await h.svc.preparePublish(fresh);
        expect(c.kind, PublishCheckKind.ready, reason: c.message);
        h.server.loseWriteResponse = true;
        final r = await h.svc.confirmPublish(c.review!, fresh);
        expect(r.ok, isTrue, reason: r.message);
        expect(h.server.mutations, 1);
        expect(h.server.requestNames('c1').where((n) => n == 'Ping'), hasLength(1));
        expect(h.ws.request(fresh.id)!.cloud!.remoteId, startsWith('new'));

        final d = await h.hydrated('r3');
        d.description = 'Liveness probe';
        final u = await h.svc.preparePublish(d);
        h.server.loseWriteResponse = true;
        final ur = await h.svc.confirmPublish(u.review!, d);
        expect(ur.ok, isTrue, reason: ur.message);
        expect(h.server.mutations, 2);
        expect(h.server.find('r3')!.$2.model['description'], 'Liveness probe');
      });

      test('partial failure: valid data is kept and only the failed resource is read again', () async {
        h.server.collections['c2'] = FakeCollection(id: 'c2', name: 'Billing', workspace: 'ws1', updatedAt: '2026-12-01T00:00:00.000Z')
          ..root.add(FakeNode.request({'id': 'b1', 'name': 'Invoices', 'method': 'GET', 'url': 'https://billing.example.test/invoices'}));
        h.server.failOnce['collection:c2'] = PostmanApiException(PostmanErrorKind.server, 'Postman had a server error (502).', status: 502);
        final s = await h.connectAndSync();
        expect(s.partial, isTrue);
        expect(s.failures.single.remoteId, 'c2');
        expect(h.ws.collections.map((c) => c.name), ['Orders API']);
        expect(h.svc.account.value!.lastSyncAt, isNull, reason: 'last successful sync only counts complete runs');

        h.server.calls.clear();
        final retry = await h.svc.sync(retryFailedOnly: true);
        expect(retry.ok, isTrue);
        expect(h.server.calls, contains('collection:c2'));
        expect(h.server.calls, isNot(contains('collection:c1')));
        expect(h.ws.collections.map((c) => c.name), containsAll(['Orders API', 'Billing']));
      });

      test('another account behind the same credentials is refused before anything is linked', () async {
        await h.connectAndSync();
        h.server.user = const RemoteUser(id: '2002', fullName: 'Someone Else');
        h.server.collections['c9'] = FakeCollection(id: 'c9', name: 'Other', workspace: 'ws1', updatedAt: '2026-12-02T00:00:00.000Z');
        final s = await h.svc.sync();
        expect(s.ok, isFalse);
        expect(h.svc.error.value, contains('another Postman account'));
        expect(h.ws.collections.map((c) => c.name), isNot(contains('Other')));
      });

      test('isolation: another account cannot see this account\'s cache; credentials stay in the keystore', () async {
        await h.connectAndSync();
        final first = h.server.user.id;
        if (method == ConnectionMethod.apiKey) {
          for (final name in Boxes.all) {
            final box = await HiveService.to.box(name);
            expect(box.toMap().toString(), isNot(contains(FakePostman.apiKey)), reason: 'box $name');
          }
          expect(h.env.secure.toString().isNotEmpty, isTrue);
        }
        final exported = jsonEncode(exportPostmanCollection(h.ws.collections.single, const [], h.ws.allRequests.toList()));
        expect(exported, isNot(contains(FakePostman.apiKey)));
        expect(exported, isNot(contains(h.server.validToken)));

        await h.svc.disconnect();
        expect(h.svc.connected, isFalse);
        expect(h.ws.collections, hasLength(1), reason: 'kept copies stay usable while nobody is connected');

        h.server.user = const RemoteUser(id: '2002', fullName: 'Second User');
        await h.connectAndSync();
        final visible = h.ws.collections;
        expect(visible, hasLength(1));
        expect(visible.single.cloud!.accountId, '2002');
        expect(h.ws.linkedCollections(first), hasLength(1), reason: 'the first account\'s copy is kept, hidden');
        expect(h.ws.environments.every((e) => e.cloud == null || e.cloud!.accountId == '2002'), isTrue);

        final local = await h.ws.createCollection('My local');
        await h.svc.disconnect(removeCache: true);
        expect(h.ws.linkedCollections('2002'), isEmpty);
        expect(h.ws.linkedCollections(first), hasLength(1), reason: 'only that account is removed');
        expect(h.ws.collection(local.id), isNotNull, reason: 'local data untouched');
      });

      test('disconnect cancels an active sync and removes the credentials', () async {
        await h.connect();
        final running = h.svc.sync();
        await h.svc.disconnect();
        await running;
        expect(h.svc.connected, isFalse);
        expect(h.ws.cloudAccountId.value, '');
        expect((await h.svc.store.accounts()).every((a) => a.credentialRef == null), isTrue);
      });
    });
  }

  group('browser sign-in specifics', () {
    late Harness h;
    setUp(() async {
      h = Harness(ConnectionMethod.browser);
      await h.boot();
    });
    tearDown(() => h.dispose());

    test('cancelling the browser connects nothing', () async {
      h.oauth.cancel = true;
      await expectLater(h.svc.connectWithBrowser(), throwsA(isA<PostmanConnectException>().having((e) => e.cancelled, 'cancelled', isTrue)));
      expect(h.svc.connected, isFalse);
      expect(await h.svc.store.accounts(), isEmpty);
    });

    test('missing MCP tools are reported and the API key is offered', () async {
      h.mcpCaps = const TransportCaps(missingReads: ['getCollection'], note: 'missing');
      await expectLater(h.svc.connectWithBrowser(), throwsA(isA<PostmanConnectException>().having((e) => e.offerApiKey, 'offerApiKey', isTrue)));
      expect(h.svc.connected, isFalse);
    });

    test('an unreadable workspace list keeps the sign-in and can be retried by choosing workspaces', () async {
      h.server.failOnce['workspaces'] = PostmanApiException(PostmanErrorKind.protocol, 'The Postman MCP server returned an unreadable result.');
      final o = await h.svc.connectWithBrowser();
      expect(h.svc.connected, isTrue, reason: 'the browser sign-in itself worked');
      expect(o.needsSelection, isFalse);
      expect(o.note, contains('workspace list could not be read'));
      expect(h.svc.error.value, contains('Choose workspaces'));
      expect(h.ws.collections, isEmpty);

      final found = await h.svc.discoverWorkspaces();
      expect(found.map((w) => w.id), ['ws1']);
      expect(h.svc.error.value, isNull);
      final s = await h.svc.selectWorkspaces(['ws1']);
      expect(s!.ok, isTrue);
      expect(h.ws.collections, hasLength(1));
    });

    test('read-only tools: data is pulled but publishing is refused with the reason', () async {
      h.mcpCaps = const TransportCaps(missingWrites: ['updateCollectionRequest', 'createCollectionRequest']);
      final s = await h.connectAndSync();
      expect(s.ok, isTrue);
      final d = await h.hydrated('r1');
      d.name = 'x';
      final c = await h.svc.preparePublish(d);
      expect(c.kind, PublishCheckKind.unavailable);
      expect(c.message, contains('cannot save'));
    });

    test('an expired session is refreshed with the refresh token', () async {
      h.oauth.expiresAt = DateTime.now().toUtc().subtract(const Duration(minutes: 1));
      final s = await h.connectAndSync();
      expect(s.ok, isTrue);
      expect(h.oauth.refreshes, greaterThan(0));
    });

    test('disconnect revokes the sign-in', () async {
      await h.connectAndSync();
      await h.svc.disconnect();
      expect(h.oauth.revokes, 1);
    });
  });

  group('API key specifics', () {
    late Harness h;
    setUp(() async {
      h = Harness(ConnectionMethod.apiKey);
      await h.boot();
    });
    tearDown(() => h.dispose());

    test('a rejected key connects nothing', () async {
      await expectLater(h.svc.connectWithKey('PMAK-wrong'), throwsA(isA<PostmanConnectException>()));
      expect(h.svc.connected, isFalse);
      expect(await h.svc.store.accounts(), isEmpty);
    });

    test('an expired key during sync asks to reconnect and keeps the data', () async {
      await h.connectAndSync();
      h.server.validApiKey = 'PMAK-rotated';
      final s = await h.svc.sync();
      expect(s.ok, isFalse);
      expect(h.svc.needsReconnect.value, isTrue);
      expect(h.ws.collections, hasLength(1));
    });

    test('several workspaces need a selection, remembered for the account', () async {
      h.server.workspaces.add(const RemoteWorkspace(id: 'ws2', name: 'Personal'));
      final o = await h.svc.connectWithKey(FakePostman.apiKey);
      expect(o.needsSelection, isTrue);
      expect(h.ws.collections, isEmpty, reason: 'nothing is pulled before a workspace is chosen');
      await h.svc.selectWorkspaces(['ws1', 'ws2']);
      expect(h.ws.collections, hasLength(1));
      await h.svc.disconnect();
      final again = await h.svc.connectWithKey(FakePostman.apiKey);
      expect(again.needsSelection, isFalse, reason: 'the selection is remembered');
      expect(h.svc.account.value!.selectedWorkspaces, ['ws1', 'ws2']);
    });
  });

  group('existing data', () {
    test('an existing install keeps its local data and works signed out', () async {
      final env = await TestEnv.bootServices();
      try {
        final ws = ApiWorkspace.to;
        await ws.ensureLoaded();
        // A record as written before Postman support (no cloud, valueKind or local fields).
        final col = await ws.createCollection('Legacy');
        final legacy = ApiRequest(name: 'Old', collectionId: col.id)..setRawUrl('https://legacy.example.test/v1?x=1');
        final raw = legacy.toJson()..remove('cloud');
        await (await HiveService.to.box(Boxes.apiRequests)).put(legacy.id, raw);
        final e = ApiEnvironment(name: 'Local env', variables: [VariableEntry(key: 'host', value: 'legacy.example.test')]);
        await ws.saveEnvironment(e);

        final restarted = await env.restart();
        try {
          final w2 = ApiWorkspace.to;
          await w2.ensureLoaded();
          expect(w2.collections.single.name, 'Legacy');
          expect(w2.request(legacy.id)!.cloud, isNull);
          expect(w2.environments.single.variables.single.value, 'legacy.example.test');
          expect(PostmanService.to.connected, isFalse);
          final p = await ApiLabService.to.plan((await w2.hydratedRequest(legacy.id))!);
          expect(p.preflight.resolvedUrl, 'https://legacy.example.test/v1?x=1');
        } finally {
          await restarted.dispose();
        }
      } catch (_) {
        await env.dispose();
        rethrow;
      }
    });

    test('file import without a network: several files, broken file isolated, re-import adds nothing', () async {
      final env = await TestEnv.bootServices();
      try {
        final ws = ApiWorkspace.to;
        await ws.ensureLoaded();
        const dir = 'test/features/api_lab/fixtures/postman';
        final sources = [
          for (final f in Directory(dir).listSync().whereType<File>()) ImportSource(f.uri.pathSegments.last, f.readAsBytesSync()),
          ImportSource('broken.json', utf8.encode('{"info": {"name": "x"}, "item": [')),
        ];
        final b = parseImportSources(sources);
        expect(b.collections, hasLength(1));
        expect(b.environments, hasLength(1));
        expect(b.globals, hasLength(1));
        expect(b.skipped.map((s) => s.fileName), contains('broken.json'));
        final r = await ws.commitImport(ws.planImport(b));
        expect(r.collections, 1);
        final counts = (ws.collections.length, ws.allRequests.length, ws.environments.length);
        expect(ws.allRequests.any((x) => x.folderId != null), isTrue, reason: 'nested folders restored');

        final again = ws.planImport(parseImportSources(sources));
        expect(again.every((p) => p.choice == ConflictChoice.skip || p.source.environment?.environment.isGlobals == true), isTrue);
        await ws.commitImport(again, globalsChoice: GlobalsChoice.mergeKeepExisting);
        expect((ws.collections.length, ws.allRequests.length, ws.environments.length), counts, reason: 'no duplicates');
        expect(ws.collections.every((c) => c.cloud == null), isTrue, reason: 'a file never creates a cloud link');
      } finally {
        await env.dispose();
      }
    });
  });
}
