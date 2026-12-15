/// Runtime value model of the DevFriend script sandbox.
///
/// JS values map to Dart as: `undefined` -> [jsUndefined], `null` -> `null`, boolean -> [bool],
/// number -> [double] (always double), string -> [String], everything else -> [JsObject] subclasses.
/// Scripts can only ever hold these types: no Dart object is reachable from script code.
library;

import 'js_ast.dart';

final class JsUndefined {
  const JsUndefined._();

  @override
  String toString() => 'undefined';
}

const JsUndefined jsUndefined = JsUndefined._();

/// Sentinel returned by [JsObject.hostGet] when a host object does not intercept a key.
final class Absent {
  const Absent._();
}

const Absent absent = Absent._();

class JsObject {
  JsObject({this.proto});

  /// Prototype for objects created with `new` on a script function or `Object.create`.
  JsObject? proto;
  final Map<String, Object?> props = <String, Object?>{};

  /// `Object.freeze`: writes are silently ignored.
  bool frozen = false;

  /// Host API objects (`pm.*`): writes throw a TypeError instead of being ignored.
  bool hostReadOnly = false;

  /// Host objects override this to compute properties dynamically.
  Object? hostGet(String key) => absent;
}

/// `Object.prototype`, `Array.prototype`, ...: a read-only view of a built-in method table, so idioms like
/// `Object.prototype.hasOwnProperty.call(o, k)` work while the tables themselves cannot be modified.
class BuiltinPrototype extends JsObject {
  BuiltinPrototype(this.methods) {
    hostReadOnly = true;
  }
  final Map<String, Object?> methods;

  @override
  Object? hostGet(String key) => methods[key] ?? absent;
}

class JsArray extends JsObject {
  JsArray(this.items);
  final List<Object?> items;
}

abstract class JsFunction extends JsObject {
  JsFunction(this.name, this.arity);
  String name;
  int arity;
}

typedef NativeFn = Object? Function(Object? self, List<Object?> args);
typedef NativeCtor = Object? Function(List<Object?> args);

class NativeFunction extends JsFunction {
  NativeFunction(super.name, super.arity, this.fn, {this.ctor, this.instanceCheck});
  final NativeFn fn;

  /// Behaviour under `new`; null means "not a constructor".
  final NativeCtor? ctor;

  /// Behaviour under `instanceof`.
  final bool Function(Object? value)? instanceCheck;
}

class Closure extends JsFunction {
  Closure(this.node, this.scope) : super(node.name ?? '', node.arity);
  final FunctionNode node;
  final Scope scope;
  JsObject? prototypeObj;
}

class BoundFunction extends JsFunction {
  BoundFunction(this.target, this.boundThis, this.boundArgs) : super('bound ${target.name}', 0);
  final JsFunction target;
  final Object? boundThis;
  final List<Object?> boundArgs;
}

/// An API that exists in Postman but not in this sandbox (or is unavailable in the current stage).
/// Reading it as a variable or property stops the script; it can never be called.
class Poison extends JsFunction {
  Poison(this.api, {this.runtimeMessage}) : super(api, 0);
  final String api;

  /// When set, using the API is a catchable runtime TypeError instead of an `unsupported` outcome.
  final String? runtimeMessage;
}

class JsRegExp extends JsObject {
  JsRegExp(this.source, this.flags, this.re);
  final String source;
  final String flags;
  final RegExp re;
  int lastIndex = 0;
  bool get global => flags.contains('g');
}

class JsDate extends JsObject {
  JsDate(this.time);

  /// Milliseconds since the epoch, NaN for an invalid date.
  double time;
}

class JsError extends JsObject {
  JsError(this.errorName, this.message);
  String errorName;
  String message;
}

class Binding {
  Binding(this.value, {this.isConst = false, this.initialized = true});
  Object? value;
  final bool isConst;
  bool initialized;
}

class Scope {
  Scope(this.parent, {this.isFunction = false, this.thisValue = jsUndefined, this.args});
  final Scope? parent;
  final Map<String, Binding> vars = <String, Binding>{};

  /// Function (or program) scope: owns `this`.
  final bool isFunction;
  final Object? thisValue;

  /// Call arguments of a non-arrow function (source of `arguments`).
  final List<Object?>? args;
  JsArray? argumentsObj;
}

// ------------------------------------------------------------------ pure conversions

bool isNullish(Object? v) => v == null || v is JsUndefined;

bool truthy(Object? v) {
  if (v is bool) return v;
  if (v == null || v is JsUndefined) return false;
  if (v is double) return !(v == 0 || v.isNaN);
  if (v is String) return v.isNotEmpty;
  return true;
}

String typeOf(Object? v) {
  if (v is JsUndefined) return 'undefined';
  if (v == null) return 'object';
  if (v is bool) return 'boolean';
  if (v is double) return 'number';
  if (v is String) return 'string';
  if (v is JsFunction) return 'function';
  return 'object';
}

bool strictEquals(Object? a, Object? b) {
  if (a is double && b is double) return a == b;
  if (a is String && b is String) return a == b;
  if (a is bool && b is bool) return a == b;
  if (a == null) return b == null;
  if (a is JsUndefined) return b is JsUndefined;
  return identical(a, b);
}

/// SameValueZero (used by `includes`).
bool sameValueZero(Object? a, Object? b) {
  if (a is double && b is double && a.isNaN && b.isNaN) return true;
  return strictEquals(a, b);
}

