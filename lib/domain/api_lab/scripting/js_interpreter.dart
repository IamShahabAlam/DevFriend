/// Tree-walking evaluator of the DevFriend script sandbox with step, time, allocation and depth budgets.
library;

import 'dart:math' as math;

import 'js_ast.dart';
import 'js_parser.dart' show patternNames;
import 'js_regexp.dart';
import 'js_values.dart';
import 'script_api.dart';

/// A JavaScript exception in flight (catchable by script `try/catch`).
class JsThrow implements Exception {
  JsThrow(this.value, this.line);
  final Object? value;
  final int line;
}

/// Stops the script for good: budgets exceeded or an unsupported API used. Never catchable by scripts.
class ScriptAbort implements Exception {
  ScriptAbort(this.outcome, this.message, {this.api, this.line});
  final ScriptOutcome outcome;
  final String message;
  final String? api;

  /// Script line, when known more precisely than the interpreter's current line.
  final int? line;
}

const int _kBreak = 1;
const int _kContinue = 2;
const int _kReturn = 3;

class _Completion {
  const _Completion(this.kind, [this.value, this.label]);
  final int kind;
  final Object? value;
  final String? label;
}

const _Completion _breakPlain = _Completion(_kBreak);
const _Completion _continuePlain = _Completion(_kContinue);

final class _ShortCircuit {
  const _ShortCircuit();
}

const _ShortCircuit _short = _ShortCircuit();

class Interpreter {
  Interpreter(this.limits, this.clock);

  final ScriptLimits limits;
  final Stopwatch clock;

  /// Longest string a script may build (about 8 MB of UTF-16).
  static const int maxStringLength = 1 << 22;

  int steps = 0;
  int allocations = 0;
  int depth = 0;

  /// Line of the statement or call being evaluated (for errors raised by built-ins).
  int line = 0;

  /// Built-in bindings (`pm`, `JSON`, ...).
  final Scope globals = Scope(null);
  late final Scope programScope = Scope(globals, isFunction: true);

  final Map<String, Object?> stringMethods = {};
  final Map<String, Object?> numberMethods = {};
  final Map<String, Object?> boolMethods = {};
  final Map<String, Object?> arrayMethods = {};
  final Map<String, Object?> objectMethods = {};
  final Map<String, Object?> functionMethods = {};
  final Map<String, Object?> regexpMethods = {};
  final Map<String, Object?> dateMethods = {};
  final Map<String, Object?> errorMethods = {};

  /// Original built-in constructors (`Object`, `Array`, `Error`, ...), for the `constructor` property.
  final Map<String, JsFunction> intrinsics = {};

  /// Unsupported APIs encountered at runtime (Poison reads and unsupported assertion chains).
  final List<String> unsupportedHits = [];

  final Map<String, RegExp> _reCache = {};

  /// Masks secret values in text derived from script values (console, error and assertion messages).
  /// Applied to each string before any truncation, so a cut can never leave part of a secret visible.
  String Function(String text) redact = _noRedaction;

  static String _noRedaction(String text) => text;

  // ------------------------------------------------------------------ budgets

  void step() {
    if (++steps > limits.maxSteps) {
      throw ScriptAbort(ScriptOutcome.timeout, 'Script exceeded its execution budget of ${limits.maxSteps} steps.');
    }
    if ((steps & 1023) == 0 && clock.elapsed > limits.timeout) _timeUp();
  }

  void stepN(int n) {
    steps += n;
    if (steps > limits.maxSteps) {
      throw ScriptAbort(ScriptOutcome.timeout, 'Script exceeded its execution budget of ${limits.maxSteps} steps.');
    }
    if (clock.elapsed > limits.timeout) _timeUp();
  }

  Never _timeUp() =>
      throw ScriptAbort(ScriptOutcome.timeout, 'Script exceeded the ${limits.timeout.inMilliseconds} ms time limit.');

  void alloc(int n) {
    allocations += n;
    if (allocations > limits.maxAllocations || n > limits.maxAllocations) {
      throw ScriptAbort(
        ScriptOutcome.resourceLimit,
        'Script exceeded its memory budget (${limits.maxAllocations} allocation units).',
      );
    }
  }

  /// Accounts for a string of [len] characters about to be created.
  void allocString(int len) {
    if (len > maxStringLength) {
      throw ScriptAbort(ScriptOutcome.resourceLimit, 'Script tried to build a string longer than $maxStringLength characters.');
    }
    alloc(1 + (len >> 6));
  }

  JsArray newArray(List<Object?> items) {
    alloc(1 + items.length);
    return JsArray(items);
  }

  JsObject newObject() {
    alloc(1);
    return JsObject();
  }

  // ------------------------------------------------------------------ errors

  JsError makeError(String name, String message) {
    alloc(1);
    return JsError(name, message);
  }

  Never throwError(String name, String message, [int? atLine]) => throw JsThrow(makeError(name, message), atLine ?? line);

  Never typeError(String message, [int? atLine]) => throwError('TypeError', message, atLine);

  Never trip(Poison p, int atLine) {
    if (p.runtimeMessage != null) typeError(p.runtimeMessage!, atLine);
    if (!unsupportedHits.contains(p.api)) unsupportedHits.add(p.api);
    throw ScriptAbort(ScriptOutcome.unsupported, '${p.api} is not supported in DevFriend scripts (line $atLine).', api: p.api, line: atLine);
  }

  // ------------------------------------------------------------------ conversions

  Object? toPrimitive(Object? v, [String hint = 'default']) {
    if (v is! JsObject) return v;
    var h = hint;
    if (v is JsDate && h == 'default') h = 'string';
    final order = h == 'string' ? const ['toString', 'valueOf'] : const ['valueOf', 'toString'];
    for (final name in order) {
      final f = _getObj(v, name);
      if (f is JsFunction && f is! Poison) {
        final r = callFunction(f, v, const []);
        if (r is! JsObject) return r;
      }
    }
    typeError('Cannot convert object to primitive value');
  }

