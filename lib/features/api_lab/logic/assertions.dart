/// Native assertion evaluation (spec §9.8): no JavaScript, evaluated after the response. Pure Dart.
library;

import 'dart:convert';

import 'http_types.dart';
import 'json_path.dart';
import 'model.dart';

enum AssertionOutcome { passed, failed, error, skipped }

class AssertionResult {
  const AssertionResult(this.name, this.status, {this.message, this.id});
  final String name;
  final AssertionOutcome status;
  final String? message;

  /// The [AssertionDef.id] this result belongs to.
  final String? id;

  Map<String, dynamic> toJson() => {
    'name': name,
    'status': status.name,
    if (message != null) 'message': message,
    if (id != null) 'id': id,
  };

  factory AssertionResult.fromJson(Map<String, dynamic> m) => AssertionResult(
    m['name']?.toString() ?? '',
    AssertionOutcome.values.firstWhere((o) => o.name == m['status'], orElse: () => AssertionOutcome.error),
    message: m['message']?.toString(),
    id: m['id']?.toString(),
  );
}

/// Readable default name of an assertion definition.
String assertionName(AssertionDef d) {
  final t = d.target.trim();
  final e = d.expected.trim();
  return switch (d.type) {
    AssertionType.statusEquals => 'Status is $e',
    AssertionType.statusRange => 'Status in $e-${d.expected2.trim()}',
    AssertionType.responseTimeBelow => 'Response time < $e ms',
    AssertionType.headerExists => 'Header $t exists',
    AssertionType.headerEquals => 'Header $t equals "$e"',
    AssertionType.jsonPathExists => 'JSON ${_normPath(t)} exists',
    AssertionType.jsonPathEquals => 'JSON ${_normPath(t)} equals $e',
    AssertionType.jsonPathType => 'JSON ${_normPath(t)} is $e',
    AssertionType.bodyContains => 'Body contains "$e"',
  };
}

String _normPath(String p) {
  if (p.isEmpty) return r'$';
  try {
    return formatJsonPath(parseJsonPath(p));
  } on JsonPathFormatException {
    return p;
  }
}

/// Evaluates [defs] against [response]. Disabled definitions are `skipped`; a transport failure makes
/// every enabled assertion an `error` ("No HTTP response"), never a pass.
List<AssertionResult> evaluateAssertions(List<AssertionDef> defs, ApiResponseData response) {
  final ctx = _Ctx(response);
  return [for (final d in defs) _eval(d, ctx)];
}

class _Ctx {
  _Ctx(this.r);
  final ApiResponseData r;
  String? _text;
  bool _jsonDone = false;
  dynamic _json;
  bool _jsonOk = false;

  String get text => _text ??= utf8.decode(r.bodyPreview, allowMalformed: true);

  /// Returns (ok, value).
  (bool, dynamic) get json {
    if (!_jsonDone) {
      _jsonDone = true;
      try {
        _json = jsonDecode(text);
        _jsonOk = true;
      } catch (_) {
        _jsonOk = false;
      }
    }
    return (_jsonOk, _json);
  }
}

