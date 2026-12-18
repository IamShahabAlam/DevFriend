/// Chai BDD subset behind `pm.expect` and `pm.response.to`, with Chai-style failure messages.
/// Any chain outside the subset stops the script with `ScriptOutcome.unsupported`, naming the chain.
library;

import 'dart:convert';

import 'js_inspect.dart';
import 'js_interpreter.dart';
import 'js_values.dart';
import 'script_api.dart';
import 'script_catalog.dart';

/// `pm.response`: carries the response snapshot so assertions can read it.
class ResponseHost extends JsObject {
  ResponseHost(this.chai, this.response) {
    hostReadOnly = true;
  }
  final Chai chai;
  final ScriptResponse response;

  @override
  Object? hostGet(String key) => key == 'to' ? chai.expect(this, root: 'pm.response.to') : absent;

  String? header(String name) {
    final n = name.toLowerCase();
    for (final h in response.headers) {
      if (h.key.toLowerCase() == n) return h.value;
    }
    return null;
  }

  /// Parsed body, or the parse error message.
  (Object?, String?) parsedJson() {
    try {
      return (jsonDecode(response.bodyText), null);
    } on FormatException catch (e) {
      return (null, e.message);
    }
  }
}

class Assertion extends JsObject {
  Assertion(this.chai, this.obj, this.root, this.customMessage) {
    hostReadOnly = true;
  }
  final Chai chai;
  Object? obj;
  final String root;
  final String? customMessage;
  bool negate = false;
  bool deep = false;
  bool any = false;
  bool contains = false;
  bool lengthFlag = false;
  bool nested = false;
  bool own = false;
  final List<String> path = [];

  @override
  Object? hostGet(String key) => chai.chain(this, key);
}

/// A Chai "chainable method" (`include`, `length`, `a`): callable, and also continues the chain.
class _Chainable extends NativeFunction {
  _Chainable(this.assertion, String name, NativeFn fn) : super(name, 1, fn) {
    hostReadOnly = true;
  }
  final Assertion assertion;

  @override
  Object? hostGet(String key) => assertion.chai.chain(assertion, key);
}

class Chai {
  Chai(this.it);
  final Interpreter it;

  Assertion expect(Object? value, {String root = 'pm.expect(…)', String? message}) {
    it.alloc(1);
    return Assertion(this, value, root, message);
  }

  static Object? _a(List<Object?> args, int i) => i < args.length ? args[i] : jsUndefined;

  String d(Object? v) => chaiDisplay(it, v);

  void _check(Assertion a, bool cond, String pos, String neg) {
    if (a.negate ? !cond : cond) return;
    final msg = a.negate ? neg : pos;
    it.throwError('AssertionError', a.customMessage == null ? msg : '${a.customMessage}: $msg');
  }

  NativeFunction _method(Assertion a, String name, void Function(List<Object?> args) body) {
    it.alloc(1);
    final f = NativeFunction(name, 1, (self, args) {
      body(args);
      return a;
    });
    f.hostReadOnly = true;
    return f;
  }

  Never _unsupported(Assertion a) {
    final name = '${a.root}.${a.path.join('.')}';
    if (!it.unsupportedHits.contains(name)) it.unsupportedHits.add(name);
    throw ScriptAbort(ScriptOutcome.unsupported, "$name is not supported by DevFriend's pm.expect (line ${it.line}).", api: name);
  }

