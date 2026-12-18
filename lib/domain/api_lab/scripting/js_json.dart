/// `JSON.stringify` / `JSON.parse` with ECMAScript semantics over sandbox values.
library;

import 'dart:convert';

import 'js_interpreter.dart';
import 'js_values.dart';
import 'script_api.dart';

const int _maxJsonDepth = 400;

/// Converts a decoded Dart JSON tree to sandbox values.
Object? dartJsonToJs(Interpreter it, Object? d, [int depth = 0]) {
  if (depth > _maxJsonDepth) throw ScriptAbort(ScriptOutcome.resourceLimit, 'JSON value is nested too deeply.');
  if (d == null || d is String || d is bool) return d;
  if (d is num) return d.toDouble();
  if (d is List) {
    it.alloc(1 + d.length);
    it.stepN(d.length ~/ 16);
    return JsArray([for (final x in d) dartJsonToJs(it, x, depth + 1)]);
  }
  if (d is Map) {
    final o = JsObject();
    it.alloc(1 + d.length);
    it.stepN(d.length ~/ 16);
    d.forEach((k, v) => o.props['$k'] = dartJsonToJs(it, v, depth + 1));
    return o;
  }
  return jsUndefined;
}

/// `JSON.parse(text)`; throws a script SyntaxError on malformed input.
Object? jsonParse(Interpreter it, String text, {String errorName = 'SyntaxError'}) {
  if (text.isEmpty) it.throwError(errorName, 'Unexpected end of JSON input');
  it.allocString(text.length);
  Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException catch (e) {
    final at = e.offset;
    it.throwError(errorName, '${e.message}${at == null ? '' : ' in JSON at position $at'}');
  }
  return dartJsonToJs(it, decoded);
}

String jsonQuote(String s) {
  final b = StringBuffer('"');
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    switch (c) {
      case 0x22:
        b.write(r'\"');
      case 0x5c:
        b.write(r'\\');
      case 0x08:
        b.write(r'\b');
      case 0x0c:
        b.write(r'\f');
      case 0x0a:
        b.write(r'\n');
      case 0x0d:
        b.write(r'\r');
      case 0x09:
        b.write(r'\t');
      default:
        final lone = (c >= 0xd800 && c <= 0xdbff && (i + 1 >= s.length || (s.codeUnitAt(i + 1) & 0xfc00) != 0xdc00)) ||
            (c >= 0xdc00 && c <= 0xdfff && (i == 0 || (s.codeUnitAt(i - 1) & 0xfc00) != 0xd800));
        if (c < 0x20 || lone) {
          b.write('\\u${c.toRadixString(16).padLeft(4, '0')}');
        } else {
          b.writeCharCode(c);
        }
    }
  }
  b.write('"');
  return b.toString();
}

/// `JSON.stringify(value, replacer, space)`; returns null for `undefined` results.
String? jsonStringify(Interpreter it, Object? value, [Object? replacer = jsUndefined, Object? space = jsUndefined]) {
  var gap = '';
  var sp = space;
  if (sp is double) {
    final n = sp.isNaN ? 0 : sp.clamp(0, 10).toInt();
    gap = ' ' * n;
  } else if (sp is String) {
    gap = sp.length > 10 ? sp.substring(0, 10) : sp;
  }
  JsFunction? replacerFn;
  List<String>? allow;
  if (replacer is JsFunction) {
    replacerFn = replacer;
  } else if (replacer is JsArray) {
    allow = <String>[];
    for (final x in replacer.items) {
      if (x is String || x is double) {
        final k = it.toStr(x);
        if (!allow.contains(k)) allow.add(k);
      }
    }
  }
  final out = StringBuffer();
  final stack = <JsObject>[];

  void check() {
    if (out.length > Interpreter.maxStringLength) it.allocString(out.length);
  }

  bool ser(Object? holder, String key, Object? v, String indent) {
    it.step();
    if (v is JsObject && v is! JsFunction) {
      final toJson = it.getProp(v, 'toJSON', it.line);
      if (toJson is JsFunction) v = it.callFunction(toJson, v, [key]);
    }
    if (replacerFn != null) v = it.callFunction(replacerFn, holder, [key, v]);
    if (v == null) {
      out.write('null');
      return true;
    }
    if (v is bool) {
      out.write(v ? 'true' : 'false');
      return true;
    }
    if (v is double) {
      out.write(v.isFinite ? numberToString(v) : 'null');
      return true;
    }
    if (v is String) {
      out.write(jsonQuote(v));
      check();
      return true;
    }
    if (v is JsUndefined || v is JsFunction) return false;
    final obj = v as JsObject;
    if (stack.any((o) => identical(o, obj))) it.typeError('Converting circular structure to JSON');
    if (stack.length > _maxJsonDepth) throw ScriptAbort(ScriptOutcome.resourceLimit, 'JSON value is nested too deeply.');
    stack.add(obj);
    final inner = indent + gap;
    if (obj is JsArray) {
      if (obj.items.isEmpty) {
        out.write('[]');
      } else {
        out.write('[');
        for (var i = 0; i < obj.items.length; i++) {
          if (i > 0) out.write(',');
          if (gap.isNotEmpty) out.write('\n$inner');
          if (!ser(obj, '$i', obj.items[i], inner)) out.write('null');
          check();
        }
        if (gap.isNotEmpty) out.write('\n$indent');
        out.write(']');
      }
    } else {
      final keys = allow ?? (obj is JsError || obj is JsRegExp || obj.hostReadOnly && obj.props.isEmpty ? <String>[] : it.ownKeys(obj));
      out.write('{');
      var any = false;
      for (final k in keys) {
        if (allow != null && !it.hasOwn(obj, k)) continue;
        final mark = out.length;
        if (any) out.write(',');
        if (gap.isNotEmpty) out.write('\n$inner');
        out.write(jsonQuote(k));
        out.write(gap.isNotEmpty ? ': ' : ':');
        final val = obj.props.containsKey(k) ? obj.props[k] : it.getProp(obj, k, it.line);
        if (ser(obj, k, val, inner)) {
          any = true;
        } else {
          final text = out.toString().substring(0, mark);
          out
            ..clear()
            ..write(text);
        }
        check();
      }
      if (any && gap.isNotEmpty) out.write('\n$indent');
      out.write('}');
    }
    stack.removeLast();
    return true;
  }

  final wrapper = JsObject();
  wrapper.props[''] = value;
  if (!ser(wrapper, '', value, '')) return null;
  final s = out.toString();
  it.allocString(s.length);
  return s;
}
