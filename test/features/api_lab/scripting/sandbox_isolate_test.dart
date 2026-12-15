import 'dart:async';
import 'dart:isolate';

import 'package:devfriend/features/api_lab/scripting/sandbox_engine.dart';
import 'package:devfriend/features/api_lab/scripting/script_api.dart';
import 'package:flutter_test/flutter_test.dart';

import 'script_harness.dart';

const String _catastrophic = r"/(a+)+$/.test('a'.repeat(40) + '!')";

void _spinRegex(SendPort ready) {
  ready.send('started');
  RegExp(r'(a+)+$').hasMatch('${'a' * 40}!');
  ready.send('finished');
}

void main() {
  group('runSandboxedScript', () {
    test('returns the same results as run() for normal scripts', () async {
      final scopes = ScriptScopes(environment: {'e': '1'}, local: {'l': 'x'});
      const src = '''
        pm.test("status", () => pm.response.to.have.status(200));
        pm.test("fails", () => pm.expect(1).to.equal(2));
        pm.environment.set("token", pm.response.json().token);
        pm.environment.unset("e");
        console.warn("hello", [1, { a: 2 }]);
      ''';
      final context = ctx(scopes: scopes, response: jsonResponse('{"token":"abc"}'));
      final direct = engine.run(src, ScriptStage.postResponse, context);
      final isolated = await runSandboxedScript(src, ScriptStage.postResponse, context);
      expect(isolated.outcome, direct.outcome);
      expect(isolated.outcome, ScriptOutcome.completed);
      expect([for (final t in isolated.tests) (t.name, t.status, t.message)], [for (final t in direct.tests) (t.name, t.status, t.message)]);
      expect([for (final l in isolated.console) (l.level, l.text)], [for (final l in direct.console) (l.level, l.text)]);
      expect(isolated.changes.environment, {'token': 'abc', 'e': null});
      expect(isolated.changes.environment, direct.changes.environment);
      expect(isolated.unsupportedApis, direct.unsupportedApis);
      expect(scopes.environment, {'e': '1'});
    });

    test('reports syntax, runtime, unsupported and timeout outcomes like run()', () async {
      final cases = {
        'let = ;': ScriptOutcome.syntaxError,
        'null.x': ScriptOutcome.runtimeError,
        'pm.sendRequest("x")': ScriptOutcome.unsupported,
        'while (true) {}': ScriptOutcome.timeout,
        '"x".repeat(1e9)': ScriptOutcome.resourceLimit,
      };
      for (final e in cases.entries) {
        final context = ctx(response: jsonResponse('{}'));
        const limits = ScriptLimits(timeout: Duration(milliseconds: 300));
        final direct = engine.run(e.key, ScriptStage.postResponse, context, limits: limits);
        final isolated = await runSandboxedScript(e.key, ScriptStage.postResponse, context, limits: limits);
        expect(isolated.outcome, e.value, reason: e.key);
        expect(isolated.outcome, direct.outcome, reason: e.key);
        expect(isolated.errorLine, direct.errorLine, reason: e.key);
        expect(isolated.unsupportedApis, direct.unsupportedApis, reason: e.key);
      }
    });

    test('a catastrophic regex is killed within timeout + kScriptKillGrace', () async {
      const limits = ScriptLimits(timeout: Duration(milliseconds: 300));
      final sw = Stopwatch()..start();
      final r = await runSandboxedScript('console.log("start"); $_catastrophic;', ScriptStage.postResponse, ctx(response: jsonResponse('{}')), limits: limits);
      sw.stop();
      expect(r.outcome, ScriptOutcome.timeout);
      expect(r.error, contains('stopped'));
      expect(sw.elapsed, lessThan(limits.timeout + kScriptKillGrace + const Duration(milliseconds: 700)));
      expect(sw.elapsed, greaterThanOrEqualTo(limits.timeout));
    });

    test('the default limits kill a catastrophic regex too', () async {
      final sw = Stopwatch()..start();
      final r = await runSandboxedScript(_catastrophic, ScriptStage.preRequest, ctx());
      expect(r.outcome, ScriptOutcome.timeout);
      expect(sw.elapsed, lessThan(const ScriptLimits().timeout + kScriptKillGrace + const Duration(milliseconds: 700)));
    });

    test('Isolate.kill really interrupts a backtracking regular expression', () async {
      final port = ReceivePort();
      final exit = ReceivePort();
      final messages = <Object?>[];
      final started = Completer<void>();
      port.listen((m) {
        messages.add(m);
        if (m == 'started' && !started.isCompleted) started.complete();
      });
      final iso = await Isolate.spawn(_spinRegex, port.sendPort, onExit: exit.sendPort);
      await started.future;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final sw = Stopwatch()..start();
      iso.kill(priority: Isolate.immediate);
      await exit.first.timeout(const Duration(seconds: 3));
      expect(sw.elapsed, lessThan(const Duration(seconds: 1)));
      expect(messages, ['started'], reason: 'the regex must not have finished');
      port.close();
    });

    test('never throws, even for hostile or huge input', () async {
      for (final src in ['', '{' * 10000, 'x' * (kMaxScriptSourceLength + 10), 'function f(){f()} f()', '\u0000￿']) {
        final r = await runSandboxedScript(src, ScriptStage.postResponse, ctx(response: jsonResponse('{}')));
        expect(r, isA<ScriptRunResult>());
      }
    });

    test('many runs in a row do not leak isolates or ports', () async {
      final results = await Future.wait([
        for (var i = 0; i < 20; i++) runSandboxedScript('pm.variables.set("i", $i)', ScriptStage.preRequest, ctx()),
      ]);
      for (var i = 0; i < 20; i++) {
        expect(results[i].outcome, ScriptOutcome.completed);
        expect(results[i].changes.local, {'i': '$i'});
      }
      // Timed-out runs are killed; subsequent runs still work normally.
      for (var i = 0; i < 3; i++) {
        final r = await runSandboxedScript('while(true){}', ScriptStage.preRequest, ctx(), limits: const ScriptLimits(timeout: Duration(milliseconds: 100)));
        expect(r.outcome, ScriptOutcome.timeout);
      }
      final ok = await runSandboxedScript('console.log(1 + 1)', ScriptStage.preRequest, ctx());
      expect(ok.console.single.text, '2');
    });
  });
}
