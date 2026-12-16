import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:devfriend/app/routes/app_pages.dart';
import 'package:devfriend/core/storage/hive_service.dart';
import 'package:devfriend/features/api_lab/data/api_history.dart';
import 'package:devfriend/features/api_lab/data/api_workspace.dart';
import 'package:devfriend/features/api_lab/import_view.dart';
import 'package:devfriend/features/api_lab/logic/assertions.dart';
import 'package:devfriend/features/api_lab/logic/http_types.dart';
import 'package:devfriend/features/api_lab/logic/import_sources.dart';
import 'package:devfriend/features/api_lab/logic/model.dart';
import 'package:devfriend/features/api_lab/request_editor_view.dart';
import 'package:devfriend/features/api_lab/runner_view.dart';
import 'package:devfriend/features/api_lab/service/api_lab_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import '../../helpers/test_app.dart';

const _fixtures = 'test/features/api_lab/fixtures/postman';

Future<void> _open(WidgetTester tester, String route, {Object? args}) async {
  Get.toNamed<void>(route, arguments: args);
  await tester.pumpAndSettle();
}

/// Lets real I/O (sockets) progress while flushing the fake-async microtasks that continue it.
Future<void> _waitFor(WidgetTester tester, bool Function() done, {int tries = 300}) async {
  for (var i = 0; i < tries && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    // Advance the fake clock too: timers created in the test zone (timeouts, debounces) only fire on elapsed time.
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(done(), isTrue, reason: 'condition not reached');
}

Future<void> _finish(WidgetTester tester, TestEnv env) async {
  try {
    Get.until((r) => r.isFirst);
    await tester.pump(const Duration(seconds: 1));
  } catch (_) {}
  await tester.pumpWidget(const SizedBox());
  // HTTP client idle timers and debounced draft saves.
  await tester.pump(const Duration(minutes: 1));
  await tester.runAsync(env.dispose);
}

void _apiTest(String name, Future<void> Function(WidgetTester tester) body) {
  testWidgets(name, (tester) async {
    final env = await pumpApp(tester);
    // testWidgets installs a mock HttpOverrides that answers every dart:io request with 400. These tests talk to a
    // real loopback HttpServer, so restore the real client for the duration of the test.
    final savedOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    try {
      await body(tester);
    } finally {
      await _finish(tester, env);
      HttpOverrides.global = savedOverrides;
    }
  });
}

Future<ApiCollection> _seedCollection() async {
  final ws = ApiWorkspace.to;
  await ws.ensureLoaded();
  final c = await ws.createCollection('Shop API');
  await ws.saveRequest(ApiRequest(collectionId: c.id, name: 'List users', method: 'GET')..setRawUrl('https://api.example.test/v1/users?page=1'));
  await ws.saveRequest(ApiRequest(collectionId: c.id, name: 'Create user', method: 'POST')..setRawUrl('https://api.example.test/v1/users'));
  return c;
}

void main() {
  _apiTest('landing shows the empty state with Import and New request', (tester) async {
    await _open(tester, PageNames.api);
    expect(find.byKey(const ValueKey('api-empty')), findsOneWidget);
    expect(find.text('No collections yet'), findsOneWidget);
    expect(find.byKey(const ValueKey('api-home-import')), findsOneWidget);
    expect(find.byKey(const ValueKey('api-home-new')), findsOneWidget);
    expect(find.text('No environment'), findsOneWidget);
  });

  _apiTest('import preview from fixtures shows counts and warnings, then commits', (tester) async {
    await _open(tester, PageNames.apiImport);
    final c = Get.find<ImportController>();
    final sources = (await tester.runAsync(() async => [
          for (final f in ['shop_v21.postman_collection.json', 'staging.postman_environment.json'])
            ImportSource(f, await File('$_fixtures/$f').readAsBytes()),
        ]))!;
    await c.parse(sources);
    await tester.pumpAndSettle();

    expect(c.phase.value, ImportPhase.preview);
    expect(find.text('Import review'), findsOneWidget);
    String stat(String key) => (tester.widget(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(Text)).at(1)) as Text).textSpan!.toPlainText();
    expect(stat('api-count-collections'), '1');
    expect(stat('api-count-requests'), '5');
    expect(stat('api-count-envs'), '1');
    expect(find.text('Shop API'), findsOneWidget);
    expect(find.text('Staging'), findsOneWidget);
    expect(c.bundle.value!.unsupportedAuthCount, 1, reason: 'digest auth is flagged');
    expect(c.bundle.value!.scriptCount, 2);
    expect(c.bundle.value!.secretWarningCount, 1, reason: 'token secret missing from the export');

    await tester.tap(find.byKey(const ValueKey('api-import-commit')));
    await tester.pumpAndSettle();
    expect(c.phase.value, ImportPhase.done);
    expect(find.text('Import complete'), findsOneWidget);
    final ws = ApiWorkspace.to;
    expect(ws.collections.single.name, 'Shop API');
    expect(ws.collections.single.scriptsEnabled, isFalse, reason: 'imported scripts start disabled');
    expect(ws.requestCount(ws.collections.single.id), 5);
    expect(ws.environments.single.variables.firstWhere((v) => v.key == 'token').secretMissing, isTrue);

    // A second import of the same file is detected as a duplicate (source id / content hash).
    await c.parse([sources.first]);
    await tester.pumpAndSettle();
    expect(c.plan.single.conflictId, ws.collections.single.id);
  });

  _apiTest('editor sends a real request to a local server and shows the response', (tester) async {
    final server = (await tester.runAsync(() => HttpServer.bind(InternetAddress.loopbackIPv4, 0)))!;
    server.listen((req) async {
      req.response.statusCode = 200;
      req.response.headers.contentType = ContentType.json;
      req.response.headers.add('set-cookie', 'sid=abc123; Path=/');
      req.response.write(jsonEncode({'ok': true, 'path': req.uri.path, 'q': req.uri.queryParameters['token']}));
      await req.response.close();
    });
    addTearDown(() => tester.runAsync(() => server.close(force: true)));

    await _open(tester, PageNames.apiRequest);
    final c = Get.find<RequestEditorController>();
    await tester.enterText(find.byKey(const ValueKey('api-url')), 'http://127.0.0.1:${server.port}/v1/ping?token=secret1');
    await tester.pumpAndSettle();
    expect(c.dirty.value, isTrue);
    expect(find.text('Unsaved'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('api-send')));
    await tester.pumpAndSettle();
    expect(find.text('Confirm before sending'), findsOneWidget, reason: 'plain HTTP needs confirmation');
    await tester.tap(find.byKey(const ValueKey('api-confirm-ok')));
    await tester.pump();
    await _waitFor(tester, () => c.result.value != null && !c.sending.value);
    await tester.pumpAndSettle();

    final r = c.result.value!;
    expect(r.response.status, 200);
    expect(r.response.errorKind, isNull);
    expect(find.text('200 OK'), findsOneWidget);
    expect(find.textContaining('"path": "/v1/ping"'), findsOneWidget);

    final history = ApiHistoryStore.to.history;
    expect(history, hasLength(1));
    expect(history.single.status, 200);
    expect(history.single.url, contains('token=REDACTED'));
    expect(history.single.url, isNot(contains('secret1')));
  });

  _apiTest('response screen tabs: body modes, search, headers masking, cookies, tests, details', (tester) async {
    final body = utf8.encode(jsonEncode({'ok': true, 'items': [1, 2]}));
    ApiLabService.to.lastResult.value = ExecutionResult(
      request: ApiRequest(name: 'Ping'),
      response: ApiResponseData(
        status: 200,
        reason: 'OK',
        headers: const [MapEntry('content-type', 'application/json'), MapEntry('set-cookie', 'sid=abc123secretvalue; Path=/')],
        bodyPreview: Uint8List.fromList(body),
        bodyBytes: body.length,
        requestUrl: 'https://api.example.test/ping',
        elapsed: const Duration(milliseconds: 42),
      ),
      assertions: const [AssertionResult('Status is 200', AssertionOutcome.passed)],
    );
    await _open(tester, PageNames.apiResponse);
    expect(find.text('200 OK'), findsOneWidget);
    expect(find.textContaining('"items": ['), findsOneWidget, reason: 'pretty JSON by default');

    await tester.ensureVisible(find.text('Raw'));

    await tester.pumpAndSettle();

    await tester.tap(find.text('Raw'));
    await tester.pumpAndSettle();
    expect(find.textContaining('{"ok":true,"items":[1,2]}'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('api-response-search')), 'items');
    await tester.pumpAndSettle();
    expect(find.text('1 found'), findsOneWidget);

    await tester.ensureVisible(find.text('Tree'));

    await tester.pumpAndSettle();

    await tester.tap(find.text('Tree'));
    await tester.pumpAndSettle();
    expect(find.textContaining(r'$: {2}'), findsOneWidget);

    await tester.ensureVisible(find.text('Headers (2)'));

    await tester.pumpAndSettle();

    await tester.tap(find.text('Headers (2)'));
    await tester.pumpAndSettle();
    expect(find.text('application/json'), findsWidgets);
    expect(find.textContaining('abc123secretvalue'), findsNothing, reason: 'Set-Cookie is masked');
    await tester.ensureVisible(find.text('Show sensitive values'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Show sensitive values'));
    await tester.pumpAndSettle();
    expect(find.textContaining('abc123secretvalue'), findsOneWidget);

    await tester.ensureVisible(find.text('Cookies (1)'));

    await tester.pumpAndSettle();

    await tester.tap(find.text('Cookies (1)'));
    await tester.pumpAndSettle();
    expect(find.text('sid'), findsOneWidget);

    await tester.ensureVisible(find.text('Tests (1)'));

    await tester.pumpAndSettle();

    await tester.tap(find.text('Tests (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Status is 200'), findsOneWidget);
    expect(find.text('Passed'), findsOneWidget);

    await tester.ensureVisible(find.text('Details'));

    await tester.pumpAndSettle();

    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(find.text('Request URL'), findsOneWidget);
    expect(find.textContaining('Unavailable (compressed'), findsOneWidget, reason: 'wire size is not invented');
  });

  _apiTest('HTML responses are shown as text only', (tester) async {
    final body = utf8.encode('<!doctype html><html><body><script>alert(1)</script></body></html>');
    ApiLabService.to.lastResult.value = ExecutionResult(
      request: ApiRequest(name: 'Page'),
      response: ApiResponseData(status: 200, reason: 'OK', headers: const [MapEntry('content-type', 'text/html')], bodyPreview: Uint8List.fromList(body), bodyBytes: body.length, requestUrl: 'https://example.test/'),
    );
    await _open(tester, PageNames.apiResponse);
    expect(find.textContaining('never rendered or executed'), findsOneWidget);
    expect(find.textContaining('<script>alert(1)</script>'), findsOneWidget);
  });

  _apiTest('environment secrets are masked, revealable, and kept out of Hive', (tester) async {
    final ws = ApiWorkspace.to;
    await ws.ensureLoaded();
    final env = ApiEnvironment(name: 'Prod', variables: [
      VariableEntry(key: 'token', value: 's3cr3t-value-123', secret: true),
      VariableEntry(key: 'apiKey', secret: true, secretMissing: true),
    ]);
    await ws.saveEnvironment(env);
    final raw = jsonMap(HiveService.to.openedBox(Boxes.apiEnvironments).get(env.id));
    final stored = jsonList(raw['variables']).first as Map<String, dynamic>;
    expect(stored.containsKey('value'), isFalse);
    expect(stored['secretRef'], startsWith('devfriend.secret.api.'));
    expect(jsonEncode(raw), isNot(contains('s3cr3t-value-123')));

    await _open(tester, PageNames.apiEnvironments, args: {'select': env.id});
    TextField field(int i) => tester.widget<TextField>(find.byKey(ValueKey('env-value-$i')));
    expect(field(0).obscureText, isTrue);
    expect(field(0).controller!.text, 's3cr3t-value-123');
    await tester.ensureVisible(find.byKey(const ValueKey('env-reveal-0')));
    await tester.tap(find.byKey(const ValueKey('env-reveal-0')));
    await tester.pumpAndSettle();
    expect(field(0).obscureText, isFalse);

    expect(find.text('Missing secrets'), findsOneWidget);
    expect(find.text('Secret value missing: enter it'), findsOneWidget);
  });

  _apiTest('runner asks for confirmation listing count, hosts and non-idempotent methods', (tester) async {
    final col = await _seedCollection();
    await _open(tester, PageNames.apiRunner, args: {'collectionId': col.id});
    expect(find.text('Not idempotent'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('api-run-start')));
    await tester.pumpAndSettle();
    expect(find.text('Run requests?'), findsOneWidget);
    expect(find.textContaining('2 requests × 1 iteration = 2 sends'), findsOneWidget);
    expect(find.textContaining('Hosts: api.example.test'), findsOneWidget);
    expect(find.textContaining('POST Create user'), findsOneWidget);
    await tester.ensureVisible(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    final c = Get.find<RunnerController>();
    expect(c.phase.value, RunnerPhase.setup, reason: 'nothing runs without confirmation');
    expect(ApiHistoryStore.to.history, isEmpty);
  });

  _apiTest('draft is autosaved encrypted and restored when the request is reopened', (tester) async {
    final col = await _seedCollection();
    final req = ApiWorkspace.to.allRequests.firstWhere((r) => r.name == 'List users');
    await _open(tester, PageNames.apiRequest, args: {'requestId': req.id});
    await tester.enterText(find.byKey(const ValueKey('api-name')), 'List users v2');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(ApiWorkspace.to.hasDraft(req.id), isTrue);
    expect(ApiWorkspace.to.request(req.id)!.name, 'List users', reason: 'saved definition is untouched');
    Get.back<void>();
    await tester.pumpAndSettle();

    await _open(tester, PageNames.apiRequest, args: {'requestId': req.id});
    expect(find.text('Draft restored'), findsOneWidget);
    expect(Get.find<RequestEditorController>().draft.name, 'List users v2');
    await tester.ensureVisible(find.byKey(const ValueKey('api-save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('api-save')));
    await tester.pumpAndSettle();
    expect(find.text('Save changes to “List users v2”?'), findsOneWidget);
    expect(tester.widget<ButtonStyleButton>(find.byKey(const ValueKey('api-decision-postman'))).onPressed, isNull, reason: 'not connected to Postman');
    await tester.tap(find.byKey(const ValueKey('api-decision-local')));
    await tester.pumpAndSettle();
    expect(ApiWorkspace.to.request(req.id)!.name, 'List users v2');
    expect(ApiWorkspace.to.hasDraft(req.id), isFalse);
    expect(col.id, isNotEmpty);
  });

  for (final route in [PageNames.api, PageNames.apiRequest]) {
    _apiTest('$route fits 320 px at 200% text', (tester) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1.0;
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });
      await _seedCollection();
      await _open(tester, route);
      expect(tester.takeException(), isNull);
      if (route == PageNames.apiRequest) {
        for (final t in ['Auth', 'Body', 'Scripts', 'Settings']) {
          await tester.ensureVisible(find.text(t).first);
          await tester.tap(find.text(t).first);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: '$t tab');
        }
      }
    });
  }
}
