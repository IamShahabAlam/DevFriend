import 'dart:convert';
import 'dart:typed_data';

/// KIT-11 line diff using Myers' O(ND) algorithm, with optional whitespace-insensitive comparison.
/// The edit script is complete: applying it to the original reconstructs the modified text exactly
/// (tested), so nothing is hidden or invented.
enum DiffOp { equal, insert, delete }

class DiffLine {
  const DiffLine(this.op, this.text, {this.oldNo, this.newNo});
  final DiffOp op;
  final String text; // for equal lines in whitespace-insensitive mode: the modified side's text
  final int? oldNo; // 1-based line number in the original
  final int? newNo; // 1-based line number in the modified text
}

class DiffResult {
  const DiffResult(this.lines, {required this.added, required this.removed, required this.unchanged});
  final List<DiffLine> lines;
  final int added;
  final int removed;
  final int unchanged;
  bool get identical => added == 0 && removed == 0;
}

class DiffTooLarge implements Exception {
  const DiffTooLarge(this.message);
  final String message;
  @override
  String toString() => message;
}

class DiffTools {
  DiffTools._();

  static const maxLines = 50000;
  /// The trace keeps one diagonal window per edit step (O(D²) memory), so the edit distance is capped.
  static const maxEditDistance = 3000;

  static List<String> splitLines(String s) {
    if (s.isEmpty) return const [];
    final lines = const LineSplitter().convert(s);
    return lines;
  }

  static String _normalize(String s) => s.trim().replaceAll(RegExp(r'\s+'), ' ');

  static DiffResult diff(String original, String modified, {bool ignoreWhitespace = false}) {
    final a = splitLines(original);
    final b = splitLines(modified);
    if (a.length > maxLines || b.length > maxLines) throw const DiffTooLarge('Each side is limited to $maxLines lines.');
    final ka = ignoreWhitespace ? a.map(_normalize).toList() : a;
    final kb = ignoreWhitespace ? b.map(_normalize).toList() : b;

    // Trim common prefix/suffix first (cheap and keeps the Myers trace small).
    var pre = 0;
    while (pre < ka.length && pre < kb.length && ka[pre] == kb[pre]) {
      pre++;
    }
    var suf = 0;
    while (suf < ka.length - pre && suf < kb.length - pre && ka[ka.length - 1 - suf] == kb[kb.length - 1 - suf]) {
      suf++;
    }
    final ops = <DiffOp>[
      ...List.filled(pre, DiffOp.equal),
      ..._myers(ka.sublist(pre, ka.length - suf), kb.sublist(pre, kb.length - suf)),
      ...List.filled(suf, DiffOp.equal),
    ];

    final lines = <DiffLine>[];
    var i = 0, j = 0, added = 0, removed = 0, same = 0;
    for (final op in ops) {
      switch (op) {
        case DiffOp.equal:
          lines.add(DiffLine(op, b[j], oldNo: i + 1, newNo: j + 1));
          i++;
          j++;
          same++;
        case DiffOp.delete:
          lines.add(DiffLine(op, a[i], oldNo: i + 1));
          i++;
          removed++;
        case DiffOp.insert:
          lines.add(DiffLine(op, b[j], newNo: j + 1));
          j++;
          added++;
      }
    }
    return DiffResult(lines, added: added, removed: removed, unchanged: same);
  }