  Object? chain(Assertion a, String key) {
    a.path.add(key);
    if (chaiLanguageChains.contains(key)) return a;
    final resp = a.obj is ResponseHost ? a.obj as ResponseHost : null;
    if (resp != null && chaiResponseWords.contains(key)) return _responseWord(a, resp, key);
    switch (key) {
      case 'not':
        a.negate = !a.negate;
        return a;
      case 'deep':
        a.deep = true;
        return a;
      case 'any':
        a.any = true;
        return a;
      case 'all':
        a.any = false;
        return a;
      case 'own':
        a.own = true;
        return a;
      case 'nested':
        a.nested = true;
        return a;
      case 'finite':
        final o = a.obj;
        _check(a, o is double && o.isFinite, 'expected ${d(o)} to be a finite number', 'expected ${d(o)} to not be a finite number');
        return a;
      case 'instanceOf':
      case 'instanceof':
        return _method(a, key, (args) {
          final ctor = _a(args, 0);
          final name = ctor is JsFunction ? ctor.name : it.toStr(ctor);
          _check(a, it.instanceOf(a.obj, ctor, it.line), 'expected ${d(a.obj)} to be an instance of $name',
              'expected ${d(a.obj)} to not be an instance of $name');
        });
      case 'closeTo':
      case 'approximately':
        return _method(a, key, (args) {
          final o = a.obj;
          final exp = _a(args, 0);
          final delta = _a(args, 1);
          if (o is! double) it.throwError('AssertionError', 'expected ${d(o)} to be a number');
          if (exp is! double || delta is! double) it.throwError('AssertionError', 'the arguments to closeTo or approximately must be numbers');
          _check(a, (o - exp).abs() <= delta, 'expected ${d(o)} to be close to ${d(exp)} +/- ${d(delta)}',
              'expected ${d(o)} not to be close to ${d(exp)} +/- ${d(delta)}');
        });
      case 'satisfy':
      case 'satisfies':
        return _method(a, key, (args) {
          final f = _a(args, 0);
          if (f is! JsFunction) it.typeError('satisfy expects a function');
          final ok = truthy(it.callFunction(f, jsUndefined, [a.obj]));
          _check(a, ok, 'expected ${d(a.obj)} to satisfy ${d(f)}', 'expected ${d(a.obj)} to not satisfy ${d(f)}');
        });
      case 'string':
        return _method(a, key, (args) {
          final o = a.obj;
          if (o is! String) it.throwError('AssertionError', 'expected ${d(o)} to be a string');
          final s = it.toStr(_a(args, 0));
          _check(a, o.contains(s), 'expected ${d(o)} to contain ${d(s)}', 'expected ${d(o)} to not contain ${d(s)}');
        });
      case 'ownProperty':
      case 'haveOwnProperty':
        a.own = true;
        return _method(a, key, (args) => _property(a, args));
      case 'throw':
      case 'throws':
      case 'Throw':
        return _method(a, key, (args) => _throws(a, args));
      case 'include':
      case 'includes':
      case 'contain':
      case 'contains':
        a.contains = true;
        it.alloc(1);
        return _Chainable(a, key, (self, args) {
          _include(a, _a(args, 0));
          return a;
        });
      case 'length':
        a.lengthFlag = true;
        it.alloc(1);
        return _Chainable(a, key, (self, args) {
          _lengthOf(a, _a(args, 0));
          return a;
        });
      case 'a':
      case 'an':
        it.alloc(1);
        return _Chainable(a, key, (self, args) {
          _type(a, _a(args, 0));
          return a;
        });
      case 'ok':
        if (resp != null) {
          _statusCode(a, resp, 200);
        } else {
          _check(a, truthy(a.obj), 'expected ${d(a.obj)} to be truthy', 'expected ${d(a.obj)} to be falsy');
        }
        return a;
      case 'true':
        _check(a, a.obj == true, 'expected ${d(a.obj)} to be true', 'expected ${d(a.obj)} to be false');
        return a;
      case 'false':
        _check(a, a.obj == false, 'expected ${d(a.obj)} to be false', 'expected ${d(a.obj)} to be true');
        return a;
      case 'null':
        _check(a, a.obj == null, 'expected ${d(a.obj)} to be null', 'expected ${d(a.obj)} not to be null');
        return a;
      case 'undefined':
        _check(a, a.obj is JsUndefined, 'expected ${d(a.obj)} to be undefined', 'expected ${d(a.obj)} not to be undefined');
        return a;
      case 'NaN':
        final o = a.obj;
        _check(a, o is double && o.isNaN, 'expected ${d(o)} to be NaN', 'expected ${d(o)} not to be NaN');
        return a;
      case 'exist':
        _check(a, !isNullish(a.obj), 'expected ${d(a.obj)} to exist', 'expected ${d(a.obj)} to not exist');
        return a;
      case 'empty':
        final o = a.obj;
        bool isEmpty;
        if (o is String) {
          isEmpty = o.isEmpty;
        } else if (o is JsArray) {
          isEmpty = o.items.isEmpty;
        } else if (o is JsObject && o is! JsFunction) {
          isEmpty = it.ownKeys(o).isEmpty;
        } else {
          it.typeError('.empty was passed non-string primitive ${d(o)}');
        }
        _check(a, isEmpty, 'expected ${d(o)} to be empty', 'expected ${d(o)} not to be empty');
        return a;
      case 'equal':
      case 'equals':
      case 'eq':
        return _method(a, key, (args) => _equal(a, _a(args, 0), a.deep));
      case 'eql':
      case 'eqls':
        return _method(a, key, (args) => _equal(a, _a(args, 0), true));
      case 'above':
      case 'gt':
      case 'greaterThan':
        return _method(a, key, (args) => _compare(a, 'above', _a(args, 0)));
      case 'below':
      case 'lt':
      case 'lessThan':
        return _method(a, key, (args) => _compare(a, 'below', _a(args, 0)));
      case 'least':
      case 'gte':
        return _method(a, key, (args) => _compare(a, 'least', _a(args, 0)));
      case 'most':
      case 'lte':
        return _method(a, key, (args) => _compare(a, 'most', _a(args, 0)));
      case 'within':
        return _method(a, key, (args) => _within(a, _a(args, 0), _a(args, 1)));
      case 'oneOf':
        return _method(a, key, (args) {
          final list = _a(args, 0);
          if (list is! JsArray) it.typeError('oneOf expects an array');
          final found = list.items.any((x) => a.deep ? deepEquals(it, x, a.obj) : strictEquals(x, a.obj));
          _check(a, found, 'expected ${d(a.obj)} to be one of ${d(list)}', 'expected ${d(a.obj)} to not be one of ${d(list)}');
        });
      case 'match':
      case 'matches':
        return _method(a, key, (args) {
          final re = _a(args, 0);
          if (re is! JsRegExp) it.typeError('match expects a regular expression');
          final s = it.toStr(a.obj);
          _check(a, re.re.hasMatch(s), 'expected ${d(a.obj)} to match /${re.source}/${re.flags}',
              'expected ${d(a.obj)} not to match /${re.source}/${re.flags}');
        });
      case 'keys':
      case 'key':
        return _method(a, key, (args) => _keys(a, args));
      case 'members':
        return _method(a, key, (args) => _members(a, _a(args, 0)));
      case 'property':
        return _method(a, key, (args) => _property(a, args));
      case 'lengthOf':
        return _method(a, key, (args) => _lengthOf(a, _a(args, 0)));
    }
    _unsupported(a);
  }

