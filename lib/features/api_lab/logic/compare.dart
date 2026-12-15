/// Response comparison (spec §9.7). Pure Dart; run large inputs through [compareResponsesAsync].
///
/// Semantics:
/// - Status and headers are compared separately from the body.
/// - Headers: names case-insensitive; repeated values compared as ordered lists.
/// - Both bodies valid JSON: structural diff. Object keys are compared independently of key order; arrays are
///   compared index by index (order preserved), extra trailing items are reported as added/removed.
///   Differences under an ignored path are listed in [CompareResult.ignoredChanges], never dropped silently.
/// - Otherwise, both bodies decodable text: line diff (Myers), optionally ignoring whitespace differences.
/// - Otherwise: binary comparison by size and SHA-256 only (no invented visual diff).
/// - Truncated or oversized inputs are reported in [CompareResult.limitations].
library;

import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'json_path.dart';

class CompareSide {
  CompareSide({
    required this.label,
    this.status,
    this.reason,
    this.headers = const [],
    Uint8List? body,
    int? totalBytes,
    this.truncated = false,
    this.contentType,
  }) : body = body ?? Uint8List(0),
       totalBytes = totalBytes ?? (body?.length ?? 0);

  final String label;
  final int? status;
  final String? reason;
  final List<MapEntry<String, String>> headers;

  /// Body bytes available for comparison (possibly a truncated preview).
  final Uint8List body;

  /// Full body size as received.
  final int totalBytes;

  /// [body] holds fewer bytes than [totalBytes].
  final bool truncated;
  final String? contentType;
}

enum ChangeKind { added, removed, changed, typeChanged }

class JsonChange {
  const JsonChange({required this.path, required this.kind, this.before, this.after});
  final String path;
  final ChangeKind kind;

  /// JSON-encoded (shortened) values; null when absent on that side.
  final String? before;
  final String? after;

  @override
  String toString() => '${kind.name} $path: ${before ?? '-'} -> ${after ?? '-'}';
}

class HeaderChange {
  const HeaderChange({required this.name, required this.kind, this.before = const [], this.after = const []});
  final String name;
  final ChangeKind kind;
  final List<String> before;
  final List<String> after;
}

enum DiffKind { same, added, removed }

class DiffLine {
  const DiffLine(this.kind, this.text, {this.aLine, this.bLine});
  final DiffKind kind;
  final String text;

  /// 1-based line numbers on each side (null when the line is absent on that side).
  final int? aLine;
  final int? bLine;
}

enum BodyCompareMode { empty, json, text, binary }

class CompareResult {
  CompareResult({
    required this.statusA,
    required this.statusB,
    this.reasonA,
    this.reasonB,
    required this.headerChanges,
    required this.mode,
    this.jsonChanges = const [],
    this.ignoredChanges = const [],
    this.lines = const [],
    this.addedLines = 0,
    this.removedLines = 0,
    required this.sizeA,
    required this.sizeB,
    this.sha256A,
    this.sha256B,
    required this.bodyEqual,
    this.lineDiffComputed = true,
    this.limitations = const [],
    this.notes = const [],
  });

  final int? statusA;
  final int? statusB;
  final String? reasonA;
  final String? reasonB;
  final List<HeaderChange> headerChanges;
  final BodyCompareMode mode;
  final List<JsonChange> jsonChanges;

  /// Differences that matched an ignored JSON path (shown separately, not hidden).
  final List<JsonChange> ignoredChanges;
  final List<DiffLine> lines;
  final int addedLines;
  final int removedLines;
  final int sizeA;
  final int sizeB;
  final String? sha256A;
  final String? sha256B;

  /// Body equal under the chosen mode and options (ignored paths / whitespace).
  final bool bodyEqual;

  /// False when the text diff was skipped because it exceeded the size guard.
  final bool lineDiffComputed;
  final List<String> limitations;
  final List<String> notes;

