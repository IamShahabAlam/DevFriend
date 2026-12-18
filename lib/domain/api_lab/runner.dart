/// Collection runner logic (spec §9.9): request ordering, data files, the strictly sequential execution
/// loop and redacted report export. Pure Dart; the actual send is injected as a [RunnerStep].
library;

import 'dart:async';
import 'dart:convert';

// ─────────────────────────────────────────────────────────────────────────────
// Ordering

/// A folder or request in a collection tree.
class RunnerNode {
  const RunnerNode({required this.id, this.parentId, required this.isFolder, this.order = 0});
  final String id;

  /// Folder id, or null for the collection root.
  final String? parentId;
  final bool isFolder;
  final double order;
}

/// Default runner order for a collection ([folderId] null) or a folder: the requests of sub-folders come
/// before the requests directly in the container, recursively, keeping relative [RunnerNode.order] within
/// each group. Cycles in malformed data are ignored (each folder is visited once).
List<String> runnerOrder({required String collectionId, String? folderId, required List<RunnerNode> nodes}) {
  final children = <String?, List<RunnerNode>>{};
  for (final n in nodes) {
    (children[n.parentId] ??= []).add(n);
  }
  for (final l in children.values) {
    l.sort((a, b) => a.order.compareTo(b.order));
  }
  final out = <String>[];
  final visited = <String?>{};
  void walk(String? container) {
    if (!visited.add(container)) return;
    final kids = children[container] ?? const [];
    for (final f in kids.where((k) => k.isFolder)) {
      walk(f.id);
    }
    for (final r in kids.where((k) => !k.isFolder)) {
      out.add(r.id);
    }
  }

  walk(folderId);
  return out;
}

// ─────────────────────────────────────────────────────────────────────────────
// Data files

class RunnerDataException implements Exception {
  RunnerDataException(this.message);
  final String message;
  @override
  String toString() => message;
}

class RunnerData {
  const RunnerData({required this.rows, this.columns = const [], this.warnings = const [], required this.format});
  final List<Map<String, String>> rows;
  final List<String> columns;
  final List<String> warnings;

  /// `csv` or `json`.
  final String format;
}

const int maxRunnerDataRows = 10000;
const int maxRunnerDataChars = 5 * 1024 * 1024;

/// Parses a CSV (RFC 4180, header row) or JSON (array of objects) data file. Format is detected from the
/// content (a leading `[` means JSON), with [fileName] as a hint only. Throws [RunnerDataException].
RunnerData parseRunnerData(String text, {String? fileName}) {
  if (text.length > maxRunnerDataChars) {
    throw RunnerDataException('The data file is larger than 5 MB. Split it into smaller files.');
  }
  var t = text;
  if (t.startsWith('﻿')) t = t.substring(1);
  final trimmed = t.trimLeft();
  if (trimmed.isEmpty) throw RunnerDataException('The data file is empty.');
  final looksJson =
      trimmed.startsWith('[') || trimmed.startsWith('{') || (fileName?.toLowerCase().endsWith('.json') ?? false);
  return looksJson ? _parseJsonData(trimmed) : _parseCsv(t);
}

RunnerData _parseJsonData(String t) {
  dynamic decoded;
  try {
    decoded = jsonDecode(t);
  } on FormatException catch (e) {
    throw RunnerDataException('The JSON data file is not valid JSON: ${e.message}');
  }
  if (decoded is! List) throw RunnerDataException('A JSON data file must be an array of objects.');
  if (decoded.length > maxRunnerDataRows) {
    throw RunnerDataException('The data file has more than $maxRunnerDataRows rows.');
  }
  final rows = <Map<String, String>>[];
  final cols = <String>{};
  for (var i = 0; i < decoded.length; i++) {
    final r = decoded[i];
    if (r is! Map) throw RunnerDataException('Row ${i + 1} is not an object.');
    final m = <String, String>{};
    r.forEach((k, v) {
      m[k.toString()] = v == null ? '' : (v is String ? v : (v is Map || v is List ? jsonEncode(v) : v.toString()));
    });
    cols.addAll(m.keys);
    rows.add(m);
  }
  return RunnerData(rows: rows, columns: cols.toList(), format: 'json');
}

