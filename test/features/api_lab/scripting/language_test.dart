import 'package:devfriend/features/api_lab/scripting/script_api.dart';
import 'package:flutter_test/flutter_test.dart';

import 'script_harness.dart';

void main() {
  group('scoping', () {
    test('var is function scoped and hoisted', () {
      expect(out('console.log(x); var x = 1; if (true) { var x = 2; } console.log(x);'), 'undefined\n2');
      expect(out('function f() { if (true) { var y = 3; } return y; } console.log(f())'), '3');
    });

    test('let and const are block scoped', () {
      expect(out('let a = 1; { let a = 2; console.log(a); } console.log(a);'), '2\n1');
      expect(out('const a = 1; if (true) { const a = 5; console.log(a) } console.log(a)'), '5\n1');
    });

    test('temporal dead zone', () {
      expectRuntimeError('console.log(a); let a = 1;', "Cannot access 'a' before initialization");
      expectRuntimeError('{ b = 2; const b = 1; }', "Cannot access 'b' before initialization");
    });

    test('const cannot be reassigned', () {
      expectRuntimeError('const a = 1; a = 2;', 'Assignment to constant variable');
      expectRuntimeError('const a = 1; a++;', 'Assignment to constant variable');
      expectRuntimeError('const a = 1; a += 1;', 'Assignment to constant variable');
      expect(out('const o = {n: 1}; o.n = 2; console.log(o.n)'), '2');
    });

    test('undeclared variables are ReferenceErrors, typeof is safe', () {
      expectRuntimeError('console.log(nope)', 'nope is not defined');
      expect(js('typeof nope'), 'undefined');
    });

    test('sloppy implicit globals stay inside the script', () {
      expect(out('function f() { g = 42; } f(); console.log(g)'), '42');
    });

    test('closures capture variables, not values', () {
      expect(out('''
        function counter() { let n = 0; return { inc: () => ++n, get: () => n }; }
        const c = counter(); c.inc(); c.inc();
        const d = counter(); d.inc();
        console.log(c.get(), d.get());
      '''), '2 1');
    });

    test('let in for loops creates a binding per iteration; var does not', () {
      expect(out('const fs = []; for (let i = 0; i < 3; i++) fs.push(() => i); console.log(fs.map(f => f()).join(","))'), '0,1,2');
      expect(out('const fs = []; for (var i = 0; i < 3; i++) fs.push(() => i); console.log(fs.map(f => f()).join(","))'), '3,3,3');
      expect(out('const fs = []; for (const k of ["a","b"]) fs.push(() => k); console.log(fs.map(f => f()).join(","))'), 'a,b');
    });

    test('function declarations are hoisted', () {
      expect(out('console.log(sq(4)); function sq(x) { return x * x; }'), '16');
    });

    test('named function expressions can recurse, the name does not leak', () {
      expect(out('const f = function fact(n) { return n <= 1 ? 1 : n * fact(n - 1); }; console.log(f(5), typeof fact)'), '120 undefined');
    });

    test('this and arguments', () {
      expect(out('const o = { n: 3, get() { return this.n; } }; console.log(o.get())'), '3');
      expect(out('function f() { return arguments.length + ":" + arguments[1]; } console.log(f(1, "b", 3))'), '3:b');
      expect(out('const o = { n: 1, f() { return [1].map(() => this.n)[0]; } }; console.log(o.f())'), '1');
      expect(out('function f() { return this; } console.log(f.call(7), typeof f())'), '7 undefined');
    });

    test('new with script constructors and instanceof', () {
      expect(out('''
        function P(x) { this.x = x; }
        P.prototype.double = function () { return this.x * 2; };
        const p = new P(21);
        console.log(p.double(), p instanceof P, {} instanceof P, [] instanceof Array, p instanceof Object);
      '''), '42 true false true true');
    });

    test('default, rest parameters and spread arguments', () {
      expect(out('function f(a, b = a + 1, ...rest) { return [a, b, rest.length]; } console.log(f(1), f(1, 5, 6, 7))'), '[ 1, 2, 0 ] [ 1, 5, 2 ]');
      expect(js('Math.max(...[1, 9, 3])'), '9');
      expect(out('function f(a,b){return a+b} console.log(f.apply(null,[2,3]), f.bind(null,10)(5), f.length)'), '5 15 2');
    });
  });

  group('coercion and equality', () {
    test('strict equality', () {
      expect(js('[1 === 1, "1" === 1, null === undefined, NaN === NaN, 0 === -0]'), '[ true, false, false, false, true ]');
    });

    test('loose equality', () {
      expect(js('[1 == "1", 0 == "", null == undefined, null == 0, true == 1, "0" == false, [] == "", [1] == 1, NaN == NaN]'),
          '[ true, true, true, false, true, true, true, true, false ]');
      expect(js('[undefined == 0, ({}) == "[object Object]", "1e3" == 1000, " 12 " == 12]'), '[ false, true, true, true ]');
    });

    test('arithmetic coercion', () {
      expect(js('[1 + "2", "3" * "4", "10" / 4, "a" * 1, true + 1, null + 1, undefined + 1, [] + [], [1,2] + 3]'),
          "[ '12', 12, 2.5, NaN, 2, 1, NaN, '', '1,23' ]");
      expect(js('[+"", +" 42 ", +"0x1f", +"12px", -"3", +[], +[5], +{}]'), '[ 0, 42, 31, NaN, -3, 0, 5, NaN ]');
    });

    test('number formatting', () {
      expect(js('[0.1 + 0.2, 1 / 3, 1e21, 1e-7, 123456789012345680000, -0, 2 ** 53, 5 / 0, -5 / 0]'),
          '[ 0.30000000000000004, 0.3333333333333333, 1e+21, 1e-7, 123456789012345680000, -0, 9007199254740992, Infinity, -Infinity ]');
      expect(out('console.log(String(-0), (1e21).toString(), String(0.000001), String(1.5e-7))'), '0 1e+21 0.000001 1.5e-7');
    });

    test('modulo, exponent and bitwise operators', () {
      expect(js('[7 % 3, -7 % 3, 5.5 % 2, 2 ** 10, 2 ** -1, 5 & 3, 5 | 3, 5 ^ 3, ~5, 1 << 31, -16 >> 2, -16 >>> 28]'),
          '[ 1, -1, 1.5, 1024, 0.5, 1, 7, 6, -6, -2147483648, -4, 15 ]');
    });

    test('relational comparison of strings and mixed values', () {
      expect(js('["a" < "b", "B" < "a", "10" < "9", "10" < 9, null < 1, undefined < 1, NaN >= NaN]'),
          '[ true, true, true, false, true, false, false ]');
    });

    test('truthiness', () {
      expect(js('[!!"", !!"0", !!0, !!NaN, !![], !!{}, !!null, !!undefined, !!-1]'), '[ false, true, false, false, true, true, false, false, true ]');
    });

    test('typeof', () {
      expect(js('[typeof 1, typeof "s", typeof true, typeof undefined, typeof null, typeof {}, typeof [], typeof (() => 1), typeof /x/, typeof new Date(), typeof pm, typeof pm.test]'),
          "[ 'number', 'string', 'boolean', 'undefined', 'object', 'object', 'object', 'function', 'object', 'object', 'object', 'function' ]");
    });

    test('valueOf and toString are used for primitives', () {
      expect(js('({ valueOf() { return 41; } }) + 1'), '42');
      expect(js(r'`${{ toString() { return "custom"; } }}`'), 'custom');
      expect(js('String({})'), '[object Object]');
    });
  });

  group('strings and templates', () {
    test('template literals with nesting, expressions and escapes', () {
      expect(out(r'const n = 3; console.log(`n=${n}, twice=${n * 2}, nested=${`in${n}`}, esc=\${x} A \x42`)'), r'n=3, twice=6, nested=in3, esc=${x} A B');
      expect(out('console.log(`line1\nline2`.split("\\n").length)'), '2');
      expect(out(r'const o = {a: {b: [1, 2]}}; console.log(`${o.a.b[1]}${JSON.stringify({x: 1})}`)'), '2{"x":1}');
    });

    test('string escapes', () {
      expect(js(r'"tab\tq\"é\u{1F600}".length'), '9');
      expect(js(r"'it\'s'"), "it's");
    });

    test('getters on strings and arrays', () {
      expect(js('["hello".length, "hello"[1], "hi".at(-1), [1, 2, 3].length, [1,2,3][2], [1,2,3].at(-1)]'), "[ 5, 'e', 'i', 3, 3, 3 ]");
      expect(out('const a = [1, 2, 3]; a.length = 1; a[3] = 4; console.log(a.length, JSON.stringify(a))'), '4 [1,null,null,4]');
    });
  });

  group('destructuring and spread', () {
    test('object destructuring with renames, defaults, nesting and rest', () {
      expect(out('const { a, b: bee, c = 3, d: { e } , ...rest } = { a: 1, b: 2, d: { e: 5 }, x: 9, y: 8 }; console.log(a, bee, c, e, JSON.stringify(rest))'),
          '1 2 3 5 {"x":9,"y":8}');
    });

    test('array destructuring with holes, defaults and rest', () {
      expect(out('const [x, , y = 7, ...zs] = [1, 2, undefined, 4, 5]; console.log(x, y, zs)'), '1 7 [ 4, 5 ]');
      expect(out('let p = 1, q = 2; [p, q] = [q, p]; console.log(p, q)'), '2 1');
    });

    test('destructuring in parameters and for-of', () {
      expect(out('const f = ({ id, tags: [first] = [] }) => id + ":" + first; console.log(f({ id: 1, tags: ["t"] }), f({ id: 2 }))'), '1:t 2:undefined');
      expect(out('for (const [k, v] of Object.entries({ a: 1, b: 2 })) console.log(k + "=" + v)'), 'a=1\nb=2');
    });

    test('destructuring null throws TypeError', () {
      expectRuntimeError('const { a } = null;', "Cannot destructure 'null'");
    });

    test('spread in arrays, objects and strings', () {
      expect(out('const a = [1, 2]; const o = { x: 1, y: 2 }; console.log([...a, 3], JSON.stringify({ ...o, y: 3, z: 4 }), [..."héllo"].length)'),
          '[ 1, 2, 3 ] {"x":1,"y":3,"z":4} 5');
      expectRuntimeError('[...5]', 'is not iterable');
    });

    test('shorthand properties, methods and computed keys', () {
      expect(out('const k = "dyn"; const v = 1; const o = { v, [k + "1"]: 2, m() { return this.v; } }; console.log(JSON.stringify(o), o.m())'), '{"v":1,"dyn1":2} 1');
    });
  });

  group('optional chaining and nullish coalescing', () {
    test('optional member, index and call', () {
      expect(js('[({a: {b: 1}})?.a?.b, (null)?.a.b.c, undefined?.[0], ({}).f?.(), ({f: () => 2}).f?.()]'), '[ 1, undefined, undefined, undefined, 2 ]');
      expect(out('const r = { data: null }; console.log(r.data?.items?.length ?? 0)'), '0');
    });

    test('nullish coalescing keeps falsy non-null values', () {
      expect(js('[0 ?? 1, "" ?? "x", null ?? "d", undefined ?? "e", false || "f", 0 || null]'), "[ 0, '', 'd', 'e', 'f', null ]");
    });

    test('logical assignment', () {
      expect(out('let a = null; a ??= 5; let b = 0; b ||= 7; let c = 1; c &&= 9; console.log(a, b, c)'), '5 7 9');
    });

    test('reading through undefined without ?. is a TypeError', () {
      expectRuntimeError('const o = {}; o.a.b', "Cannot read properties of undefined (reading 'b')");
      expectRuntimeError('null.x', "Cannot read properties of null (reading 'x')");
      expectRuntimeError('undefined.x = 1', 'Cannot set properties of undefined');
      expectRuntimeError('const o = {}; o.f()', 'o.f is not a function');
    });
  });

  group('control flow', () {
    test('for, while, do-while', () {
      expect(out('let s = 0; for (let i = 1; i <= 10; i++) s += i; console.log(s)'), '55');
      expect(out('let i = 0; while (i < 5) i++; console.log(i)'), '5');
      expect(out('let i = 10; do { i++; } while (i < 5); console.log(i)'), '11');
      expect(out('let n = 0; for (;;) { if (++n > 3) break; } console.log(n)'), '4');
    });

    test('for-in over objects and arrays, for-of over strings', () {
      expect(out('const ks = []; for (const k in { b: 1, a: 2, 1: 0, 0: 0 }) ks.push(k); console.log(ks.join(","))'), '0,1,b,a');
      expect(out('const ks = []; for (const i in ["x", "y"]) ks.push(typeof i + i); console.log(ks.join(","))'), 'string0,string1');
      expect(out('let s = ""; for (const ch of "abc") s = ch + s; console.log(s)'), 'cba');
    });

    test('break and continue, including labels', () {
      expect(out('const r = []; for (let i = 0; i < 6; i++) { if (i % 2) continue; if (i > 3) break; r.push(i); } console.log(r)'), '[ 0, 2 ]');
      expect(out('''
        const r = [];
        outer: for (let i = 0; i < 3; i++) {
          for (let j = 0; j < 3; j++) {
            if (j === 1) continue outer;
            if (i === 2) break outer;
            r.push(i + "" + j);
          }
        }
        console.log(r.join(","));
      '''), '00,10');
      expect(out('let n = 0; while (true) { n++; if (n < 3) continue; break; } console.log(n)'), '3');
      expect(out('blk: { console.log("a"); break blk; }'), 'a');
    });

    test('switch with fall-through, default and strict matching', () {
      const src = '''
        function f(x) {
          let r = [];
          switch (x) {
            case 1: r.push("one");
            case 2: r.push("two"); break;
            case "3": r.push("three-string"); break;
            default: r.push("other");
            case 4: r.push("four");
          }
          return r.join("+");
        }
        console.log(f(1), f(2), f(3), f("3"), f(4), f(9));
      ''';
      expect(out(src), 'one+two two other+four three-string four other+four');
    });

    test('switch inside a loop: break leaves the switch, continue the loop', () {
      expect(out('const r = []; for (const x of [1,2,3]) { switch (x) { case 2: continue; default: r.push(x); break; } r.push("after" + x); } console.log(r.join(","))'),
          '1,after1,3,after3');
    });

    test('return from nested loops', () {
      expect(out('function f() { for (const a of [1,2]) { for (const b of [3,4]) { if (b === 4) return a * b; } } } console.log(f())'), '4');
    });
  });

  group('exceptions', () {
    test('try/catch/finally ordering', () {
      expect(out('''
        const log = [];
        try { log.push("try"); throw new Error("boom"); log.push("never"); }
        catch (e) { log.push("catch:" + e.message); }
        finally { log.push("finally"); }
        console.log(log.join(","));
      '''), 'try,catch:boom,finally');
    });

    test('finally runs on return and can override it', () {
      expect(out('function f() { try { return "try"; } finally { console.log("fin"); } } console.log(f())'), 'fin\ntry');
      expect(out('function f() { try { throw 1; } catch (e) { return "c"; } finally { return "f"; } } console.log(f())'), 'f');
    });

    test('throwing non-errors and rethrowing', () {
      expect(out('try { throw { code: 7 }; } catch ({ code }) { console.log(code); }'), '7');
      expect(out('try { try { throw "inner"; } finally { console.log("f1"); } } catch (e) { console.log("outer got " + e); }'), 'f1\nouter got inner');
      expect(out('try { throw 1 } catch { console.log("optional binding") }'), 'optional binding');
    });

    test('error types, name, message, instanceof', () {
      expect(out('try { null.x } catch (e) { console.log(e.name, e instanceof TypeError, e instanceof Error, e instanceof RangeError) }'), 'TypeError true true false');
      expect(out('const e = new RangeError("r"); console.log(String(e), e.message, e.name)'), 'RangeError: r r RangeError');
      expect(out('try { JSON.parse("{bad") } catch (e) { console.log(e.name) }'), 'SyntaxError');
    });

    test('uncaught errors report runtime error with the line', () {
      final r = run('const a = 1;\nconst b = 2;\nthrow new Error("line three");');
      expect(r.outcome, ScriptOutcome.runtimeError);
      expect(r.error, 'Error: line three');
      expect(r.errorLine, 3);
      final r2 = run('\n\nthrow {a: 1}');
      expect(r2.error, 'Uncaught { a: 1 }');
    });

    test('runtime TypeError line numbers point at the faulting line', () {
      final r = run('let x = {};\n\n\nx.y.z = 1;');
      expect(r.outcome, ScriptOutcome.runtimeError);
      expect(r.errorLine, 4);
    });
  });

  group('syntax errors', () {
    test('report the line number and do not execute anything', () {
      final r = run('console.log("ran");\nlet x = ;\n');
      expect(r.outcome, ScriptOutcome.syntaxError);
      expect(r.errorLine, 2);
      expect(r.error, startsWith('SyntaxError:'));
      expect(r.console, isEmpty);
    });

    test('unterminated constructs', () {
      expect(run('let s = "abc').outcome, ScriptOutcome.syntaxError);
      expect(run('let s = `abc').outcome, ScriptOutcome.syntaxError);
      expect(run('/* comment').outcome, ScriptOutcome.syntaxError);
      expect(run('function f() {').outcome, ScriptOutcome.syntaxError);
      final r = run('\n\nif (x {\n}');
      expect(r.outcome, ScriptOutcome.syntaxError);
      expect(r.errorLine, 3);
    });

    test('unsupported syntax is a syntax error with a clear message', () {
      for (final src in ['class A {}', 'async function f() {}', 'const f = async () => 1', 'function* g() {}', 'import x from "y"', 'const o = { get a() { return 1; } }', 'await x', 'with (a) {}', '10n']) {
        final r = run(src);
        expect(r.outcome, ScriptOutcome.syntaxError, reason: src);
        expect(r.error, isNotEmpty);
      }
    });

    test('invalid regex literal is a syntax error', () {
      final r = run('const r = /(/;');
      expect(r.outcome, ScriptOutcome.syntaxError);
    });

    test('automatic semicolon insertion', () {
      expect(out('let a = 1\nlet b = 2\nconsole.log(a + b)\n'), '3');
      expect(out('function f() {\n return\n 42\n}\nconsole.log(f())'), 'undefined');
      expect(out('let i = 0\ni\n++\ni\nconsole.log(i)'), '1');
    });

    test('deeply nested source is rejected, not a crash', () {
      final r = run('${'(' * 5000}1${')' * 5000}');
      expect(r.outcome, ScriptOutcome.syntaxError);
      final a = engine.analyze('${'[' * 5000}${']' * 5000}');
      expect(a.parses, isFalse);
    });
  });
}
