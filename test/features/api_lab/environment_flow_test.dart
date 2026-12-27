import 'package:devfriend/data/repositories/api_lab/api_history.dart';
import 'package:devfriend/data/repositories/api_lab/api_workspace.dart';
import 'package:devfriend/domain/api_lab/model.dart';
import 'package:devfriend/domain/api_lab/variables.dart';
import 'package:devfriend/presentation/api_lab/request_editor_view.dart';
import 'package:devfriend/routes/app_pages.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

import '../../helpers/test_app.dart';

Future<void> _open(WidgetTester tester, String route, {Object? args}) async {
  Get.toNamed<void>(route, arguments: args);
  await tester.pumpAndSettle();
}

/// A phone-sized (390 × 844) app; the keyboard is simulated with view insets where a test needs it.
void _phoneTest(String name, Future<void> Function(WidgetTester tester) body, {Size size = const Size(390, 844)}) {
  testWidgets(name, (tester) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final env = await pumpApp(tester);
    try {
      await body(tester);
    } finally {
      try {
        Get.until((r) => r.isFirst);
        await tester.pump(const Duration(seconds: 1));
      } catch (_) {}
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 1));
      await tester.runAsync(env.dispose);
    }
  });
}

Finder _key(String k) => find.byKey(ValueKey(k));

Future<List<ApiEnvironment>> _seed(int n) async {
  final ws = ApiWorkspace.to;
  await ws.ensureLoaded();
  final out = <ApiEnvironment>[];
  for (var i = 0; i < n; i++) {
    final e = ApiEnvironment(name: 'Env ${i.toString().padLeft(2, '0')}', variables: [VariableEntry(key: 'baseUrl', value: 'https://env$i.example.test')]);
    await ws.saveEnvironment(e);
    out.add(e);
  }
  return out;
}