/// Canonical array index of [k], or -1.
int arrayIndexOf(String k) {
  final n = k.length;
  if (n == 0 || n > 10) return -1;
  final c0 = k.codeUnitAt(0);
  if (c0 == 0x30) return n == 1 ? 0 : -1;
  var v = 0;
  for (var i = 0; i < n; i++) {
    final c = k.codeUnitAt(i);
    if (c < 0x30 || c > 0x39) return -1;
    v = v * 10 + (c - 0x30);
  }
  return v < 4294967295 ? v : -1;
}

/// JS property enumeration order: integer keys ascending, then string keys in insertion order.
List<String> orderedKeys(Iterable<String> keys) {
  List<int>? ints;
  final strs = <String>[];
  for (final k in keys) {
    final idx = arrayIndexOf(k);
    if (idx >= 0) {
      (ints ??= <int>[]).add(idx);
    } else {
      strs.add(k);
    }
  }
  if (ints == null) return strs;
  ints.sort();
  return [for (final i in ints) '$i', ...strs];
}

bool isJsWhitespace(int c) =>
    c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0b || c == 0x0c || c == 0x0d || c == 0xa0 || c == 0x1680 ||
    (c >= 0x2000 && c <= 0x200a) || c == 0x2028 || c == 0x2029 || c == 0x202f || c == 0x205f || c == 0x3000 || c == 0xfeff;

String jsTrim(String s) => jsTrimEnd(jsTrimStart(s));

String jsTrimStart(String s) {
  var i = 0;
  while (i < s.length && isJsWhitespace(s.codeUnitAt(i))) {
    i++;
  }
  return i == 0 ? s : s.substring(i);
}

String jsTrimEnd(String s) {
  var j = s.length;
  while (j > 0 && isJsWhitespace(s.codeUnitAt(j - 1))) {
    j--;
  }
  return j == s.length ? s : s.substring(0, j);
}

final RegExp _decimalLiteral = RegExp(r'^[+-]?(?:\d+\.?\d*(?:[eE][+-]?\d+)?|\.\d+(?:[eE][+-]?\d+)?)$');

/// `Number(string)` semantics.
double stringToNumber(String input) {
  final s = jsTrim(input);
  if (s.isEmpty) return 0;
  if (s.length > 2 && s[0] == '0') {
    final p = s[1];
    final radix = (p == 'x' || p == 'X') ? 16 : (p == 'o' || p == 'O') ? 8 : (p == 'b' || p == 'B') ? 2 : 0;
    if (radix != 0) {
      final body = s.substring(2);
      final valid = RegExp(radix == 16 ? r'^[0-9a-fA-F]+$' : (radix == 8 ? r'^[0-7]+$' : r'^[01]+$'));
      if (!valid.hasMatch(body)) return double.nan;
      return BigInt.parse(body, radix: radix).toDouble();
    }
  }
  if (s == 'Infinity' || s == '+Infinity') return double.infinity;
  if (s == '-Infinity') return double.negativeInfinity;
  if (!_decimalLiteral.hasMatch(s)) return double.nan;
  var t = s;
  if (t.endsWith('.')) t = '${t}0';
  return double.tryParse(t) ?? double.nan;
}

/// `Number.prototype.toString()` (radix 10) with ECMAScript formatting.
String numberToString(double d) {
  if (d.isNaN) return 'NaN';
  if (d == 0) return '0';
  if (d.isInfinite) return d > 0 ? 'Infinity' : '-Infinity';
  final neg = d < 0;
  final a = d.abs();
  if (a < 9007199254740992 && a == a.truncateToDouble()) return '${neg ? '-' : ''}${a.toInt()}';
  // Decompose Dart's shortest round-trip representation into digits and a decimal exponent.
  final s = a.toString();
  String mant = s;
  var exp = 0;
  final ei = s.indexOf('e');
  if (ei >= 0) {
    mant = s.substring(0, ei);
    exp = int.parse(s.substring(ei + 1));
  }
  final dot = mant.indexOf('.');
  String digits;
  int pointPos;
  if (dot >= 0) {
    digits = mant.substring(0, dot) + mant.substring(dot + 1);
    pointPos = dot + exp;
  } else {
    digits = mant;
    pointPos = mant.length + exp;
  }
  var lead = 0;
  while (lead < digits.length - 1 && digits.codeUnitAt(lead) == 0x30) {
    lead++;
  }
  digits = digits.substring(lead);
  pointPos -= lead;
  var end = digits.length;
  while (end > 1 && digits.codeUnitAt(end - 1) == 0x30) {
    end--;
  }
  digits = digits.substring(0, end);
  final k = digits.length;
  final n = pointPos;
  String out;
  if (k <= n && n <= 21) {
    out = digits + '0' * (n - k);
  } else if (0 < n && n <= 21) {
    out = '${digits.substring(0, n)}.${digits.substring(n)}';
  } else if (-6 < n && n <= 0) {
    out = '0.${'0' * (-n)}$digits';
  } else {
    final e = n - 1;
    final es = e < 0 ? '-${-e}' : '+$e';
    out = k == 1 ? '${digits}e$es' : '${digits[0]}.${digits.substring(1)}e$es';
  }
  return neg ? '-$out' : out;
}

/// ECMAScript ToInt32.
int toInt32Of(double n) {
  if (n.isNaN || n.isInfinite) return 0;
  final r = n.truncateToDouble().remainder(4294967296.0);
  var x = r.toInt() & 0xFFFFFFFF;
  if (x >= 0x80000000) x -= 0x100000000;
  return x;
}

/// ECMAScript ToUint32.
int toUint32Of(double n) => toInt32Of(n) & 0xFFFFFFFF;