  String toStr(Object? v) {
    if (v is String) return v;
    if (v is double) return numberToString(v);
    if (v is bool) return v ? 'true' : 'false';
    if (v == null) return 'null';
    if (v is JsUndefined) return 'undefined';
    return toStr(toPrimitive(v, 'string'));
  }

  double toNumber(Object? v) {
    if (v is double) return v;
    if (v is String) return stringToNumber(v);
    if (v is bool) return v ? 1 : 0;
    if (v == null) return 0;
    if (v is JsUndefined) return double.nan;
    return toNumber(toPrimitive(v, 'number'));
  }

  int toInt32(Object? v) => toInt32Of(toNumber(v));

  /// ToIntegerOrInfinity clamped to an int range usable for indices.
  int toInteger(Object? v, [int ifUndefined = 0]) {
    if (v is JsUndefined) return ifUndefined;
    final n = toNumber(v);
    if (n.isNaN) return 0;
    if (n >= 9007199254740992) return 9007199254740992;
    if (n <= -9007199254740992) return -9007199254740992;
    return n.truncate();
  }

  /// A property key: a String, or a double for fast array indexing.
  Object toKey(Object? v) {
    if (v is String || v is double) return v!;
    return toStr(v);
  }

  String keyString(Object key) => key is String ? key : numberToString(key as double);

  bool looseEquals(Object? a, Object? b) {
    if (a is double && b is double) return a == b;
    if (a is String && b is String) return a == b;
    if (a is bool && b is bool) return a == b;
    if (isNullish(a) && isNullish(b)) return true;
    if (isNullish(a) || isNullish(b)) return false;
    if (a is JsObject && b is JsObject) return identical(a, b);
    if (a is double && b is String) return a == stringToNumber(b);
    if (a is String && b is double) return stringToNumber(a) == b;
    if (a is bool) return looseEquals(a ? 1.0 : 0.0, b);
    if (b is bool) return looseEquals(a, b ? 1.0 : 0.0);
    if ((a is double || a is String) && b is JsObject) return looseEquals(a, toPrimitive(b));
    if (a is JsObject && (b is double || b is String)) return looseEquals(toPrimitive(a), b);
    return false;
  }

  // ------------------------------------------------------------------ regexp

  RegExp compileRegExp(String pattern, String flags) {
    final key = '$flags/$pattern';
    final cached = _reCache[key];
    if (cached != null) return cached;
    try {
      final re = compileJsRegExp(pattern, flags);
      _reCache[key] = re;
      return re;
    } on FormatException catch (e) {
      throwError('SyntaxError', e.message);
    }
  }

  JsRegExp makeRegExp(String pattern, String flags) {
    alloc(2);
    return JsRegExp(pattern, flags, compileRegExp(pattern, flags));
  }

  // ------------------------------------------------------------------ properties

  Object? getProp(Object? obj, Object key, int atLine) {
    if (obj is JsObject) {
      final v = _getObj(obj, key);
      if (v is Poison) trip(v, atLine);
      return v;
    }
    if (obj is String) {
      if (key is double) {
        final i = key.toInt();
        if (i == key && i >= 0) return i < obj.length ? obj[i] : jsUndefined;
      }
      final k = keyString(key);
      if (k == 'length') return obj.length.toDouble();
      final idx = arrayIndexOf(k);
      if (idx >= 0) return idx < obj.length ? obj[idx] : jsUndefined;
      return stringMethods[k] ?? (k == 'constructor' ? intrinsics['String'] : null) ?? jsUndefined;
    }
    if (obj is double) {
      final k = keyString(key);
      return numberMethods[k] ?? (k == 'constructor' ? intrinsics['Number'] : null) ?? jsUndefined;
    }
    if (obj is bool) {
      final k = keyString(key);
      return boolMethods[k] ?? (k == 'constructor' ? intrinsics['Boolean'] : null) ?? jsUndefined;
    }
    final what = obj == null ? 'null' : 'undefined';
    typeError("Cannot read properties of $what (reading '${keyString(key)}')", atLine);
  }

  Object? _getObj(JsObject o, Object key) {
    if (o is JsArray && key is double) {
      final i = key.toInt();
      if (i == key && i >= 0) return i < o.items.length ? o.items[i] : (o.props[keyString(key)] ?? jsUndefined);
    }
    final k = keyString(key);
    final h = o.hostGet(k);
    if (!identical(h, absent)) return h;
    if (o is JsArray) {
      if (k == 'length') return o.items.length.toDouble();
      final idx = arrayIndexOf(k);
      if (idx >= 0) return idx < o.items.length ? o.items[idx] : jsUndefined;
    } else if (o is JsFunction) {
      if (o.props.containsKey(k)) return o.props[k];
      if (k == 'name') return o.name;
      if (k == 'length') return o.arity.toDouble();
      if (k == 'prototype' && o is Closure && !o.node.isArrow) return closurePrototype(o);
      return functionMethods[k] ?? jsUndefined;
    } else if (o is JsRegExp) {
      switch (k) {
        case 'lastIndex':
          return o.lastIndex.toDouble();
        case 'source':
          return o.source;
        case 'flags':
          return o.flags;
        case 'global':
          return o.flags.contains('g');
        case 'ignoreCase':
          return o.flags.contains('i');
        case 'multiline':
          return o.flags.contains('m');
        case 'dotAll':
          return o.flags.contains('s');
        case 'unicode':
          return o.flags.contains('u');
      }
    } else if (o is JsError) {
      if (!o.props.containsKey(k)) {
        if (k == 'message') return o.message;
        if (k == 'name') return o.errorName;
        if (k == 'stack') return '${o.errorName}: ${o.message}';
      }
    }
    if (o.props.containsKey(k)) return o.props[k];
    for (var p = o.proto; p != null; p = p.proto) {
      if (p.props.containsKey(k)) return p.props[k];
    }
    final Object? m;
    if (o is JsArray) {
      m = arrayMethods[k];
    } else if (o is JsRegExp) {
      m = regexpMethods[k];
    } else if (o is JsDate) {
      m = dateMethods[k];
    } else if (o is JsError) {
      m = errorMethods[k];
    } else {
      m = null;
    }
    final r = m ?? objectMethods[k];
    if (r != null) return r;
    if (k == 'constructor') return constructorOf(o);
    return jsUndefined;
  }