  void _equal(Assertion a, Object? exp, bool deep) {
    final cond = deep ? deepEquals(it, a.obj, exp) : strictEquals(a.obj, exp);
    final w = deep ? 'deeply equal' : 'equal';
    _check(a, cond, 'expected ${d(a.obj)} to $w ${d(exp)}', 'expected ${d(a.obj)} to not $w ${d(exp)}');
  }

  static String chaiType(Object? v) {
    if (v == null) return 'null';
    if (v is JsUndefined) return 'undefined';
    if (v is String) return 'string';
    if (v is double) return 'number';
    if (v is bool) return 'boolean';
    if (v is JsArray) return 'array';
    if (v is JsFunction) return 'function';
    if (v is JsRegExp) return 'regexp';
    if (v is JsDate) return 'date';
    if (v is JsError) return 'error';
    return 'object';
  }

  void _type(Assertion a, Object? t) {
    final type = it.toStr(t).toLowerCase();
    final article = RegExp('^[aeiou]').hasMatch(type) ? 'an' : 'a';
    _check(a, chaiType(a.obj) == type, 'expected ${d(a.obj)} to be $article $type', 'expected ${d(a.obj)} not to be $article $type');
  }

  void _include(Assertion a, Object? val) {
    final o = a.obj;
    bool cond;
    if (o is String) {
      cond = o.contains(it.toStr(val));
    } else if (o is JsArray) {
      cond = o.items.any((x) => a.deep ? deepEquals(it, x, val) : strictEquals(x, val));
    } else if (o is JsObject && o is! JsFunction && val is JsObject) {
      cond = it.ownKeys(val).every((k) {
        if (!it.hasOwn(o, k)) return false;
        final x = it.getProp(o, k, it.line);
        final y = it.getProp(val, k, it.line);
        return a.deep ? deepEquals(it, x, y) : strictEquals(x, y);
      });
    } else {
      it.typeError('the given combination of arguments (${chaiType(o)} and ${chaiType(val)}) is invalid for this assertion. '
          'You can use an array, an object or a string instead of a ${chaiType(o)}');
    }
    final w = a.deep ? 'deep include' : 'include';
    _check(a, cond, 'expected ${d(o)} to $w ${d(val)}', 'expected ${d(o)} to not $w ${d(val)}');
  }