  bool get statusEqual => statusA == statusB;
  bool get headersEqual => headerChanges.isEmpty;
  bool get identical => statusEqual && headersEqual && bodyEqual;
}

/// Max lines per side for a line diff, and the max edit distance explored (memory/time guard).
const int maxDiffLines = 20000;
const int maxDiffEdits = 2000;
const int maxJsonChanges = 5000;

CompareResult compareResponses(
  CompareSide a,
  CompareSide b, {
  bool ignoreWhitespace = false,
  Set<String> ignoreJsonPaths = const {},
  bool ignoreHeaderOrder = true,
}) {
  final limitations = <String>[];
  final notes = <String>[];
  for (final s in [a, b]) {
    if (s.truncated || s.body.length < s.totalBytes) {
      limitations.add(
        '${s.label}: only the first ${s.body.length} of ${s.totalBytes} bytes are available; '
        'differences after that point are not shown.',
      );
    }
  }

  final headerChanges = _diffHeaders(a.headers, b.headers);
  if (!ignoreHeaderOrder) {
    final na = a.headers.map((h) => h.key.toLowerCase()).toList();
    final nb = b.headers.map((h) => h.key.toLowerCase()).toList();
    if (na.join('\n') != nb.join('\n') && headerChanges.isEmpty) notes.add('Header order differs.');
  }

  final shaA = sha256.convert(a.body).toString();
  final shaB = sha256.convert(b.body).toString();

  CompareResult build({
    required BodyCompareMode mode,
    required bool bodyEqual,
    List<JsonChange> jsonChanges = const [],
    List<JsonChange> ignored = const [],
    List<DiffLine> lines = const [],
    int added = 0,
    int removed = 0,
    bool lineDiffComputed = true,
  }) => CompareResult(
    statusA: a.status,
    statusB: b.status,
    reasonA: a.reason,
    reasonB: b.reason,
    headerChanges: headerChanges,
    mode: mode,
    jsonChanges: jsonChanges,
    ignoredChanges: ignored,
    lines: lines,
    addedLines: added,
    removedLines: removed,
    sizeA: a.totalBytes,
    sizeB: b.totalBytes,
    sha256A: shaA,
    sha256B: shaB,
    bodyEqual: bodyEqual,
    lineDiffComputed: lineDiffComputed,
    limitations: limitations,
    notes: notes,
  );

  if (a.body.isEmpty && b.body.isEmpty) {
    return build(mode: BodyCompareMode.empty, bodyEqual: a.totalBytes == b.totalBytes);
  }

  final ta = _decodeText(a.body);
  final tb = _decodeText(b.body);

  if (ta != null && tb != null) {
    final ja = _tryJson(ta);
    final jb = _tryJson(tb);
    if (ja.$1 && jb.$1) {
      final ignore = <List<JsonPathSegment>>[];
      for (final p in ignoreJsonPaths) {
        try {
          ignore.add(parseJsonPath(p));
        } on JsonPathFormatException catch (e) {
          limitations.add('Ignored path "$p" is invalid and was not applied: ${e.message}');
        }
      }
      final changes = <JsonChange>[];
      final ignored = <JsonChange>[];
      var capped = false;
      void emit(
        List<JsonPathSegment> path,
        ChangeKind kind,
        dynamic before,
        dynamic after,
        bool hasBefore,
        bool hasAfter,
      ) {
        final c = JsonChange(
          path: formatJsonPath(path),
          kind: kind,
          before: hasBefore ? _short(jsonEncode(before)) : null,
          after: hasAfter ? _short(jsonEncode(after)) : null,
        );
        if (ignore.any((ig) => _isUnder(path, ig))) {
          if (ignored.length < maxJsonChanges) ignored.add(c);
          return;
        }
        if (changes.length >= maxJsonChanges) {
          capped = true;
          return;
        }
        changes.add(c);
      }

      _diffJson(ja.$2, jb.$2, <JsonPathSegment>[], emit);
      if (capped) {
        limitations.add('More than $maxJsonChanges JSON differences; only the first $maxJsonChanges are listed.');
      }
      final truncated = limitations.isNotEmpty && (a.truncated || b.truncated);
      return build(
        mode: BodyCompareMode.json,
        bodyEqual: changes.isEmpty && !truncated,
        jsonChanges: changes,
        ignored: ignored,
      );
    }
    if (ja.$1 != jb.$1) notes.add('Only one side is valid JSON; compared as text.');
    return _textDiff(ta, tb, ignoreWhitespace, build, limitations);
  }

  // Binary.
  final equal = a.totalBytes == b.totalBytes && shaA == shaB && !a.truncated && !b.truncated;
  if (a.truncated || b.truncated) {
    limitations.add('SHA-256 covers only the stored bytes, not the full bodies.');
  }
  notes.add('Binary content is compared by size and SHA-256 only.');
  return build(mode: BodyCompareMode.binary, bodyEqual: equal);
}

