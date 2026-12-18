/// KIT-01 JSON validation, formatting and tree model (RFC 8259).
///
/// A strict hand-written parser is used instead of `jsonDecode` so that:
/// * errors carry an exact line and column,
/// * number and string literals are re-emitted verbatim (no float rounding of `1.10` or
///   `12345678901234567890`, no re-escaping of strings), so formatting preserves parsed semantics,
/// * duplicate keys are kept in order and reported (jsonDecode silently keeps the last one).
///
/// Invalid JSON is never repaired.
library;

enum JsonKind { object, array, string, number, boolean, nullValue }

class JsonNode {
  JsonNode(this.kind, {this.raw = '', List<MapEntry<String, JsonNode>>? entries, List<JsonNode>? items})
      : entries = entries ?? const [],
        items = items ?? const [];

  final JsonKind kind;

  /// Literal source text for scalars (strings keep their quotes and escapes).
  final String raw;
  final List<MapEntry<String, JsonNode>> entries; // object members, in source order
  final List<JsonNode> items; // array items

  bool get isContainer => kind == JsonKind.object || kind == JsonKind.array;
  int get childCount => kind == JsonKind.object ? entries.length : items.length;

  /// Decoded value of a string literal (for display and search).
  String get stringValue => kind == JsonKind.string ? JsonTools.unescape(raw) : raw;
}

class JsonError {
  const JsonError(this.message, this.offset, this.line, this.column);
  final String message;
  final int offset;
  final int line; // 1-based
  final int column; // 1-based, in UTF-16 code units

  @override
  String toString() => 'Line $line, column $column: $message';
}

class JsonParseResult {
  const JsonParseResult._(this.root, this.error, this.duplicateKeys, this.stats);
  final JsonNode? root;
  final JsonError? error;
  final List<String> duplicateKeys; // JSON paths
  final JsonStats stats;
  bool get ok => root != null;
}

class JsonStats {
  const JsonStats({this.objects = 0, this.arrays = 0, this.values = 0, this.maxDepth = 0});
  final int objects;
  final int arrays;
  final int values;
  final int maxDepth;
}

enum JsonFormat {
  pretty2('Pretty (2 spaces)'),
  pretty4('Pretty (4 spaces)'),
  tabs('Pretty (tabs)'),
  minify('Minify');

  const JsonFormat(this.label);
  final String label;

  String? get indent => switch (this) {
        JsonFormat.pretty2 => '  ',
        JsonFormat.pretty4 => '    ',
        JsonFormat.tabs => '\t',
        JsonFormat.minify => null,
      };
}

class JsonTools {
  JsonTools._();

  static const maxDepth = 512;

  static JsonParseResult parse(String source) => _Parser(source).run();

  /// Formats [root] re-emitting literals verbatim. [sortKeys] sorts object keys (stable, by code unit).
  static String format(JsonNode root, JsonFormat format, {bool sortKeys = false}) {
    final b = StringBuffer();
    final ind = format.indent;
    void write(JsonNode n, int depth) {
      switch (n.kind) {
        case JsonKind.object:
          if (n.entries.isEmpty) {
            b.write('{}');
            return;
          }
          final entries = sortKeys ? ([...n.entries]..sort((a, c) => a.key.compareTo(c.key))) : n.entries;
          b.write('{');
          for (var i = 0; i < entries.length; i++) {
            if (i > 0) b.write(',');
            if (ind != null) b.write('\n${ind * (depth + 1)}');
            b.write(entries[i].key);
            b.write(ind == null ? ':' : ': ');
            write(entries[i].value, depth + 1);
          }
          if (ind != null) b.write('\n${ind * depth}');
          b.write('}');
        case JsonKind.array:
          if (n.items.isEmpty) {
            b.write('[]');
            return;
          }
          b.write('[');
          for (var i = 0; i < n.items.length; i++) {
            if (i > 0) b.write(',');
            if (ind != null) b.write('\n${ind * (depth + 1)}');
            write(n.items[i], depth + 1);
          }
          if (ind != null) b.write('\n${ind * depth}');
          b.write(']');
        default:
          b.write(n.raw);
      }
    }

    write(root, 0);
    return b.toString();
  }

  /// One-shot: parse and format. Returns either the formatted text or the error.
  static ({String? output, JsonParseResult result}) formatSource(String source, JsonFormat format, {bool sortKeys = false}) {
    final r = parse(source);
    return (output: r.ok ? JsonTools.format(r.root!, format, sortKeys: sortKeys) : null, result: r);
  }

