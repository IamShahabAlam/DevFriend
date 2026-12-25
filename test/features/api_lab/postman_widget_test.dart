import 'dart:convert';
import 'dart:io';

import 'package:devfriend/routes/app_pages.dart';
import 'package:devfriend/data/repositories/api_lab/api_workspace.dart';
import 'package:devfriend/domain/api_lab/model.dart';
import 'package:devfriend/domain/api_lab/postman_cloud.dart';
import 'package:devfriend/presentation/api_lab/request_editor_view.dart';
import 'package:devfriend/data/services/api_lab/postman_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import '../../helpers/test_app.dart';
import 'postman_fakes.dart';

Future<void> _open(WidgetTester tester, String route, {Object? args}) async {
  Get.toNamed<void>(route, arguments: args);
  await tester.pumpAndSettle();
}

Future<void> _waitFor(WidgetTester tester, bool Function() done, {int tries = 300}) async {
  for (var i = 0; i < tries && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(done(), isTrue, reason: 'condition not reached');
}

void _noException(WidgetTester tester) {
  final e = tester.takeException();
  expect(e, isNull, reason: e is FlutterError ? e.toStringDeep() : '$e');
}

Future<void> _tap(WidgetTester tester, String key) async {
  final f = find.byKey(ValueKey(key));
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

/// Replaces the app's Postman service with one wired to [server] (API key method).
PostmanService _install(FakePostman server) {
  Get.delete<PostmanService>(force: true);
  return Get.put(
    PostmanService(
      rest: (key, region) => FakePostmanTransport(server, apiKey: key, region: region),
      mcp: (endpoint, token, region) => FakePostmanTransport(server, token: token, method: ConnectionMethod.browser),
      oauth: FakeOAuth(server),
    ),
    permanent: true,
  );
}

void _pmTest(String name, Future<void> Function(WidgetTester tester, FakePostman server, PostmanService svc) body) {
  testWidgets(name, (tester) async {
    final env = await pumpApp(tester);
    final saved = HttpOverrides.current;
    HttpOverrides.global = null;
    final server = FakePostman();
    final svc = _install(server);
    try {
      await body(tester, server, svc);
    } finally {
      try {
        Get.until((r) => r.isFirst);
        await tester.pump(const Duration(seconds: 1));
      } catch (_) {}
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 1));
      await tester.runAsync(env.dispose);
      HttpOverrides.global = saved;
    }
  });
}