RunnerData _parseCsv(String t) {
  final records = parseCsv(t);
  if (records.isEmpty) throw RunnerDataException('The CSV file is empty.');
  final header = records.first.map((h) => h.trim()).toList();
  if (header.every((h) => h.isEmpty)) throw RunnerDataException('The CSV header row is empty.');
  final dupes = <String>{};
  final seen = <String>{};
  for (final h in header) {
    if (!seen.add(h)) dupes.add(h);
  }
  final warnings = <String>[];
  if (dupes.isNotEmpty) warnings.add('Duplicate column names (${dupes.join(', ')}): the last value wins.');
  final rows = <Map<String, String>>[];
  var ragged = 0;
  for (var i = 1; i < records.length; i++) {
    final rec = records[i];
    if (rec.length == 1 && rec.first.isEmpty) continue; // blank line
    if (rec.length != header.length) ragged++;
    final m = <String, String>{};
    for (var c = 0; c < header.length; c++) {
      if (header[c].isEmpty) continue;
      m[header[c]] = c < rec.length ? rec[c] : '';
    }
    rows.add(m);
    if (rows.length > maxRunnerDataRows) {
      throw RunnerDataException('The data file has more than $maxRunnerDataRows rows.');
    }
  }
  if (ragged > 0) {
    warnings.add(
      '$ragged row(s) have a different number of fields than the header; missing fields are empty and extra fields are ignored.',
    );
  }
  if (rows.isEmpty) warnings.add('The CSV file has a header but no data rows.');
  return RunnerData(rows: rows, columns: header.where((h) => h.isNotEmpty).toList(), warnings: warnings, format: 'csv');
}

/// RFC 4180 CSV parser: quoted fields, `""` escapes, embedded newlines, CRLF/LF line endings.
/// Throws [RunnerDataException] for an unterminated quoted field.
List<List<String>> parseCsv(String text) {
  final out = <List<String>>[];
  var row = <String>[];
  final field = StringBuffer();
  var inQuotes = false;
  var i = 0;
  var fieldStarted = false;
  while (i < text.length) {
    final c = text[i];
    if (inQuotes) {
      if (c == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          field.write('"');
          i += 2;
          continue;
        }
        inQuotes = false;
        i++;
        continue;
      }
      field.write(c);
      i++;
      continue;
    }
    if (c == '"' && !fieldStarted) {
      inQuotes = true;
      fieldStarted = true;
      i++;
      continue;
    }
    if (c == ',') {
      row.add(field.toString());
      field.clear();
      fieldStarted = false;
      i++;
      continue;
    }
    if (c == '\r' || c == '\n') {
      row.add(field.toString());
      field.clear();
      fieldStarted = false;
      out.add(row);
      row = <String>[];
      i += (c == '\r' && i + 1 < text.length && text[i + 1] == '\n') ? 2 : 1;
      continue;
    }
    field.write(c);
    fieldStarted = true;
    i++;
  }
  if (inQuotes) throw RunnerDataException('The CSV file has an unterminated quoted field.');
  if (field.isNotEmpty || fieldStarted || row.isNotEmpty) {
    row.add(field.toString());
    out.add(row);
  }
  return out;
}

// ─────────────────────────────────────────────────────────────────────────────
// Execution

class RunnerConfig {
  RunnerConfig({
    required this.requestIds,
    int iterations = 1,
    this.data = const [],
    Duration delay = Duration.zero,
    this.stopOnError = false,
  }) : iterations = iterations.clamp(1, 100),
       delay = delay < Duration.zero
           ? Duration.zero
           : (delay > const Duration(seconds: 60) ? const Duration(seconds: 60) : delay);

  final List<String> requestIds;

  /// 1-100.
  final int iterations;
  final List<Map<String, String>> data;

  /// Pause between consecutive requests, 0-60 s.
  final Duration delay;
  final bool stopOnError;

  int get total => iterations * requestIds.length;

  /// Data row for a 0-based iteration: row i, or the last row when there are fewer rows (Postman behavior).
  Map<String, String> rowFor(int iteration) {
    if (data.isEmpty) return const {};
    return iteration < data.length ? data[iteration] : data.last;
  }
}

/// Cooperative cancellation for a run; [onCancel] callbacks cancel the in-flight request.
class RunnerCancel {
  bool _cancelled = false;
  final List<void Function()> _callbacks = [];
  final Completer<void> _done = Completer<void>();