  /// Decodes a JSON string literal (with quotes). The literal has already been validated.
  static String unescape(String raw) {
    final s = raw.substring(1, raw.length - 1);
    if (!s.contains(r'\')) return s;
    final b = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      final c = s[i];
      if (c != r'\') {
        b.write(c);
        continue;
      }
      final e = s[++i];
      switch (e) {
        case 'n':
          b.write('\n');
        case 't':
          b.write('\t');
        case 'r':
          b.write('\r');
        case 'b':
          b.write('\b');
        case 'f':
          b.write('\f');
        case 'u':
          b.writeCharCode(int.parse(s.substring(i + 1, i + 5), radix: 16));
          i += 4;
        default:
          b.write(e); // " \ /
      }
    }
    return b.toString();
  }

  /// JSONPath-like key accessor for display: `$.a.b[0]` or `$["odd key"]`.
  static String childPath(String parent, Object key) {
    if (key is int) return '$parent[$key]';
    final k = key as String;
    return RegExp(r'^[A-Za-z_$][A-Za-z0-9_$]*$').hasMatch(k) ? '$parent.$k' : '$parent[${_quote(k)}]';
  }

  static String _quote(String s) => '"${s.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';

  /// Converts a character offset into a 1-based line/column.
  static (int, int) lineColumn(String source, int offset) {
    var line = 1;
    var lineStart = 0;
    final end = offset.clamp(0, source.length);
    for (var i = 0; i < end; i++) {
      if (source.codeUnitAt(i) == 0x0A) {
        line++;
        lineStart = i + 1;
      }
    }
    return (line, end - lineStart + 1);
  }

  /// The offending source line with a caret under the error column (for the error card).
  static String excerpt(String source, JsonError e, {int maxWidth = 80}) {
    final lines = source.split('\n');
    if (e.line - 1 >= lines.length) return '';
    var text = lines[e.line - 1].replaceAll('\r', '');
    var col = e.column - 1;
    if (text.length > maxWidth) {
      final start = (col - maxWidth ~/ 2).clamp(0, text.length - maxWidth);
      text = text.substring(start, start + maxWidth);
      col -= start;
    }
    return '$text\n${' ' * col.clamp(0, text.length)}^';
  }
}

class _ParseFailure implements Exception {
  _ParseFailure(this.message, this.offset);
  final String message;
  final int offset;
}

class _Parser {
  _Parser(this.s);
  final String s;
  int i = 0;
  int objects = 0, arrays = 0, values = 0, maxDepth = 0;
  final dups = <String>[];

  JsonParseResult run() {
    try {
      if (s.trim().isEmpty) throw _ParseFailure('Input is empty', 0);
      if (s.codeUnitAt(0) == 0xFEFF) i = 1; // tolerate a byte-order mark
      _ws();
      final root = _value(0, r'$');
      _ws();
      if (i < s.length) throw _ParseFailure('Unexpected ${_describe(i)} after the end of the JSON value', i);
      return JsonParseResult._(root, null, dups, JsonStats(objects: objects, arrays: arrays, values: values, maxDepth: maxDepth));
    } on _ParseFailure catch (f) {
      final (line, col) = JsonTools.lineColumn(s, f.offset);
      return JsonParseResult._(null, JsonError(f.message, f.offset, line, col), const [], const JsonStats());
    }
  }

  String _describe(int at) {
    if (at >= s.length) return 'end of input';
    final c = s[at];
    final code = c.codeUnitAt(0);
    if (code < 0x20) return 'control character U+${code.toRadixString(16).padLeft(4, '0').toUpperCase()}';
    return "'$c'";
  }

