import 'dart:async';
import 'dart:convert';

import 'package:devfriend/features/api_lab/logic/runner.dart';
import 'package:flutter_test/flutter_test.dart';

RunnerStepResult ok(String id, {int? status = 200, int failed = 0, String? errorKind}) => RunnerStepResult(
  requestId: id,
  name: 'Req $id',
  method: 'GET',
  url: 'https://api.example.test/$id',
  status: errorKind == null ? status : null,
  durationMs: 5,
  passed: 1,
  failed: failed,
  errorKind: errorKind,
);

Future<RunnerSummary> collect(Stream<RunnerEvent> s, [List<RunnerEvent>? into]) async {
  RunnerSummary? summary;
  await for (final e in s) {
    into?.add(e);
    if (e.type == RunnerEventType.finished) summary = e.summary;
  }
  return summary!;
}

void main() {
  group('runnerOrder', () {
    // Collection root: r1, F1 (r2, F1a (r3), r4), r5, F2 (r6)
    final nodes = [
      const RunnerNode(id: 'r1', isFolder: false, order: 0),
      const RunnerNode(id: 'F1', isFolder: true, order: 1),
      const RunnerNode(id: 'r2', parentId: 'F1', isFolder: false, order: 0),
      const RunnerNode(id: 'F1a', parentId: 'F1', isFolder: true, order: 1),
      const RunnerNode(id: 'r3', parentId: 'F1a', isFolder: false, order: 0),
      const RunnerNode(id: 'r4', parentId: 'F1', isFolder: false, order: 2),
      const RunnerNode(id: 'r5', isFolder: false, order: 2),
      const RunnerNode(id: 'F2', isFolder: true, order: 3),
      const RunnerNode(id: 'r6', parentId: 'F2', isFolder: false, order: 0),
    ];

    test('folder requests before container requests, recursively, keeping relative order', () {
      expect(runnerOrder(collectionId: 'c', nodes: nodes), ['r3', 'r2', 'r4', 'r6', 'r1', 'r5']);
    });

    test('a single folder', () {
      expect(runnerOrder(collectionId: 'c', folderId: 'F1', nodes: nodes), ['r3', 'r2', 'r4']);
    });

    test('order field, not list position, decides', () {
      final shuffled = [...nodes.reversed];
      expect(runnerOrder(collectionId: 'c', nodes: shuffled), ['r3', 'r2', 'r4', 'r6', 'r1', 'r5']);
    });

    test('cyclic parent links do not loop forever', () {
      final bad = [
        const RunnerNode(id: 'A', parentId: 'B', isFolder: true),
        const RunnerNode(id: 'B', parentId: 'A', isFolder: true),
        const RunnerNode(id: 'r', parentId: 'A', isFolder: false),
      ];
      expect(runnerOrder(collectionId: 'c', folderId: 'A', nodes: bad), ['r']);
    });
  });

  group('Data files', () {
    test('CSV with quotes, escaped quotes, embedded newline and CRLF', () {
      const csv = 'name,comment,id\r\n"Smith, Ada","said ""hi""",1\r\nBob,"line1\nline2",2\r\n';
      final d = parseRunnerData(csv, fileName: 'data.csv');
      expect(d.format, 'csv');
      expect(d.columns, ['name', 'comment', 'id']);
      expect(d.rows.length, 2);
      expect(d.rows[0], {'name': 'Smith, Ada', 'comment': 'said "hi"', 'id': '1'});
      expect(d.rows[1]['comment'], 'line1\nline2');
      expect(d.warnings, isEmpty);
    });

    test('ragged rows produce a warning; BOM and blank lines tolerated', () {
      final d = parseRunnerData('﻿a,b\n1\n\n2,3,4\n');
      expect(d.rows, [
        {'a': '1', 'b': ''},
        {'a': '2', 'b': '3'},
      ]);
      expect(d.warnings.single, contains('2 row(s)'));
    });

    test('unterminated quote is an error', () {
      expect(() => parseRunnerData('a,b\n"open,1\n'), throwsA(isA<RunnerDataException>()));
    });

    test('JSON array of objects, values stringified', () {
      final d = parseRunnerData(
        jsonEncode([
          {
            'user': 'ada',
            'n': 1,
            'flag': true,
            'obj': {'x': 1},
            'nil': null,
          },
          {'user': 'bob'},
        ]),
      );
      expect(d.format, 'json');
      expect(d.rows[0], {'user': 'ada', 'n': '1', 'flag': 'true', 'obj': '{"x":1}', 'nil': ''});
      expect(d.rows[1], {'user': 'bob'});
    });

    test('malformed JSON data is rejected with a user-facing message', () {
      expect(
        () => parseRunnerData('[{"a":1},'),
        throwsA(isA<RunnerDataException>().having((e) => e.message, 'message', contains('not valid JSON'))),
      );
      expect(
        () => parseRunnerData('{"a":1}'),
        throwsA(isA<RunnerDataException>().having((e) => e.message, 'message', contains('array'))),
      );
      expect(
        () => parseRunnerData('[1,2]'),
        throwsA(isA<RunnerDataException>().having((e) => e.message, 'message', contains('Row 1'))),
      );
      expect(() => parseRunnerData('   '), throwsA(isA<RunnerDataException>()));
    });

    test('row limit enforced', () {
      final big = StringBuffer('a\n');
      for (var i = 0; i < maxRunnerDataRows + 1; i++) {
        big.write('$i\n');
      }
      expect(() => parseRunnerData(big.toString()), throwsA(isA<RunnerDataException>()));
    });
  });

  group('runSequential', () {
    test('strictly sequential, iteration x requests, data row per iteration (last row repeats)', () async {
      final calls = <String>[];
      var inFlight = 0;
      Future<RunnerStepResult> step(String id, int it, Map<String, String> row, RunnerCancel c) async {
        inFlight++;
        expect(inFlight, 1, reason: 'never more than one request at a time');
        calls.add('$it:$id:${row['user']}');
        await Future<void>.delayed(const Duration(milliseconds: 2));
        inFlight--;
        return ok(id);
      }

      final events = <RunnerEvent>[];
      final s = await collect(
        runSequential(
          RunnerConfig(
            requestIds: ['a', 'b'],
            iterations: 3,
            data: [
              {'user': 'u1'},
              {'user': 'u2'},
            ],
          ),
          step,
        ),
        events,
      );
      expect(calls, ['0:a:u1', '0:b:u1', '1:a:u2', '1:b:u2', '2:a:u2', '2:b:u2']);
      expect(s.status, RunnerStatus.completed);
      expect(s.totals.requests, 6);
      expect(s.totals.passed, 6);
      expect(s.plannedRequests, 6);
      expect(s.results.map((r) => r.iteration), [0, 0, 1, 1, 2, 2]);
      expect(events.first.type, RunnerEventType.started);
      expect(events.last.type, RunnerEventType.finished);
      expect(events.where((e) => e.type == RunnerEventType.stepFinished).map((e) => e.index), [0, 1, 2, 3, 4, 5]);
      expect(events.every((e) => e.total == 6), isTrue);
    });

    test('iterations are clamped to 1-100 and delay to 0-60 s', () {
      expect(RunnerConfig(requestIds: const ['a'], iterations: 0).iterations, 1);
      expect(RunnerConfig(requestIds: const ['a'], iterations: 1000).iterations, 100);
      expect(
        RunnerConfig(requestIds: const ['a'], delay: const Duration(minutes: 5)).delay,
        const Duration(seconds: 60),
      );
    });

    test('stop on error vs continue', () async {
      Future<RunnerStepResult> step(String id, int it, Map<String, String> row, RunnerCancel c) async =>
          id == 'b' ? ok(id, errorKind: 'connect') : ok(id);

      final stop = await collect(runSequential(RunnerConfig(requestIds: ['a', 'b', 'c'], stopOnError: true), step));
      expect(stop.status, RunnerStatus.stopped);
      expect(stop.results.map((r) => r.requestId), ['a', 'b']);
      expect(stop.totals.errorRequests, 1);

      final cont = await collect(runSequential(RunnerConfig(requestIds: ['a', 'b', 'c']), step));
      expect(cont.status, RunnerStatus.completed);
      expect(cont.results.map((r) => r.requestId), ['a', 'b', 'c']);
    });

    test('failed assertion counts as error; HTTP 500 alone does not', () async {
      expect(ok('x', failed: 1).isError, isTrue);
      expect(ok('x', status: 500).isError, isFalse);
      expect(ok('x', errorKind: 'timeout').isError, isTrue);
    });

    test('step exceptions become error results, never success', () async {
      Future<RunnerStepResult> step(String id, int it, Map<String, String> row, RunnerCancel c) async =>
          throw StateError('boom');
      final s = await collect(runSequential(RunnerConfig(requestIds: ['a']), step));
      expect(s.results.single.isError, isTrue);
      expect(s.results.single.errorKind, 'unknown');
    });

    test('cancel during the delay stops future requests and cancels the in-flight one', () async {
      final cancel = RunnerCancel();
      final calls = <String>[];
      var inFlightCancelled = false;
      Future<RunnerStepResult> step(String id, int it, Map<String, String> row, RunnerCancel c) async {
        calls.add(id);
        if (id == 'b') {
          final done = Completer<RunnerStepResult>();
          void onC() {
            inFlightCancelled = true;
            done.complete(ok(id, errorKind: 'cancelled'));
          }

          c.onCancel(onC);
          final r = await done.future;
          c.removeOnCancel(onC);
          return r;
        }
        return ok(id);
      }

      final events = <RunnerEvent>[];
      final run = collect(
        runSequential(
          RunnerConfig(requestIds: ['a', 'b', 'c'], delay: const Duration(milliseconds: 30)),
          step,
          cancel: cancel,
        ),
        events,
      );
      // Wait until 'b' is in flight, then cancel.
      while (!calls.contains('b')) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      cancel.cancel();
      final s = await run;
      expect(inFlightCancelled, isTrue);
      expect(calls, ['a', 'b']);
      expect(s.status, RunnerStatus.cancelled);
      expect(s.results.last.errorKind, 'cancelled');

      // Cancel while waiting in the delay: no further request.
      final c2 = RunnerCancel();
      final calls2 = <String>[];
      final run2 = collect(
        runSequential(RunnerConfig(requestIds: ['a', 'b'], delay: const Duration(seconds: 30)), (id, it, row, c) async {
          calls2.add(id);
          return ok(id);
        }, cancel: c2),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final sw = Stopwatch()..start();
      c2.cancel();
      final s2 = await run2;
      expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
      expect(calls2, ['a']);
      expect(s2.status, RunnerStatus.cancelled);
    });

    test('results are bounded', () async {
      final ids = List.generate(maxRunnerResults + 20, (i) => 'r$i');
      final s = await collect(runSequential(RunnerConfig(requestIds: ids), (id, it, row, c) async => ok(id)));
      expect(s.results.length, maxRunnerResults);
      expect(s.droppedResults, 20);
      expect(s.totals.requests, maxRunnerResults + 20);
    });
  });

  group('Reports', () {
    final summary = RunnerSummary(
      status: RunnerStatus.completed,
      totals: const RunnerTotals(requests: 2, errorRequests: 1, passed: 1, failed: 1),
      results: [
        const RunnerStepResult(
          requestId: '1',
          name: 'List, users',
          method: 'GET',
          url: 'https://api.example.test/users?token=<redacted>',
          status: 200,
          durationMs: 12,
          passed: 1,
        ),
        const RunnerStepResult(
          requestId: '2',
          name: '=cmd',
          method: 'POST',
          url: 'https://api.example.test/users',
          iteration: 1,
          errorKind: 'timeout',
          error: 'Timed "out"',
          failed: 1,
        ),
      ],
      startedAt: DateTime.utc(2026, 1, 2, 3, 4, 5),
      finishedAt: DateTime.utc(2026, 1, 2, 3, 4, 6),
      plannedRequests: 2,
    );

    test('CSV escaping and formula neutralisation', () {
      final csv = runnerReportCsv(summary);
      final lines = csv.trim().split('\r\n');
      expect(
        lines.first,
        'iteration,request,method,url,status,duration_ms,passed,failed,errors,skipped,error_kind,error',
      );
      expect(lines[1], '1,"List, users",GET,https://api.example.test/users?token=<redacted>,200,12,1,0,0,0,,');
      expect(lines[2], contains("'=cmd"));
      expect(lines[2], contains('"Timed ""out"""'));
      expect(lines[2], startsWith('2,'));
    });

    test('JSON report round trips the summary and has no bodies', () {
      final j = jsonDecode(runnerReportJson(summary, name: 'Smoke run')) as Map<String, dynamic>;
      expect(j['format'], 'devfriend.runner-report');
      expect(j['name'], 'Smoke run');
      expect((j['results'] as List).length, 2);
      final back = RunnerSummary.fromJson(j);
      expect(back.status, RunnerStatus.completed);
      expect(back.totals.failed, 1);
      expect(back.results[1].errorKind, 'timeout');
      expect(back.startedAt, summary.startedAt);
      expect(jsonEncode(j).contains('body'), isFalse);
    });

    test('unknown persisted status reads as interrupted', () {
      final back = RunnerSummary.fromJson({'status': 'weird', 'startedAt': '2026-01-01T00:00:00Z'});
      expect(back.status, RunnerStatus.interrupted);
    });
  });
}
