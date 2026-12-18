/// Minimal JSON path subset for native assertions and comparison ignore-lists. Pure Dart.
///
/// Supported: `$` (root), `.key`, `['key']` / `["key"]` (with `\'`/`\"`/`\\` escapes), `[0]` (non-negative
/// index), nested in any combination. A leading `$` is optional (`data.id` == `$.data.id`). Wildcards,
/// filters, slices and negative indices are not supported and produce a parse error (never a guess).
library;

/// One parsed path segment: an object key or an array index.
class JsonPathSegment {
  const JsonPathSegment.key(String this.key) : index = null;
  const JsonPathSegment.index(int this.index) : key = null;
  final String? key;
  final int? index;

  bool get isIndex => index != null;

  @override
  String toString() => isIndex
      ? '[$index]'
      : (_plainKey.hasMatch(key!) ? '.$key' : "['${key!.replaceAll(r'\', r'\\').replaceAll("'", r"\'")}']");
}

final RegExp _plainKey = RegExp(r'^[A-Za-z_$][A-Za-z0-9_$\-]*$');

/// Result of evaluating a path: either a parse [error], or [found] with its [value] (which may be null
/// when the JSON value is `null`).
class JsonPathResult {
  const JsonPathResult._({required this.found, this.value, this.error, this.missingAt});
  const JsonPathResult.found(dynamic value) : this._(found: true, value: value);
  const JsonPathResult.notFound(String missingAt) : this._(found: false, missingAt: missingAt);
  const JsonPathResult.invalid(String error) : this._(found: false, error: error);

  final bool found;
  final dynamic value;

  /// Path syntax error (user-facing).
  final String? error;

  /// Normalised path prefix at which resolution stopped.
  final String? missingAt;

  bool get isValidPath => error == null;
}

class JsonPathFormatException implements Exception {
  JsonPathFormatException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Parses [path] into segments. Throws [JsonPathFormatException] with a user-facing message.
List<JsonPathSegment> parseJsonPath(String path) {
  final p = path.trim();
  if (p.isEmpty) throw JsonPathFormatException('JSON path is empty');
  var i = 0;
  final out = <JsonPathSegment>[];
  if (p.startsWith(r'$')) {
    i = 1;
  } else {
    // Bare leading key: `data.id`.
    final m = RegExp(r'^[^.\[\]]+').firstMatch(p);
    if (m == null) throw JsonPathFormatException('JSON path must start with \$');
    out.add(JsonPathSegment.key(m.group(0)!));
    i = m.end;
  }
  while (i < p.length) {
    final c = p[i];
    if (c == '.') {
      i++;
      final start = i;
      while (i < p.length && p[i] != '.' && p[i] != '[') {
        i++;
      }
      final key = p.substring(start, i);
      if (key.isEmpty) throw JsonPathFormatException('Empty key after "." at position $start');
      if (key == '*') throw JsonPathFormatException('Wildcards are not supported');
      out.add(JsonPathSegment.key(key));
    } else if (c == '[') {
      i++;
      if (i >= p.length) throw JsonPathFormatException('Unclosed "["');
      final q = p[i];
      if (q == "'" || q == '"') {
        i++;
        final b = StringBuffer();
        var closed = false;
        while (i < p.length) {
          final ch = p[i];
          if (ch == r'\' && i + 1 < p.length) {
            b.write(p[i + 1]);
            i += 2;
            continue;
          }
          if (ch == q) {
            closed = true;
            i++;
            break;
          }
          b.write(ch);
          i++;
        }
        if (!closed) throw JsonPathFormatException('Unclosed quoted key');
        if (i >= p.length || p[i] != ']') throw JsonPathFormatException('Expected "]" after quoted key');
        i++;
        out.add(JsonPathSegment.key(b.toString()));
      } else {
        final end = p.indexOf(']', i);
        if (end < 0) throw JsonPathFormatException('Unclosed "["');
        final inner = p.substring(i, end).trim();
        final n = int.tryParse(inner);
        if (n == null) {
          if (inner == '*') throw JsonPathFormatException('Wildcards are not supported');
          if (inner.contains(':')) throw JsonPathFormatException('Slices are not supported');
          if (inner.startsWith('?')) throw JsonPathFormatException('Filters are not supported');
          throw JsonPathFormatException('Invalid index "$inner"');
        }
        if (n < 0) throw JsonPathFormatException('Negative indices are not supported');
        out.add(JsonPathSegment.index(n));
        i = end + 1;
      }
    } else {
      throw JsonPathFormatException('Unexpected "$c" at position $i');
    }
  }
  return out;
}

/// Normalised textual form of [segments] (`$.a.b[0]['x y']`).
String formatJsonPath(List<JsonPathSegment> segments) => '\$${segments.join()}';

/// Evaluates [path] against a decoded JSON value.
JsonPathResult evalJsonPath(dynamic root, String path) {
  final List<JsonPathSegment> segs;
  try {
    segs = parseJsonPath(path);
  } on JsonPathFormatException catch (e) {
    return JsonPathResult.invalid(e.message);
  }
  dynamic cur = root;
  for (var i = 0; i < segs.length; i++) {
    final s = segs[i];
    if (s.isIndex) {
      if (cur is List && s.index! < cur.length) {
        cur = cur[s.index!];
        continue;
      }
    } else if (cur is Map && cur.containsKey(s.key)) {
      cur = cur[s.key];
      continue;
    }
    return JsonPathResult.notFound(formatJsonPath(segs.sublist(0, i + 1)));
  }
  return JsonPathResult.found(cur);
}

/// JSON type name: string, integer, number, boolean, null, object, array. `integer` values also satisfy
/// a `number` type check (see [jsonTypeMatches]).
String jsonTypeName(dynamic v) {
  if (v == null) return 'null';
  if (v is String) return 'string';
  if (v is bool) return 'boolean';
  if (v is int) return 'integer';
  if (v is double) return v == v.truncateToDouble() && v.isFinite ? 'integer' : 'number';
  if (v is Map) return 'object';
  if (v is List) return 'array';
  return 'unknown';
}

/// Whether [v] is of the JSON type [expected] (case-insensitive; `number` accepts integers too).
bool jsonTypeMatches(dynamic v, String expected) {
  final e = expected.trim().toLowerCase();
  final t = jsonTypeName(v);
  if (e == 'number') return t == 'number' || t == 'integer';
  if (e == 'bool') return t == 'boolean';
  if (e == 'int') return t == 'integer';
  return t == e;
}

/// Deep equality of decoded JSON values (object key order ignored, array order significant, 1 == 1.0).
bool jsonDeepEquals(dynamic a, dynamic b) {
  if (a is num && b is num) return a == b;
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final k in a.keys) {
      if (!b.containsKey(k) || !jsonDeepEquals(a[k], b[k])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!jsonDeepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}