  bool get isCancelled => _cancelled;

  /// Completes when [cancel] is called (used to interrupt the delay between requests).
  Future<void> get whenCancelled => _done.future;

  void onCancel(void Function() callback) {
    if (_cancelled) {
      callback();
    } else {
      _callbacks.add(callback);
    }
  }

  void removeOnCancel(void Function() callback) => _callbacks.remove(callback);

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final c in List.of(_callbacks)) {
      try {
        c();
      } catch (_) {}
    }
    _callbacks.clear();
    if (!_done.isCompleted) _done.complete();
  }
}

class RunnerStepResult {
  const RunnerStepResult({
    required this.requestId,
    required this.name,
    required this.method,
    required this.url,
    this.iteration = 0,
    this.status,
    this.durationMs = 0,
    this.passed = 0,
    this.failed = 0,
    this.errors = 0,
    this.skipped = 0,
    this.errorKind,
    this.error,
  });

  final String requestId;
  final String name;
  final String method;

  /// Already redacted by the caller.
  final String url;

  /// 0-based iteration.
  final int iteration;
  final int? status;
  final int durationMs;
  final int passed;
  final int failed;
  final int errors;
  final int skipped;

  /// Transport error category name (null for an HTTP response).
  final String? errorKind;

  /// Redacted error message.
  final String? error;

  /// For stop-on-error: a transport error (or other failure with [error]/[errorKind]), or any failed or
  /// errored assertion/test. HTTP 4xx/5xx alone is not an error unless an assertion says so.
  bool get isError => errorKind != null || status == null || failed > 0 || errors > 0;

  RunnerStepResult withIteration(int i) => RunnerStepResult(
    requestId: requestId,
    name: name,
    method: method,
    url: url,
    iteration: i,
    status: status,
    durationMs: durationMs,
    passed: passed,
    failed: failed,
    errors: errors,
    skipped: skipped,
    errorKind: errorKind,
    error: error,
  );

  Map<String, dynamic> toJson() => {
    'requestId': requestId,
    'name': name,
    'method': method,
    'url': url,
    'iteration': iteration,
    'status': status,
    'durationMs': durationMs,
    'passed': passed,
    'failed': failed,
    'errors': errors,
    'skipped': skipped,
    if (errorKind != null) 'errorKind': errorKind,
    if (error != null) 'error': error,
  };

  factory RunnerStepResult.fromJson(Map<String, dynamic> m) => RunnerStepResult(
    requestId: m['requestId']?.toString() ?? '',
    name: m['name']?.toString() ?? '',
    method: m['method']?.toString() ?? '',
    url: m['url']?.toString() ?? '',
    iteration: (m['iteration'] as num?)?.toInt() ?? 0,
    status: (m['status'] as num?)?.toInt(),
    durationMs: (m['durationMs'] as num?)?.toInt() ?? 0,
    passed: (m['passed'] as num?)?.toInt() ?? 0,
    failed: (m['failed'] as num?)?.toInt() ?? 0,
    errors: (m['errors'] as num?)?.toInt() ?? 0,
    skipped: (m['skipped'] as num?)?.toInt() ?? 0,
    errorKind: m['errorKind']?.toString(),
    error: m['error']?.toString(),
  );
}

typedef RunnerStep =
    Future<RunnerStepResult> Function(
      String requestId,
      int iteration,
      Map<String, String> dataRow,
      RunnerCancel cancel,
    );

enum RunnerStatus { running, completed, cancelled, stopped, interrupted }

class RunnerTotals {
  const RunnerTotals({
    this.requests = 0,
    this.errorRequests = 0,
    this.passed = 0,
    this.failed = 0,
    this.errors = 0,
    this.skipped = 0,
    this.durationMs = 0,
  });
  final int requests;

  /// Requests with [RunnerStepResult.isError].
  final int errorRequests;
  final int passed;
  final int failed;
  final int errors;
  final int skipped;
  final int durationMs;

  RunnerTotals add(RunnerStepResult r) => RunnerTotals(
    requests: requests + 1,
    errorRequests: errorRequests + (r.isError ? 1 : 0),
    passed: passed + r.passed,
    failed: failed + r.failed,
    errors: errors + r.errors,
    skipped: skipped + r.skipped,
    durationMs: durationMs + r.durationMs,
  );