void main() {
  _phoneTest('selecting an environment shows its variables without scrolling', (tester) async {
    final envs = await _seed(10);
    await _open(tester, PageNames.apiEnvironments);
    await tester.tap(_key('api-env-${envs[2].id}'));
    await tester.pumpAndSettle();
    expect(_key('env-value-0').hitTestable(), findsOneWidget);
    expect(find.text('https://env2.example.test'), findsOneWidget);
  });

  _phoneTest('creating an environment opens it, ready for its first variable', (tester) async {
    await _seed(6);
    await _open(tester, PageNames.apiEnvironments);
    await tester.tap(_key('api-env-new'));
    await tester.pumpAndSettle();
    // The keyboard is open while typing and closes with the dialog.
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    await tester.enterText(_key('api-prompt-field'), 'Staging');
    await tester.tap(_key('api-prompt-ok'));
    await tester.pump(const Duration(milliseconds: 20));
    tester.view.viewInsets = FakeViewPadding.zero;
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(ApiWorkspace.to.environments.map((e) => e.name), contains('Staging'));
    expect(_key('env-add').hitTestable(), findsOneWidget);
  });

  _phoneTest('a variable created on the phone is usable in a request right away', (tester) async {
    await _open(tester, PageNames.apiEnvironments);
    await tester.tap(_key('api-env-new'));
    await tester.pumpAndSettle();
    await tester.enterText(_key('api-prompt-field'), 'Phone');
    await tester.tap(_key('api-prompt-ok'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(_key('env-add'));
    await tester.tap(_key('env-add'));
    await tester.pumpAndSettle();
    // Mobile keyboards append a space after an accepted suggestion.
    await tester.enterText(_key('env-key-0'), 'host ');
    await tester.enterText(_key('env-value-0'), 'https://phone.example.test');
    await tester.pumpAndSettle();
    await tester.tap(_key('api-env-save'));
    await tester.pumpAndSettle();
    await _open(tester, PageNames.apiRequest);
    await tester.enterText(_key('api-url'), '{{host}}/v1');
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    final plan = Get.find<RequestEditorController>().plan.value!;
    expect(plan.preflight.resolvedUrl, 'https://phone.example.test/v1');
    expect(plan.preflight.unresolved, isEmpty);
  });

  _phoneTest('search filters environments and variables; clearing restores the list', (tester) async {
    final envs = await _seed(8);
    final ws = ApiWorkspace.to;
    await ws.saveEnvironment(ApiEnvironment(name: 'Payments', variables: [VariableEntry(key: 'merchantId', value: 'm-77'), VariableEntry(key: 'other', value: 'x'), VariableEntry(key: 'pin', value: 'hidden-pin', secret: true)]));
    await _open(tester, PageNames.apiEnvironments);
    await tester.enterText(_key('api-env-search'), 'merchant');
    await tester.pumpAndSettle();
    final id = ws.environments.firstWhere((e) => e.name == 'Payments').id;
    expect(_key('api-env-$id'), findsOneWidget);
    expect(_key('api-env-${envs.first.id}'), findsNothing);
    await tester.tap(_key('api-env-$id'));
    await tester.pumpAndSettle();
    expect(_key('env-key-0'), findsOneWidget);
    expect(_key('env-key-1'), findsNothing, reason: 'only matching variables are listed');
    await tester.enterText(_key('api-env-search'), 'hidden-pin');
    await tester.pumpAndSettle();
    expect(find.text('No matches'), findsOneWidget, reason: 'secret values are not searchable');
    await tester.tap(_key('api-env-search-clear'));
    await tester.pumpAndSettle();
    expect(_key('api-env-${envs.first.id}'), findsOneWidget);
    expect(_key('env-key-1'), findsOneWidget);
  });

  _phoneTest('edit, rename, delete a variable and delete the environment, each kept in storage', (tester) async {
    final env = (await _seed(3))[1];
    final ws = ApiWorkspace.to;
    await ws.setActiveEnvironment(env.id);
    await _open(tester, PageNames.apiEnvironments);
    await tester.enterText(_key('env-value-0'), 'https://changed.example.test');
    await tester.pumpAndSettle();
    // Renaming saves only the name; the unsaved value stays an unsaved edit.
    await tester.tap(_key('api-env-rename'));
    await tester.pumpAndSettle();
    await tester.enterText(_key('api-prompt-field'), 'env 02');
    await tester.tap(_key('api-prompt-ok'));
    await tester.pumpAndSettle();
    expect(find.text('An environment with this name exists'), findsOneWidget);
    await tester.enterText(_key('api-prompt-field'), 'QA');
    await tester.tap(_key('api-prompt-ok'));
    await tester.pumpAndSettle();
    expect(ws.environment(env.id)!.name, 'QA');
    expect(ws.environment(env.id)!.variables.single.value, 'https://env1.example.test');
    await tester.tap(_key('api-env-save'));
    await tester.pumpAndSettle();
    await ws.reload();
    await tester.pumpAndSettle();
    expect(ws.environment(env.id)!.variables.single.value, 'https://changed.example.test');

    await tester.tap(_key('env-delete-0'));
    await tester.pumpAndSettle();
    await tester.tap(_key('api-env-save'));
    await tester.pumpAndSettle();
    expect(ws.environment(env.id)!.variables, isEmpty);

    await tester.tap(_key('api-env-delete'));
    await tester.pumpAndSettle();
    expect(find.textContaining('It is the active environment'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(ws.environment(env.id), isNotNull);
    await tester.tap(_key('api-env-delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(ws.environment(env.id), isNull);
    expect(ws.activeEnvironment, isNull);
    await ws.reload();
    expect(ws.environment(env.id), isNull);
    expect(ws.environments, hasLength(2));
  });

  _phoneTest('an empty name is explained, not ignored', (tester) async {
    await _open(tester, PageNames.apiEnvironments);
    await tester.tap(_key('api-env-new'));
    await tester.pumpAndSettle();
    await tester.tap(_key('api-prompt-ok'));
    await tester.pumpAndSettle();
    expect(find.text('Name is required'), findsOneWidget);
    expect(ApiWorkspace.to.environments, isEmpty);
  });

  _phoneTest('typing {{ suggests variables and inserts the chosen one', (tester) async {
    final ws = ApiWorkspace.to;
    await ws.ensureLoaded();
    final env = ApiEnvironment(name: 'Dev', variables: [VariableEntry(key: 'baseUrl', value: 'https://dev.example.test'), VariableEntry(key: 'token', value: 'very-secret', secret: true)]);
    await ws.saveEnvironment(env);
    await ws.setActiveEnvironment(env.id);
    await _open(tester, PageNames.apiRequest);
    await tester.enterText(_key('api-url'), '{{');
    await tester.pumpAndSettle();
    expect(_key('api-var-baseUrl').hitTestable(), findsOneWidget);
    expect(_key('api-var-token'), findsOneWidget);
    expect(find.textContaining('very-secret'), findsNothing);
    await tester.enterText(_key('api-url'), '{{BASE');
    await tester.pumpAndSettle();
    expect(_key('api-var-token'), findsNothing);
    await tester.tap(_key('api-var-baseUrl'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    final c = Get.find<RequestEditorController>();
    expect(c.url.text, '{{baseUrl}}');
    expect(c.plan.value!.preflight.resolvedUrl, startsWith('https://dev.example.test'));
    expect(_key('api-var-suggestions'), findsNothing);
  });

  _phoneTest('a typo while typing suggests the variable it looks like', (tester) async {
    await _seed(1);
    await ApiWorkspace.to.setActiveEnvironment(ApiWorkspace.to.environments.first.id);
    await _open(tester, PageNames.apiRequest);
    await tester.enterText(_key('api-url'), '{{baseUrll');
    await tester.pumpAndSettle();
    expect(find.textContaining('Did you mean'), findsOneWidget);
    await tester.tap(_key('api-var-baseUrl'));
    await tester.pumpAndSettle();
    expect(find.text('{{baseUrl}}'), findsOneWidget);
  });

  _phoneTest('an unknown variable is flagged and can be created, corrected or found in another environment', (tester) async {
    final envs = await _seed(2);
    final ws = ApiWorkspace.to;
    await ws.saveEnvironment(envs[0].copy()..variables = [VariableEntry(key: 'apiKey', value: 'k')]);
    await ws.setActiveEnvironment(envs[0].id);
    await _open(tester, PageNames.apiRequest);
    Future<void> type(String s) async {
      await tester.enterText(_key('api-url'), s);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
    }

    final c = Get.find<RequestEditorController>();
    // Defined only in the other environment.
    await type('{{baseUrl}}/a');
    await tester.tap(_key('api-unresolved-baseUrl'));
    await tester.pumpAndSettle();
    await tester.tap(_key('api-use-env-${envs[1].id}'));
    await tester.pumpAndSettle();
    expect(ws.activeEnvironment!.id, envs[1].id);
    expect(_key('api-unresolved-baseUrl'), findsNothing);
    expect(c.plan.value!.preflight.resolvedUrl, 'https://env1.example.test/a');
    // A typo.
    await type('{{baseUlr}}/a');
    await tester.tap(_key('api-unresolved-baseUlr'));
    await tester.pumpAndSettle();
    await tester.tap(_key('api-similar-baseUrl'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(c.url.text, '{{baseUrl}}/a');
    // Really new.
    await type('{{baseUrl}}/{{tenant}}');
    await tester.tap(_key('api-unresolved-tenant'));
    await tester.pumpAndSettle();
    await tester.tap(_key('api-variable-create'));
    await tester.pumpAndSettle();
    await tester.enterText(_key('api-prompt-field'), 't1');
    await tester.tap(_key('api-prompt-ok'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(c.plan.value!.preflight.resolvedUrl, 'https://env1.example.test/t1');
    expect(ws.environment(envs[1].id)!.variables.map((v) => v.key), contains('tenant'));
  });

  _phoneTest('request search marks the matching path', (tester) async {
    final ws = ApiWorkspace.to;
    await ws.ensureLoaded();
    final col = await ws.createCollection('Shop');
    final r = await ws.saveRequest(ApiRequest(collectionId: col.id, name: 'List', method: 'GET')..setRawUrl('https://api.example.test/v1/orders?page=1'));
    await _open(tester, PageNames.apiSearch);
    await tester.enterText(_key('api-search-field'), 'orders');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    final path = tester.widget<Text>(_key('api-path-${r.id}'));
    final parts = <(String, bool)>[];
    path.textSpan!.visitChildren((s) {
      if (s is TextSpan && s.text != null) parts.add((s.text!, s.style?.backgroundColor != null));
      return true;
    });
    expect(parts, [('/v1/', false), ('orders', true), ('?page=1', false)]);
  });

  for (final (label, size, scale) in [('320 px at 200% text', const Size(320, 700), 2.0), ('desktop width', const Size(1280, 800), 1.0)]) {
    _phoneTest('environment editor and variable suggestions fit $label', size: size, (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final envs = await _seed(3);
      await ApiWorkspace.to.setActiveEnvironment(envs.first.id);
      await _open(tester, PageNames.apiEnvironments);
      expect(_key('env-value-0'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _open(tester, PageNames.apiRequest);
      await tester.enterText(_key('api-url'), '{{ba');
      await tester.pumpAndSettle();
      expect(_key('api-var-baseUrl'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.enterText(_key('api-url'), '{{nope}}/x');
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      await tester.ensureVisible(_key('api-more'));
      await tester.tap(_key('api-more'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  group('environment sheet of an open request', () {
    Future<List<ApiEnvironment>> openSheet(WidgetTester tester) async {
      final ws = ApiWorkspace.to;
      await ws.ensureLoaded();
      final envs = [
        for (final n in ['Production EU', 'production us', 'Staging', 'Müller (QA)']) ApiEnvironment(name: n, variables: [VariableEntry(key: 'baseUrl', value: 'https://${n.hashCode}.example.test')]),
      ];
      for (final e in envs) {
        await ws.saveEnvironment(e);
      }
      await ws.setActiveEnvironment(envs[2].id);
      await _open(tester, PageNames.apiRequest);
      await tester.enterText(_key('api-url'), '{{baseUrl}}/draft');
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      await tester.ensureVisible(_key('api-env-chip'));
      await tester.tap(_key('api-env-chip'));
      await tester.pumpAndSettle();
      return envs;
    }

    Finder row(ApiEnvironment e) => _key('api-env-pick-${e.id}');
    Future<void> search(WidgetTester tester, String q) async {
      await tester.enterText(_key('api-env-picker-search'), q);
      await tester.pump();
    }

    _phoneTest('filters by partial name in any case, explains no results and clears', (tester) async {
      final envs = await openSheet(tester);
      expect(find.text('No environment'), findsOneWidget);
      expect(_key('api-env-picker-search-clear'), findsNothing);
      for (final q in ['prod', 'PROD', 'duction', '  Production ']) {
        await search(tester, q);
        expect([for (final e in envs) row(e).evaluate().length], [1, 1, 0, 0], reason: q);
      }
      expect(find.text('No environment'), findsNothing);
      await search(tester, 'production u');
      expect([for (final e in envs) row(e).evaluate().length], [0, 1, 0, 0]);
      await search(tester, 'MÜLLER (');
      expect([for (final e in envs) row(e).evaluate().length], [0, 0, 0, 1]);
      await search(tester, 'baseUrl');
      expect(find.text('No matches'), findsOneWidget, reason: 'only names are searched');
      expect(find.textContaining('“baseUrl”'), findsOneWidget);
      await tester.tap(find.text('Clear search'));
      await tester.pumpAndSettle();
      expect([for (final e in envs) row(e).evaluate().length], [1, 1, 1, 1]);
      await search(tester, 'stag');
      await tester.tap(_key('api-env-picker-search-clear'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(_key('api-env-picker-search')).controller!.text, isEmpty);
      expect([for (final e in envs) row(e).evaluate().length], [1, 1, 1, 1]);
      expect(find.text('No environment'), findsOneWidget);
      expect(ApiWorkspace.to.activeEnvironment!.id, envs[2].id, reason: 'searching never switches');
    });

    _phoneTest('a filtered environment can be chosen; the draft follows and the next search starts empty', (tester) async {
      final envs = await openSheet(tester);
      final c = Get.find<RequestEditorController>();
      await search(tester, 'EU');
      await tester.tap(row(envs[0]));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(_key('api-env-picker-search'), findsNothing);
      expect(ApiWorkspace.to.activeEnvironment!.id, envs[0].id);
      expect(c.url.text, '{{baseUrl}}/draft');
      expect(c.plan.value!.preflight.resolvedUrl, '${envs[0].variables.single.value}/draft');
      await tester.tap(_key('api-env-chip'));
      await tester.pumpAndSettle();
      expect([for (final e in envs) row(e).evaluate().length], [1, 1, 1, 1]);
      expect(tester.widget<RadioGroup<String>>(find.byType(RadioGroup<String>)).groupValue, envs[0].id);
      await tester.tap(find.text('No environment').last);
      await tester.pumpAndSettle();
      expect(ApiWorkspace.to.activeEnvironment, isNull);
      expect(tester.takeException(), isNull);
    });

    _phoneTest('fits 320 px at 200% text with the keyboard open', size: const Size(320, 700), (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final envs = await openSheet(tester);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      await search(tester, 'stag');
      expect(row(envs[2]).hitTestable(), findsOneWidget);
      await search(tester, 'zzz');
      expect(find.text('No matches'), findsOneWidget);
      expect(tester.takeException(), isNull);
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  _phoneTest('history can be searched by path and cleared back to the full list', (tester) async {
    final store = ApiHistoryStore.to;
    await store.ensureLoaded();
    await store.record(HistoryEntry(name: 'List users', method: 'GET', url: 'https://a.example.test/v1/users', status: 200));
    await store.record(HistoryEntry(name: 'Create order', method: 'POST', url: 'https://a.example.test/v1/orders', status: 500));
    await _open(tester, PageNames.apiHistory);
    expect(find.text('List users'), findsOneWidget);
    expect(find.text('Create order'), findsOneWidget);
    await tester.enterText(_key('api-history-search'), 'v1/orders');
    await tester.pumpAndSettle();
    expect(find.text('Create order'), findsOneWidget);
    expect(find.text('List users'), findsNothing);
    await tester.enterText(_key('api-history-search'), 'nothing-like-this');
    await tester.pumpAndSettle();
    expect(find.text('No matching history'), findsOneWidget);
    await tester.tap(find.text('Clear search'));
    await tester.pumpAndSettle();
    expect(find.text('List users'), findsOneWidget);
    expect(find.text('Create order'), findsOneWidget);
  });

  test('a key saved with surrounding spaces still resolves', () {
    final r = VariableResolver(ResolutionContext.fromEntries(environment: [VariableEntry(key: 'host ', value: 'x')])).resolve('{{host}}');
    expect(r.text, 'x');
  });
}