  int? _lengthOfValue(Object? o) {
    if (o is String) return o.length;
    if (o is JsArray) return o.items.length;
    return null;
  }

  void _lengthOf(Assertion a, Object? n) {
    final len = _lengthOfValue(a.obj);
    if (len == null) it.throwError('AssertionError', 'expected ${d(a.obj)} to have property \'length\'');
    final exp = it.toNumber(n);
    _check(a, len == exp, 'expected ${d(a.obj)} to have a length of ${d(n)} but got $len',
        'expected ${d(a.obj)} to not have a length of $len');
  }

  void _compare(Assertion a, String kind, Object? n) {
    final o = a.obj;
    double actual;
    if (a.lengthFlag) {
      final len = _lengthOfValue(o);
      if (len == null) it.throwError('AssertionError', 'expected ${d(o)} to have property \'length\'');
      actual = len.toDouble();
    } else if (o is double) {
      actual = o;
    } else if (o is JsDate) {
      actual = o.time;
    } else {
      it.throwError('AssertionError', 'expected ${d(o)} to be a number or a date');
    }
    final exp = n is JsDate ? n.time : (n is double ? n : null);
    if (exp == null) it.throwError('AssertionError', 'the argument to $kind must be a number');
    final cond = switch (kind) {
      'above' => actual > exp,
      'below' => actual < exp,
      'least' => actual >= exp,
      _ => actual <= exp,
    };
    final words = const {
      'above': ('above', 'at most'),
      'below': ('below', 'at least'),
      'least': ('at least', 'below'),
      'most': ('at most', 'above'),
    }[kind]!;
    if (a.lengthFlag) {
      _check(a, cond, 'expected ${d(o)} to have a length ${words.$1} ${d(n)} but got ${numberToString(actual)}',
          'expected ${d(o)} to not have a length ${words.$1} ${d(n)}');
    } else {
      _check(a, cond, 'expected ${d(o)} to be ${words.$1} ${d(n)}', 'expected ${d(o)} to be ${words.$2} ${d(n)}');
    }
  }

  void _within(Assertion a, Object? lo, Object? hi) {
    final o = a.obj;
    double actual;
    if (a.lengthFlag) {
      final len = _lengthOfValue(o);
      if (len == null) it.throwError('AssertionError', 'expected ${d(o)} to have property \'length\'');
      actual = len.toDouble();
    } else if (o is double) {
      actual = o;
    } else {
      it.throwError('AssertionError', 'expected ${d(o)} to be a number or a date');
    }
    final l = it.toNumber(lo);
    final h = it.toNumber(hi);
    final range = '${numberToString(l)}..${numberToString(h)}';
    final what = a.lengthFlag ? 'have a length within' : 'be within';
    _check(a, actual >= l && actual <= h, 'expected ${d(o)} to $what $range', 'expected ${d(o)} to not $what $range');
  }

  void _keys(Assertion a, List<Object?> args) {
    final o = a.obj;
    if (o is! JsObject || o is JsFunction) it.typeError('.keys requires an object target, got ${chaiType(o)}');
    List<String> keys;
    final first = _a(args, 0);
    if (args.length == 1 && first is JsArray) {
      keys = [for (final x in first.items) it.toStr(x)];
    } else if (args.length == 1 && first is JsObject && first is! JsFunction) {
      keys = it.ownKeys(first);
    } else {
      keys = [for (final x in args) it.toStr(x)];
    }
    if (keys.isEmpty) it.throwError('Error', 'keys required');
    final actual = it.ownKeys(o);
    final bool cond;
    if (a.any) {
      cond = keys.any(actual.contains);
    } else {
      cond = keys.every(actual.contains) && (a.contains || actual.length == keys.length);
    }
    final shown = [for (final k in keys) d(k)];
    var str = shown.length > 1
        ? '${shown.sublist(0, shown.length - 1).join(', ')}, ${a.any ? 'or' : 'and'} ${shown.last}'
        : shown.first;
    str = '${shown.length > 1 ? 'keys' : 'key'} $str';
    str = '${a.contains ? 'contain' : 'have'} $str';
    _check(a, cond, 'expected ${d(o)} to $str', 'expected ${d(o)} to not $str');
  }