  /// `value.constructor` for built-in kinds. Instances of script constructors report `Object`.
  Object? constructorOf(JsObject o) {
    final String name;
    if (o is JsArray) {
      name = 'Array';
    } else if (o is JsRegExp) {
      name = 'RegExp';
    } else if (o is JsDate) {
      name = 'Date';
    } else if (o is JsError) {
      name = intrinsics.containsKey(o.errorName) ? o.errorName : 'Error';
    } else {
      name = 'Object';
    }
    return intrinsics[name] ?? jsUndefined;
  }

  JsObject closurePrototype(Closure c) {
    final existing = c.prototypeObj;
    if (existing != null) return existing;
    alloc(1);
    return c.prototypeObj = JsObject();
  }

  bool hasProperty(JsObject o, String k) {
    if (!identical(o.hostGet(k), absent)) return true;
    if (o.props.containsKey(k)) return true;
    if (o is JsArray) {
      if (k == 'length') return true;
      final idx = arrayIndexOf(k);
      if (idx >= 0 && idx < o.items.length) return true;
      if (arrayMethods.containsKey(k)) return true;
    }
    if (o is JsFunction && (k == 'name' || k == 'length' || functionMethods.containsKey(k))) return true;
    if (o is JsError && (k == 'message' || k == 'name' || k == 'stack')) return true;
    for (var p = o.proto; p != null; p = p.proto) {
      if (p.props.containsKey(k)) return true;
    }
    return k == 'constructor' || objectMethods.containsKey(k);
  }

  bool hasOwn(Object? o, String k) {
    if (o is JsArray) {
      if (k == 'length') return true;
      final idx = arrayIndexOf(k);
      if (idx >= 0) return idx < o.items.length;
      return o.props.containsKey(k);
    }
    if (o is JsError && (k == 'message')) return true;
    if (o is JsObject) return o.props.containsKey(k) || !identical(o.hostGet(k), absent) && o.hostReadOnly;
    if (o is String) {
      if (k == 'length') return true;
      final idx = arrayIndexOf(k);
      return idx >= 0 && idx < o.length;
    }
    return false;
  }

  /// Own enumerable keys in JS order (Object.keys semantics).
  List<String> ownKeys(Object? o) {
    if (o is JsArray) {
      return [for (var i = 0; i < o.items.length; i++) '$i', ...orderedKeys(o.props.keys)];
    }
    if (o is JsObject) return orderedKeys(o.props.keys);
    if (o is String) return [for (var i = 0; i < o.length; i++) '$i'];
    return const [];
  }

  void setProp(Object? obj, Object key, Object? v, int atLine) {
    if (obj is JsObject) {
      if (obj.hostReadOnly) typeError("Cannot assign to read only property '${keyString(key)}' of a DevFriend API object", atLine);
      if (obj.frozen) return;
      if (obj is JsArray) {
        int idx = -1;
        if (key is double) {
          final i = key.toInt();
          if (i == key && i >= 0) idx = i;
        }
        final k = idx >= 0 ? null : keyString(key);
        if (k != null) idx = arrayIndexOf(k);
        if (idx >= 0) {
          _setIndex(obj, idx, v);
          return;
        }
        if (k == 'length') {
          _setLength(obj, v);
          return;
        }
      }
      final k = keyString(key);
      if (obj is JsRegExp && k == 'lastIndex') {
        obj.lastIndex = toInteger(v);
        return;
      }
      if (obj is JsError && (k == 'message' || k == 'name')) {
        if (k == 'message') {
          obj.message = toStr(v);
        } else {
          obj.errorName = toStr(v);
        }
        return;
      }
      if (obj is JsFunction) {
        if (k == 'name' || k == 'length') return;
        if (k == 'prototype' && obj is Closure) {
          obj.prototypeObj = v is JsObject ? v : null;
          return;
        }
      }
      if (!obj.props.containsKey(k)) alloc(1);
      obj.props[k] = v;
      return;
    }
    if (isNullish(obj)) {
      typeError("Cannot set properties of ${obj == null ? 'null' : 'undefined'} (setting '${keyString(key)}')", atLine);
    }
    // Writes to primitives are ignored (sloppy mode).
  }

  void _setIndex(JsArray a, int idx, Object? v) {
    final items = a.items;
    if (idx < items.length) {
      items[idx] = v;
      return;
    }
    final grow = idx - items.length + 1;
    alloc(grow);
    stepN(grow ~/ 64);
    for (var i = items.length; i < idx; i++) {
      items.add(jsUndefined);
    }
    items.add(v);
  }

  void _setLength(JsArray a, Object? v) {
    final n = toNumber(v);
    if (n.isNaN || n < 0 || n != n.truncateToDouble() || n > 4294967295) throwError('RangeError', 'Invalid array length');
    final len = n.toInt();
    if (len < a.items.length) {
      a.items.removeRange(len, a.items.length);
    } else if (len > a.items.length) {
      final grow = len - a.items.length;
      alloc(grow);
      stepN(grow ~/ 64);
      a.items.addAll(List<Object?>.filled(grow, jsUndefined));
    }
  }

  bool deleteProp(Object? obj, Object key, int atLine) {
    if (obj is JsObject) {
      if (obj.hostReadOnly) typeError("Cannot delete property '${keyString(key)}' of a DevFriend API object", atLine);
      if (obj.frozen) return false;
      final k = keyString(key);
      if (obj is JsArray) {
        final idx = arrayIndexOf(k);
        if (idx >= 0) {
          if (idx < obj.items.length) obj.items[idx] = jsUndefined;
          return true;
        }
      }
      obj.props.remove(k);
      return true;
    }
    if (isNullish(obj)) typeError("Cannot convert undefined or null to object", atLine);
    return true;
  }

  List<Object?> iterableToList(Object? v, int atLine) {
    if (v is JsArray) return List<Object?>.of(v.items);
    if (v is String) {
      alloc(1 + v.length);
      return [for (final r in v.runes) String.fromCharCode(r)];
    }
    typeError('${describeValue(v)} is not iterable', atLine);
  }