AssertionResult _eval(AssertionDef d, _Ctx c) {
  final name = assertionName(d);
  AssertionResult res(AssertionOutcome o, [String? msg]) => AssertionResult(name, o, message: msg, id: d.id);
  if (!d.enabled) return res(AssertionOutcome.skipped, 'Disabled');
  final r = c.r;
  if (!r.isHttp) {
    return res(
      AssertionOutcome.error,
      'No HTTP response${r.errorKind != null ? ' (${transportErrorLabel(r.errorKind!)})' : ''}',
    );
  }
  final status = r.status!;
  switch (d.type) {
    case AssertionType.statusEquals:
      final e = int.tryParse(d.expected.trim());
      if (e == null) return res(AssertionOutcome.error, 'Expected status "${d.expected}" is not a number');
      return status == e ? res(AssertionOutcome.passed) : res(AssertionOutcome.failed, 'Status was $status');
    case AssertionType.statusRange:
      final lo = int.tryParse(d.expected.trim());
      final hi = int.tryParse(d.expected2.trim());
      if (lo == null || hi == null) return res(AssertionOutcome.error, 'Range bounds must be numbers');
      if (lo > hi) return res(AssertionOutcome.error, 'Range start is greater than range end');
      return status >= lo && status <= hi
          ? res(AssertionOutcome.passed)
          : res(AssertionOutcome.failed, 'Status was $status');
    case AssertionType.responseTimeBelow:
      final ms = int.tryParse(d.expected.trim());
      if (ms == null || ms < 0) {
        return res(AssertionOutcome.error, 'Threshold "${d.expected}" is not a valid number of milliseconds');
      }
      final took = r.elapsed.inMilliseconds;
      return took < ms ? res(AssertionOutcome.passed, 'Took $took ms') : res(AssertionOutcome.failed, 'Took $took ms');
    case AssertionType.headerExists:
      if (d.target.trim().isEmpty) return res(AssertionOutcome.error, 'Header name is empty');
      return r.header(d.target.trim()) != null
          ? res(AssertionOutcome.passed)
          : res(AssertionOutcome.failed, 'Header not present');
    case AssertionType.headerEquals:
      if (d.target.trim().isEmpty) return res(AssertionOutcome.error, 'Header name is empty');
      final values = r.headerAll(d.target.trim());
      if (values.isEmpty) return res(AssertionOutcome.failed, 'Header not present');
      return values.any((v) => v.trim() == d.expected.trim())
          ? res(AssertionOutcome.passed)
          : res(AssertionOutcome.failed, 'Value was "${values.join(', ')}"');
    case AssertionType.jsonPathExists:
    case AssertionType.jsonPathEquals:
    case AssertionType.jsonPathType:
      final (ok, root) = c.json;
      if (!ok) {
        return res(
          AssertionOutcome.error,
          r.previewTruncated
              ? 'Response body is not valid JSON (body preview was truncated)'
              : 'Response body is not valid JSON',
        );
      }
      final p = evalJsonPath(root, d.target.trim().isEmpty ? r'$' : d.target);
      if (!p.isValidPath) return res(AssertionOutcome.error, 'Invalid JSON path: ${p.error}');
      if (d.type == AssertionType.jsonPathExists) {
        return p.found ? res(AssertionOutcome.passed) : res(AssertionOutcome.failed, 'Not found at ${p.missingAt}');
      }
      if (!p.found) return res(AssertionOutcome.failed, 'Not found at ${p.missingAt}');
      if (d.type == AssertionType.jsonPathType) {
        const known = {'string', 'number', 'integer', 'int', 'boolean', 'bool', 'null', 'object', 'array'};
        if (!known.contains(d.expected.trim().toLowerCase())) {
          return res(
            AssertionOutcome.error,
            'Unknown type "${d.expected}" (use string, number, integer, boolean, null, object or array)',
          );
        }
        return jsonTypeMatches(p.value, d.expected)
            ? res(AssertionOutcome.passed)
            : res(AssertionOutcome.failed, 'Type was ${jsonTypeName(p.value)}');
      }
      dynamic expected;
      var literal = false;
      try {
        expected = jsonDecode(d.expected.trim());
        literal = true;
      } catch (_) {
        expected = d.expected;
      }
      final equal = literal ? jsonDeepEquals(p.value, expected) : (p.value is String && p.value == expected);
      return equal
          ? res(AssertionOutcome.passed)
          : res(AssertionOutcome.failed, 'Value was ${_short(jsonEncode(p.value))}');
    case AssertionType.bodyContains:
      if (d.expected.isEmpty) return res(AssertionOutcome.error, 'Text to find is empty');
      if (c.text.contains(d.expected)) return res(AssertionOutcome.passed);
      return res(
        AssertionOutcome.failed,
        r.previewTruncated
            ? 'Not found in the first ${r.bodyPreview.length} bytes (body preview was truncated)'
            : 'Not found',
      );
  }
}

String _short(String s) => s.length <= 120 ? s : '${s.substring(0, 117)}...';