  void _members(Assertion a, Object? set) {
    final o = a.obj;
    if (o is! JsArray || set is! JsArray) it.typeError('.members requires arrays');
    bool has(List<Object?> list, Object? x) => list.any((y) => a.deep ? deepEquals(it, x, y) : strictEquals(x, y));
    if (a.contains) {
      _check(a, set.items.every((x) => has(o.items, x)), 'expected ${d(o)} to be a superset of ${d(set)}',
          'expected ${d(o)} to not be a superset of ${d(set)}');
    } else {
      final cond = o.items.length == set.items.length && set.items.every((x) => has(o.items, x)) && o.items.every((x) => has(set.items, x));
      _check(a, cond, 'expected ${d(o)} to have the same members as ${d(set)}',
          'expected ${d(o)} to not have the same members as ${d(set)}');
    }
  }

  /// Whether [o] has [name] (own only when [own]) and its value.
  (bool, Object?) _lookup(Object? o, String name, {required bool own}) {
    bool has;
    if (own) {
      has = it.hasOwn(o, name);
    } else if (o is JsObject) {
      has = it.hasProperty(o, name);
    } else if (o is String) {
      has = name == 'length' || (arrayIndexOf(name) >= 0 && arrayIndexOf(name) < o.length);
    } else {
      has = false;
    }
    return (has, has ? it.getProp(o, name, it.line) : jsUndefined);
  }

  void _property(Assertion a, List<Object?> args) {
    final o = a.obj;
    if (isNullish(o)) it.throwError('AssertionError', 'Target cannot be null or undefined.');
    final name = it.toStr(_a(args, 0));
    var has = false;
    Object? actual = jsUndefined;
    if (a.nested) {
      Object? cur = o;
      has = true;
      for (final m in _pathToken.allMatches(name)) {
        final part = m.group(1) ?? m.group(2) ?? m.group(3) ?? m.group(4)!;
        if (isNullish(cur)) {
          has = false;
          break;
        }
        final (h, v) = _lookup(cur, part, own: false);
        if (!h) {
          has = false;
          break;
        }
        cur = v;
      }
      if (has) actual = cur;
    } else {
      (has, actual) = _lookup(o, name, own: a.own);
    }
    final w = [if (a.deep) 'deep', if (a.nested) 'nested', if (a.own && !a.nested) 'own', 'property'].join(' ');
    if (args.length > 1) {
      final exp = args[1];
      final cond = has && (a.deep ? deepEquals(it, actual, exp) : strictEquals(actual, exp));
      _check(a, cond, 'expected ${d(o)} to have $w ${d(name)} of ${d(exp)}, but got ${d(actual)}',
          'expected ${d(o)} to not have $w ${d(name)} of ${d(exp)}');
    } else {
      _check(a, has, 'expected ${d(o)} to have $w ${d(name)}', 'expected ${d(o)} to not have $w ${d(name)}');
    }
    a.obj = actual;
  }