  String describeValue(Object? v) {
    if (v is String) {
      final r = redact(v);
      return '"${r.length > 30 ? '${r.substring(0, 30)}...' : r}"';
    }
    if (v is JsFunction) return 'function ${v.name}';
    if (v is JsArray) return 'array';
    if (v is JsObject) return 'object';
    return toStr(v);
  }

  // ------------------------------------------------------------------ calls

  Object? callFunction(JsFunction f, Object? thisVal, List<Object?> args) {
    if (f is NativeFunction) return f.fn(thisVal, args);
    if (f is Closure) return _callClosure(f, thisVal, args);
    if (f is BoundFunction) return callFunction(f.target, f.boundThis, [...f.boundArgs, ...args]);
    if (f is Poison) trip(f, line);
    typeError('${f.name} is not a function');
  }

  Object? construct(Object? ctor, List<Object?> args, String description, int atLine) {
    if (ctor is Poison) trip(ctor, atLine);
    if (ctor is NativeFunction && ctor.ctor != null) return ctor.ctor!(args);
    if (ctor is Closure && !ctor.node.isArrow) {
      alloc(1);
      final obj = JsObject(proto: closurePrototype(ctor));
      final r = _callClosure(ctor, obj, args);
      return r is JsObject ? r : obj;
    }
    if (ctor is BoundFunction) return construct(ctor.target, [...ctor.boundArgs, ...args], description, atLine);
    typeError('$description is not a constructor', atLine);
  }

  bool instanceOf(Object? v, Object? ctor, int atLine) {
    if (ctor is Poison) trip(ctor, atLine);
    if (ctor is BoundFunction) return instanceOf(v, ctor.target, atLine);
    if (ctor is NativeFunction) return ctor.instanceCheck?.call(v) ?? false;
    if (ctor is Closure) {
      if (v is! JsObject) return false;
      final proto = closurePrototype(ctor);
      for (var p = v.proto; p != null; p = p.proto) {
        if (identical(p, proto)) return true;
      }
      return false;
    }
    typeError("Right-hand side of 'instanceof' is not callable", atLine);
  }

  Object? _callClosure(Closure f, Object? thisVal, List<Object?> args) {
    if (++depth > limits.maxCallDepth) {
      depth--;
      throw ScriptAbort(
        ScriptOutcome.resourceLimit,
        'Maximum call stack size exceeded (more than ${limits.maxCallDepth} nested function calls).',
      );
    }
    try {
      final fn = f.node;
      final scope = Scope(f.scope, isFunction: !fn.isArrow, thisValue: thisVal, args: fn.isArrow ? null : args);
      alloc(1);
      final params = fn.params;
      for (var i = 0; i < params.length; i++) {
        final p = params[i];
        final v = i < args.length ? args[i] : jsUndefined;
        if (p is IdentPat) {
          scope.vars[p.name] = Binding(v);
        } else {
          _bind(p, v, scope, 'let');
        }
      }
      if (fn.rest != null) {
        _bind(fn.rest!, newArray(args.length > params.length ? args.sublist(params.length) : <Object?>[]), scope, 'let');
      }
      final exprBody = fn.exprBody;
      if (exprBody != null) return eval(exprBody, scope);
      for (final n in fn.varNames) {
        scope.vars.putIfAbsent(n, () => Binding(jsUndefined));
      }
      if (!fn.lex.isEmpty) _declareLex(fn.lex, scope);
      final c = _execList(fn.body!, scope);
      if (c != null && c.kind == _kReturn) return c.value;
      return jsUndefined;
    } finally {
      depth--;
    }
  }

  // ------------------------------------------------------------------ program

  void runProgram(Program p) {
    final scope = programScope;
    for (final n in p.varNames) {
      scope.vars.putIfAbsent(n, () => Binding(jsUndefined));
    }
    if (!p.lex.isEmpty) _declareLex(p.lex, scope);
    _execList(p.body, scope);
  }

  void _declareLex(LexInfo lex, Scope s) {
    for (final n in lex.lets) {
      s.vars[n] = Binding(jsUndefined, initialized: false);
    }
    for (final n in lex.consts) {
      s.vars[n] = Binding(jsUndefined, isConst: true, initialized: false);
    }
    for (final f in lex.funcs) {
      s.vars[f.fn.name!] = Binding(_makeFunction(f.fn, s));
    }
  }

  JsFunction _makeFunction(FunctionNode fn, Scope s) {
    alloc(1);
    if (!fn.isArrow && fn.name != null) {
      final named = Scope(s);
      final c = Closure(fn, named);
      named.vars[fn.name!] = Binding(c);
      return c;
    }
    return Closure(fn, s);
  }

  Object? lookup(String name, Scope s, int atLine) {
    for (Scope? c = s; c != null; c = c.parent) {
      final b = c.vars[name];
      if (b != null) {
        if (!b.initialized) throwError('ReferenceError', "Cannot access '$name' before initialization", atLine);
        final v = b.value;
        if (v is Poison) trip(v, atLine);
        return v;
      }
      final args = c.args;
      if (args != null && name == 'arguments') return c.argumentsObj ??= newArray(List<Object?>.of(args));
    }
    throwError('ReferenceError', '$name is not defined', atLine);
  }

  void _assignIdent(String name, Object? v, Scope s, int atLine) {
    for (Scope? c = s; c != null; c = c.parent) {
      final b = c.vars[name];
      if (b != null) {
        if (!b.initialized) throwError('ReferenceError', "Cannot access '$name' before initialization", atLine);
        if (b.isConst) typeError('Assignment to constant variable.', atLine);
        b.value = v;
        return;
      }
    }
    // Sloppy-mode implicit global, kept in the script's own top-level scope.
    alloc(1);
    programScope.vars[name] = Binding(v);
  }

  Object? _thisValue(Scope s) {
    for (Scope? c = s; c != null; c = c.parent) {
      if (c.isFunction) return c.thisValue;
    }
    return jsUndefined;
  }

