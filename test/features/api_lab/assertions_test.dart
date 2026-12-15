import 'dart:convert';
import 'dart:typed_data';

import 'package:devfriend/features/api_lab/logic/assertions.dart';
import 'package:devfriend/features/api_lab/logic/http_types.dart';
import 'package:devfriend/features/api_lab/logic/json_path.dart';
import 'package:devfriend/features/api_lab/logic/model.dart';
import 'package:flutter_test/flutter_test.dart';

ApiResponseData resp({
  int? status = 200,
  String body = '',
  List<MapEntry<String, String>> headers = const [],
  int ms = 120,
  TransportErrorKind? error,
  bool truncated = false,
}) => ApiResponseData(
  status: error == null ? status : null,
  reason: 'OK',
  headers: headers,
  bodyPreview: Uint8List.fromList(utf8.encode(body)),
  bodyBytes: body.length,
  previewTruncated: truncated,
  elapsed: Duration(milliseconds: ms),
  requestUrl: 'https://api.example.test/v1/users',
  errorKind: error,
  errorMessage: error == null ? null : 'failed',
);

AssertionResult one(AssertionDef d, ApiResponseData r) => evaluateAssertions([d], r).single;

void main() {
  group('JSON path', () {
    const doc = {
      'data': {
        'id': 7,
        'tags': ['a', 'b'],
        'weird key': {'x.y': true},
        'nothing': null,
      },
      'items': [
        {'name': 'first'},
        {'name': 'second'},
      ],
    };

    test('dot, bracket, quoted and index segments', () {
      expect(evalJsonPath(doc, r'$.data.id').value, 7);
      expect(evalJsonPath(doc, r'$.items[1].name').value, 'second');
      expect(evalJsonPath(doc, r"$['data']['weird key']['x.y']").value, true);
      expect(evalJsonPath(doc, r'$["data"].tags[0]').value, 'a');
      expect(evalJsonPath(doc, 'data.id').value, 7, reason: 'leading \$ is optional');
      expect(evalJsonPath(doc, r'$').value, doc);
    });

    test('null value is found, missing key is not', () {
      final n = evalJsonPath(doc, r'$.data.nothing');
      expect(n.found, isTrue);
      expect(n.value, isNull);
      final m = evalJsonPath(doc, r'$.data.missing.deeper');
      expect(m.found, isFalse);
      expect(m.isValidPath, isTrue);
      expect(m.missingAt, r'$.data.missing');
      expect(evalJsonPath(doc, r'$.items[5]').found, isFalse);
    });

    test('unsupported syntax is a parse error, never a guess', () {
      for (final p in [
        r'$.items[*]',
        r'$.items[-1]',
        r'$.items[0:2]',
        r'$..name',
        r'$.items[?(@.a)]',
        r"$['open",
        '',
      ]) {
        final r = evalJsonPath(doc, p);
        expect(r.isValidPath, isFalse, reason: p);
        expect(r.error, isNotEmpty);
      }
    });

    test('type names and deep equality', () {
      expect(jsonTypeName(1), 'integer');
      expect(jsonTypeName(1.5), 'number');
      expect(jsonTypeName('s'), 'string');
      expect(jsonTypeName(null), 'null');
      expect(jsonTypeName(<dynamic>[]), 'array');
      expect(jsonTypeName(<String, dynamic>{}), 'object');
      expect(jsonTypeMatches(3, 'number'), isTrue);
      expect(jsonTypeMatches(3.2, 'integer'), isFalse);
      expect(
        jsonDeepEquals(
          {
            'a': 1,
            'b': [1, 2],
          },
          {
            'b': [1, 2],
            'a': 1.0,
          },
        ),
        isTrue,
      );
      expect(jsonDeepEquals([1, 2], [2, 1]), isFalse);
    });

    test('formatJsonPath normalises segments', () {
      expect(formatJsonPath(parseJsonPath(r"$['data'].items[0]['a b']")), r"$.data.items[0]['a b']");
    });
  });

  group('Assertions', () {
    final json = resp(
      body: jsonEncode({
        'data': {'id': 7, 'name': 'Ada', 'active': true},
        'items': [1, 2, 3],
      }),
      headers: const [
        MapEntry('Content-Type', 'application/json'),
        MapEntry('Set-Cookie', 'a=1'),
        MapEntry('Set-Cookie', 'b=2'),
      ],
    );

    test('status equals and range', () {
      expect(
        one(AssertionDef(type: AssertionType.statusEquals, expected: '200'), json).status,
        AssertionOutcome.passed,
      );
      final f = one(AssertionDef(type: AssertionType.statusEquals, expected: '201'), json);
      expect(f.status, AssertionOutcome.failed);
      expect(f.message, contains('200'));
      expect(f.name, 'Status is 201');
      final range = AssertionDef(type: AssertionType.statusRange, expected: '200', expected2: '299');
      expect(one(range, json).status, AssertionOutcome.passed);
      expect(one(range, resp(status: 404)).status, AssertionOutcome.failed);
      expect(one(range, json).name, 'Status in 200-299');
      expect(one(AssertionDef(type: AssertionType.statusEquals, expected: 'abc'), json).status, AssertionOutcome.error);
      expect(
        one(AssertionDef(type: AssertionType.statusRange, expected: '300', expected2: '200'), json).status,
        AssertionOutcome.error,
      );
    });

    test('4xx/5xx are HTTP responses: status assertions are evaluated normally', () {
      expect(
        one(AssertionDef(type: AssertionType.statusEquals, expected: '500'), resp(status: 500)).status,
        AssertionOutcome.passed,
      );
    });

    test('response time threshold', () {
      final d = AssertionDef(type: AssertionType.responseTimeBelow, expected: '500');
      expect(one(d, resp(ms: 120)).status, AssertionOutcome.passed);
      expect(one(d, resp(ms: 900)).status, AssertionOutcome.failed);
      expect(one(d, resp()).name, 'Response time < 500 ms');
      expect(
        one(AssertionDef(type: AssertionType.responseTimeBelow, expected: '-1'), resp()).status,
        AssertionOutcome.error,
      );
    });

    test('header exists and equals (case-insensitive, repeated headers)', () {
      expect(
        one(AssertionDef(type: AssertionType.headerExists, target: 'content-type'), json).status,
        AssertionOutcome.passed,
      );
      expect(
        one(AssertionDef(type: AssertionType.headerExists, target: 'X-Missing'), json).status,
        AssertionOutcome.failed,
      );
      expect(
        one(AssertionDef(type: AssertionType.headerExists, target: 'Content-Type'), json).name,
        'Header Content-Type exists',
      );
      expect(
        one(
          AssertionDef(type: AssertionType.headerEquals, target: 'Content-Type', expected: 'application/json'),
          json,
        ).status,
        AssertionOutcome.passed,
      );
      expect(
        one(AssertionDef(type: AssertionType.headerEquals, target: 'set-cookie', expected: 'b=2'), json).status,
        AssertionOutcome.passed,
      );
      expect(
        one(AssertionDef(type: AssertionType.headerEquals, target: 'Content-Type', expected: 'text/html'), json).status,
        AssertionOutcome.failed,
      );
    });

    test('JSON path exists / equals / type', () {
      expect(
        one(AssertionDef(type: AssertionType.jsonPathExists, target: r'$.data.id'), json).status,
        AssertionOutcome.passed,
      );
      expect(
        one(AssertionDef(type: AssertionType.jsonPathExists, target: r'$.data.nope'), json).status,
        AssertionOutcome.failed,
      );
      final eq = AssertionDef(type: AssertionType.jsonPathEquals, target: r'$.data.id', expected: '7');
      expect(one(eq, json).status, AssertionOutcome.passed);
      expect(one(eq, json).name, r'JSON $.data.id equals 7');
      expect(
        one(AssertionDef(type: AssertionType.jsonPathEquals, target: r'$.data.id', expected: '"7"'), json).status,
        AssertionOutcome.failed,
        reason: 'string "7" is not number 7',
      );
      expect(
        one(AssertionDef(type: AssertionType.jsonPathEquals, target: r'$.data.name', expected: 'Ada'), json).status,
        AssertionOutcome.passed,
        reason: 'non-JSON expected compared as string',
      );
      expect(
        one(AssertionDef(type: AssertionType.jsonPathEquals, target: r'$.items', expected: '[1,2,3]'), json).status,
        AssertionOutcome.passed,
      );
      expect(
        one(AssertionDef(type: AssertionType.jsonPathEquals, target: r'$.data.active', expected: 'true'), json).status,
        AssertionOutcome.passed,
      );
      final ty = AssertionDef(type: AssertionType.jsonPathType, target: r'$.items', expected: 'array');
      expect(one(ty, json).status, AssertionOutcome.passed);
      expect(one(ty, json).name, r'JSON $.items is array');
      expect(
        one(AssertionDef(type: AssertionType.jsonPathType, target: r'$.data.id', expected: 'string'), json).status,
        AssertionOutcome.failed,
      );
      expect(
        one(AssertionDef(type: AssertionType.jsonPathType, target: r'$.data.id', expected: 'banana'), json).status,
        AssertionOutcome.error,
      );
      expect(
        one(AssertionDef(type: AssertionType.jsonPathExists, target: r'$.items[*]'), json).status,
        AssertionOutcome.error,
      );
    });

    test('malformed JSON gives a meaningful error, not a pass', () {
      final bad = resp(body: '{"data": ');
      final r = one(AssertionDef(type: AssertionType.jsonPathExists, target: r'$.data'), bad);
      expect(r.status, AssertionOutcome.error);
      expect(r.message, 'Response body is not valid JSON');
      final t = one(
        AssertionDef(type: AssertionType.jsonPathExists, target: r'$.data'),
        resp(body: '{"data": ', truncated: true),
      );
      expect(t.message, contains('truncated'));
    });

    test('body contains', () {
      expect(
        one(AssertionDef(type: AssertionType.bodyContains, expected: 'Ada'), json).status,
        AssertionOutcome.passed,
      );
      expect(one(AssertionDef(type: AssertionType.bodyContains, expected: 'ok'), json).name, 'Body contains "ok"');
      final miss = one(
        AssertionDef(type: AssertionType.bodyContains, expected: 'Grace'),
        resp(body: 'abc', truncated: true),
      );
      expect(miss.status, AssertionOutcome.failed);
      expect(miss.message, contains('truncated'));
      expect(one(AssertionDef(type: AssertionType.bodyContains, expected: ''), json).status, AssertionOutcome.error);
    });

    test('disabled assertions are skipped; transport errors are errors, never passes', () {
      final defs = [
        AssertionDef(type: AssertionType.statusEquals, expected: '200', enabled: false),
        AssertionDef(type: AssertionType.statusEquals, expected: '200'),
      ];
      final ok = evaluateAssertions(defs, json);
      expect(ok.map((r) => r.status), [AssertionOutcome.skipped, AssertionOutcome.passed]);
      final failed = evaluateAssertions(defs, resp(error: TransportErrorKind.timeout));
      expect(failed.map((r) => r.status), [AssertionOutcome.skipped, AssertionOutcome.error]);
      expect(failed[1].message, contains('No HTTP response'));
      expect(failed[1].message, contains('Timed out'));
      expect(failed[1].id, defs[1].id);
    });

    test('result JSON round trip', () {
      const r = AssertionResult('Status is 200', AssertionOutcome.failed, message: 'Status was 500', id: 'x');
      final back = AssertionResult.fromJson(r.toJson());
      expect(back.name, r.name);
      expect(back.status, r.status);
      expect(back.message, r.message);
      expect(back.id, 'x');
    });
  });
}