  /// Myers shortest edit script; returns ops in order.
  static List<DiffOp> _myers(List<String> a, List<String> b) {
    final n = a.length, m = b.length;
    if (n == 0) return List.filled(m, DiffOp.insert);
    if (m == 0) return List.filled(n, DiffOp.delete);
    final max = n + m;
    final offset = max + 1; // one spare slot on each side for the trace windows
    final v = List<int>.filled(2 * max + 4, 0);
    final trace = <Int32List>[]; // trace[d] = v[-d-1 .. d+1] before step d
    var found = false;
    for (var d = 0; d <= max; d++) {
      if (d > maxEditDistance) throw const DiffTooLarge('Too many differences to display (more than $maxEditDistance changed lines).');
      trace.add(Int32List.fromList(v.sublist(offset - d - 1, offset + d + 2)));
      for (var k = -d; k <= d; k += 2) {
        int x;
        if (k == -d || (k != d && v[offset + k - 1] < v[offset + k + 1])) {
          x = v[offset + k + 1];
        } else {
          x = v[offset + k - 1] + 1;
        }
        var y = x - k;
        while (x < n && y < m && a[x] == b[y]) {
          x++;
          y++;
        }
        v[offset + k] = x;
        if (x >= n && y >= m) {
          found = true;
          break;
        }
      }
      if (found) break;
    }
    // Backtrack.
    final ops = <DiffOp>[];
    var x = n, y = m;
    for (var d = trace.length - 1; d >= 0; d--) {
      final vd = trace[d];
      final k = x - y;
      int prevK;
      if (k == -d || (k != d && vd[k - 1 + d + 1] < vd[k + 1 + d + 1])) {
        prevK = k + 1;
      } else {
        prevK = k - 1;
      }
      final prevX = vd[prevK + d + 1];
      final prevY = prevX - prevK;
      while (x > prevX && y > prevY) {
        ops.add(DiffOp.equal);
        x--;
        y--;
      }
      if (d > 0) {
        if (x == prevX) {
          ops.add(DiffOp.insert);
          y--;
        } else {
          ops.add(DiffOp.delete);
          x--;
        }
      }
    }
    return ops.reversed.toList();
  }

  /// Applies the edit script to the original lines (for verification): returns the modified lines.
  static List<String> apply(List<String> original, DiffResult r) {
    final out = <String>[];
    var i = 0;
    for (final l in r.lines) {
      switch (l.op) {
        case DiffOp.equal:
          out.add(l.text);
          i++;
        case DiffOp.delete:
          i++;
        case DiffOp.insert:
          out.add(l.text);
      }
    }
    assert(i == original.length);
    return out;
  }

  /// Unified-diff text (`---`/`+++`, `@@` hunks with [context] lines).
  static String unified(DiffResult r, {String oldName = 'original', String newName = 'modified', int context = 3}) {
    final b = StringBuffer('--- $oldName\n+++ $newName\n');
    final lines = r.lines;
    var idx = 0;
    while (idx < lines.length) {
      while (idx < lines.length && lines[idx].op == DiffOp.equal) {
        idx++;
      }
      if (idx >= lines.length) break;
      var start = (idx - context).clamp(0, lines.length);
      var end = idx;
      // Extend the hunk while changes are within 2*context of each other.
      while (end < lines.length) {
        if (lines[end].op != DiffOp.equal) {
          end++;
          continue;
        }
        var run = 0;
        while (end + run < lines.length && lines[end + run].op == DiffOp.equal) {
          run++;
        }
        if (end + run >= lines.length || run > context * 2) {
          end = (end + context).clamp(0, lines.length);
          break;
        }
        end += run;
      }
      final hunk = lines.sublist(start, end);
      final oldStart = hunk.firstWhere((l) => l.oldNo != null, orElse: () => const DiffLine(DiffOp.equal, '', oldNo: 0)).oldNo!;
      final newStart = hunk.firstWhere((l) => l.newNo != null, orElse: () => const DiffLine(DiffOp.equal, '', newNo: 0)).newNo!;
      final oldCount = hunk.where((l) => l.op != DiffOp.insert).length;
      final newCount = hunk.where((l) => l.op != DiffOp.delete).length;
      b.writeln('@@ -${oldCount == 0 ? oldStart - 1 : oldStart},$oldCount +${newCount == 0 ? newStart - 1 : newStart},$newCount @@');
      for (final l in hunk) {
        b.writeln('${switch (l.op) { DiffOp.equal => ' ', DiffOp.insert => '+', DiffOp.delete => '-' }}${l.text}');
      }
      idx = end;
      start = end;
    }
    return b.toString();
  }

  /// Heuristic binary detection: NUL bytes in the first 8 KB or invalid UTF-8.
  static bool looksBinary(List<int> bytes) {
    final head = bytes.length > 8192 ? bytes.sublist(0, 8192) : bytes;
    if (head.contains(0)) return true;
    try {
      utf8.decode(bytes);
      return false;
    } on FormatException {
      return true;
    }
  }
}