  void _ws() {
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09) {
        i++;
      } else {
        break;
      }
    }
  }

  JsonNode _value(int depth, String path) {
    if (depth > JsonTools.maxDepth) throw _ParseFailure('Nesting is deeper than ${JsonTools.maxDepth} levels', i);
    if (depth > maxDepth) maxDepth = depth;
    if (i >= s.length) throw _ParseFailure('Unexpected end of input: a value was expected', i);
    final c = s[i];
    switch (c) {
      case '{':
        return _object(depth, path);
      case '[':
        return _array(depth, path);
      case '"':
        values++;
        return JsonNode(JsonKind.string, raw: _string());
      case 't':
        return _literal('true', JsonKind.boolean);
      case 'f':
        return _literal('false', JsonKind.boolean);
      case 'n':
        return _literal('null', JsonKind.nullValue);
      default:
        if (c == '-' || (c.codeUnitAt(0) >= 0x30 && c.codeUnitAt(0) <= 0x39)) {
          values++;
          return JsonNode(JsonKind.number, raw: _number());
        }
        if (c == "'") throw _ParseFailure('Strings must use double quotes, not single quotes', i);
        if (c == '}' || c == ']') throw _ParseFailure('Unexpected ${_describe(i)}: a value was expected (trailing comma?)', i);
        throw _ParseFailure('Unexpected ${_describe(i)}: a value was expected', i);
    }
  }

  JsonNode _literal(String word, JsonKind kind) {
    if (s.startsWith(word, i)) {
      i += word.length;
      values++;
      return JsonNode(kind, raw: word);
    }
    throw _ParseFailure('Invalid literal: expected "$word"', i);
  }

  JsonNode _object(int depth, String path) {
    objects++;
    i++; // {
    final entries = <MapEntry<String, JsonNode>>[];
    final seen = <String>{};
    _ws();
    if (i < s.length && s[i] == '}') {
      i++;
      return JsonNode(JsonKind.object, entries: entries);
    }
    while (true) {
      _ws();
      if (i >= s.length) throw _ParseFailure('Unexpected end of input: object is not closed', i);
      if (s[i] == '}') throw _ParseFailure("Trailing comma before '}' is not allowed", i);
      if (s[i] != '"') {
        throw _ParseFailure(s[i] == "'" ? 'Keys must use double quotes, not single quotes' : 'Expected a double-quoted key, found ${_describe(i)}', i);
      }
      final keyRaw = _string();
      final key = JsonTools.unescape(keyRaw);
      if (!seen.add(key)) dups.add(JsonTools.childPath(path, key));
      _ws();
      if (i >= s.length || s[i] != ':') throw _ParseFailure("Expected ':' after the key, found ${_describe(i)}", i);
      i++;
      _ws();
      entries.add(MapEntry(keyRaw, _value(depth + 1, JsonTools.childPath(path, key))));
      _ws();
      if (i >= s.length) throw _ParseFailure("Unexpected end of input: expected ',' or '}'", i);
      if (s[i] == ',') {
        i++;
        continue;
      }
      if (s[i] == '}') {
        i++;
        return JsonNode(JsonKind.object, entries: entries);
      }
      throw _ParseFailure("Expected ',' or '}' after an object member, found ${_describe(i)}", i);
    }
  }

  JsonNode _array(int depth, String path) {
    arrays++;
    i++; // [
    final items = <JsonNode>[];
    _ws();
    if (i < s.length && s[i] == ']') {
      i++;
      return JsonNode(JsonKind.array, items: items);
    }
    while (true) {
      _ws();
      if (i < s.length && s[i] == ']') throw _ParseFailure("Trailing comma before ']' is not allowed", i);
      items.add(_value(depth + 1, JsonTools.childPath(path, items.length)));
      _ws();
      if (i >= s.length) throw _ParseFailure("Unexpected end of input: expected ',' or ']'", i);
      if (s[i] == ',') {
        i++;
        continue;
      }
      if (s[i] == ']') {
        i++;
        return JsonNode(JsonKind.array, items: items);
      }
      throw _ParseFailure("Expected ',' or ']' after an array item, found ${_describe(i)}", i);
    }
  }

  String _string() {
    final start = i;
    i++; // opening quote
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (c == 0x22) {
        i++;
        return s.substring(start, i);
      }
      if (c < 0x20) throw _ParseFailure('Unescaped ${_describe(i)} inside a string (use \\n, \\t, ...)', i);
      if (c == 0x5C) {
        if (i + 1 >= s.length) break;
        final e = s[i + 1];
        if (e == 'u') {
          final hex = i + 6 <= s.length ? s.substring(i + 2, i + 6) : '';
          if (!RegExp(r'^[0-9a-fA-F]{4}$').hasMatch(hex)) throw _ParseFailure(r'Invalid \u escape: four hex digits expected', i);
          i += 6;
          continue;
        }
        if (!'"\\/bfnrt'.contains(e)) throw _ParseFailure('Invalid escape sequence \\$e', i);
        i += 2;
        continue;
      }
      i++;
    }
    throw _ParseFailure('Unterminated string (missing closing quote)', start);
  }

  String _number() {
    final start = i;
    if (s[i] == '-') i++;
    if (i >= s.length) throw _ParseFailure('Invalid number: digit expected after "-"', i);
    if (s[i] == '0') {
      i++;
      if (i < s.length && _digit(s.codeUnitAt(i))) throw _ParseFailure('Invalid number: leading zeros are not allowed', start);
    } else if (_digit(s.codeUnitAt(i))) {
      while (i < s.length && _digit(s.codeUnitAt(i))) {
        i++;
      }
    } else {
      throw _ParseFailure('Invalid number: digit expected', i);
    }
    if (i < s.length && s[i] == '.') {
      i++;
      if (i >= s.length || !_digit(s.codeUnitAt(i))) throw _ParseFailure('Invalid number: digit expected after "."', i);
      while (i < s.length && _digit(s.codeUnitAt(i))) {
        i++;
      }
    }
    if (i < s.length && (s[i] == 'e' || s[i] == 'E')) {
      i++;
      if (i < s.length && (s[i] == '+' || s[i] == '-')) i++;
      if (i >= s.length || !_digit(s.codeUnitAt(i))) throw _ParseFailure('Invalid number: exponent digits expected', i);
      while (i < s.length && _digit(s.codeUnitAt(i))) {
        i++;
      }
    }
    return s.substring(start, i);
  }

  bool _digit(int c) => c >= 0x30 && c <= 0x39;
}