/// [compareResponses] on a background isolate (large bodies must not freeze the UI).
Future<CompareResult> compareResponsesAsync(
  CompareSide a,
  CompareSide b, {
  bool ignoreWhitespace = false,
  Set<String> ignoreJsonPaths = const {},
  bool ignoreHeaderOrder = true,
}) => Isolate.run(
  () => compareResponses(
    a,
    b,
    ignoreWhitespace: ignoreWhitespace,
    ignoreJsonPaths: ignoreJsonPaths,
    ignoreHeaderOrder: ignoreHeaderOrder,
  ),
);

// ─────────────────────────────────────────────────────────────────────────────

List<HeaderChange> _diffHeaders(List<MapEntry<String, String>> a, List<MapEntry<String, String>> b) {
  Map<String, (String, List<String>)> group(List<MapEntry<String, String>> hs) {
    final m = <String, (String, List<String>)>{};
    for (final h in hs) {
      final k = h.key.toLowerCase();
      final cur = m[k];
      if (cur == null) {
        m[k] = (h.key, [h.value]);
      } else {
        cur.$2.add(h.value);
      }
    }
    return m;
  }

  final ga = group(a);
  final gb = group(b);
  final out = <HeaderChange>[];
  for (final e in ga.entries) {
    final other = gb[e.key];
    if (other == null) {
      out.add(HeaderChange(name: e.value.$1, kind: ChangeKind.removed, before: e.value.$2));
    } else if (e.value.$2.join('\u0000') != other.$2.join('\u0000')) {
      out.add(HeaderChange(name: e.value.$1, kind: ChangeKind.changed, before: e.value.$2, after: other.$2));
    }
  }
  for (final e in gb.entries) {
    if (!ga.containsKey(e.key)) out.add(HeaderChange(name: e.value.$1, kind: ChangeKind.added, after: e.value.$2));
  }
  return out;
}

String? _decodeText(Uint8List bytes) {
  if (bytes.isEmpty) return '';
  String s;
  try {
    s = utf8.decode(bytes);
  } on FormatException {
    return null;
  }
  var control = 0;
  for (final c in s.codeUnits) {
    if (c < 0x20 && c != 0x09 && c != 0x0A && c != 0x0D && c != 0x0C) control++;
  }
  return control > s.length / 100 ? null : s;
}

(bool, dynamic) _tryJson(String s) {
  final t = s.trim();
  if (t.isEmpty) return (false, null);
  try {
    return (true, jsonDecode(t));
  } on FormatException {
    return (false, null);
  }
}

bool _isUnder(List<JsonPathSegment> path, List<JsonPathSegment> prefix) {
  if (prefix.length > path.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    final p = prefix[i];
    final s = path[i];
    if (p.isIndex != s.isIndex) return false;
    if (p.isIndex ? p.index != s.index : p.key != s.key) return false;
  }
  return true;
}

