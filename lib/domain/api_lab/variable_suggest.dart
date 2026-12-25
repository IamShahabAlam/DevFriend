/// Autocomplete and "did you mean" rules for `{{variable}}` references. Pure Dart: unit-tested.
library;

import 'model.dart';
import 'variables.dart';

/// The reference being typed around the cursor: from its `{{` to the end of the name (and its `}}`, if any).
class OpenReference {
  const OpenReference(this.start, this.end, this.query);
  final int start;
  final int end;

  /// What was typed after `{{` up to the cursor.
  final String query;
}

final RegExp _nameChar = RegExp(r'[^\s{}/?&=:#,;"<>]');

/// Finds an unfinished or edited reference at [cursor], or null when the cursor is not inside one.
OpenReference? openReferenceAt(String text, int cursor) {
  if (cursor < 2 || cursor > text.length) return null;
  final before = text.substring(0, cursor);
  final start = before.lastIndexOf('{{');
  if (start < 0) return null;
  final query = before.substring(start + 2);
  if (query.contains(RegExp(r'[{}\n]')) || query.length > 200) return null;
  var end = cursor;
  while (end < text.length && _nameChar.hasMatch(text[end])) {
    end++;
  }
  final closed = text.startsWith('}}', end);
  if (closed) {
    end += 2;
  } else {
    // Not closed: whatever follows the cursor belongs to the rest of the text, not to the name.
    end = cursor;
  }
  return OpenReference(start, end, query.trimLeft());
}

/// Replaces [ref] in [text] with `{{name}}`. Returns the new text and cursor position.
(String, int) completeReference(String text, OpenReference ref, String name) {
  final insert = '{{$name}}';
  return (text.replaceRange(ref.start, ref.end, insert), ref.start + insert.length);
}

/// One variable offered by autocomplete.
class VarSuggestion {
  const VarSuggestion(this.name, this.status, {this.scope, this.secret = false, this.preview = ''});
  final String name;
  final VarStatus status;
  final VarScope? scope;
  final bool secret;

  /// Resolved value for display; empty for secrets, which are never shown here.
  final String preview;

  bool get usable => !varStatusBlocks(status);
}

/// Variables of [context] matching [query]: usable before unusable, prefix matches before other matches.
/// An empty query lists everything. Supported dynamic variables are included.
List<VarSuggestion> suggestVariables(ResolutionContext context, String query, {int limit = 20}) {
  final q = query.trim().toLowerCase();
  final names = <String>{for (final s in context.scopes.values) ...s.keys, ...supportedDynamicVariables};
  final ranked = <(int, VarSuggestion)>[];
  for (final name in names) {
    final n = name.toLowerCase();
    if (!n.contains(q)) continue;
    final dynamicName = name.startsWith(r'$');
    final uses = VariableResolver(context).resolve('{{$name}}').uses;
    // Nested references are reported first; the last use is the name itself.
    final use = uses.isEmpty ? VarUse(name: name, status: VarStatus.missing) : uses.last;
    final s = VarSuggestion(name, use.status, scope: use.scope, secret: use.secret, preview: use.secret || dynamicName ? '' : (use.value ?? ''));
    ranked.add(((s.usable ? 0 : 4) + (dynamicName ? 2 : 0) + (n.startsWith(q) ? 0 : 1), s));
  }
  ranked.sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.name.toLowerCase().compareTo(b.$2.name.toLowerCase()));
  return [for (final r in ranked.take(limit)) r.$2];
}

/// Defined names that look like [name] (different case or separators, a typo or two), closest first.
List<String> similarNames(String name, Iterable<String> defined, {int limit = 3}) {
  String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[\s_\-.]'), '');
  final target = norm(name);
  if (target.isEmpty) return const [];
  final allowed = target.length <= 4 ? 1 : 2;
  final out = <(int, String)>[];
  for (final d in defined.toSet()) {
    if (d == name) continue;
    final n = norm(d);
    if (n.isEmpty) continue;
    final dist = n == target ? 0 : _editDistance(target, n, allowed);
    if (dist <= allowed) {
      out.add((dist, d));
    } else if (target.length >= 3 && n.length >= 3 && (n.contains(target) || target.contains(n))) {
      out.add((allowed + 1, d));
    }
  }
  out.sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
  return [for (final o in out.take(limit)) o.$2];
}

/// Levenshtein distance, or `max + 1` when it is larger than [max].
int _editDistance(String a, String b, int max) {
  if ((a.length - b.length).abs() > max) return max + 1;
  var prev = [for (var j = 0; j <= b.length; j++) j];
  for (var i = 1; i <= a.length; i++) {
    final row = List<int>.filled(b.length + 1, i);
    for (var j = 1; j <= b.length; j++) {
      final sub = prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1);
      row[j] = [sub, prev[j] + 1, row[j - 1] + 1].reduce((x, y) => x < y ? x : y);
    }
    prev = row;
  }
  return prev[b.length];
}

/// Replaces every `{{from}}` in the request's own fields with `{{to}}`. Returns how many were found; with
/// [dryRun] nothing is changed.
int renameReferences(ApiRequest r, String from, String to, {bool dryRun = false}) {
  final re = RegExp('\\{\\{\\s*${RegExp.escape(from)}\\s*\\}\\}');
  var n = 0;
  String fix(String s) {
    n += re.allMatches(s).length;
    return dryRun ? s : s.replaceAll(re, '{{$to}}');
  }

  r.url = fix(r.url);
  if (r.fragment != null) r.fragment = fix(r.fragment!);
  for (final rows in [r.query, r.headers, r.pathVars, r.body.urlencoded, r.body.formdata]) {
    for (final row in rows) {
      row
        ..key = fix(row.key)
        ..value = fix(row.value);
    }
  }
  r.body
    ..raw = fix(r.body.raw)
    ..graphqlQuery = fix(r.body.graphqlQuery)
    ..graphqlVariables = fix(r.body.graphqlVariables);
  final a = r.auth;
  if (a != null) a.values = a.values.map((k, v) => MapEntry(k, fix(v)));
  return n;
}