  // ------------------------------------------------------------------ statements

  _Completion? _execList(List<Stmt> body, Scope s) {
    for (final st in body) {
      final c = _exec(st, s);
      if (c != null) return c;
    }
    return null;
  }

  _Completion? _execBlock(BlockStmt b, Scope s) {
    if (b.lex.isEmpty) return _execList(b.body, s);
    final ns = Scope(s);
    _declareLex(b.lex, ns);
    _hoistBlockFunctions(b.lex, ns, s);
    return _execList(b.body, ns);
  }

  /// Annex B: copies block-level function declarations to the enclosing function's `var` binding.
  void _hoistBlockFunctions(LexInfo lex, Scope block, Scope outer) {
    for (final f in lex.funcs) {
      final name = f.fn.name!;
      for (Scope? c = outer; c != null; c = c.parent) {
        final b = c.vars[name];
        if (b != null) {
          if (!b.isConst && b.initialized) b.value = block.vars[name]!.value;
          break;
        }
        if (c.isFunction) break;
      }
    }
  }

  _Completion? _exec(Stmt st, Scope s) {
    step();
    line = st.line;
    switch (st) {
      case ExprStmt():
        eval(st.expr, s);
        return null;
      case VarDecl():
        _execVarDecl(st, s);
        return null;
      case IfStmt():
        if (truthy(eval(st.test, s))) return _exec(st.cons, s);
        final alt = st.alt;
        return alt == null ? null : _exec(alt, s);
      case BlockStmt():
        return _execBlock(st, s);
      case ReturnStmt():
        final arg = st.arg;
        return _Completion(_kReturn, arg == null ? jsUndefined : eval(arg, s));
      case ForStmt():
        return _execFor(st, s, null);
      case ForInOfStmt():
        return _execForInOf(st, s, null);
      case WhileStmt():
        return _execWhile(st, s, null);
      case DoWhileStmt():
        return _execDoWhile(st, s, null);
      case BreakStmt():
        return st.label == null ? _breakPlain : _Completion(_kBreak, null, st.label);
      case ContinueStmt():
        return st.label == null ? _continuePlain : _Completion(_kContinue, null, st.label);
      case ThrowStmt():
        throw JsThrow(eval(st.arg, s), st.line);
      case TryStmt():
        return _execTry(st, s);
      case SwitchStmt():
        return _execSwitch(st, s, null);
      case LabeledStmt():
        return _execLabeled(st, s);
      case FuncDecl():
      case EmptyStmt():
        return null;
    }
  }

  void _execVarDecl(VarDecl st, Scope s) {
    for (final d in st.decls) {
      final init = d.init;
      if (init == null) {
        if (st.kind == 'var') continue;
        _bind(d.target, jsUndefined, s, st.kind);
        continue;
      }
      _bind(d.target, _evalNamed(init, s, d.target), s, st.kind);
    }
  }

  Object? _evalNamed(Expr e, Scope s, Pattern target) {
    final v = eval(e, s);
    if (e is FuncExpr && v is Closure && v.name.isEmpty && target is IdentPat) v.name = target.name;
    return v;
  }

  /// Binds [p] to [v]. [kind] is `var`/`let`/`const` for declarations, or null for assignment.
  void _bind(Pattern p, Object? v, Scope s, String? kind) {
    switch (p) {
      case IdentPat():
        if (kind == null || kind == 'var') {
          _assignIdent(p.name, v, s, p.line);
        } else {
          final b = s.vars[p.name];
          if (b != null && !b.initialized) {
            b.value = v;
            b.initialized = true;
          } else {
            s.vars[p.name] = Binding(v, isConst: kind == 'const');
          }
        }
      case MemberPat():
        final m = p.member;
        final obj = eval(m.object, s);
        final key = m.name ?? toKey(eval(m.prop!, s));
        setProp(obj, key, v, p.line);
      case DefaultPat():
        _bind(p.target, v is JsUndefined ? _evalNamed(p.defaultValue, s, p.target) : v, s, kind);
      case ObjPat():
        if (isNullish(v)) {
          typeError("Cannot destructure '${toStr(v)}' as it is ${v == null ? 'null' : 'undefined'}.", p.line);
        }
        final used = <String>{};
        for (final prop in p.props) {
          final key = prop.key ?? toStr(toKey(eval(prop.computedKey!, s)));
          used.add(key);
          _bind(prop.value, getProp(v, key, p.line), s, kind);
        }
        final rest = p.rest;
        if (rest != null) {
          final o = newObject();
          for (final k in ownKeys(v)) {
            if (used.contains(k)) continue;
            alloc(1);
            o.props[k] = getProp(v, k, p.line);
          }
          _bind(rest, o, s, kind);
        }
      case ArrPat():
        final items = iterableToList(v, p.line);
        for (var i = 0; i < p.elements.length; i++) {
          final el = p.elements[i];
          if (el != null) _bind(el, i < items.length ? items[i] : jsUndefined, s, kind);
        }
        final rest = p.rest;
        if (rest != null) {
          _bind(rest, newArray(items.length > p.elements.length ? items.sublist(p.elements.length) : <Object?>[]), s, kind);
        }
    }
  }

  /// 0 = keep looping, 1 = leave the loop, 2 = propagate [c].
  int _loopCtl(_Completion c, Set<String>? labels) {
    if (c.kind == _kBreak) return (c.label == null || (labels?.contains(c.label) ?? false)) ? 1 : 2;
    if (c.kind == _kContinue) return (c.label == null || (labels?.contains(c.label) ?? false)) ? 0 : 2;
    return 2;
  }

  _Completion? _execLabeled(LabeledStmt st, Scope s) {
    final labels = <String>{st.label};
    var body = st.body;
    while (body is LabeledStmt) {
      labels.add(body.label);
      body = body.body;
    }
    _Completion? c;
    switch (body) {
      case ForStmt():
        c = _execFor(body, s, labels);
      case ForInOfStmt():
        c = _execForInOf(body, s, labels);
      case WhileStmt():
        c = _execWhile(body, s, labels);
      case DoWhileStmt():
        c = _execDoWhile(body, s, labels);
      case SwitchStmt():
        c = _execSwitch(body, s, labels);
      default:
        c = _exec(body, s);
    }
    if (c != null && c.kind == _kBreak && c.label != null && labels.contains(c.label)) return null;
    return c;
  }