/// Connects in the test's own (fake-async) zone: the fake transport needs no real I/O, and futures created
/// inside `runAsync` would later stall when awaited from this zone (and the other way round).
Future<void> _connect(WidgetTester tester, PostmanService svc) async {
  var done = false;
  Object? error;
  Future<void> run() async {
    await svc.connectWithKey(FakePostman.apiKey);
    await svc.sync();
  }

  run().then((_) => done = true, onError: (Object e) {
    error = e;
    done = true;
  });
  for (var i = 0; i < 500 && !done; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(error, isNull);
  expect(done, isTrue, reason: 'connect did not finish');
  expect(svc.summary.value?.ok, isTrue);
  await tester.pumpAndSettle();
}

void main() {
  _pmTest('home → Postman → API key connects, pulls and shows the summary', (tester, server, svc) async {
    await _open(tester, PageNames.api);
    expect(find.byKey(const ValueKey('api-empty-postman')), findsOneWidget);
    await _tap(tester, 'api-home-postman');
    expect(find.byKey(const ValueKey('api-postman-sheet')), findsOneWidget);
    expect(find.byKey(const ValueKey('api-postman-file')), findsOneWidget);
    expect(find.byKey(const ValueKey('api-postman-browser')), findsOneWidget);

    final key = find.byKey(const ValueKey('api-postman-key'));
    await tester.ensureVisible(key);
    await tester.enterText(key, FakePostman.apiKey);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.descendant(of: key, matching: find.byType(TextField), matchRoot: true)).obscureText, isTrue);
    await _tap(tester, 'api-postman-key-connect');
    await _waitFor(tester, () => svc.summary.value != null && svc.phase.value == PostmanPhase.idle);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('api-postman-summary')), findsOneWidget);
    expect(find.textContaining('Team API'), findsWidgets);
    expect(find.byKey(const ValueKey('api-postman-last-sync')), findsOneWidget);
    expect(find.textContaining(FakePostman.apiKey), findsNothing);
    expect(ApiWorkspace.to.collections.single.name, 'Orders API');
    expect(server.mutations, 0);

    Get.back<void>();
    await tester.pumpAndSettle();
    expect(find.text('Orders API'), findsOneWidget);
    expect(find.textContaining('Postman: Synced'), findsOneWidget);
  });

  _pmTest('test and discard: three real sends, zero Postman writes, saved request unchanged', (tester, server, svc) async {
    final hits = <String>[];
    final target = (await tester.runAsync(() => HttpServer.bind(InternetAddress.loopbackIPv4, 0)))!;
    target.listen((req) async {
      hits.add(req.uri.toString());
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({'ok': true}));
      await req.response.close();
    });
    addTearDown(() => tester.runAsync(() => target.close(force: true)));
    server.collections['c1']!.variables.firstWhere((v) => v['key'] == 'baseUrl')['value'] = 'http://127.0.0.1:${target.port}';
    await _connect(tester, svc);

    final ws = ApiWorkspace.to;
    final health = ws.allRequests.firstWhere((r) => r.cloud?.remoteId == 'r3');
    final before = health.url;
    await _open(tester, PageNames.apiRequest, args: {'requestId': health.id});
    final c = Get.find<RequestEditorController>();
    expect(find.text('Synced'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('api-url')), '{{baseUrl}}/health?probe=1');
    await tester.pumpAndSettle();
    expect(find.text('Unsaved'), findsOneWidget);

    for (var i = 1; i <= 3; i++) {
      // No pumpAndSettle while a real request is in flight (its progress indicator never settles).
      await tester.ensureVisible(find.byKey(const ValueKey('api-send')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('api-send')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final confirm = find.byKey(const ValueKey('api-confirm-ok'));
      if (confirm.evaluate().isNotEmpty) {
        await tester.tap(confirm);
        await tester.pump();
      }
      await _waitFor(tester, () => hits.length == i && c.result.value != null && !c.sending.value);
      await tester.pumpAndSettle();
    }
    expect(hits, everyElement('/health?probe=1'));
    expect(server.mutations, 0, reason: 'Send never writes to Postman');

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('api-save-decision')), findsOneWidget);
    expect(find.textContaining('already sent'), findsOneWidget);
    await _tap(tester, 'api-decision-discard');
    expect(find.byType(RequestEditorView), findsNothing, reason: 'the editor closed');

    expect(hits, hasLength(3));
    expect(server.mutations, 0);
    expect(server.writeAttempts, 0);
    expect(ws.request(health.id)!.url, before);
    expect(ws.hasDraft(health.id), isFalse);
    expect(server.find('r3')!.$2.model['url'], '{{baseUrl}}/health');
  });

  _pmTest('save to Postman needs the final confirmation; cancel writes nothing, confirm writes once', (tester, server, svc) async {
    await _connect(tester, svc);
    final ws = ApiWorkspace.to;
    final health = ws.allRequests.firstWhere((r) => r.cloud?.remoteId == 'r3');
    await _open(tester, PageNames.apiRequest, args: {'requestId': health.id});
    await tester.enterText(find.byKey(const ValueKey('api-name')), 'Health v2');
    await tester.pumpAndSettle();

    await _tap(tester, 'api-save');
    expect(find.text('Save changes to “Health v2”?'), findsOneWidget);
    await _tap(tester, 'api-decision-postman');
    expect(find.byKey(const ValueKey('api-publish-confirm')), findsOneWidget);
    expect(find.text('Save this request to Postman?'), findsOneWidget);
    expect(find.textContaining('Team API'), findsWidgets);
    expect(find.textContaining('Orders API'), findsWidgets);
    await _tap(tester, 'api-publish-cancel');
    expect(server.mutations, 0);
    expect(Get.find<RequestEditorController>().dirty.value, isTrue, reason: 'cancel keeps the draft');

    await _tap(tester, 'api-more');
    await _tap(tester, 'api-publish');
    expect(find.byKey(const ValueKey('api-publish-confirm')), findsOneWidget);
    final ok = find.byKey(const ValueKey('api-publish-ok'));
    await tester.ensureVisible(ok);
    await tester.pumpAndSettle();
    // A double tap: both taps land on the confirmation before it closes; only one save may happen.
    await tester.tap(ok);
    await tester.tap(ok, warnIfMissed: false);
    await tester.pumpAndSettle();
    await _waitFor(tester, () => svc.phase.value == PostmanPhase.idle);
    await tester.pumpAndSettle();

    expect(server.mutations, 1);
    expect(server.find('r3')!.$2.model['name'], 'Health v2');
    expect(ws.request(health.id)!.name, 'Health v2');
    expect(ws.request(health.id)!.cloud!.hasLocalChanges, isFalse);
    expect(find.text('Synced'), findsOneWidget);
  });

  for (final dark in [false, true]) {
    _pmTest('Postman page and sheets fit 320 px at 200% text (${dark ? 'dark' : 'light'})', (tester, server, svc) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1.0;
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      tester.platformDispatcher.platformBrightnessTestValue = dark ? Brightness.dark : Brightness.light;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
        tester.platformDispatcher.clearPlatformBrightnessTestValue();
      });
      await _open(tester, PageNames.apiPostman);
      _noException(tester);
      await _tap(tester, 'api-postman-connect');
      expect(find.byKey(const ValueKey('api-postman-sheet')), findsOneWidget);
      _noException(tester);
      Navigator.of(tester.element(find.byKey(const ValueKey('api-postman-sheet')))).pop();
      await tester.pumpAndSettle();

      await _connect(tester, svc);
      expect(find.byKey(const ValueKey('api-postman-summary')), findsOneWidget);
      _noException(tester);

      final health = ApiWorkspace.to.allRequests.firstWhere((r) => r.cloud?.remoteId == 'r3');
      await _open(tester, PageNames.apiRequest, args: {'requestId': health.id});
      await tester.enterText(find.byKey(const ValueKey('api-name')), 'Health v2');
      await tester.pumpAndSettle();
      await _tap(tester, 'api-save');
      expect(find.byKey(const ValueKey('api-save-decision')), findsOneWidget);
      _noException(tester);
      await _tap(tester, 'api-decision-postman');
      expect(find.byKey(const ValueKey('api-publish-confirm')), findsOneWidget);
      _noException(tester);
      await _tap(tester, 'api-publish-cancel');
      expect(server.mutations, 0);
    });
  }

  _pmTest('Needs attention: review and roll back one request; the other change and Postman stay', (tester, server, svc) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await _connect(tester, svc);
    final ws = ApiWorkspace.to;
    ApiRequest local(String rid) => ws.allRequests.firstWhere((r) => r.cloud?.remoteId == rid);
    for (final rid in ['r1', 'r3']) {
      final h = (await ws.hydratedRequest(local(rid).id))!;
      h.name = 'Edited $rid';
      await ws.saveRequest(h);
    }
    final id = local('r3').id;
    await _open(tester, PageNames.apiPostman);
    expect(find.text('Needs attention (2)'), findsOneWidget);

    // Cancelling the review or the confirmation changes nothing.
    await _tap(tester, 'api-rollback-$id');
    expect(find.byKey(const ValueKey('api-rollback')), findsOneWidget);
    expect(find.text('Edited r3'), findsWidgets);
    expect(find.text('Health'), findsOneWidget, reason: 'the last synced name is shown');
    await _tap(tester, 'api-rollback-cancel');
    expect(ws.request(id)!.name, 'Edited r3');

    await _tap(tester, 'api-rollback-$id');
    await _tap(tester, 'api-rollback-start');
    expect(find.text('Roll back local changes?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Roll back').last);
    await tester.pumpAndSettle();
    expect(ws.request(id)!.name, 'Health');
    expect(ws.request(id)!.cloud!.hasLocalChanges, isFalse);
    expect(local('r1').name, 'Edited r1');
    expect(find.text('Needs attention (1)'), findsOneWidget);
    expect(server.mutations, 0);
    expect(server.writeAttempts, 0);
    _noException(tester);
  });

  _pmTest('Roll back all restores every local change after one confirmation', (tester, server, svc) async {
    await _connect(tester, svc);
    final ws = ApiWorkspace.to;
    for (final r in ws.allRequests.toList()) {
      final h = (await ws.hydratedRequest(r.id))!..name = 'X ${r.name}';
      await ws.saveRequest(h);
    }
    await _open(tester, PageNames.apiPostman);
    await tester.ensureVisible(find.text('Roll back all'));
    await tester.tap(find.text('Roll back all'));
    await tester.pumpAndSettle();
    await _tap(tester, 'api-confirm-ok');
    expect(ws.allRequests.where((r) => r.name.startsWith('X ')), isEmpty);
    expect(find.textContaining('Needs attention'), findsNothing);
    expect(server.writeAttempts, 0);
  });

  _pmTest('the editor rolls back a saved change and its open draft', (tester, server, svc) async {
    await _connect(tester, svc);
    final ws = ApiWorkspace.to;
    final id = ws.allRequests.firstWhere((r) => r.cloud?.remoteId == 'r3').id;
    final h = (await ws.hydratedRequest(id))!..name = 'Saved locally';
    await ws.saveRequest(h);
    await _open(tester, PageNames.apiRequest, args: {'requestId': id});
    await tester.enterText(find.byKey(const ValueKey('api-name')), 'Draft on top');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(ws.hasDraft(id), isTrue);
    await _tap(tester, 'api-more');
    await _tap(tester, 'api-rollback-open');
    await _tap(tester, 'api-rollback-start');
    await tester.tap(find.widgetWithText(FilledButton, 'Roll back').last);
    await tester.pumpAndSettle();
    final c = Get.find<RequestEditorController>();
    expect(c.draft.name, 'Health');
    expect(c.dirty.value, isFalse);
    expect(ws.hasDraft(id), isFalse);
    expect(find.text('Synced'), findsOneWidget);
    expect(server.writeAttempts, 0);
  });
}