  Map<String, dynamic> toJson() => {
    'requests': requests,
    'errorRequests': errorRequests,
    'passed': passed,
    'failed': failed,
    'errors': errors,
    'skipped': skipped,
    'durationMs': durationMs,
  };

  factory RunnerTotals.fromJson(Map<String, dynamic> m) {
    int i(String k) => (m[k] as num?)?.toInt() ?? 0;
    return RunnerTotals(
      requests: i('requests'),
      errorRequests: i('errorRequests'),
      passed: i('passed'),
      failed: i('failed'),
      errors: i('errors'),
      skipped: i('skipped'),
      durationMs: i('durationMs'),
    );
  }
}

/// Max per-request results kept in a summary (persistence is bounded).
const int maxRunnerResults = 500;

class RunnerSummary {
  RunnerSummary({
    required this.status,
    required this.totals,
    required this.results,
    this.droppedResults = 0,
    required this.startedAt,
    this.finishedAt,
    this.plannedRequests = 0,
    this.iterations = 1,
  });

  final RunnerStatus status;
  final RunnerTotals totals;
  final List<RunnerStepResult> results;

  /// Results beyond [maxRunnerResults] that were counted in [totals] but not kept.
  final int droppedResults;
  final DateTime startedAt;
  final DateTime? finishedAt;
  final int plannedRequests;
  final int iterations;

  RunnerSummary copyWith({RunnerStatus? status, DateTime? finishedAt}) => RunnerSummary(
    status: status ?? this.status,
    totals: totals,
    results: results,
    droppedResults: droppedResults,
    startedAt: startedAt,
    finishedAt: finishedAt ?? this.finishedAt,
    plannedRequests: plannedRequests,
    iterations: iterations,
  );

  Map<String, dynamic> toJson() => {
    'status': status.name,
    'totals': totals.toJson(),
    'results': [for (final r in results.take(maxRunnerResults)) r.toJson()],
    'droppedResults': droppedResults + (results.length > maxRunnerResults ? results.length - maxRunnerResults : 0),
    'startedAt': startedAt.toUtc().toIso8601String(),
    if (finishedAt != null) 'finishedAt': finishedAt!.toUtc().toIso8601String(),
    'plannedRequests': plannedRequests,
    'iterations': iterations,
  };

  factory RunnerSummary.fromJson(Map<String, dynamic> m) => RunnerSummary(
    status: RunnerStatus.values.firstWhere((s) => s.name == m['status'], orElse: () => RunnerStatus.interrupted),
    totals: m['totals'] is Map
        ? RunnerTotals.fromJson(Map<String, dynamic>.from(m['totals'] as Map))
        : const RunnerTotals(),
    results: [
      for (final r in (m['results'] is List ? m['results'] as List : const []))
        if (r is Map) RunnerStepResult.fromJson(Map<String, dynamic>.from(r)),
    ],
    droppedResults: (m['droppedResults'] as num?)?.toInt() ?? 0,
    startedAt:
        DateTime.tryParse(m['startedAt']?.toString() ?? '')?.toUtc() ??
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    finishedAt: DateTime.tryParse(m['finishedAt']?.toString() ?? '')?.toUtc(),
    plannedRequests: (m['plannedRequests'] as num?)?.toInt() ?? 0,
    iterations: (m['iterations'] as num?)?.toInt() ?? 1,
  );
}

enum RunnerEventType { started, stepStarted, stepFinished, finished }

class RunnerEvent {
  const RunnerEvent(
    this.type, {
    required this.index,
    required this.total,
    this.iteration = 0,
    this.requestId,
    this.result,
    this.summary,
  });
  final RunnerEventType type;

  /// 0-based position of the current step in the run (number of completed steps for `finished`).
  final int index;
  final int total;
  final int iteration;
  final String? requestId;
  final RunnerStepResult? result;

  /// Set on [RunnerEventType.finished].
  final RunnerSummary? summary;
}