  _Completion? _execWhile(WhileStmt st, Scope s, Set<String>? labels) {
    while (truthy(eval(st.test, s))) {
      final c = _exec(st.body, s);
      if (c != null) {
        final k = _loopCtl(c, labels);
        if (k == 1) break;
        if (k == 2) return c;
      }
    }
    return null;
  }

  _Completion? _execDoWhile(DoWhileStmt st, Scope s, Set<String>? labels) {
    do {
      final c = _exec(st.body, s);
      if (c != null) {
        final k = _loopCtl(c, labels);
        if (k == 1) break;
        if (k == 2) return c;
      }
    } while (truthy(eval(st.test, s)));
    return null;
  }

  Scope _copyScope(Scope from, Scope parent, List<String> names) {
    final n = Scope(parent);
    alloc(1);
    for (final name in names) {
      final b = from.vars[name]!;
      n.vars[name] = Binding(b.value, isConst: b.isConst, initialized: b.initialized);
    }
    return n;
  }

  _Completion? _execFor(ForStmt st, Scope s, Set<String>? labels) {
    var scope = s;
    List<String>? perIter;
    final init = st.init;
    if (init is VarDecl && init.kind != 'var') {
      scope = Scope(s);
      final names = [for (final d in init.decls) ...patternNames(d.target)];
      for (final n in names) {
        scope.vars[n] = Binding(jsUndefined, isConst: init.kind == 'const', initialized: false);
      }
      _execVarDecl(init, scope);
      if (init.kind == 'let') perIter = names;
    } else if (init != null) {
      _exec(init, s);
    }
    if (perIter != null) scope = _copyScope(scope, s, perIter);
    final test = st.test;
    final update = st.update;
    while (true) {
      step();
      if (test != null && !truthy(eval(test, scope))) break;
      final c = _exec(st.body, scope);
      if (c != null) {
        final k = _loopCtl(c, labels);
        if (k == 1) break;
        if (k == 2) return c;
      }
      if (perIter != null) scope = _copyScope(scope, s, perIter);
      if (update != null) eval(update, scope);
    }
    return null;
  }

  _Completion? _execForInOf(ForInOfStmt st, Scope s, Set<String>? labels) {
    final right = eval(st.right, s);
    _Completion? body(Object? v) {
      var iterScope = s;
      final kind = st.declKind;
      if (kind == 'let' || kind == 'const') {
        iterScope = Scope(s);
        _bind(st.target, v, iterScope, kind);
      } else {
        _bind(st.target, v, s, kind);
      }
      return _exec(st.body, iterScope);
    }

    if (st.isOf) {
      if (right is JsArray) {
        for (var i = 0; i < right.items.length; i++) {
          final c = body(right.items[i]);
          if (c != null) {
            final k = _loopCtl(c, labels);
            if (k == 1) break;
            if (k == 2) return c;
          }
        }
        return null;
      }
      if (right is String) {
        for (final r in right.runes) {
          final c = body(String.fromCharCode(r));
          if (c != null) {
            final k = _loopCtl(c, labels);
            if (k == 1) break;
            if (k == 2) return c;
          }
        }
        return null;
      }
      typeError('${describeValue(right)} is not iterable', st.line);
    }
    final keys = <String>[];
    if (right is JsObject) {
      keys.addAll(ownKeys(right));
      for (var p = right.proto; p != null; p = p.proto) {
        for (final k in orderedKeys(p.props.keys)) {
          if (!keys.contains(k)) keys.add(k);
        }
      }
    } else if (right is String) {
      keys.addAll(ownKeys(right));
    }
    alloc(keys.length);
    for (final k in keys) {
      final c = body(k);
      if (c != null) {
        final kk = _loopCtl(c, labels);
        if (kk == 1) break;
        if (kk == 2) return c;
      }
    }
    return null;
  }

  _Completion? _execTry(TryStmt st, Scope s) {
    _Completion? result;
    JsThrow? pending;
    try {
      result = _execBlock(st.block, s);
    } on JsThrow catch (e) {
      final handler = st.handler;
      if (handler != null) {
        try {
          final ns = Scope(s);
          final param = st.param;
          if (param != null) _bind(param, e.value, ns, 'let');
          result = _execBlock(handler, ns);
        } on JsThrow catch (e2) {
          if (st.finalizer == null) rethrow;
          pending = e2;
        }
      } else {
        pending = e;
      }
    }
    final fin = st.finalizer;
    if (fin != null) {
      final fc = _execBlock(fin, s);
      if (fc != null) return fc;
    }
    if (pending != null) throw pending;
    return result;
  }

  _Completion? _execSwitch(SwitchStmt st, Scope s, Set<String>? labels) {
    final d = eval(st.disc, s);
    var scope = s;
    if (!st.lex.isEmpty) {
      scope = Scope(s);
      _declareLex(st.lex, scope);
      _hoistBlockFunctions(st.lex, scope, s);
    }
    var start = -1;
    var defaultIdx = -1;
    for (var i = 0; i < st.cases.length; i++) {
      final test = st.cases[i].test;
      if (test == null) {
        defaultIdx = i;
        continue;
      }
      if (strictEquals(d, eval(test, scope))) {
        start = i;
        break;
      }
    }
    if (start < 0) start = defaultIdx;
    if (start < 0) return null;
    for (var j = start; j < st.cases.length; j++) {
      for (final stmt in st.cases[j].body) {
        final c = _exec(stmt, scope);
        if (c != null) {
          if (c.kind == _kBreak && (c.label == null || (labels?.contains(c.label) ?? false))) return null;
          return c;
        }
      }
    }
    return null;
  }

  // ------------------------------------------------------------------ expressions

