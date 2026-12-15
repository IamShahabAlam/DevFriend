import 'package:devfriend/features/api_lab/scripting/script_api.dart';
import 'package:flutter_test/flutter_test.dart';

import 'script_harness.dart';

/// (api reported, script using it).
const List<(String, String)> _cases = [
  ('require', 'const moment = require("moment"); moment();'),
  ('eval', 'eval("1 + 1")'),
  ('Function', 'const f = new Function("return 1"); f();'),
  ('Function', 'Function("return this")()'),
  ('setTimeout', 'setTimeout(() => console.log("later"), 10)'),
  ('setInterval', 'setInterval(function () {}, 1000)'),
  ('pm.sendRequest', 'pm.sendRequest("https://example.test", (err, res) => {})'),
  ('pm.execution.runRequest', 'pm.execution.runRequest("abc")'),
  ('pm.vault', 'pm.vault.get("key")'),
  ('postman.setNextRequest', 'postman.setNextRequest("Next")'),
  ('pm.execution.setNextRequest', 'pm.execution.setNextRequest(null)'),
  ('xml2Json', 'const j = xml2Json(pm.response.text());'),
  ('cheerio', 'const \$ = cheerio.load("<p></p>");'),
  ('CryptoJS', 'const h = CryptoJS.HmacSHA256("msg", "key").toString();'),
  ('CryptoJS', 'const enc = CryptoJS.enc.Base64.stringify(x);'),
  ('_', 'const same = _.isEqual({}, {});'),
  ('tv4', 'pm.test("schema", () => pm.expect(tv4.validate({}, {})).to.be.true);'),
  ('pm.require', 'const lib = pm.require("@team/lib");'),
  ('pm.visualizer', 'pm.visualizer.set("<p></p>")'),
  ('postman.setEnvironmentVariable', 'postman.setEnvironmentVariable("a", "b")'),
  ('responseBody', 'const body = JSON.parse(responseBody);'),
  ('tests', 'tests["legacy"] = responseCode.code === 200;'),
  ('globalThis', 'globalThis.x = 1'),
  ('Promise', 'new Promise(r => r(1))'),
  ('Buffer', 'Buffer.from("x").toString("base64")'),
];

void main() {
  group('every unsupported API is flagged statically', () {
    for (final (api, src) in _cases) {
      test('$api: $src', () {
        final a = engine.analyze(src);
        expect(a.parses, isTrue, reason: a.syntaxError);
        expect(a.unsupportedApis, contains(api));
        expect(a.supported, isFalse);
      });
    }
  });

  group('every unsupported API stops the script at runtime', () {
    for (final (api, src) in _cases) {
      test('$api: $src', () {
        final r = run('console.log("before");\n$src\nconsole.log("after");');
        expect(r.outcome, ScriptOutcome.unsupported, reason: r.error);
        expect(r.unsupportedApis, contains(api));
        expect(r.error, contains('not supported'));
        expect(r.errorLine, 2);
        expect(r.console.map((l) => l.text), ['before'], reason: 'nothing after the unsupported call may run');
      });
    }
  });

  test('unsupported APIs cannot be caught, aliased or reached dynamically', () {
    for (final src in [
      'try { require("x") } catch (e) { console.log("caught") }',
      'const r = require; console.log("aliased")',
      'const k = "send" + "Request"; pm[k]("x")',
      'const p = pm; p.sendRequest("x")',
      'const { sendRequest } = pm; sendRequest("x")',
      'const fns = [setTimeout]; console.log(fns.length)',
      'typeof setTimeout',
      'try { postman.anything } catch (e) { console.log("caught") }',
    ]) {
      final r = run(src);
      expect(r.outcome, ScriptOutcome.unsupported, reason: src);
      expect(r.console, isEmpty, reason: src);
    }
  });

  test('dynamic pm access is flagged as possibly mutating', () {
    expect(engine.analyze('const k = "set"; pm.environment[k]("a", 1)').mutatesVariables, isTrue);
  });

  group('analyzer', () {
    test('reports parse errors with the line', () {
      final a = engine.analyze('let a = 1;\nlet = = 2;');
      expect(a.parses, isFalse);
      expect(a.syntaxError, startsWith('Line 2:'));
      expect(a.supported, isFalse);
    });

    test('lists used pm APIs and whether variables are mutated', () {
      final a = engine.analyze('''
        pm.test("x", () => pm.expect(pm.response.json().a).to.equal(1));
        pm.environment.set("t", pm.response.json().token);
        console.log(pm.variables.get("v"));
      ''');
      expect(a.supported, isTrue);
      expect(a.usedApis, containsAll(['pm.test', 'pm.expect', 'pm.response.json', 'pm.environment.set', 'pm.variables.get', 'console.log']));
      expect(a.mutatesVariables, isTrue);
      expect(engine.analyze('pm.test("x", () => pm.response.to.have.status(200))').mutatesVariables, isFalse);
    });

    test('local declarations shadow unsupported global names only in their own scope', () {
      expect(engine.analyze('const data = pm.response.json(); const _ = data.items; console.log(_.length);').supported, isTrue);
      expect(engine.analyze('function f(require) { return require("x"); } f(() => 1);').supported, isTrue);
      expect(engine.analyze('[1, 2].map((_, i) => i);').supported, isTrue);
      final a = engine.analyze('[1, 2].map((_, i) => i); const same = _.isEqual(1, 1);');
      expect(a.unsupportedApis, ['_']);
      final b = engine.analyze('function f() { const CryptoJS = {}; return CryptoJS; } CryptoJS.MD5("x");');
      expect(b.unsupportedApis, ['CryptoJS']);
      final c = engine.analyze('{ let data = 1; } console.log(data);');
      expect(c.unsupportedApis, ['data']);
      final d = engine.analyze('try { x() } catch (tv4) { tv4.message } tv4.validate();');
      expect(d.unsupportedApis, ['tv4']);
      final e = engine.analyze('for (const _ of [1]) {} for (var tests = 0; tests < 1; tests++) {} console.log(tests)');
      expect(e.supported, isTrue);
    });

    test('analysis never executes the script', () {
      final a = engine.analyze('while (true) {}');
      expect(a.supported, isTrue);
    });

    test('oversized scripts are rejected without a crash', () {
      final big = 'let a = 1;\n' * 60000;
      expect(engine.analyze(big).parses, isFalse);
      expect(run(big).outcome, ScriptOutcome.resourceLimit);
    });
  });
}
