import 'package:devfriend/features/api_lab/scripting/sandbox_engine.dart';
import 'package:devfriend/features/api_lab/scripting/script_api.dart';
import 'package:flutter_test/flutter_test.dart';

import 'script_harness.dart';

void main() {
  group('time budget', () {
    test('while(true){} times out within the wall-clock limit', () {
      final sw = Stopwatch()..start();
      final r = run('while (true) {}', limits: const ScriptLimits(timeout: Duration(milliseconds: 300), maxSteps: 1 << 40));
      expect(r.outcome, ScriptOutcome.timeout);
      expect(sw.elapsed, lessThan(const Duration(seconds: 2)));
      expect(r.error, contains('time limit'));
    });

    test('step budget also stops runaway loops', () {
      final r = run('for (;;) {}', limits: const ScriptLimits(maxSteps: 100000));
      expect(r.outcome, ScriptOutcome.timeout);
      expect(r.error, contains('execution budget'));
    });

    test('timeouts cannot be caught and keep tests recorded so far', () {
      final r = run('''
        pm.test("before", () => pm.expect(1).to.equal(1));
        try { while (true) {} } catch (e) { console.log("caught"); }
        pm.test("after", () => {});
      ''', limits: const ScriptLimits(timeout: Duration(milliseconds: 200), maxSteps: 1 << 40));
      expect(r.outcome, ScriptOutcome.timeout);
      expect(r.console, isEmpty);
      expect(r.tests.map((t) => t.name), ['before']);
    });

    test('a loop inside pm.test marks that test as error and stops', () {
      final r = run('pm.test("spins", () => { for (;;) {} });', limits: const ScriptLimits(maxSteps: 50000));
      expect(r.outcome, ScriptOutcome.timeout);
      expect(r.tests.single.status, ScriptTestStatus.error);
    });

    test('long native work in sort/regex callbacks still counts steps', () {
      final r = run('const a = []; for (let i = 0; i < 2000; i++) a.push(2000 - i); while (true) a.slice().sort((x, y) => x - y);',
          limits: const ScriptLimits(timeout: Duration(milliseconds: 300), maxSteps: 1 << 40));
      expect(r.outcome, ScriptOutcome.timeout);
    });
  });

  group('call depth', () {
    test('deep recursion is a resource limit, never a crash', () {
      final r = run('function f(n) { return f(n + 1) + 1; } f(0);');
      expect(r.outcome, ScriptOutcome.resourceLimit);
      expect(r.error, contains('Maximum call stack size exceeded'));
      final r2 = run('const o = { valueOf() { return this + 1; } }; o + 1;');
      expect(r2.outcome, ScriptOutcome.resourceLimit);
    });

    test('mutual recursion through native callbacks is bounded too', () {
      final r = run('function f(n) { return [n].map(x => f(x + 1))[0]; } f(0);');
      expect(r.outcome, ScriptOutcome.resourceLimit);
      final r2 = run('function f() { return JSON.stringify({ toJSON: f }); } f();');
      expect(r2.outcome, ScriptOutcome.resourceLimit);
    });

    test('recursion within the limit works, try/catch cannot swallow the limit', () {
      expect(js('(function fib(n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); })(15)'), '610');
      expect(js('(function d(n) { return n === 0 ? 0 : 1 + d(n - 1); })(150)'), '150');
      final r = run('function f() { try { f(); } catch (e) { console.log("caught"); } } f();');
      expect(r.outcome, ScriptOutcome.resourceLimit);
      expect(r.console, isEmpty);
    });

    test('cyclic arrays join like JavaScript (cycles become empty strings)', () {
      expect(out(r'const a = [1]; a.push(a, 2); console.log(String(a), `${a}`, a.join("-"), [[a]].toString())'), '1,,2 1,,2 1--2 1,,2');
    });

    test('Dart stack overflow is still caught and reported as a resource limit', () {
      final r = run('function f(n) { return f(n + 1); } f(0);', limits: const ScriptLimits(maxCallDepth: 1 << 30));
      expect(r.outcome, ScriptOutcome.resourceLimit);
    });
  });

  group('memory budget', () {
    test('huge arrays are rejected before allocation', () {
      for (final src in [
        'new Array(1e9)',
        'const a = []; a.length = 4e9;',
        'const a = []; a[3e9] = 1;',
        'let a = [1]; while (true) a = a.concat(a);',
        'const a = []; while (true) a.push({ x: 1 });',
        'Array.from({ length: 1e9 })',
      ]) {
        final r = run(src);
        expect(r.outcome, ScriptOutcome.resourceLimit, reason: '$src: ${r.error}');
        expect(r.error, isNotEmpty);
      }
    });

    test('huge strings are rejected before allocation', () {
      for (final src in [
        '"x".repeat(1e9)',
        'let s = "x"; while (true) s += s;',
        '"a".padStart(1e9)',
        'let s = "abcdefgh"; for (let i = 0; i < 40; i++) s = s + s; ',
        'const parts = []; for (let i = 0; i < 300000; i++) parts.push("01234567890123456789"); parts.join("");',
        'JSON.stringify(new Array(5e6).fill("xxxxxxxxxx"))',
        'pm.variables.replaceIn("{{a}}")',
      ]) {
        final r = run(src, scopes: ScriptScopes(local: {'a': '{{b}}{{b}}{{b}}{{b}}', 'b': '{{c}}{{c}}{{c}}{{c}}', 'c': 'x' * 300000}));
        expect(r.outcome, ScriptOutcome.resourceLimit, reason: '$src: ${r.error}');
      }
    });

    test('memory limit cannot be caught', () {
      final r = run('try { "x".repeat(1e9) } catch (e) { console.log("caught") }');
      expect(r.outcome, ScriptOutcome.resourceLimit);
      expect(r.console, isEmpty);
    });

    test('oversized source is rejected', () {
      final r = run('//${'x' * (kMaxScriptSourceLength + 1)}');
      expect(r.outcome, ScriptOutcome.resourceLimit);
    });
  });

  group('output budget', () {
    test('console flood is capped by line count with a truncation marker', () {
      final r = run('for (let i = 0; i < 100000; i++) console.log("line " + i);');
      expect(r.outcome, ScriptOutcome.completed);
      expect(r.console.length, const ScriptLimits().maxConsoleLines + 1);
      expect(r.console.last.level, ScriptConsoleLevel.warn);
      expect(r.console.last.text, contains('truncated'));
      expect(r.console.last.text, contains('99800 more'));
    });

    test('console output is capped by characters', () {
      final r = run('const big = "y".repeat(100000); console.log(big); console.log(big);');
      expect(r.outcome, ScriptOutcome.completed);
      final total = r.console.fold<int>(0, (n, l) => n + l.text.length);
      expect(total, lessThan(const ScriptLimits().maxOutputChars + 200));
      expect(r.console.last.text, contains('truncated'));
    });

    test('huge objects are summarized, not fully rendered', () {
      final r = run('const a = []; for (let i = 0; i < 10000; i++) a.push({ i }); console.log(a);');
      expect(r.outcome, ScriptOutcome.completed);
      expect(r.console.single.text, endsWith('... 9900 more items ]'));
    });

    test('custom limits are honoured', () {
      final r = run('for (let i = 0; i < 10; i++) console.log(i);', limits: const ScriptLimits(maxConsoleLines: 3));
      expect(r.console.map((l) => l.text).take(3), ['0', '1', '2']);
      expect(r.console.length, 4);
    });
  });

  group('ordinary scripts stay well inside the default limits', () {
    String bigJson(int items) {
      final b = StringBuffer('{"items":[');
      for (var i = 0; i < items; i++) {
        if (i > 0) b.write(',');
        b.write('{"id":$i,"name":"item number $i","price":${i * 1.25},"active":${i.isEven},"tags":["a","b","c"],"meta":{"created":"2024-01-01T00:00:00Z","owner":"user$i"}}');
      }
      b.write(']}');
      return b.toString();
    }

    test('10k-iteration loops with string and object work', () {
      final r = run('''
        let s = 0; const out = [];
        for (let i = 0; i < 10000; i++) { s += i % 7; if (i % 100 === 0) out.push({ i, label: "row-" + i }); }
        const csv = out.map(o => o.i + "," + o.label).join("\\n");
        pm.variables.set("sum", s); pm.variables.set("csvLength", csv.length);
      ''');
      expect(r.outcome, ScriptOutcome.completed, reason: r.error);
      expect(r.changes.local['sum'], '29994');
      expect(r.elapsed, lessThan(const ScriptLimits().timeout));
    });

    test('parsing and walking a ~1 MB JSON response', () {
      final body = bigJson(7000);
      expect(body.length, greaterThan(1000000));
      final r = run('''
        const json = pm.response.json();
        let total = 0, active = 0;
        json.items.forEach(item => { total += item.price; if (item.active) active++; });
        const names = json.items.filter(i => i.id % 2 === 0).map(i => i.name.toUpperCase());
        pm.test("count", () => pm.expect(json.items).to.have.lengthOf(7000));
        pm.test("every item has an id", () => json.items.forEach(i => pm.expect(i).to.have.property("id")));
        pm.variables.set("summary", JSON.stringify({ total, active, names: names.length }));
        const again = JSON.parse(JSON.stringify(json));
        pm.expect(again.items.length).to.equal(7000);
      ''', response: jsonResponse(body));
      expect(r.outcome, ScriptOutcome.completed, reason: r.error);
      expect(r.tests.every((t) => t.status == ScriptTestStatus.passed), isTrue);
      expect(r.changes.local['summary'], '{"total":30620625,"active":3500,"names":3500}');
      expect(r.elapsed, lessThan(const ScriptLimits().timeout));
    });

    test('sorting 10k numbers with a comparator and building a lookup map', () {
      final r = run('''
        const a = [];
        for (let i = 0; i < 10000; i++) a.push((i * 7919) % 10007);
        a.sort((x, y) => x - y);
        const byKey = {};
        for (const v of a) byKey["k" + v] = v;
        pm.variables.set("first", a[0]); pm.variables.set("keys", Object.keys(byKey).length);
      ''');
      expect(r.outcome, ScriptOutcome.completed, reason: r.error);
      expect(r.changes.local, {'first': '0', 'keys': '10000'});
      expect(r.elapsed, lessThan(const ScriptLimits().timeout));
    });
  });
}