  Object? eval(Expr e, Scope s) {
    step();
    switch (e) {
      case Ident():
        return lookup(e.name, s, e.line);
      case NumLit():
        return e.value;
      case StrLit():
        return e.value;
      case MemberExpr():
        return _evalMember(e, s);
      case CallExpr():
        return _evalCall(e, s);
      case BinaryExpr():
        final l = eval(e.left, s);
        final r = eval(e.right, s);
        return binary(e.op, l, r, e.line);
      case LogicalExpr():
        final l = eval(e.left, s);
        switch (e.op) {
          case '&&':
            return truthy(l) ? eval(e.right, s) : l;
          case '||':
            return truthy(l) ? l : eval(e.right, s);
          default:
            return isNullish(l) ? eval(e.right, s) : l;
        }
      case AssignExpr():
        return _evalAssign(e, s);
      case UnaryExpr():
        return _evalUnary(e, s);
      case UpdateExpr():
        return _evalUpdate(e, s);
      case CondExpr():
        return truthy(eval(e.test, s)) ? eval(e.cons, s) : eval(e.alt, s);
      case BoolLit():
        return e.value;
      case NullLit():
        return null;
      case TemplateLit():
        final b = StringBuffer(e.quasis[0]);
        for (var i = 0; i < e.exprs.length; i++) {
          b.write(toStr(eval(e.exprs[i], s)));
          b.write(e.quasis[i + 1]);
          allocString(b.length);
        }
        return b.toString();
      case ObjectLit():
        return _evalObject(e, s);
      case ArrayLit():
        final items = <Object?>[];
        for (final el in e.elements) {
          if (el == null) {
            items.add(jsUndefined);
          } else if (el is SpreadExpr) {
            items.addAll(iterableToList(eval(el.arg, s), el.line));
          } else {
            items.add(eval(el, s));
          }
        }
        return newArray(items);
      case FuncExpr():
        return _makeFunction(e.fn, s);
      case ThisExpr():
        return _thisValue(s);
      case NewExpr():
        final ctor = eval(e.callee, s);
        final args = _evalArgs(e.args, s);
        line = e.line;
        return construct(ctor, args, _describe(e.callee), e.line);
      case SeqExpr():
        Object? v = jsUndefined;
        for (final x in e.exprs) {
          v = eval(x, s);
        }
        return v;
      case OptionalChain():
        final v = eval(e.expr, s);
        return identical(v, _short) ? jsUndefined : v;
      case RegexLit():
        line = e.line;
        return makeRegExp(e.pattern, e.flags);
      case SpreadExpr():
        throwError('SyntaxError', 'Unexpected spread', e.line);
    }
  }

  Object? _evalObject(ObjectLit e, Scope s) {
    final o = newObject();
    for (final p in e.props) {
      if (p.kind == PropKind.spread) {
        final src = eval(p.value, s);
        if (src is JsObject || src is String) {
          for (final k in ownKeys(src)) {
            alloc(1);
            o.props[k] = getProp(src, k, e.line);
          }
        }
        continue;
      }
      final key = p.key ?? toStr(toKey(eval(p.computedKey!, s)));
      final v = eval(p.value, s);
      if (p.value is FuncExpr && v is Closure && v.name.isEmpty) v.name = key;
      if (!o.props.containsKey(key)) alloc(1);
      o.props[key] = v;
    }
    return o;
  }

  List<Object?> _evalArgs(List<Expr> args, Scope s) {
    if (args.isEmpty) return <Object?>[];
    final out = <Object?>[];
    for (final a in args) {
      if (a is SpreadExpr) {
        out.addAll(iterableToList(eval(a.arg, s), a.line));
      } else {
        out.add(eval(a, s));
      }
    }
    return out;
  }

  Object? _evalMember(MemberExpr e, Scope s) {
    final obj = eval(e.object, s);
    if (identical(obj, _short)) return _short;
    if (e.optional && isNullish(obj)) return _short;
    final key = e.name ?? toKey(eval(e.prop!, s));
    return getProp(obj, key, e.line);
  }

  String _describe(Expr e) {
    switch (e) {
      case Ident():
        return e.name;
      case MemberExpr():
        final base = _describe(e.object);
        return e.name != null ? '$base.${e.name}' : '$base[...]';
      case CallExpr():
        return '${_describe(e.callee)}(...)';
      case ThisExpr():
        return 'this';
      case OptionalChain():
        return _describe(e.expr);
      default:
        return 'expression';
    }
  }

  Object? _evalCall(CallExpr e, Scope s) {
    final callee = e.callee;
    Object? thisVal = jsUndefined;
    Object? fn;
    if (callee is MemberExpr) {
      final obj = eval(callee.object, s);
      if (identical(obj, _short)) return _short;
      if (callee.optional && isNullish(obj)) return _short;
      final key = callee.name ?? toKey(eval(callee.prop!, s));
      fn = getProp(obj, key, callee.line);
      thisVal = obj;
    } else {
      fn = eval(callee, s);
      if (identical(fn, _short)) return _short;
    }
    if (e.optional && isNullish(fn)) return _short;
    final args = _evalArgs(e.args, s);
    if (fn is! JsFunction) typeError('${_describe(callee)} is not a function', e.line);
    line = e.line;
    return callFunction(fn, thisVal, args);
  }

  Object? _evalAssign(AssignExpr e, Scope s) {
    final target = e.target;
    final op = e.op;
    if (op == '=') {
      if (target is IdentPat) {
        final v = _evalNamed(e.value, s, target);
        _assignIdent(target.name, v, s, e.line);
        return v;
      }
      if (target is MemberPat) {
        final m = target.member;
        final obj = eval(m.object, s);
        final key = m.name ?? toKey(eval(m.prop!, s));
        final v = eval(e.value, s);
        setProp(obj, key, v, e.line);
        return v;
      }
      final v = eval(e.value, s);
      _bind(target, v, s, null);
      return v;
    }
    Object? obj;
    Object key = '';
    Object? current;
    if (target is IdentPat) {
      current = lookup(target.name, s, e.line);
    } else if (target is MemberPat) {
      final m = target.member;
      obj = eval(m.object, s);
      key = m.name ?? toKey(eval(m.prop!, s));
      current = getProp(obj, key, e.line);
    } else {
      throwError('SyntaxError', 'Invalid left-hand side in assignment', e.line);
    }
    Object? v;
    switch (op) {
      case '&&=':
        if (!truthy(current)) return current;
        v = eval(e.value, s);
      case '||=':
        if (truthy(current)) return current;
        v = eval(e.value, s);
      case '??=':
        if (!isNullish(current)) return current;
        v = eval(e.value, s);
      default:
        v = binary(op.substring(0, op.length - 1), current, eval(e.value, s), e.line);
    }
    if (target is IdentPat) {
      _assignIdent(target.name, v, s, e.line);
    } else {
      setProp(obj, key, v, e.line);
    }
    return v;
  }

