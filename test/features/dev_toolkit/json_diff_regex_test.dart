import 'dart:convert';
import 'dart:math';

import 'package:devfriend/features/dev_toolkit/logic/diff_tools.dart';
import 'package:devfriend/features/dev_toolkit/logic/json_tools.dart';
import 'package:devfriend/features/dev_toolkit/logic/regex_tools.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('JSON formatter & validator (KIT-01)', () {
    const sample = '{"service":"demo","version":2,"active":true,"price":19.90,"ratio":-1.5e-3,"tags":["a","b"],'
        '"owner":{"name":"Ada \\u00c9xample","email":"ada@example.test"},"empty":{},"list":[],"retries":null}';

    test('pretty and minify preserve parsed semantics', () {
      final pretty = JsonTools.formatSource(sample, JsonFormat.pretty2).output!;
      final minified = JsonTools.formatSource(pretty, JsonFormat.minify).output!;
      expect(jsonDecode(pretty), jsonDecode(sample));
      expect(jsonDecode(minified), jsonDecode(sample));
      expect(minified, sample, reason: 'minifying pretty output restores the compact source');
      expect(pretty.split('\n')[1], '  "service": "demo",');
      expect(JsonTools.formatSource(sample, JsonFormat.pretty4).output!.split('\n')[1], startsWith('    "'));
      expect(JsonTools.formatSource(sample, JsonFormat.tabs).output!.split('\n')[1], startsWith('\t"'));
    });

    test('number and string literals are re-emitted verbatim', () {
      const big = '{"id":12345678901234567890,"p":1.10,"s":"caf\\u00e9 \\"q\\""}';
      final out = JsonTools.formatSource(big, JsonFormat.pretty2).output!;
      expect(out, contains('12345678901234567890'));
      expect(out, contains('1.10'));
      expect(out, contains(r'"caf\u00e9 \"q\""'));
    });

    test('sort keys is optional and stable', () {
      final out = JsonTools.formatSource('{"b":1,"a":{"d":1,"c":2}}', JsonFormat.minify, sortKeys: true).output!;
      expect(out, '{"a":{"c":2,"d":1},"b":1}');
    });

    test('errors point to line and column and are never repaired', () {
      JsonError err(String s) => JsonTools.parse(s).error!;
      final trailing = err('{\n  "a": 1,\n}');
      expect((trailing.line, trailing.column), (3, 1));
      expect(trailing.message, contains('Trailing comma'));
      final colon = err('{"a" 1}');
      expect((colon.line, colon.column), (1, 6));
      expect(err("{'a': 1}").message, contains('double quotes'));
      expect(err('{"a": "x}').message, contains('Unterminated'));
      expect(err('[01]').message, contains('leading zeros'));
      expect(err('').message, contains('empty'));
      expect(err('{"a":1} x').message, contains('after the end'));
      expect(err('[1,]').message, contains('Trailing comma'));
      expect(err('{"a":tru}').message, contains('true'));
      expect(err('"tab\there"').message, contains('control character'));
      expect(JsonTools.parse('{"a":1,}').ok, isFalse);
      expect(JsonTools.excerpt('{"a" 1}', colon), '{"a" 1}\n     ^');
    });

    test('duplicate keys are kept and reported', () {
      final r = JsonTools.parse('{"a":1,"b":{"x":1,"x":2},"a":3}');
      expect(r.ok, isTrue);
      expect(r.duplicateKeys, [r'$.b.x', r'$.a']);
      expect(JsonTools.format(r.root!, JsonFormat.minify), '{"a":1,"b":{"x":1,"x":2},"a":3}');
    });

    test('stats, depth limit, unescape and paths', () {
      final r = JsonTools.parse(sample);
      expect(r.stats.objects, 3);
      expect(r.stats.arrays, 2);
      expect(JsonTools.parse('${'[' * 600}${']' * 600}').error!.message, contains('deeper'));
      expect(JsonTools.unescape(r'"é\n\"x\""'), 'é\n"x"');
      expect(JsonTools.childPath(r'$', 'odd key'), r'$["odd key"]');
      expect(JsonTools.childPath(r'$.a', 2), r'$.a[2]');
      expect(JsonTools.lineColumn('ab\ncd', 4), (2, 2));
    });
  });

  group('Text diff (KIT-11)', () {
    void expectReconstructs(String a, String b, {bool ws = false}) {
      final r = DiffTools.diff(a, b, ignoreWhitespace: ws);
      final rebuilt = DiffTools.apply(DiffTools.splitLines(a), r);
      if (ws) {
        expect(rebuilt.length, DiffTools.splitLines(b).length);
      } else {
        expect(rebuilt, DiffTools.splitLines(b));
      }
      expect(r.lines.where((l) => l.op != DiffOp.insert).length, DiffTools.splitLines(a).length);
    }

    test('edit script reconstructs the modified text', () {
      const a = 'version: 1\nname: DevFriend\nstatus: draft\nowner: ada@example.test\nretries: 3';
      const b = 'version: 2\nname: DevFriend\nstatus: ready\nowner:   ada@example.test\nretries: 3\ntimeout: 30';
      final r = DiffTools.diff(a, b);
      expect((r.added, r.removed, r.unchanged), (4, 3, 2));
      expectReconstructs(a, b);
      expectReconstructs('', 'x\ny');
      expectReconstructs('x\ny', '');
      expectReconstructs('same', 'same');
    });

    test('randomized edits always reconstruct', () {
      final rnd = Random(42);
      for (var round = 0; round < 40; round++) {
        final a = List.generate(rnd.nextInt(60), (_) => 'l${rnd.nextInt(8)}');
        final b = [...a];
        for (var e = 0; e < rnd.nextInt(12); e++) {
          if (b.isNotEmpty && rnd.nextBool()) {
            b.removeAt(rnd.nextInt(b.length));
          } else {
            b.insert(rnd.nextInt(b.length + 1), 'n${rnd.nextInt(8)}');
          }
        }
        expectReconstructs(a.join('\n'), b.join('\n'));
      }
    });

    test('whitespace toggle', () {
      const a = 'alpha  beta\n  gamma';
      const b = 'alpha beta\ngamma  ';
      expect(DiffTools.diff(a, b).identical, isFalse);
      final ws = DiffTools.diff(a, b, ignoreWhitespace: true);
      expect(ws.identical, isTrue);
      expect(ws.lines.first.text, 'alpha beta', reason: 'equal lines show the modified side');
      expectReconstructs(a, b, ws: true);
    });

    test('unified output has hunks with correct ranges', () {
      final r = DiffTools.diff('a\nb\nc', 'a\nB\nc');
      final u = DiffTools.unified(r, oldName: 'old.txt', newName: 'new.txt');
      expect(u, startsWith('--- old.txt\n+++ new.txt\n'));
      expect(u, contains('@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n'));
    });

    test('large edit distance is refused rather than exhausting memory', () {
      final a = List.generate(DiffTools.maxEditDistance + 10, (i) => 'a$i').join('\n');
      final b = List.generate(DiffTools.maxEditDistance + 10, (i) => 'b$i').join('\n');
      expect(() => DiffTools.diff(a, b), throwsA(isA<DiffTooLarge>()));
    });

    test('binary detection', () {
      expect(DiffTools.looksBinary([0x50, 0x4b, 0x03, 0x04, 0x00]), isTrue);
      expect(DiffTools.looksBinary([0xff, 0xfe, 0xfd]), isTrue);
      expect(DiffTools.looksBinary(utf8.encode('plain text é')), isFalse);
    });
  });

  group('Regex tester (KIT-09)', () {
    const flags = RegexFlags();

    test('captures, named groups and match count', () {
      final r = RegexTools.evaluate(r'(?<user>[\w.+-]+)@(?<domain>[\w-]+\.[\w.]+)', flags, 'ada@example.test, grace.h@example.org and dev@localhost');
      expect(r.syntaxError, isNull);
      expect(r.totalMatches, 2);
      expect(r.matches.first.text, 'ada@example.test');
      expect({for (final g in r.matches.first.groups) g.name: g.value}, {'1': 'ada', '2': 'example.test', 'user': 'ada', 'domain': 'example.test'});
      expect(r.matches[1].start, 18);
    });

    test('flags: global, ignore case, multiline, dotAll', () {
      expect(RegexTools.evaluate('a', const RegexFlags(global: false), 'aaa').totalMatches, 1);
      expect(RegexTools.evaluate('a', flags, 'AaA').totalMatches, 1);
      expect(RegexTools.evaluate('a', const RegexFlags(caseInsensitive: true), 'AaA').totalMatches, 3);
      expect(RegexTools.evaluate(r'^x', flags, 'x\nx').totalMatches, 1);
      expect(RegexTools.evaluate(r'^x', const RegexFlags(multiLine: true), 'x\nx').totalMatches, 2);
      expect(RegexTools.evaluate(r'a.b', flags, 'a\nb').totalMatches, 0);
      expect(RegexTools.evaluate(r'a.b', const RegexFlags(dotAll: true), 'a\nb').totalMatches, 1);
      expect(RegexFlags.fromLetters('gims').letters, 'gims');
    });

    test('replace preview supports ECMAScript substitutions', () {
      String rep(String p, String t, String with_, {RegexFlags f = flags}) => RegexTools.evaluate(p, f, t, replacement: with_).replaced!;
      expect(rep(r'(\w+)@(\w+)', 'ada@example', r'$2/$1'), 'example/ada');
      expect(rep(r'(?<u>\w+)@', 'ada@x', r'$<u> at '), 'ada at x');
      expect(rep('b', 'abc', r'[$&]'), 'a[b]c');
      expect(rep('b', 'abc', r'$$'), r'a$c');
      expect(rep('b', 'abc', r"$`|$'"), 'aa|cc');
      expect(rep('o', 'foo', '0', f: const RegexFlags(global: false)), 'f0o');
      expect(rep('x', 'abc', 'y'), 'abc');
    });

    test('syntax errors are reported', () {
      expect(RegexTools.evaluate('(', flags, 'x').syntaxError, isNotNull);
      expect(RegexTools.evaluate('[a-', flags, 'x').syntaxError, isNotNull);
    });

    test('isolate job returns results', () async {
      final job = await RegexJob.start(r'\d+', flags, 'a1b22c333');
      final r = await job.result;
      expect(r.matches.map((m) => m.text), ['1', '22', '333']);
    });

    test('catastrophic backtracking is stopped by the isolate timeout', () async {
      final sw = Stopwatch()..start();
      final job = await RegexJob.start(r'^(a+)+$', flags, '${'a' * 40}!', timeout: const Duration(milliseconds: 400));
      await expectLater(job.result, throwsA(isA<RegexTimeout>()));
      expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test('a running evaluation can be cancelled', () async {
      final job = await RegexJob.start(r'^(a+)+$', flags, '${'a' * 40}!', timeout: const Duration(seconds: 30));
      Future<void>.delayed(const Duration(milliseconds: 100), job.cancel);
      await expectLater(job.result, throwsA(isA<RegexCancelled>()));
    });
  });
}
