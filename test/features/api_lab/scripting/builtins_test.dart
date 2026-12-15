import 'dart:math' as math;

import 'package:devfriend/features/api_lab/scripting/js_builtins.dart' show exactToFixed, exactToPrecision;
import 'package:devfriend/features/api_lab/scripting/script_api.dart';
import 'package:flutter_test/flutter_test.dart';

import 'script_harness.dart';

void main() {
  group('JSON', () {
    test('round trip preserves structure and key order', () {
      expect(out('''
        const src = { b: 1, a: [true, null, "x", 1.5, { "nested key": "v" }], "0": "zero", e: "\\u00e9\\n\\"" };
        const text = JSON.stringify(src);
        console.log(text);
        console.log(JSON.stringify(JSON.parse(text)) === text);
      '''), '{"0":"zero","b":1,"a":[true,null,"x",1.5,{"nested key":"v"}],"e":"é\\n\\""}\ntrue');
    });

    test('stringify edge cases', () {
      expect(js('JSON.stringify({ u: undefined, f() {}, n: NaN, i: -Infinity, d: new Date(0), arr: [undefined, () => 1] })'),
          '{"n":null,"i":null,"d":"1970-01-01T00:00:00.000Z","arr":[null,null]}');
      expect(js('[JSON.stringify(undefined), JSON.stringify("s"), JSON.stringify(null), JSON.stringify(1e21)]'), "[ undefined, '\"s\"', 'null', '1e+21' ]");
      expect(out('console.log(JSON.stringify({ a: [1, { b: 2 }] }, null, 2))'), '{\n  "a": [\n    1,\n    {\n      "b": 2\n    }\n  ]\n}');
      expect(js('JSON.stringify({ a: 1, b: 2, c: 3 }, ["a", "c"])'), '{"a":1,"c":3}');
      expect(js('JSON.stringify({ a: 1, b: "x" }, (k, v) => typeof v === "number" ? v * 10 : v)'), '{"a":10,"b":"x"}');
      expect(js('JSON.stringify({ toJSON() { return { replaced: true }; } })'), '{"replaced":true}');
      expect(js(r'JSON.stringify("\u0007\ud800")'), r'"\u0007\ud800"');
    });

    test('circular structures throw TypeError', () {
      expectRuntimeError('const o = {}; o.self = o; JSON.stringify(o);', 'Converting circular structure to JSON');
    });

    test('parse values, reviver, and errors', () {
      expect(js('JSON.parse(" [1, \\"2\\", {\\"a\\": null}] ")'), "[ 1, '2', { a: null } ]");
      expect(js('JSON.parse("{\\"a\\":1,\\"b\\":{\\"c\\":2}}", (k, v) => typeof v === "number" ? v + 1 : v)'), '{ a: 2, b: { c: 3 } }');
      expect(js('JSON.parse("12.5e1")'), '125');
      for (final bad in ['{bad', '', '[1,]', "{'a':1}", 'undefined', '{"a":1}x']) {
        final r = run('try { JSON.parse(${_q(bad)}); console.log("parsed") } catch (e) { console.log(e.name + "|" + (e.message.length > 0)) }');
        expect(r.console.single.text, 'SyntaxError|true', reason: bad);
      }
      expectRuntimeError('JSON.parse("{oops")', 'SyntaxError');
    });

    test('deeply nested JSON is a resource limit, never a crash', () {
      final r = run('JSON.parse("[".repeat(100000) + "]".repeat(100000))');
      expect(r.outcome, ScriptOutcome.resourceLimit);
      final r2 = run('let o = {}; for (let i = 0; i < 5000; i++) o = { o }; JSON.stringify(o);');
      expect(r2.outcome, ScriptOutcome.resourceLimit);
    });
  });

  group('regular expressions', () {
    test('literals, flags and properties', () {
      expect(js(r'[/a+/g.source, /a/gi.flags, /x/m.multiline, /x/.global, /x/s.dotAll]'), "[ 'a+', 'gi', true, false, true ]");
      expect(js(r'[/^\d{3}-\d{4}$/.test("555-1234"), /hello/i.test("HeLLo world"), /a.c/s.test("a\nc"), /^b/m.test("a\nb")]'), '[ true, true, true, true ]');
      expect(js(r'String(/a\/b/g)'), r'/a\/b/g');
    });

    test('exec with groups, named groups, index and lastIndex', () {
      expect(out(r'''
        const m = /(?<year>\d{4})-(\d{2})/.exec("on 2024-05-01");
        console.log(m[0], m[1], m[2], m.index, m.groups.year, m.length);
        const re = /o/g; const hits = []; let x;
        while ((x = re.exec("foo boo")) !== null) hits.push(x.index + "@" + re.lastIndex);
        console.log(hits.join(","));
      '''), '2024-05 2024 05 3 2024 3\n1@2,2@3,5@6,6@7');
    });

    test('string match, matchAll, search, replace, replaceAll, split', () {
      expect(js(r'"a1b22c333".match(/\d+/g)'), "[ '1', '22', '333' ]");
      expect(js(r'"a1b22".match(/(\d)(\d)?/).slice(0, 3)'), "[ '1', '1', undefined ]");
      expect(js(r'"abc".match(/x/)'), 'null');
      expect(js(r'[..."k1=v1;k2=v2".matchAll(/(\w+)=(\w+)/g)].map(m => m[2])'), "[ 'v1', 'v2' ]");
      expect(js(r'"hello".search(/l+/)'), '2');
      expect(js(r'"2024-05-01".replace(/(\d+)-(\d+)-(\d+)/, "$3/$2/$1")'), '01/05/2024');
      expect(js(r'"aaa".replace(/a/g, (m, i) => i)'), '012');
      expect(js(r'"a-b-c".replace("-", "+")'), 'a+b-c');
      expect(js(r'"a-b-c".replaceAll("-", "+")'), 'a+b+c');
      expect(js(r'"John Smith".replace(/(?<first>\w+) (?<last>\w+)/, "$<last>, $<first>")'), 'Smith, John');
      expect(js(r'"x".replace("x", "$&$&$$")'), r'xx$');
      expect(js(r'"a, b,c ,d".split(/\s*,\s*/)'), "[ 'a', 'b', 'c', 'd' ]");
      expect(js(r'"a1b2c".split(/(\d)/)'), "[ 'a', '1', 'b', '2', 'c' ]");
      expect(js(r'["".split(","), "abc".split(""), "a,b,c".split(",", 2), "abc".split()]'), "[ [ '' ], [ 'a', 'b', 'c' ], [ 'a', 'b' ], [ 'abc' ] ]");
      expectRuntimeError(r'"aXa".replaceAll(/a/, "b")', 'global RegExp');
    });

    test('RegExp constructor and invalid patterns', () {
      expect(js(r'new RegExp("^a\\d$", "i").test("A1")'), 'true');
      expect(js(r'RegExp("x+").source'), 'x+');
      expectRuntimeError('new RegExp("(")', 'Invalid regular expression');
      expectRuntimeError('new RegExp("a", "gz")', 'Invalid flags');
    });
  });

  group('strings', () {
    test('common methods', () {
      expect(js('["  pad ".trim(), "abc".toUpperCase(), "ABC".toLowerCase(), "abc".includes("b"), "abc".startsWith("ab"), "abc".endsWith("bc")]'),
          "[ 'pad', 'ABC', 'abc', true, true, true ]");
      expect(js('["abcdef".slice(1, -1), "abcdef".substring(4, 1), "abcdef".substr(-3, 2), "abc".indexOf("c"), "abcabc".lastIndexOf("a"), "abc".charAt(1), "abc".charCodeAt(0)]'),
          "[ 'bcde', 'bcd', 'de', 2, 3, 'b', 97 ]");
      expect(js('["5".padStart(3, "0"), "x".padEnd(3, "ab"), "ab".repeat(3), "a".concat("b", 1), String.fromCharCode(72, 105), "é".codePointAt(0)]'),
          "[ '005', 'xab', 'ababab', 'ab1', 'Hi', 233 ]");
      expect(js('["b".localeCompare("a"), "a".localeCompare("b"), "a".localeCompare("a")]'), '[ 1, -1, 0 ]');
    });

    test('encoding helpers', () {
      expect(js('[encodeURIComponent("a b&c=d/é"), decodeURIComponent("a%20b%26%C3%A9"), encodeURI("http://x/a b?q=1#h")]'),
          "[ 'a%20b%26c%3Dd%2F%C3%A9', 'a b&é', 'http://x/a%20b?q=1#h' ]");
      expect(js('[btoa("user:pass"), atob("dXNlcjpwYXNz")]'), "[ 'dXNlcjpwYXNz', 'user:pass' ]");
      expectRuntimeError('decodeURIComponent("%E0%A4%A")', 'URI malformed');
      expectRuntimeError('btoa("é€")', 'Latin1');
    });
  });

  group('numbers', () {
    test('toFixed', () {
      expect(js('[(1.005).toFixed(2), (1.45).toFixed(1), (2.5).toFixed(0), (0.5).toFixed(0), (-1.5).toFixed(0), (123.456).toFixed(1), (0).toFixed(2), (1e21).toFixed(2), (12).toFixed()]'),
          "[ '1.00', '1.4', '3', '1', '-2', '123.5', '0.00', '1e+21', '12' ]");
      expect(js('(0.1).toFixed(25)'), '0.1000000000000000055511151');
      expect(js('(1.5).toFixed(30)'), '1.500000000000000000000000000000');
      expectRuntimeError('(1).toFixed(101)', 'RangeError');
    });

    test('exact decimal formatting agrees with the platform formatter where both apply', () {
      final rnd = math.Random(7);
      for (var i = 0; i < 2000; i++) {
        final x = (rnd.nextDouble() - 0.5) * math.pow(10, rnd.nextInt(30) - 10);
        if (x.abs() >= 1e21) continue;
        final d = rnd.nextInt(21);
        expect(exactToFixed(x, d), x.toStringAsFixed(d), reason: '$x toFixed $d');
        final p = rnd.nextInt(21) + 1;
        expect(exactToPrecision(x, p), x.toStringAsPrecision(p), reason: '$x toPrecision $p');
      }
    });

    test('toPrecision, toString(radix), parse helpers', () {
      expect(js('[(123.456).toPrecision(4), (0.00012).toPrecision(2), (255).toString(16), (255).toString(2), (-7.5).toString(2), (0.5).toString(16)]'),
          "[ '123.5', '0.00012', 'ff', '11111111', '-111.1', '0.8' ]");
      expect(js('(1).toPrecision(25)'), '1.000000000000000000000000');
      expect(js('[parseInt("42px"), parseInt("0x1A"), parseInt("101", 2), parseInt("  -7.9"), parseInt("abc"), parseFloat("3.14abc"), parseFloat(".5"), parseFloat("-Infinityx")]'),
          '[ 42, 26, 5, -7, NaN, 3.14, 0.5, -Infinity ]');
      expect(js('[Number("12"), Number(""), Number("1,2"), Number(null), Number(undefined), Number(true), Number.isInteger(5.0), Number.isInteger("5"), Number.isNaN("x"), isNaN("x")]'),
          '[ 12, 0, NaN, 0, NaN, 1, true, false, false, true ]');
      expect(js('[Number.MAX_SAFE_INTEGER, Number.EPSILON > 0, (1234567.891).toLocaleString()]'), "[ 9007199254740991, true, '1,234,567.891' ]");
    });

    test('Math', () {
      expect(js('[Math.round(2.5), Math.round(-2.5), Math.round(-2.6), Math.floor(-1.1), Math.ceil(1.1), Math.trunc(-1.9), Math.abs(-3), Math.sign(-2), Math.max(), Math.min(1, "0"), Math.pow(2, 8), Math.sqrt(16), Math.hypot(3, 4)]'),
          '[ 3, -2, -3, -2, 2, -1, 3, -1, -Infinity, 0, 256, 4, 5 ]');
      expect(out('let ok = true; for (let i = 0; i < 1000; i++) { const r = Math.random(); if (r < 0 || r >= 1) ok = false; } console.log(ok)'), 'true');
    });
  });

  group('arrays', () {
    test('sort with and without comparator, stable', () {
      expect(js('[10, 9, 1, 100].sort()'), '[ 1, 10, 100, 9 ]');
      expect(js('[10, 9, 1, 100].sort((a, b) => a - b)'), '[ 1, 9, 10, 100 ]');
      expect(js('[3, undefined, 1].sort()'), '[ 1, 3, undefined ]');
      expect(js('[{n:"b",k:1},{n:"a",k:2},{n:"c",k:1},{n:"d",k:2}].sort((x, y) => x.k - y.k).map(x => x.n).join("")'), 'bcad');
      expect(js('["b", "a", "C"].sort((a, b) => a.localeCompare(b))'), "[ 'a', 'b', 'C' ]");
      expectRuntimeError('[1,2].sort("x")', 'comparison function');
    });

    test('iteration helpers', () {
      expect(js('[[1,2,3].map(x => x * 2), [1,2,3,4].filter(x => x % 2), [1,2,3].reduce((a, b) => a + b), [1,2,3].reduce((a, b) => a + b, 10), [[1],[2,[3]]].flat(), [1,2].flatMap(x => [x, x])]'),
          '[ [ 2, 4, 6 ], [ 1, 3 ], 6, 16, [ 1, 2, [ 3 ] ], [ 1, 1, 2, 2 ] ]');
      expect(js('[[1,2,3].find(x => x > 1), [1,2,3].findIndex(x => x > 5), [1,2,3].some(x => x > 2), [1,2,3].every(x => x > 0), [1,2,3].includes(2), [NaN].includes(NaN), [NaN].indexOf(NaN)]'),
          '[ 2, -1, true, true, true, true, -1 ]');
      expect(js('[[1,2,3,4].slice(1, -1), [1,2,3].concat([4], 5), [1,2,3].join("-"), [3,1,2].reverse(), Array.from("ab"), Array.from({length: 3}, (_, i) => i * i), Array.of(7), Array.isArray([])]'),
          "[ [ 2, 3 ], [ 1, 2, 3, 4, 5 ], '1-2-3', [ 2, 1, 3 ], [ 'a', 'b' ], [ 0, 1, 4 ], [ 7 ], true ]");
      expect(out('const a = [1,2,3,4,5]; const removed = a.splice(1, 2, "x"); console.log(a, removed); a.unshift(0); a.push(9); console.log(a.shift(), a.pop(), a.length)'),
          "[ 1, 'x', 4, 5 ] [ 2, 3 ]\n0 9 4");
      expectRuntimeError('[].reduce((a, b) => a)', 'Reduce of empty array');
    });

    test('Object helpers', () {
      expect(js('[Object.keys({a: 1, b: 2}), Object.values({a: 1}), Object.entries({a: 1}), Object.assign({a: 1}, {b: 2}, null), Object.fromEntries([["x", 1]])]'),
          "[ [ 'a', 'b' ], [ 1 ], [ [ 'a', 1 ] ], { a: 1, b: 2 }, { x: 1 } ]");
      expect(out('const o = Object.freeze({a: 1}); o.a = 2; o.b = 3; console.log(o.a, o.b, Object.isFrozen(o), ({a:1}).hasOwnProperty("a"), "a" in {a: 1}, "toString" in {})'),
          '1 undefined true true true true');
      expect(out('const o = {a: 1, b: 2}; delete o.a; console.log(JSON.stringify(o), Object.keys([5, 6]))'), "{\"b\":2} [ '0', '1' ]");
    });
  });

  group('Date', () {
    test('construction, ISO output and arithmetic', () {
      expect(js('new Date("2024-02-29T12:34:56.789Z").toISOString()'), '2024-02-29T12:34:56.789Z');
      expect(js('new Date(Date.UTC(2020, 0, 31)).getUTCDate()'), '31');
      expect(js('new Date(0).getTime()'), '0');
      expect(js('Date.parse("Tue, 15 Nov 1994 08:12:31 GMT")'), '784887151000');
      expect(js('isNaN(new Date("garbage").getTime())'), 'true');
      expect(out('const a = Date.now(); const d = new Date(); console.log(typeof a, Math.abs(d.getTime() - a) < 5000, new Date(2000, 0, 1).getFullYear())'), 'number true 2000');
      expect(js('new Date("2024-01-01T00:00:00Z") < new Date("2024-01-02T00:00:00Z")'), 'true');
      expectRuntimeError('new Date(NaN).toISOString()', 'Invalid time value');
    });
  });
}

String _q(String s) => '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';