typedef _Emit =
    void Function(
      List<JsonPathSegment> path,
      ChangeKind kind,
      dynamic before,
      dynamic after,
      bool hasBefore,
      bool hasAfter,
    );

String _kind(dynamic v) {
  final t = jsonTypeName(v);
  return t == 'integer' ? 'number' : t;
}

void _diffJson(dynamic a, dynamic b, List<JsonPathSegment> path, _Emit emit) {
  final ka = _kind(a);
  final kb = _kind(b);
  if (ka != kb) {
    emit(path, ChangeKind.typeChanged, a, b, true, true);
    return;
  }
  if (a is Map && b is Map) {
    for (final k in a.keys) {
      final p = [...path, JsonPathSegment.key(k.toString())];
      if (!b.containsKey(k)) {
        emit(p, ChangeKind.removed, a[k], null, true, false);
      } else {
        _diffJson(a[k], b[k], p, emit);
      }
    }
    for (final k in b.keys) {
      if (!a.containsKey(k)) {
        emit([...path, JsonPathSegment.key(k.toString())], ChangeKind.added, null, b[k], false, true);
      }
    }
    return;
  }
  if (a is List && b is List) {
    final n = a.length < b.length ? a.length : b.length;
    for (var i = 0; i < n; i++) {
      _diffJson(a[i], b[i], [...path, JsonPathSegment.index(i)], emit);
    }
    for (var i = n; i < a.length; i++) {
      emit([...path, JsonPathSegment.index(i)], ChangeKind.removed, a[i], null, true, false);
    }
    for (var i = n; i < b.length; i++) {
      emit([...path, JsonPathSegment.index(i)], ChangeKind.added, null, b[i], false, true);
    }
    return;
  }
  if (!jsonDeepEquals(a, b)) emit(path, ChangeKind.changed, a, b, true, true);
}

String _short(String s) => s.length <= 200 ? s : '${s.substring(0, 197)}...';

String _normWs(String s) => s.replaceAll(RegExp(r'\s+'), ' ').trim();

List<String> _splitLines(String s) {
  final lines = s.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  if (lines.length > 1 && lines.last.isEmpty) lines.removeLast();
  return lines;
}

CompareResult _textDiff(
  String ta,
  String tb,
  bool ignoreWhitespace,
  CompareResult Function({
    required BodyCompareMode mode,
    required bool bodyEqual,
    List<JsonChange> jsonChanges,
    List<JsonChange> ignored,
    List<DiffLine> lines,
    int added,
    int removed,
    bool lineDiffComputed,
  })
  build,
  List<String> limitations,
) {
  final la = _splitLines(ta);
  final lb = _splitLines(tb);
  final truncated = limitations.isNotEmpty;
  if (la.length > maxDiffLines || lb.length > maxDiffLines) {
    limitations.add(
      'Line diff skipped: more than $maxDiffLines lines on one side (${la.length} vs ${lb.length} lines).',
    );
    final equal = ignoreWhitespace ? _normWs(ta) == _normWs(tb) : ta == tb;
    return build(mode: BodyCompareMode.text, bodyEqual: equal && !truncated, lineDiffComputed: false);
  }
  // Intern lines (normalised for comparison when ignoring whitespace).
  final ids = <String, int>{};
  int id(String s) => ids.putIfAbsent(ignoreWhitespace ? _normWs(s) : s, () => ids.length);
  final ia = Int32List.fromList([for (final l in la) id(l)]);
  final ib = Int32List.fromList([for (final l in lb) id(l)]);
  final ops = myersDiff(ia, ib, maxEdits: maxDiffEdits);
  if (ops == null) {
    limitations.add('Line diff skipped: more than $maxDiffEdits changed lines.');
    return build(mode: BodyCompareMode.text, bodyEqual: false, lineDiffComputed: false);
  }
  final out = <DiffLine>[];
  var added = 0;
  var removed = 0;
  for (final op in ops) {
    switch (op.kind) {
      case DiffKind.same:
        out.add(DiffLine(DiffKind.same, lb[op.b!], aLine: op.a! + 1, bLine: op.b! + 1));
      case DiffKind.removed:
        removed++;
        out.add(DiffLine(DiffKind.removed, la[op.a!], aLine: op.a! + 1));
      case DiffKind.added:
        added++;
        out.add(DiffLine(DiffKind.added, lb[op.b!], bLine: op.b! + 1));
    }
  }
  return build(
    mode: BodyCompareMode.text,
    bodyEqual: added == 0 && removed == 0 && !truncated,
    lines: out,
    added: added,
    removed: removed,
  );
}