  Object? _evalUnary(UnaryExpr e, Scope s) {
    switch (e.op) {
      case 'typeof':
        final arg = e.arg;
        if (arg is Ident) {
          for (Scope? c = s; c != null; c = c.parent) {
            if (c.vars.containsKey(arg.name) || (c.args != null && arg.name == 'arguments')) {
              return typeOf(lookup(arg.name, s, e.line));
            }
          }
          return 'undefined';
        }
        final v = eval(arg, s);
        return typeOf(identical(v, _short) ? jsUndefined : v);
      case 'delete':
        final arg = e.arg;
        final inner = arg is OptionalChain ? arg.expr : arg;
        if (inner is MemberExpr) {
          final obj = eval(inner.object, s);
          if (identical(obj, _short) || (inner.optional && isNullish(obj))) return true;
          final key = inner.name ?? toKey(eval(inner.prop!, s));
          return deleteProp(obj, key, e.line);
        }
        if (arg is Ident) return false;
        eval(arg, s);
        return true;
      case '!':
        return !truthy(eval(e.arg, s));
      case '-':
        return -toNumber(eval(e.arg, s));
      case '+':
        return toNumber(eval(e.arg, s));
      case '~':
        return (~toInt32(eval(e.arg, s))).toDouble();
      case 'void':
        eval(e.arg, s);
        return jsUndefined;
    }
    throwError('SyntaxError', 'Unknown operator ${e.op}', e.line);
  }

  Object? _evalUpdate(UpdateExpr e, Scope s) {
    final delta = e.op == '++' ? 1.0 : -1.0;
    final target = e.target;
    if (target is Ident) {
      final old = toNumber(lookup(target.name, s, e.line));
      final nv = old + delta;
      _assignIdent(target.name, nv, s, e.line);
      return e.prefix ? nv : old;
    }
    final m = target as MemberExpr;
    final obj = eval(m.object, s);
    final key = m.name ?? toKey(eval(m.prop!, s));
    final old = toNumber(getProp(obj, key, e.line));
    final nv = old + delta;
    setProp(obj, key, nv, e.line);
    return e.prefix ? nv : old;
  }

  /// Relational comparison `a < b`; null when undefined (NaN involved).
  bool? _less(Object? a, Object? b) {
    final pa = toPrimitive(a, 'number');
    final pb = toPrimitive(b, 'number');
    if (pa is String && pb is String) return pa.compareTo(pb) < 0;
    final na = toNumber(pa);
    final nb = toNumber(pb);
    if (na.isNaN || nb.isNaN) return null;
    return na < nb;
  }

  Object? binary(String op, Object? a, Object? b, int atLine) {
    switch (op) {
      case '+':
        if (a is double && b is double) return a + b;
        if (a is String && b is String) {
          allocString(a.length + b.length);
          return a + b;
        }
        final pa = toPrimitive(a);
        final pb = toPrimitive(b);
        if (pa is String || pb is String) {
          final sa = toStr(pa);
          final sb = toStr(pb);
          allocString(sa.length + sb.length);
          return sa + sb;
        }
        return toNumber(pa) + toNumber(pb);
      case '-':
        return toNumber(a) - toNumber(b);
      case '*':
        return toNumber(a) * toNumber(b);
      case '/':
        return toNumber(a) / toNumber(b);
      case '%':
        final x = toNumber(a);
        final y = toNumber(b);
        if (y == 0 || x.isInfinite || x.isNaN || y.isNaN) return double.nan;
        if (y.isInfinite) return x;
        return x.remainder(y);
      case '**':
        return jsPow(toNumber(a), toNumber(b));
      case '===':
        return strictEquals(a, b);
      case '!==':
        return !strictEquals(a, b);
      case '==':
        return looseEquals(a, b);
      case '!=':
        return !looseEquals(a, b);
      case '<':
        return _less(a, b) ?? false;
      case '>':
        return _less(b, a) ?? false;
      case '<=':
        final r = _less(b, a);
        return r == null ? false : !r;
      case '>=':
        final r = _less(a, b);
        return r == null ? false : !r;
      case '&':
        return (toInt32(a) & toInt32(b)).toDouble();
      case '|':
        return toInt32Of((toInt32(a) | toInt32(b)).toDouble()).toDouble();
      case '^':
        return toInt32Of((toInt32(a) ^ toInt32(b)).toDouble()).toDouble();
      case '<<':
        return toInt32Of(((toInt32(a) << (toUint32Of(toNumber(b)) & 31)) & 0xFFFFFFFF).toDouble()).toDouble();
      case '>>':
        return (toInt32(a) >> (toUint32Of(toNumber(b)) & 31)).toDouble();
      case '>>>':
        return (toUint32Of(toNumber(a)) >> (toUint32Of(toNumber(b)) & 31)).toDouble();
      case 'instanceof':
        return instanceOf(a, b, atLine);
      case 'in':
        if (b is! JsObject) typeError("Cannot use 'in' operator to search for '${toStr(a)}' in ${describeValue(b)}", atLine);
        return hasProperty(b, toStr(toKey(a)));
    }
    throwError('SyntaxError', 'Unknown operator $op', atLine);
  }
}

double jsPow(double x, double y) {
  if (y.isNaN) return double.nan;
  if (y == 0) return 1;
  if ((x == 1 || x == -1) && y.isInfinite) return double.nan;
  return math.pow(x, y).toDouble();
}