/// Runs [config] strictly sequentially (each step awaited before the next starts). Cancel stops future
/// requests and triggers the in-flight step's cancel callbacks; no rollback of external side effects.
/// Exceptions thrown by [step] are recorded as an error result, never as success.
Stream<RunnerEvent> runSequential(
  RunnerConfig config,
  RunnerStep step, {
  RunnerCancel? cancel,
  DateTime Function()? clock,
}) async* {
  final c = cancel ?? RunnerCancel();
  final now = clock ?? () => DateTime.now().toUtc();
  final startedAt = now();
  final total = config.total;
  var totals = const RunnerTotals();
  final results = <RunnerStepResult>[];
  var dropped = 0;
  var index = 0;
  var status = RunnerStatus.completed;

  yield RunnerEvent(RunnerEventType.started, index: 0, total: total);
  outer:
  for (var it = 0; it < config.iterations; it++) {
    final row = config.rowFor(it);
    for (final id in config.requestIds) {
      if (c.isCancelled) {
        status = RunnerStatus.cancelled;
        break outer;
      }
      if (index > 0 && config.delay > Duration.zero) {
        await Future.any<void>([Future<void>.delayed(config.delay), c.whenCancelled]);
        if (c.isCancelled) {
          status = RunnerStatus.cancelled;
          break outer;
        }
      }
      yield RunnerEvent(RunnerEventType.stepStarted, index: index, total: total, iteration: it, requestId: id);
      RunnerStepResult r;
      try {
        r = (await step(id, it, row, c)).withIteration(it);
      } catch (e) {
        r = RunnerStepResult(
          requestId: id,
          name: id,
          method: '',
          url: '',
          iteration: it,
          errorKind: 'unknown',
          error: 'Step failed: ${e.runtimeType}',
        );
      }
      totals = totals.add(r);
      if (results.length < maxRunnerResults) {
        results.add(r);
      } else {
        dropped++;
      }
      yield RunnerEvent(
        RunnerEventType.stepFinished,
        index: index,
        total: total,
        iteration: it,
        requestId: id,
        result: r,
      );
      index++;
      if (c.isCancelled) {
        status = RunnerStatus.cancelled;
        break outer;
      }
      if (config.stopOnError && r.isError) {
        status = RunnerStatus.stopped;
        break outer;
      }
    }
  }
  final summary = RunnerSummary(
    status: status,
    totals: totals,
    results: results,
    droppedResults: dropped,
    startedAt: startedAt,
    finishedAt: now(),
    plannedRequests: total,
    iterations: config.iterations,
  );
  yield RunnerEvent(RunnerEventType.finished, index: index, total: total, summary: summary);
}

// ─────────────────────────────────────────────────────────────────────────────
// Reports

/// Redacted JSON report: metadata, totals and per-request results. Never contains bodies or headers.
String runnerReportJson(RunnerSummary s, {String? name}) {
  final m = <String, dynamic>{'format': 'devfriend.runner-report', 'version': 1, 'name': ?name, ...s.toJson()};
  return const JsonEncoder.withIndent('  ').convert(m);
}

/// CSV report: one row per executed request.
String runnerReportCsv(RunnerSummary s) {
  final b = StringBuffer();
  const header = [
    'iteration',
    'request',
    'method',
    'url',
    'status',
    'duration_ms',
    'passed',
    'failed',
    'errors',
    'skipped',
    'error_kind',
    'error',
  ];
  b.write(header.join(','));
  b.write('\r\n');
  for (final r in s.results) {
    final cells = [
      '${r.iteration + 1}',
      r.name,
      r.method,
      r.url,
      r.status?.toString() ?? '',
      '${r.durationMs}',
      '${r.passed}',
      '${r.failed}',
      '${r.errors}',
      '${r.skipped}',
      r.errorKind ?? '',
      r.error ?? '',
    ];
    b.write(cells.map(csvEscape).join(','));
    b.write('\r\n');
  }
  return b.toString();
}

/// RFC 4180 field escaping; also neutralises spreadsheet formula injection (`=`, `+`, `-`, `@` prefixes).
String csvEscape(String v) {
  var s = v;
  if (s.isNotEmpty && const {'=', '+', '-', '@', '\t', '\r'}.contains(s[0]) && int.tryParse(s) == null) s = "'$s";
  if (s.contains(',') || s.contains('"') || s.contains('\n') || s.contains('\r')) {
    return '"${s.replaceAll('"', '""')}"';
  }
  return s;
}