/// One edit-script operation over two sequences (0-based indices).
class DiffOp {
  const DiffOp(this.kind, {this.a, this.b});
  final DiffKind kind;
  final int? a;
  final int? b;
}

/// Myers O(ND) diff over integer sequences. Returns null when the edit distance exceeds [maxEdits]
/// (the caller reports a limitation instead of a wrong diff). Common prefix/suffix are trimmed first.
List<DiffOp>? myersDiff(List<int> a, List<int> b, {int maxEdits = maxDiffEdits}) {
  var pre = 0;
  while (pre < a.length && pre < b.length && a[pre] == b[pre]) {
    pre++;
  }
  var suf = 0;
  while (suf < a.length - pre && suf < b.length - pre && a[a.length - 1 - suf] == b[b.length - 1 - suf]) {
    suf++;
  }
  final n = a.length - pre - suf;
  final m = b.length - pre - suf;
  final head = [for (var i = 0; i < pre; i++) DiffOp(DiffKind.same, a: i, b: i)];
  final tail = [for (var i = 0; i < suf; i++) DiffOp(DiffKind.same, a: a.length - suf + i, b: b.length - suf + i)];
  if (n == 0 && m == 0) return [...head, ...tail];

  int av(int i) => a[pre + i];
  int bv(int i) => b[pre + i];

  final max = n + m;
  final off = max + 1;
  final v = Int32List(2 * max + 3);
  // trace[d] = V before step d, restricted to k in [-(d+1), d+1].
  final trace = <Int32List>[];
  var found = -1;
  for (var d = 0; d <= max; d++) {
    if (d > maxEdits) return null;
    trace.add(Int32List.fromList(v.sublist(off - d - 1, off + d + 2)));
    for (var k = -d; k <= d; k += 2) {
      int x;
      if (k == -d || (k != d && v[off + k - 1] < v[off + k + 1])) {
        x = v[off + k + 1];
      } else {
        x = v[off + k - 1] + 1;
      }
      var y = x - k;
      while (x < n && y < m && av(x) == bv(y)) {
        x++;
        y++;
      }
      v[off + k] = x;
      if (x >= n && y >= m) {
        found = d;
        break;
      }
    }
    if (found >= 0) break;
  }

  final rev = <DiffOp>[];
  var x = n;
  var y = m;
  for (var d = found; d >= 0; d--) {
    final t = trace[d];
    int tv(int k) => t[k + d + 1];
    final k = x - y;
    int prevK;
    if (k == -d || (k != d && tv(k - 1) < tv(k + 1))) {
      prevK = k + 1;
    } else {
      prevK = k - 1;
    }
    final prevX = d == 0 ? 0 : tv(prevK);
    final prevY = d == 0 ? 0 : prevX - prevK;
    while (x > prevX && y > prevY) {
      rev.add(DiffOp(DiffKind.same, a: pre + x - 1, b: pre + y - 1));
      x--;
      y--;
    }
    if (d > 0) {
      if (x == prevX) {
        rev.add(DiffOp(DiffKind.added, b: pre + prevY));
      } else {
        rev.add(DiffOp(DiffKind.removed, a: pre + prevX));
      }
    }
    x = prevX;
    y = prevY;
  }
  return [...head, ...rev.reversed, ...tail];
}