  void _throws(Assertion a, List<Object?> args) {
    final f = a.obj;
    if (f is! JsFunction) it.throwError('AssertionError', 'expected ${d(f)} to be a function');
    JsThrow? caught;
    try {
      it.callFunction(f, jsUndefined, const []);
    } on JsThrow catch (e) {
      caught = e;
    }
    Object? errorLike = _a(args, 0);
    Object? msgMatcher = _a(args, 1);
    if (errorLike is String || errorLike is JsRegExp) {
      msgMatcher = errorLike;
      errorLike = jsUndefined;
    }
    final thrown = caught?.value;
    String messageOf(Object? v) => v is JsError ? v.message : it.toStr(v);
    var cond = caught != null;
    final expected = <String>[];
    if (errorLike is JsFunction) {
      expected.add(errorLike.name);
      cond = cond && it.instanceOf(thrown, errorLike, it.line);
    } else if (errorLike is JsError) {
      expected.add(d(errorLike));
      cond = cond && identical(thrown, errorLike);
    }
    if (msgMatcher is String) {
      expected.add('error including ${d(msgMatcher)}');
      cond = cond && messageOf(thrown).contains(msgMatcher);
    } else if (msgMatcher is JsRegExp) {
      expected.add('error matching /${msgMatcher.source}/${msgMatcher.flags}');
      cond = cond && msgMatcher.re.hasMatch(messageOf(thrown));
    }
    final what = expected.isEmpty ? 'an error' : expected.join(' with ');
    final got = caught == null ? '' : ' but ${d(thrown)} was thrown';
    _check(a, cond, 'expected ${d(f)} to throw $what${caught == null ? '' : got}', 'expected ${d(f)} to not throw $what$got');
  }

  // ------------------------------------------------------------------ response assertions

  void _statusCode(Assertion a, ResponseHost r, int code) {
    _check(a, r.response.code == code, 'expected response code to be $code but found ${r.response.code}',
        'expected response code to not be $code but found ${r.response.code}');
  }

  void _statusClass(Assertion a, ResponseHost r, List<int> classes) {
    final c = r.response.code ~/ 100;
    final label = classes.map((x) => '${x}XX').join(' or ');
    _check(a, classes.contains(c), 'expected response code to be $label but found ${r.response.code}',
        'expected response code to not be $label but found ${r.response.code}');
  }

  Object? _responseWord(Assertion a, ResponseHost r, String key) {
    switch (key) {
      case 'success':
        _statusClass(a, r, [2]);
      case 'info':
        _statusClass(a, r, [1]);
      case 'redirection':
        _statusClass(a, r, [3]);
      case 'clientError':
        _statusClass(a, r, [4]);
      case 'serverError':
        _statusClass(a, r, [5]);
      case 'error':
        _statusClass(a, r, [4, 5]);
      case 'accepted':
        _statusCode(a, r, 202);
      case 'badRequest':
        _statusCode(a, r, 400);
      case 'unauthorized':
        _statusCode(a, r, 401);
      case 'forbidden':
        _statusCode(a, r, 403);
      case 'notFound':
        _statusCode(a, r, 404);
      case 'notAcceptable':
        _statusCode(a, r, 406);
      case 'rateLimited':
        _statusCode(a, r, 429);
      case 'json':
        final (_, err) = r.parsedJson();
        _check(a, err == null, 'expected response body to be a valid json but got error $err',
            'expected response body not to be a valid json');
      case 'withBody':
        _check(a, r.response.bodyText.isNotEmpty, 'expected response to have content in body',
            'expected response to not have content in body');
      case 'status':
        return _method(a, key, (args) {
          final x = _a(args, 0);
          if (x is String) {
            _check(a, r.response.status == x, 'expected response to have status reason ${d(x)} but got ${d(r.response.status)}',
                'expected response to not have status reason ${d(x)}');
          } else {
            final code = it.toNumber(x);
            _check(a, r.response.code == code, 'expected response to have status code ${d(x)} but got ${r.response.code}',
                'expected response to not have status code ${r.response.code}');
          }
        });
      case 'header':
        return _method(a, key, (args) {
          final name = it.toStr(_a(args, 0));
          final actual = r.header(name);
          if (args.length > 1) {
            final exp = it.toStr(args[1]);
            _check(a, actual == exp, "expected '$name' response header to be ${d(exp)} but got ${d(actual ?? jsUndefined)}",
                "expected '$name' response header to not be ${d(exp)}");
          } else {
            _check(a, actual != null, "expected response to have header with key '$name'",
                "expected response to not have header with key '$name'");
          }
        });
      case 'body':
        return _method(a, key, (args) {
          final body = r.response.bodyText;
          if (args.isEmpty || args[0] is JsUndefined) {
            _check(a, body.isNotEmpty, 'expected response to have content in body', 'expected response to not have content in body');
            return;
          }
          final exp = args[0];
          if (exp is String) {
            _check(a, body == exp, 'expected response body to equal ${d(exp)} but got ${d(body)}',
                'expected response body to not equal ${d(exp)}');
          } else {
            final (json, err) = r.parsedJson();
            final actual = err == null ? _toJs(json) : jsUndefined;
            _check(a, err == null && deepEquals(it, actual, exp), 'expected response body json to equal ${d(exp)} but got ${d(actual)}',
                'expected response body json to not equal ${d(exp)}');
          }
        });
      case 'jsonBody':
        return _method(a, key, (args) {
          final (json, err) = r.parsedJson();
          if (args.isEmpty || args[0] is JsUndefined) {
            _check(a, err == null, 'expected response body to be a valid json but got error $err',
                'expected response body not to be a valid json');
            return;
          }
          if (err != null) it.throwError('AssertionError', 'expected response body to be a valid json but got error $err');
          final path = it.toStr(args[0]);
          final (found, value) = jsonPathLookup(json, path);
          if (args.length > 1) {
            final actual = found ? _toJs(value) : jsUndefined;
            _check(a, found && deepEquals(it, actual, args[1]),
                'expected response body json at ${d(path)} to equal ${d(args[1])} but got ${d(actual)}',
                'expected response body json at ${d(path)} to not equal ${d(args[1])}');
          } else {
            _check(a, found, 'expected response body json to have path ${d(path)}',
                'expected response body json to not have path ${d(path)}');
          }
        });
    }
    return a;
  }

