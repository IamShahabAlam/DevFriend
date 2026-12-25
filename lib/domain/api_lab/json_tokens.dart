/// Minimal JSON tokenizer for syntax colouring. Pure Dart: unit-tested.
library;

enum JsonTokenKind { key, string, number, boolean, nullValue, punctuation }

class JsonToken {
  const JsonToken(this.start, this.end, this.kind);
  final int start;
  final int end;
  final JsonTokenKind kind;
}

final RegExp _tokenRe = RegExp(r'("(?:[^"\\]|\\.)*")(\s*:)?|(-?\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)|\b(true|false)\b|\b(null)\b|([{}\[\],]+)');

/// Tokens of [text] in order; anything between them (whitespace, malformed parts) is plain text. Works on a
/// truncated document. At most [max] tokens are returned, so very large bodies stay cheap to render.
List<JsonToken> jsonTokens(String text, {int max = 20000}) {
  final out = <JsonToken>[];
  for (final m in _tokenRe.allMatches(text)) {
    if (out.length >= max) break;
    if (m.group(1) != null) {
      final end = m.start + m.group(1)!.length;
      out.add(JsonToken(m.start, end, m.group(2) != null ? JsonTokenKind.key : JsonTokenKind.string));
    } else {
      out.add(JsonToken(
        m.start,
        m.end,
        m.group(3) != null
            ? JsonTokenKind.number
            : m.group(4) != null
                ? JsonTokenKind.boolean
                : m.group(5) != null
                    ? JsonTokenKind.nullValue
                    : JsonTokenKind.punctuation,
      ));
    }
  }
  return out;
}

/// Non-overlapping, ordered ranges of [text] (case-insensitive) that contain one of [terms].
List<(int, int)> matchRanges(String text, Iterable<String> terms, {int max = 2000}) {
  final lower = text.toLowerCase();
  final raw = <(int, int)>[];
  for (final t in terms) {
    final q = t.toLowerCase();
    if (q.isEmpty) continue;
    var i = lower.indexOf(q);
    while (i >= 0 && raw.length < max) {
      raw.add((i, i + q.length));
      i = lower.indexOf(q, i + q.length);
    }
  }
  raw.sort((a, b) => a.$1.compareTo(b.$1));
  final out = <(int, int)>[];
  for (final r in raw) {
    if (r.$2 > text.length) continue; // lower-casing changed the length (rare scripts)
    if (out.isNotEmpty && r.$1 <= out.last.$2) {
      if (r.$2 > out.last.$2) out[out.length - 1] = (out.last.$1, r.$2);
    } else {
      out.add(r);
    }
  }
  return out;
}
