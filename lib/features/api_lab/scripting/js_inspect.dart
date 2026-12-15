/// Human-readable rendering of script values for console output and Chai-style assertion messages.
library;

import 'js_interpreter.dart';
import 'js_values.dart';

final RegExp _identLike = RegExp(r'^[A-Za-z_$][A-Za-z0-9_$]*$');

String _quote(String s) => "'${s.replaceAll(r'\', r'\\').replaceAll("'", r"\'").replaceAll('\n', r'\n')}'";

String _isoOrInvalid(JsDate d) {
  if (d.time.isNaN) return 'Invalid Date';
  return DateTime.fromMillisecondsSinceEpoch(d.time.toInt(), isUtc: true).toIso8601String();
}

/// Node-style `util.inspect` subset. Output is cut once it exceeds [budget] characters.
String inspectValue(Interpreter it, Object? v, {int budget = 4096, bool rawStrings = false, int maxDepth = 2}) {
  if (rawStrings && v is String) {
    final r = it.redact(v);
    return r.length > budget ? r.substring(0, budget) : r;
  }
  final b = StringBuffer();
  _insp(it, v, b, 0, <JsObject>[], budget, maxDepth);
  final s = b.toString();
  return s.length > budget ? s.substring(0, budget) : s;
}

void _insp(Interpreter it, Object? v, StringBuffer b, int depth, List<JsObject> stack, int budget, int maxDepth) {
  if (b.length > budget) return;
  if (v is String) {
    b.write(_quote(it.redact(v)));
  } else if (v is double) {
    b.write(v == 0 && v.isNegative ? '-0' : numberToString(v));
  } else if (v is bool || v == null || v is JsUndefined) {
    b.write(v is JsUndefined ? 'undefined' : '$v');
  } else if (v is JsFunction) {
    b.write(v.name.isEmpty ? '[Function (anonymous)]' : '[Function: ${v.name}]');
  } else if (v is JsRegExp) {
    b.write('/${v.source}/${v.flags}');
  } else if (v is JsDate) {
    b.write(_isoOrInvalid(v));
  } else if (v is JsError) {
    b.write('${v.errorName}: ${v.message}');
  } else if (v is JsArray) {
    if (stack.any((o) => identical(o, v))) {
      b.write('[Circular]');
      return;
    }
    if (v.items.isEmpty) {
      b.write('[]');
      return;
    }
    if (depth > maxDepth) {
      b.write('[Array]');
      return;
    }
    stack.add(v);
    b.write('[ ');
    final n = v.items.length;
    final shown = n > 100 ? 100 : n;
    for (var i = 0; i < shown; i++) {
      if (i > 0) b.write(', ');
      _insp(it, v.items[i], b, depth + 1, stack, budget, maxDepth);
      if (b.length > budget) break;
    }
    if (n > shown) b.write(', ... ${n - shown} more items');
    b.write(' ]');
    stack.removeLast();
  } else if (v is JsObject) {
    if (stack.any((o) => identical(o, v))) {
      b.write('[Circular]');
      return;
    }
    final keys = it.ownKeys(v);
    if (keys.isEmpty) {
      b.write('{}');
      return;
    }
    if (depth > maxDepth) {
      b.write('[Object]');
      return;
    }
    stack.add(v);
    b.write('{ ');
    var first = true;
    for (final k in keys) {
      if (!first) b.write(', ');
      first = false;
      final key = it.redact(k);
      b.write(_identLike.hasMatch(key) ? key : _quote(key));
      b.write(': ');
      _insp(it, v.props[k], b, depth + 1, stack, budget, maxDepth);
      if (b.length > budget) break;
    }
    b.write(' }');
    stack.removeLast();
  } else {
    b.write('[unknown]');
  }
}

/// Chai's `objDisplay`: short values verbatim, long arrays/objects summarized.
String chaiDisplay(Interpreter it, Object? v) {
  final str = inspectValue(it, v, budget: 2000);
  if (str.length < 40) return str;
  if (v is JsFunction) return v.name.isEmpty ? '[Function]' : '[Function: ${v.name}]';
  if (v is JsArray) return '[ Array(${v.items.length}) ]';
  if (v is JsObject && v is! JsError && v is! JsDate && v is! JsRegExp) {
    final keys = it.ownKeys(v);
    final kstr = keys.length > 2 ? '${keys.take(2).join(', ')}, ...' : keys.join(', ');
    return '{ Object ($kstr) }';
  }
  return str.length > 200 ? '${str.substring(0, 200)}...' : str;
}
