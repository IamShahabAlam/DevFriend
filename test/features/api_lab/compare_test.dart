import 'dart:convert';
import 'dart:typed_data';

import 'package:devfriend/features/api_lab/logic/compare.dart';
import 'package:flutter_test/flutter_test.dart';

CompareSide side(
  String label,
  String body, {
  int status = 200,
  List<MapEntry<String, String>> headers = const [],
  int? total,
  bool truncated = false,
}) {
  final bytes = Uint8List.fromList(utf8.encode(body));
  return CompareSide(
    label: label,
    status: status,
    reason: 'OK',
    headers: headers,
    body: bytes,
    totalBytes: total ?? bytes.length,
    truncated: truncated,
  );
}

void main() {
  group('Status and headers', () {
    test('compared separately from the body', () {
      final r = compareResponses(
        side('A', 'same', status: 200, headers: const [MapEntry('Content-Type', 'text/plain'), MapEntry('X-Old', '1')]),
        side('B', 'same', status: 404, headers: const [MapEntry('content-type', 'text/html'), MapEntry('X-New', '2')]),
      );
      expect(r.statusEqual, isFalse);
      expect(r.bodyEqual, isTrue);
      expect(r.identical, isFalse);
      final byName = {for (final h in r.headerChanges) h.name.toLowerCase(): h};
      expect(byName['content-type']!.kind, ChangeKind.changed);
      expect(byName['content-type']!.before, ['text/plain']);
      expect(byName['content-type']!.after, ['text/html']);
      expect(byName['x-old']!.kind, ChangeKind.removed);
      expect(byName['x-new']!.kind, ChangeKind.added);
    });

    test('repeated headers compared as ordered lists; name case ignored', () {
      final a = side('A', '', headers: const [MapEntry('Set-Cookie', 'a=1'), MapEntry('Set-Cookie', 'b=2')]);
      final same = side('B', '', headers: const [MapEntry('set-cookie', 'a=1'), MapEntry('SET-COOKIE', 'b=2')]);
      final swapped = side('B', '', headers: const [MapEntry('Set-Cookie', 'b=2'), MapEntry('Set-Cookie', 'a=1')]);
      expect(compareResponses(a, same).headersEqual, isTrue);
      expect(compareResponses(a, swapped).headerChanges.single.kind, ChangeKind.changed);
    });

    test('header order only noted when not ignoring order', () {
      final a = side('A', '', headers: const [MapEntry('A', '1'), MapEntry('B', '2')]);
      final b = side('B', '', headers: const [MapEntry('B', '2'), MapEntry('A', '1')]);
      expect(compareResponses(a, b).notes, isEmpty);
      expect(compareResponses(a, b, ignoreHeaderOrder: false).notes, contains('Header order differs.'));
    });
  });

  group('JSON', () {
    test('object key order is ignored', () {
      final r = compareResponses(side('A', '{"a":1,"b":{"c":2,"d":3}}'), side('B', '{"b":{"d":3,"c":2},"a":1}'));
      expect(r.mode, BodyCompareMode.json);
      expect(r.bodyEqual, isTrue);
      expect(r.jsonChanges, isEmpty);
    });

    test('added, removed, changed and type changes with paths', () {
      final r = compareResponses(
        side('A', '{"user":{"id":1,"name":"Ada","age":36},"tags":["x"],"n":1}'),
        side('B', '{"user":{"id":2,"name":"Ada","email":"a@example.test"},"tags":"x","n":1.0}'),
      );
      expect(r.bodyEqual, isFalse);
      final byPath = {for (final c in r.jsonChanges) c.path: c};
      expect(byPath[r'$.user.id']!.kind, ChangeKind.changed);
      expect(byPath[r'$.user.id']!.before, '1');
      expect(byPath[r'$.user.id']!.after, '2');
      expect(byPath[r'$.user.age']!.kind, ChangeKind.removed);
      expect(byPath[r'$.user.age']!.after, isNull);
      expect(byPath[r'$.user.email']!.kind, ChangeKind.added);
      expect(byPath[r'$.tags']!.kind, ChangeKind.typeChanged);
      expect(byPath.containsKey(r'$.n'), isFalse, reason: '1 and 1.0 are the same JSON number');
    });

    test('arrays preserve order (index by index) and report trailing items', () {
      final reordered = compareResponses(side('A', '[1,2,3]'), side('B', '[3,2,1]'));
      expect(reordered.bodyEqual, isFalse);
      expect(reordered.jsonChanges.map((c) => c.path), [r'$[0]', r'$[2]']);
      final longer = compareResponses(side('A', '{"items":[{"id":1}]}'), side('B', '{"items":[{"id":1},{"id":2}]}'));
      expect(longer.jsonChanges.single.path, r'$.items[1]');
      expect(longer.jsonChanges.single.kind, ChangeKind.added);
      final shorter = compareResponses(side('A', '[1,2]'), side('B', '[1]'));
      expect(shorter.jsonChanges.single.kind, ChangeKind.removed);
    });

    test('ignored paths are listed separately, never silently dropped', () {
      final r = compareResponses(
        side('A', '{"id":1,"meta":{"requestId":"aaa","at":"t1"},"items":[{"ts":1}]}'),
        side('B', '{"id":1,"meta":{"requestId":"bbb","at":"t2"},"items":[{"ts":2}]}'),
        ignoreJsonPaths: {r'$.meta', r'$.items[0].ts'},
      );
      expect(r.bodyEqual, isTrue);
      expect(r.jsonChanges, isEmpty);
      expect(r.ignoredChanges.map((c) => c.path).toSet(), {r'$.meta.requestId', r'$.meta.at', r'$.items[0].ts'});
    });

    test('invalid ignore path is reported', () {
      final r = compareResponses(side('A', '{"a":1}'), side('B', '{"a":1}'), ignoreJsonPaths: {r'$.a[*]'});
      expect(r.limitations.single, contains('invalid'));
    });
  });

  group('Text', () {
    test('line diff with added/removed lines and line numbers', () {
      final r = compareResponses(side('A', 'one\ntwo\nthree\nfour'), side('B', 'one\n2\nthree\nfour\nfive'));
      expect(r.mode, BodyCompareMode.text);
      expect(r.bodyEqual, isFalse);
      expect(r.addedLines, 2);
      expect(r.removedLines, 1);
      final removed = r.lines.where((l) => l.kind == DiffKind.removed).single;
      expect(removed.text, 'two');
      expect(removed.aLine, 2);
      final added = r.lines.where((l) => l.kind == DiffKind.added).map((l) => l.text).toList();
      expect(added, ['2', 'five']);
      final same = r.lines.where((l) => l.kind == DiffKind.same).map((l) => l.text).toList();
      expect(same, ['one', 'three', 'four']);
    });

    test('ignore whitespace and CRLF normalisation', () {
      final a = side('A', 'hello   world\r\n  x\r\n');
      final b = side('B', 'hello world\nx\n');
      expect(compareResponses(a, b).bodyEqual, isFalse);
      expect(compareResponses(a, b, ignoreWhitespace: true).bodyEqual, isTrue);
    });

    test('only one side JSON is compared as text with a note', () {
      final r = compareResponses(side('A', '{"a":1}'), side('B', '<html></html>'));
      expect(r.mode, BodyCompareMode.text);
      expect(r.notes.join(), contains('Only one side'));
    });

    test('Myers diff produces a valid edit script for random-ish input', () {
      final a = [for (var i = 0; i < 300; i++) (i * 7) % 13];
      final b = [for (var i = 0; i < 280; i++) (i * 5) % 11];
      final ops = myersDiff(a, b)!;
      final ra = <int>[];
      final rb = <int>[];
      for (final op in ops) {
        if (op.kind != DiffKind.added) ra.add(a[op.a!]);
        if (op.kind != DiffKind.removed) rb.add(b[op.b!]);
        if (op.kind == DiffKind.same) expect(a[op.a!], b[op.b!]);
      }
      expect(ra, a);
      expect(rb, b);
    });

    test('too many changes is a reported limitation, not a wrong diff', () {
      final a = [for (var i = 0; i < 3000; i++) i];
      final b = [for (var i = 0; i < 3000; i++) i + 100000];
      expect(myersDiff(a, b, maxEdits: 100), isNull);
      final ta = List.generate(3000, (i) => 'a$i').join('\n');
      final tb = List.generate(3000, (i) => 'b$i').join('\n');
      final r = compareResponses(side('A', ta), side('B', tb));
      expect(r.lineDiffComputed, isFalse);
      expect(r.bodyEqual, isFalse);
      expect(r.limitations.join(), contains('Line diff skipped'));
    });
  });

  group('Binary and limits', () {
    test('binary compared by size and SHA-256', () {
      final a = CompareSide(label: 'A', status: 200, body: Uint8List.fromList([0, 1, 2, 3, 0, 0, 255, 254]));
      final b = CompareSide(label: 'B', status: 200, body: Uint8List.fromList([0, 1, 2, 3, 0, 0, 255, 254]));
      final c = CompareSide(label: 'C', status: 200, body: Uint8List.fromList([0, 1, 2, 3, 0, 0, 255, 253]));
      final same = compareResponses(a, b);
      expect(same.mode, BodyCompareMode.binary);
      expect(same.bodyEqual, isTrue);
      expect(same.sha256A, same.sha256B);
      final diff = compareResponses(a, c);
      expect(diff.bodyEqual, isFalse);
      expect(diff.sha256A, isNot(diff.sha256B));
      expect(diff.notes.join(), contains('size and SHA-256'));
    });

    test('truncated input is reported and never claimed equal', () {
      final r = compareResponses(
        side('A', 'abc', total: 5000000, truncated: true),
        side('B', 'abc', total: 5000000, truncated: true),
      );
      expect(r.limitations.length, 2);
      expect(r.limitations.first, contains('only the first 3 of 5000000 bytes'));
      expect(r.bodyEqual, isFalse);
    });

    test('both empty', () {
      final r = compareResponses(side('A', ''), side('B', ''));
      expect(r.mode, BodyCompareMode.empty);
      expect(r.identical, isTrue);
    });

    test('async variant matches', () async {
      final r = await compareResponsesAsync(side('A', '{"a":1}'), side('B', '{"a":2}'));
      expect(r.jsonChanges.single.path, r'$.a');
    });
  });
}