  Object? _toJs(Object? json) {
    if (json == null || json is String || json is bool) return json;
    if (json is num) return json.toDouble();
    if (json is List) return it.newArray([for (final x in json) _toJs(x)]);
    if (json is Map) {
      final o = it.newObject();
      json.forEach((k, v) => o.props['$k'] = _toJs(v));
      return o;
    }
    return jsUndefined;
  }
}

final RegExp _pathToken = RegExp(r'''([^.\[\]]+)|\[(\d+)\]|\["([^"]*)"\]|\['([^']*)'\]''');

/// Lodash-style path lookup (`data.items[0].id`) in a decoded JSON tree.
(bool, Object?) jsonPathLookup(Object? json, String path) {
  Object? cur = json;
  for (final m in _pathToken.allMatches(path)) {
    final key = m.group(1) ?? m.group(2) ?? m.group(3) ?? m.group(4)!;
    if (cur is Map) {
      if (!cur.containsKey(key)) return (false, null);
      cur = cur[key];
    } else if (cur is List) {
      final i = int.tryParse(key);
      if (i == null || i < 0 || i >= cur.length) return (false, null);
      cur = cur[i];
    } else {
      return (false, null);
    }
  }
  return (true, cur);
}

/// Chai `deep-eql` subset over sandbox values.
bool deepEquals(Interpreter it, Object? x, Object? y, [int depth = 0]) {
  if (depth > 200) throw ScriptAbort(ScriptOutcome.resourceLimit, 'Deep equality nested too deeply.');
  it.step();
  if (x is double && y is double) return x == y || (x.isNaN && y.isNaN);
  if (strictEquals(x, y)) return true;
  if (x is JsDate && y is JsDate) return x.time == y.time || (x.time.isNaN && y.time.isNaN);
  if (x is JsRegExp && y is JsRegExp) return x.source == y.source && x.flags == y.flags;
  if (x is JsArray && y is JsArray) {
    if (x.items.length != y.items.length) return false;
    for (var i = 0; i < x.items.length; i++) {
      if (!deepEquals(it, x.items[i], y.items[i], depth + 1)) return false;
    }
    return true;
  }
  if (x is JsArray || y is JsArray || x is JsFunction || y is JsFunction) return false;
  if (x is JsError && y is JsError) return x.errorName == y.errorName && x.message == y.message;
  if (x is JsObject && y is JsObject) {
    final kx = it.ownKeys(x);
    final ky = it.ownKeys(y);
    if (kx.length != ky.length) return false;
    for (final k in kx) {
      if (!y.props.containsKey(k)) return false;
      if (!deepEquals(it, x.props[k], y.props[k], depth + 1)) return false;
    }
    return true;
  }
  return false;
}
