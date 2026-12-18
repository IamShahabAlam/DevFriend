/// Global objects and prototype methods available to sandboxed scripts. Every binding is created here,
/// per interpreter, so nothing persists between runs and nothing outside this file is reachable.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'js_interpreter.dart';
import 'js_json.dart';
import 'js_values.dart';

/// Global names that exist in Postman/Node/browsers but are deliberately absent here. Using one stops the
/// script with `ScriptOutcome.unsupported` (and `analyze()` flags it statically).
const List<String> unsupportedGlobalNames = [
  // Required by the DevFriend contract (spec §9.8).
  'require', 'eval', 'Function', 'setTimeout', 'setInterval', 'setImmediate', 'clearTimeout', 'clearInterval', //
  'clearImmediate', 'xml2Json', 'cheerio', 'CryptoJS', '_', 'tv4',
  // Legacy Postman sandbox globals.
  'tests', 'responseBody', 'responseCode', 'responseHeaders', 'responseTime', 'responseCookies', 'request',
  'environment', 'globals', 'data', 'iteration',
  // Node / browser APIs outside the subset.
  'Buffer', 'URL', 'URLSearchParams', 'Promise', 'fetch', 'XMLHttpRequest', 'Map', 'Set', 'WeakMap', 'WeakSet',
  'Symbol', 'Proxy', 'Reflect', 'Intl', 'BigInt', 'globalThis', 'window', 'self', 'global', 'process', 'module',
  'exports', 'structuredClone', 'TextEncoder', 'TextDecoder', 'queueMicrotask', 'crypto',
];

void installBuiltins(Interpreter it) => _Builtins(it).install();

const List<String> _weekdays = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
const List<String> _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// Parses the date formats scripts commonly use (ISO 8601 and RFC 1123 HTTP dates). NaN when unknown.
double parseJsDate(String input) {
  final s = input.trim();
  if (RegExp(r'^[+-]?\d{4,6}(-\d{2}(-\d{2})?)?$').hasMatch(s)) {
    var t = s;
    if (t.length == 4 || (t.length == 5 && (t[0] == '+' || t[0] == '-'))) t = '$t-01';
    if (RegExp(r'-\d{2}$').hasMatch(t) && !RegExp(r'-\d{2}-\d{2}$').hasMatch(t)) t = '$t-01';
    final d = DateTime.tryParse('${t}T00:00:00Z');
    return d == null ? double.nan : d.millisecondsSinceEpoch.toDouble();
  }
  if (RegExp(r'^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}').hasMatch(s)) {
    final d = DateTime.tryParse(s);
    return d == null ? double.nan : d.millisecondsSinceEpoch.toDouble();
  }
  final m = RegExp(
    r'^(?:[A-Za-z]{3},?\s+)?(\d{1,2})[\s-]+([A-Za-z]{3})[\s-]+(\d{4})\s+(\d{1,2}):(\d{2})(?::(\d{2}))?\s*(GMT|UTC|Z|[+-]\d{4})?$',
  ).firstMatch(s);
  if (m != null) {
    final mon = _months.indexWhere((x) => x.toLowerCase() == m.group(2)!.toLowerCase());
    if (mon < 0) return double.nan;
    final y = int.parse(m.group(3)!);
    final d = int.parse(m.group(1)!);
    final h = int.parse(m.group(4)!);
    final mi = int.parse(m.group(5)!);
    final sec = int.parse(m.group(6) ?? '0');
    final zone = m.group(7);
    if (zone == null) return DateTime(y, mon + 1, d, h, mi, sec).millisecondsSinceEpoch.toDouble();
    var t = DateTime.utc(y, mon + 1, d, h, mi, sec).millisecondsSinceEpoch.toDouble();
    if (zone.startsWith('+') || zone.startsWith('-')) {
      final sign = zone.startsWith('-') ? -1 : 1;
      final off = int.parse(zone.substring(1, 3)) * 60 + int.parse(zone.substring(3, 5));
      t -= sign * off * 60000;
    }
    return t;
  }
  return double.nan;
}

double _timeClip(double t) => (t.isNaN || t.isInfinite || t.abs() > 8.64e15) ? double.nan : t.truncateToDouble();

String _two(int n) => n.toString().padLeft(2, '0');

String _offsetText(Duration off) {
  final mins = off.inMinutes;
  final sign = mins < 0 ? '-' : '+';
  final a = mins.abs();
  return '$sign${_two(a ~/ 60)}${_two(a % 60)}';
}

class _Builtins {
  _Builtins(this.it);
  final Interpreter it;
  final math.Random _rnd = math.Random();

  /// Arrays currently inside `join` (cycle detection).
  final List<JsArray> _joining = [];

  static Object? a(List<Object?> args, int i) => i < args.length ? args[i] : jsUndefined;

  NativeFunction fn(String name, int arity, NativeFn f, {NativeCtor? ctor, bool Function(Object?)? check}) =>
      NativeFunction(name, arity, f, ctor: ctor, instanceCheck: check);

  void def(String name, Object? v, {bool isConst = false}) => it.globals.vars[name] = Binding(v, isConst: isConst);

  /// Defines a built-in constructor with a read-only `prototype` exposing [methods].
  void defCtor(String name, NativeFunction ctor, Map<String, Object?> methods) {
    it.alloc(1);
    ctor.props['prototype'] = BuiltinPrototype(methods);
    it.intrinsics[name] = ctor;
    def(name, ctor);
  }

  JsFunction cb(Object? f) {
    if (f is JsFunction) return f;
    it.typeError('${it.describeValue(f)} is not a function');
  }

  void install() {
    def('undefined', jsUndefined, isConst: true);
    def('NaN', double.nan, isConst: true);
    def('Infinity', double.infinity, isConst: true);
    for (final n in unsupportedGlobalNames) {
      def(n, Poison(n));
    }
    _installGlobalsFunctions();
    _installObject();
    _installFunctionProto();
    _installString();
    _installNumber();
    _installArray();
    _installMath();
    _installJson();
    _installRegExp();
    _installDate();
    _installErrors();
  }

  // ------------------------------------------------------------------ global functions

  void _installGlobalsFunctions() {
    def('parseInt', fn('parseInt', 2, (_, args) => _parseInt(it.toStr(a(args, 0)), a(args, 1))));
    def('parseFloat', fn('parseFloat', 1, (_, args) => _parseFloat(it.toStr(a(args, 0)))));
    def('isNaN', fn('isNaN', 1, (_, args) => it.toNumber(a(args, 0)).isNaN));
    def('isFinite', fn('isFinite', 1, (_, args) => it.toNumber(a(args, 0)).isFinite));
    defCtor('Boolean', fn('Boolean', 1, (_, args) => truthy(a(args, 0)), ctor: (args) => truthy(a(args, 0)), check: (_) => false), it.boolMethods);
    def('encodeURIComponent', fn('encodeURIComponent', 1, (_, args) => _encode(it.toStr(a(args, 0)), _uriUnreserved)));
    def('encodeURI', fn('encodeURI', 1, (_, args) => _encode(it.toStr(a(args, 0)), '$_uriUnreserved;,/?:@&=+\$#')));
    def('decodeURIComponent', fn('decodeURIComponent', 1, (_, args) => _decode(it.toStr(a(args, 0)), '')));
    def('decodeURI', fn('decodeURI', 1, (_, args) => _decode(it.toStr(a(args, 0)), ';/?:@&=+\$,#')));
    def('btoa', fn('btoa', 1, (_, args) {
      final s = it.toStr(a(args, 0));
      for (final c in s.codeUnits) {
        if (c > 0xff) {
          it.throwError('InvalidCharacterError', "Failed to execute 'btoa': The string to be encoded contains characters outside of the Latin1 range.");
        }
      }
      final out = base64Encode(s.codeUnits);
      it.allocString(out.length);
      return out;
    }));
    def('atob', fn('atob', 1, (_, args) {
      var s = it.toStr(a(args, 0)).replaceAll(RegExp(r'[\t\n\f\r ]'), '');
      if (s.length % 4 == 0 && s.endsWith('==')) {
        s = s.substring(0, s.length - 2);
      } else if (s.length % 4 == 0 && s.endsWith('=')) {
        s = s.substring(0, s.length - 1);
      }
      if (s.length % 4 == 1 || !RegExp(r'^[A-Za-z0-9+/]*$').hasMatch(s)) {
        it.throwError('InvalidCharacterError', "Failed to execute 'atob': The string to be decoded is not correctly encoded.");
      }
      final padded = s.padRight((s.length + 3) ~/ 4 * 4, '=');
      final bytes = base64Decode(padded);
      it.allocString(bytes.length);
      return String.fromCharCodes(bytes);
    }));
  }

  static const String _uriUnreserved = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()";

  String _encode(String s, String keep) {
    final b = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c < 128 && keep.contains(String.fromCharCode(c))) {
        b.writeCharCode(c);
        continue;
      }
      int cp = c;
      if (c >= 0xdc00 && c <= 0xdfff) it.throwError('URIError', 'URI malformed');
      if (c >= 0xd800 && c <= 0xdbff) {
        if (i + 1 >= s.length) it.throwError('URIError', 'URI malformed');
        final d = s.codeUnitAt(i + 1);
        if (d < 0xdc00 || d > 0xdfff) it.throwError('URIError', 'URI malformed');
        cp = 0x10000 + ((c - 0xd800) << 10) + (d - 0xdc00);
        i++;
      }
      for (final byte in utf8.encode(String.fromCharCode(cp))) {
        b.write('%${byte.toRadixString(16).toUpperCase().padLeft(2, '0')}');
      }
    }
    it.allocString(b.length);
    return b.toString();
  }

  String _decode(String s, String reserved) {
    final b = StringBuffer();
    var i = 0;
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (c != 0x25) {
        b.writeCharCode(c);
        i++;
        continue;
      }
      final start = i;
      final bytes = <int>[];
      int readByte() {
        if (i + 3 > s.length || s.codeUnitAt(i) != 0x25) it.throwError('URIError', 'URI malformed');
        final v = int.tryParse(s.substring(i + 1, i + 3), radix: 16);
        if (v == null || s.substring(i + 1, i + 3).contains(RegExp('[^0-9a-fA-F]'))) it.throwError('URIError', 'URI malformed');
        i += 3;
        return v;
      }

      final first = readByte();
      bytes.add(first);
      final extra = first < 0x80 ? 0 : (first >= 0xf0 ? 3 : (first >= 0xe0 ? 2 : (first >= 0xc0 ? 1 : -1)));
      if (extra < 0) it.throwError('URIError', 'URI malformed');
      for (var k = 0; k < extra; k++) {
        bytes.add(readByte());
      }
      String decoded;
      try {
        decoded = utf8.decode(bytes);
      } on FormatException {
        it.throwError('URIError', 'URI malformed');
      }
      if (decoded.length == 1 && reserved.contains(decoded)) {
        b.write(s.substring(start, i));
      } else {
        b.write(decoded);
      }
    }
    return b.toString();
  }

  double _parseInt(String input, Object? radixArg) {
    var s = jsTrimStart(input);
    var sign = 1.0;
    if (s.startsWith('-')) {
      sign = -1;
      s = s.substring(1);
    } else if (s.startsWith('+')) {
      s = s.substring(1);
    }
    var radix = toInt32Of(it.toNumber(radixArg));
    var strip = true;
    if (radix != 0) {
      if (radix < 2 || radix > 36) return double.nan;
      if (radix != 16) strip = false;
    } else {
      radix = 10;
    }
    if (strip && (s.startsWith('0x') || s.startsWith('0X'))) {
      s = s.substring(2);
      radix = 16;
    }
    var end = 0;
    while (end < s.length) {
      final c = s.codeUnitAt(end) | 0x20;
      final v = (c >= 0x30 && c <= 0x39) ? c - 0x30 : ((c >= 0x61 && c <= 0x7a) ? c - 0x61 + 10 : 99);
      if (v >= radix) break;
      end++;
    }
    if (end == 0) return double.nan;
    final digits = s.substring(0, end);
    if (radix == 10 && end > 15) return sign * double.parse(digits);
    return sign * BigInt.parse(digits, radix: radix).toDouble();
  }

  static final RegExp _floatPrefix = RegExp(r'^[+-]?(?:Infinity|(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?)');

  double _parseFloat(String input) {
    final s = jsTrimStart(input);
    final m = _floatPrefix.firstMatch(s);
    if (m == null) return double.nan;
    final t = m.group(0)!;
    if (t.endsWith('Infinity')) return t.startsWith('-') ? double.negativeInfinity : double.infinity;
    return double.parse(t.endsWith('.') ? '${t}0' : t);
  }

  // ------------------------------------------------------------------ Object

  void _installObject() {
    final m = it.objectMethods;
    m['hasOwnProperty'] = fn('hasOwnProperty', 1, (self, args) => it.hasOwn(self, it.toStr(a(args, 0))));
    m['propertyIsEnumerable'] = fn('propertyIsEnumerable', 1, (self, args) => it.hasOwn(self, it.toStr(a(args, 0))));
    m['toString'] = fn('toString', 0, (self, args) {
      if (self is JsArray) return '[object Array]';
      if (self is JsFunction) return '[object Function]';
      if (self is JsDate) return '[object Date]';
      if (self is JsRegExp) return '[object RegExp]';
      if (self is JsError) return '[object Error]';
      if (self == null) return '[object Null]';
      if (self is JsUndefined) return '[object Undefined]';
      if (self is String) return '[object String]';
      if (self is double) return '[object Number]';
      if (self is bool) return '[object Boolean]';
      return '[object Object]';
    });
    m['toLocaleString'] = fn('toLocaleString', 0, (self, args) => it.toStr(self));
    m['valueOf'] = fn('valueOf', 0, (self, args) => self);

    Object? requireObj(Object? o) {
      if (isNullish(o)) it.typeError('Cannot convert undefined or null to object');
      return o;
    }

    final object = fn('Object', 1, (_, args) {
      final v = a(args, 0);
      return isNullish(v) ? it.newObject() : v;
    }, ctor: (args) {
      final v = a(args, 0);
      return v is JsObject ? v : it.newObject();
    }, check: (v) => v is JsObject);
    final p = object.props;
    p['keys'] = fn('keys', 1, (_, args) => it.newArray(List<Object?>.of(it.ownKeys(requireObj(a(args, 0))))));
    p['getOwnPropertyNames'] = p['keys'];
    p['values'] = fn('values', 1, (_, args) {
      final o = requireObj(a(args, 0));
      return it.newArray([for (final k in it.ownKeys(o)) it.getProp(o, k, it.line)]);
    });
    p['entries'] = fn('entries', 1, (_, args) {
      final o = requireObj(a(args, 0));
      return it.newArray([
        for (final k in it.ownKeys(o)) it.newArray([k, it.getProp(o, k, it.line)]),
      ]);
    });
    p['assign'] = fn('assign', 2, (_, args) {
      final target = requireObj(a(args, 0));
      for (var i = 1; i < args.length; i++) {
        final src = args[i];
        if (isNullish(src)) continue;
        for (final k in it.ownKeys(src)) {
          it.setProp(target, k, it.getProp(src, k, it.line), it.line);
        }
      }
      return target;
    });
    p['freeze'] = fn('freeze', 1, (_, args) {
      final o = a(args, 0);
      if (o is JsObject && !o.hostReadOnly) o.frozen = true;
      return o;
    });
    p['isFrozen'] = fn('isFrozen', 1, (_, args) {
      final o = a(args, 0);
      return o is! JsObject || o.frozen || o.hostReadOnly;
    });
    p['fromEntries'] = fn('fromEntries', 1, (_, args) {
      final o = it.newObject();
      for (final e in it.iterableToList(a(args, 0), it.line)) {
        final pair = it.iterableToList(e, it.line);
        it.setProp(o, it.toStr(pair.isNotEmpty ? pair[0] : jsUndefined), pair.length > 1 ? pair[1] : jsUndefined, it.line);
      }
      return o;
    });
    p['create'] = fn('create', 1, (_, args) {
      final proto = a(args, 0);
      if (proto != null && proto is! JsObject) it.typeError('Object prototype may only be an Object or null');
      it.alloc(1);
      return JsObject(proto: proto is JsObject && !proto.hostReadOnly ? proto : null);
    });
    p['hasOwn'] = fn('hasOwn', 2, (_, args) => it.hasOwn(requireObj(a(args, 0)), it.toStr(a(args, 1))));
    defCtor('Object', object, it.objectMethods);
  }

  void _installFunctionProto() {
    final m = it.functionMethods;
    // `fn.constructor` would be `Function`, which can build code from strings: it is unsupported.
    m['constructor'] = Poison('Function');
    m['call'] = fn('call', 1, (self, args) => it.callFunction(cb(self), a(args, 0), args.length > 1 ? args.sublist(1) : const []));
    m['apply'] = fn('apply', 2, (self, args) {
      final list = a(args, 1);
      final argv = isNullish(list) ? <Object?>[] : it.iterableToList(list, it.line);
      return it.callFunction(cb(self), a(args, 0), argv);
    });
    m['bind'] = fn('bind', 1, (self, args) {
      it.alloc(1);
      return BoundFunction(cb(self), a(args, 0), args.length > 1 ? args.sublist(1) : const []);
    });
    m['toString'] = fn('toString', 0, (self, args) => 'function ${self is JsFunction ? self.name : ''}() { [native code] }');
  }

  // ------------------------------------------------------------------ String

  String thisStr(Object? self) {
    if (self is String) return self;
    if (isNullish(self)) it.typeError('String.prototype method called on null or undefined');
    return it.toStr(self);
  }

  int _rel(Object? v, int len, int dflt) {
    if (v is JsUndefined) return dflt;
    final n = it.toInteger(v);
    if (n < 0) return math.max(len + n, 0);
    return math.min(n, len);
  }

  void _installString() {
    final m = it.stringMethods;
    void add(String name, int arity, Object? Function(String s, List<Object?> args) f) {
      m[name] = fn(name, arity, (self, args) => f(thisStr(self), args));
    }

    add('charAt', 1, (s, args) {
      final i = it.toInteger(a(args, 0));
      return i >= 0 && i < s.length ? s[i] : '';
    });
    add('charCodeAt', 1, (s, args) {
      final i = it.toInteger(a(args, 0));
      return i >= 0 && i < s.length ? s.codeUnitAt(i).toDouble() : double.nan;
    });
    add('codePointAt', 1, (s, args) {
      final i = it.toInteger(a(args, 0));
      if (i < 0 || i >= s.length) return jsUndefined;
      final c = s.codeUnitAt(i);
      if (c >= 0xd800 && c <= 0xdbff && i + 1 < s.length) {
        final d = s.codeUnitAt(i + 1);
        if (d >= 0xdc00 && d <= 0xdfff) return (0x10000 + ((c - 0xd800) << 10) + (d - 0xdc00)).toDouble();
      }
      return c.toDouble();
    });
    add('at', 1, (s, args) {
      var i = it.toInteger(a(args, 0));
      if (i < 0) i += s.length;
      return i >= 0 && i < s.length ? s[i] : jsUndefined;
    });
    add('indexOf', 1, (s, args) {
      final from = it.toInteger(a(args, 1)).clamp(0, s.length);
      return s.indexOf(it.toStr(a(args, 0)), from).toDouble();
    });
    add('lastIndexOf', 1, (s, args) {
      final pos = a(args, 1);
      final n = it.toNumber(pos);
      final from = (pos is JsUndefined || n.isNaN) ? s.length : it.toInteger(pos).clamp(0, s.length);
      return s.lastIndexOf(it.toStr(a(args, 0)), from).toDouble();
    });
    add('includes', 1, (s, args) {
      if (a(args, 0) is JsRegExp) it.typeError('First argument to String.prototype.includes must not be a regular expression');
      return s.contains(it.toStr(a(args, 0)), it.toInteger(a(args, 1)).clamp(0, s.length));
    });
    add('startsWith', 1, (s, args) {
      if (a(args, 0) is JsRegExp) it.typeError('First argument to String.prototype.startsWith must not be a regular expression');
      return s.startsWith(it.toStr(a(args, 0)), it.toInteger(a(args, 1)).clamp(0, s.length));
    });
    add('endsWith', 1, (s, args) {
      if (a(args, 0) is JsRegExp) it.typeError('First argument to String.prototype.endsWith must not be a regular expression');
      final end = a(args, 1) is JsUndefined ? s.length : it.toInteger(a(args, 1)).clamp(0, s.length);
      return s.substring(0, end).endsWith(it.toStr(a(args, 0)));
    });
    add('slice', 2, (s, args) {
      final start = _rel(a(args, 0), s.length, 0);
      final end = _rel(a(args, 1), s.length, s.length);
      return start < end ? s.substring(start, end) : '';
    });
    add('substring', 2, (s, args) {
      var start = it.toInteger(a(args, 0)).clamp(0, s.length);
      var end = a(args, 1) is JsUndefined ? s.length : it.toInteger(a(args, 1)).clamp(0, s.length);
      if (start > end) {
        final t = start;
        start = end;
        end = t;
      }
      return s.substring(start, end);
    });
    add('substr', 2, (s, args) {
      final start = _rel(a(args, 0), s.length, 0);
      final len = a(args, 1) is JsUndefined ? s.length - start : it.toInteger(a(args, 1)).clamp(0, s.length - start);
      return len <= 0 ? '' : s.substring(start, start + len);
    });
    add('toUpperCase', 0, (s, args) => s.toUpperCase());
    add('toLowerCase', 0, (s, args) => s.toLowerCase());
    add('toLocaleUpperCase', 0, (s, args) => s.toUpperCase());
    add('toLocaleLowerCase', 0, (s, args) => s.toLowerCase());
    add('trim', 0, (s, args) => jsTrim(s));
    add('trimStart', 0, (s, args) => jsTrimStart(s));
    add('trimEnd', 0, (s, args) => jsTrimEnd(s));
    add('trimLeft', 0, (s, args) => jsTrimStart(s));
    add('trimRight', 0, (s, args) => jsTrimEnd(s));
    String pad(String s, List<Object?> args, bool start) {
      final target = it.toInteger(a(args, 0));
      final filler = a(args, 1) is JsUndefined ? ' ' : it.toStr(a(args, 1));
      if (target <= s.length || filler.isEmpty) return s;
      it.allocString(target);
      final need = target - s.length;
      final fill = (filler * (need ~/ filler.length + 1)).substring(0, need);
      return start ? fill + s : s + fill;
    }

    add('padStart', 2, (s, args) => pad(s, args, true));
    add('padEnd', 2, (s, args) => pad(s, args, false));
    add('repeat', 1, (s, args) {
      final n = it.toNumber(a(args, 0));
      if (n < 0 || n.isInfinite) it.throwError('RangeError', 'Invalid count value: ${numberToString(n)}');
      final count = n.isNaN ? 0 : n.truncate();
      it.allocString(s.length * count);
      return s * count;
    });
    add('concat', 1, (s, args) {
      final b = StringBuffer(s);
      for (final x in args) {
        b.write(it.toStr(x));
      }
      it.allocString(b.length);
      return b.toString();
    });
    add('localeCompare', 1, (s, args) {
      final o = it.toStr(a(args, 0));
      final c = s.toLowerCase().compareTo(o.toLowerCase());
      if (c != 0) return c.sign.toDouble();
      return (-s.compareTo(o).sign).toDouble();
    });
    add('toString', 0, (s, args) => s);
    add('valueOf', 0, (s, args) => s);
    add('split', 2, (s, args) => _split(s, a(args, 0), a(args, 1)));
    add('replace', 2, (s, args) => _replace(s, a(args, 0), a(args, 1), all: false));
    add('replaceAll', 2, (s, args) {
      final p = a(args, 0);
      if (p is JsRegExp && !p.global) it.typeError('replaceAll must be called with a global RegExp');
      return _replace(s, p, a(args, 1), all: true);
    });
    add('match', 1, (s, args) {
      final re = _toRegExp(a(args, 0));
      if (!re.global) return _exec(re, s);
      re.lastIndex = 0;
      final out = <Object?>[];
      for (final mm in re.re.allMatches(s)) {
        it.step();
        out.add(mm.group(0));
      }
      return out.isEmpty ? null : it.newArray(out);
    });
    add('matchAll', 1, (s, args) {
      final re = _toRegExp(a(args, 0));
      if (a(args, 0) is JsRegExp && !re.global) it.typeError('String.prototype.matchAll called with a non-global RegExp argument');
      final out = <Object?>[];
      for (final mm in re.re.allMatches(s)) {
        it.step();
        out.add(_matchArray(mm, s));
      }
      return it.newArray(out);
    });
    add('search', 1, (s, args) {
      final re = _toRegExp(a(args, 0));
      final mm = re.re.firstMatch(s);
      return (mm == null ? -1 : mm.start).toDouble();
    });

    final string = fn('String', 1, (_, args) => args.isEmpty ? '' : it.toStr(args[0]),
        ctor: (args) => args.isEmpty ? '' : it.toStr(args[0]), check: (_) => false);
    string.props['fromCharCode'] = fn('fromCharCode', 1, (_, args) {
      it.allocString(args.length);
      return String.fromCharCodes([for (final x in args) toUint32Of(it.toNumber(x)) & 0xffff]);
    });
    string.props['fromCodePoint'] = fn('fromCodePoint', 1, (_, args) {
      final codes = <int>[];
      for (final x in args) {
        final n = it.toNumber(x);
        if (n.isNaN || n < 0 || n > 0x10ffff || n != n.truncateToDouble()) {
          it.throwError('RangeError', 'Invalid code point ${it.toStr(x)}');
        }
        codes.add(n.toInt());
      }
      it.allocString(codes.length * 2);
      return String.fromCharCodes(codes);
    });
    defCtor('String', string, it.stringMethods);
  }

  JsRegExp _toRegExp(Object? v) {
    if (v is JsRegExp) return v;
    return it.makeRegExp(v is JsUndefined ? '(?:)' : it.toStr(v), '');
  }

  JsArray _matchArray(RegExpMatch m, String input) {
    final items = <Object?>[for (var g = 0; g <= m.groupCount; g++) m.group(g) ?? jsUndefined];
    final arr = it.newArray(items);
    arr.props['index'] = m.start.toDouble();
    arr.props['input'] = input;
    Object? groups = jsUndefined;
    final names = m.groupNames.toList();
    if (names.isNotEmpty) {
      final g = it.newObject();
      for (final n in names) {
        g.props[n] = m.namedGroup(n) ?? jsUndefined;
      }
      groups = g;
    }
    arr.props['groups'] = groups;
    return arr;
  }

  Object? _exec(JsRegExp re, String s) {
    it.step();
    if (re.global) {
      if (re.lastIndex > s.length) {
        re.lastIndex = 0;
        return null;
      }
      final iter = re.re.allMatches(s, re.lastIndex).iterator;
      if (!iter.moveNext()) {
        re.lastIndex = 0;
        return null;
      }
      final mm = iter.current;
      re.lastIndex = mm.end;
      return _matchArray(mm, s);
    }
    final mm = re.re.firstMatch(s);
    return mm == null ? null : _matchArray(mm, s);
  }

  Object? _split(String s, Object? sep, Object? limitArg) {
    final limit = limitArg is JsUndefined ? 4294967295 : toUint32Of(it.toNumber(limitArg));
    final out = <Object?>[];
    if (limit == 0) return it.newArray(out);
    if (sep is JsUndefined) return it.newArray([s]);
    if (sep is JsRegExp) {
      if (s.isEmpty) return it.newArray(sep.re.hasMatch(s) ? [] : [s]);
      var p = 0;
      for (final m in sep.re.allMatches(s)) {
        it.step();
        if (m.start >= s.length) break;
        if (m.end == m.start && m.start == p) continue;
        if (m.end == m.start && m.start == 0) continue;
        out.add(s.substring(p, m.start));
        if (out.length >= limit) return it.newArray(out);
        for (var g = 1; g <= m.groupCount; g++) {
          out.add(m.group(g) ?? jsUndefined);
          if (out.length >= limit) return it.newArray(out);
        }
        p = m.end;
      }
      out.add(s.substring(p));
      return it.newArray(out.length > limit ? out.sublist(0, limit) : out);
    }
    final sepStr = it.toStr(sep);
    final parts = sepStr.isEmpty ? [for (var i = 0; i < s.length; i++) s[i]] : s.split(sepStr);
    it.stepN(parts.length ~/ 16);
    return it.newArray(parts.length > limit ? parts.sublist(0, limit) : parts);
  }

  String _expand(String tmpl, String matched, int position, String s, List<String?> captures, Map<String, String?>? named) {
    if (!tmpl.contains(r'$')) return tmpl;
    final b = StringBuffer();
    var i = 0;
    while (i < tmpl.length) {
      final c = tmpl[i];
      if (c != r'$' || i + 1 >= tmpl.length) {
        b.write(c);
        i++;
        continue;
      }
      final n = tmpl[i + 1];
      if (n == r'$') {
        b.write(r'$');
        i += 2;
      } else if (n == '&') {
        b.write(matched);
        i += 2;
      } else if (n == '`') {
        b.write(s.substring(0, position));
        i += 2;
      } else if (n == "'") {
        b.write(s.substring(math.min(position + matched.length, s.length)));
        i += 2;
      } else if (n == '<' && named != null) {
        final end = tmpl.indexOf('>', i + 2);
        if (end < 0) {
          b.write(r'$<');
          i += 2;
        } else {
          b.write(named[tmpl.substring(i + 2, end)] ?? '');
          i = end + 1;
        }
      } else if (RegExp(r'\d').hasMatch(n)) {
        var used = 0;
        var idx = 0;
        if (i + 2 < tmpl.length && RegExp(r'\d').hasMatch(tmpl[i + 2])) {
          final two = int.parse(tmpl.substring(i + 1, i + 3));
          if (two >= 1 && two <= captures.length) {
            idx = two;
            used = 2;
          }
        }
        if (used == 0) {
          final one = int.parse(n);
          if (one >= 1 && one <= captures.length) {
            idx = one;
            used = 1;
          }
        }
        if (used == 0) {
          b.write(c);
          i++;
        } else {
          b.write(captures[idx - 1] ?? '');
          i += 1 + used;
        }
      } else {
        b.write(c);
        i++;
      }
    }
    return b.toString();
  }

  String _replace(String s, Object? pattern, Object? replacement, {required bool all}) {
    final b = StringBuffer();
    var last = 0;
    void emit(String matched, int pos, List<String?> caps, Map<String, String?>? named) {
      b.write(s.substring(last, pos));
      if (replacement is JsFunction) {
        final args = <Object?>[matched, for (final c in caps) c ?? jsUndefined, pos.toDouble(), s];
        if (named != null) {
          final g = it.newObject();
          named.forEach((k, v) => g.props[k] = v ?? jsUndefined);
          args.add(g);
        }
        b.write(it.toStr(it.callFunction(replacement, jsUndefined, args)));
      } else {
        b.write(_expand(it.toStr(replacement), matched, pos, s, caps, named));
      }
      last = pos + matched.length;
      it.allocString(b.length);
    }

    if (pattern is JsRegExp) {
      final global = pattern.global;
      if (global) pattern.lastIndex = 0;
      final matches = global ? pattern.re.allMatches(s) : [?pattern.re.firstMatch(s)];
      for (final m in matches) {
        it.step();
        final names = m.groupNames.toList();
        emit(
          m.group(0)!,
          m.start,
          [for (var g = 1; g <= m.groupCount; g++) m.group(g)],
          names.isEmpty ? null : {for (final n in names) n: m.namedGroup(n)},
        );
      }
    } else {
      final needle = it.toStr(pattern);
      var from = 0;
      while (true) {
        it.step();
        final idx = s.indexOf(needle, from);
        if (idx < 0) break;
        emit(needle, idx, const [], null);
        if (!all) break;
        from = needle.isEmpty ? idx + 1 : idx + needle.length;
        if (from > s.length) break;
      }
    }
    b.write(s.substring(math.min(last, s.length)));
    final out = b.toString();
    it.allocString(out.length);
    return out;
  }

  // ------------------------------------------------------------------ Number & Boolean

  double thisNum(Object? self) {
    if (self is double) return self;
    it.typeError('Number.prototype method called on a non-number');
  }

  String _radix(double x, int radix) {
    if (x.isNaN) return 'NaN';
    if (x.isInfinite) return x > 0 ? 'Infinity' : '-Infinity';
    final neg = x < 0;
    final ax = x.abs();
    final ip = ax.truncateToDouble();
    var out = BigInt.from(ip).toRadixString(radix);
    var frac = ax - ip;
    if (frac > 0) {
      final b = StringBuffer('.');
      for (var i = 0; i < 52 && frac > 0; i++) {
        frac *= radix;
        final d = frac.truncate();
        b.write(d.toRadixString(radix));
        frac -= d;
      }
      out += b.toString();
    }
    return neg ? '-$out' : out;
  }

  void _installNumber() {
    final m = it.numberMethods;
    m['toFixed'] = fn('toFixed', 1, (self, args) {
      var x = thisNum(self);
      final d = it.toInteger(a(args, 0));
      if (d < 0 || d > 100) it.throwError('RangeError', 'toFixed() digits argument must be between 0 and 100');
      if (x.isNaN) return 'NaN';
      if (x.abs() >= 1e21 || x.isInfinite) return numberToString(x);
      if (x == 0) x = 0;
      return d <= 20 ? x.toStringAsFixed(d) : exactToFixed(x, d);
    });
    m['toPrecision'] = fn('toPrecision', 1, (self, args) {
      final x = thisNum(self);
      if (a(args, 0) is JsUndefined) return numberToString(x);
      final p = it.toInteger(a(args, 0));
      if (!x.isFinite) return numberToString(x);
      if (p < 1 || p > 100) it.throwError('RangeError', 'toPrecision() argument must be between 1 and 100');
      return p <= 21 ? x.toStringAsPrecision(p) : exactToPrecision(x, p);
    });
    m['toString'] = fn('toString', 1, (self, args) {
      final x = thisNum(self);
      final r = a(args, 0);
      if (r is JsUndefined) return numberToString(x);
      final radix = it.toInteger(r);
      if (radix < 2 || radix > 36) it.throwError('RangeError', 'toString() radix must be between 2 and 36');
      return radix == 10 ? numberToString(x) : _radix(x, radix);
    });
    m['toLocaleString'] = fn('toLocaleString', 0, (self, args) {
      final x = thisNum(self);
      if (!x.isFinite) return numberToString(x);
      var s = x.abs().toStringAsFixed(3);
      s = s.replaceFirst(RegExp(r'\.?0+$'), '');
      final parts = s.split('.');
      final ip = parts[0].replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
      return '${x < 0 ? '-' : ''}$ip${parts.length > 1 ? '.${parts[1]}' : ''}';
    });
    m['valueOf'] = fn('valueOf', 0, (self, args) => thisNum(self));

    it.boolMethods['toString'] = fn('toString', 0, (self, args) => self == true ? 'true' : 'false');
    it.boolMethods['valueOf'] = fn('valueOf', 0, (self, args) => self);

    final number = fn('Number', 1, (_, args) => args.isEmpty ? 0.0 : it.toNumber(args[0]),
        ctor: (args) => args.isEmpty ? 0.0 : it.toNumber(args[0]), check: (_) => false);
    final p = number.props;
    bool isInt(Object? v) => v is double && v.isFinite && v == v.truncateToDouble();
    p['isInteger'] = fn('isInteger', 1, (_, args) => isInt(a(args, 0)));
    p['isSafeInteger'] = fn('isSafeInteger', 1, (_, args) {
      final v = a(args, 0);
      return isInt(v) && (v as double).abs() <= 9007199254740991;
    });
    p['isFinite'] = fn('isFinite', 1, (_, args) => a(args, 0) is double && (a(args, 0) as double).isFinite);
    p['isNaN'] = fn('isNaN', 1, (_, args) => a(args, 0) is double && (a(args, 0) as double).isNaN);
    p['parseFloat'] = it.globals.vars['parseFloat']!.value;
    p['parseInt'] = it.globals.vars['parseInt']!.value;
    p['MAX_SAFE_INTEGER'] = 9007199254740991.0;
    p['MIN_SAFE_INTEGER'] = -9007199254740991.0;
    p['MAX_VALUE'] = double.maxFinite;
    p['MIN_VALUE'] = 5e-324;
    p['EPSILON'] = 2.220446049250313e-16;
    p['POSITIVE_INFINITY'] = double.infinity;
    p['NEGATIVE_INFINITY'] = double.negativeInfinity;
    p['NaN'] = double.nan;
    defCtor('Number', number, it.numberMethods);
  }

  // ------------------------------------------------------------------ Array

  JsArray thisArr(Object? self) {
    if (self is JsArray) return self;
    it.typeError('Array.prototype method called on a non-array value');
  }

  List<Object?> _mergeSort(List<Object?> list, int Function(Object?, Object?) cmp) {
    if (list.length < 2) return list;
    var src = List<Object?>.of(list);
    var dst = List<Object?>.filled(list.length, null);
    for (var width = 1; width < src.length; width *= 2) {
      for (var lo = 0; lo < src.length; lo += 2 * width) {
        final mid = math.min(lo + width, src.length);
        final hi = math.min(lo + 2 * width, src.length);
        var i = lo, j = mid, k = lo;
        while (i < mid && j < hi) {
          if (cmp(src[j], src[i]) < 0) {
            dst[k++] = src[j++];
          } else {
            dst[k++] = src[i++];
          }
        }
        while (i < mid) {
          dst[k++] = src[i++];
        }
        while (j < hi) {
          dst[k++] = src[j++];
        }
      }
      final t = src;
      src = dst;
      dst = t;
    }
    return src;
  }

  List<Object?> _flatten(List<Object?> items, int depth, List<Object?> out) {
    for (final x in items) {
      it.step();
      if (x is JsArray && depth > 0) {
        _flatten(x.items, depth - 1, out);
      } else {
        out.add(x);
      }
    }
    return out;
  }

  void _installArray() {
    final m = it.arrayMethods;
    void add(String name, int arity, Object? Function(JsArray arr, List<Object?> args) f) {
      m[name] = fn(name, arity, (self, args) => f(thisArr(self), args));
    }

    /// Calls [f] for each index of the length at call time (like the JS iteration methods).
    Object? each(JsArray arr, List<Object?> args, bool? Function(Object? r, Object? v, int i) onResult) {
      final f = cb(a(args, 0));
      final thisArg = a(args, 1);
      final len = arr.items.length;
      for (var i = 0; i < len && i < arr.items.length; i++) {
        final v = arr.items[i];
        final r = it.callFunction(f, thisArg, [v, i.toDouble(), arr]);
        final stop = onResult(r, v, i);
        if (stop == true) return i;
      }
      return null;
    }

    add('push', 1, (arr, args) {
      it.alloc(args.length);
      arr.items.addAll(args);
      return arr.items.length.toDouble();
    });
    add('pop', 0, (arr, args) => arr.items.isEmpty ? jsUndefined : arr.items.removeLast());
    add('shift', 0, (arr, args) {
      it.stepN(arr.items.length ~/ 64);
      return arr.items.isEmpty ? jsUndefined : arr.items.removeAt(0);
    });
    add('unshift', 1, (arr, args) {
      it.alloc(args.length);
      it.stepN(arr.items.length ~/ 64);
      arr.items.insertAll(0, args);
      return arr.items.length.toDouble();
    });
    add('slice', 2, (arr, args) {
      final len = arr.items.length;
      final start = _rel(a(args, 0), len, 0);
      final end = _rel(a(args, 1), len, len);
      return it.newArray(start < end ? arr.items.sublist(start, end) : <Object?>[]);
    });
    add('splice', 2, (arr, args) {
      final len = arr.items.length;
      final start = _rel(a(args, 0), len, 0);
      final del = args.isEmpty ? 0 : (args.length < 2 ? len - start : it.toInteger(a(args, 1)).clamp(0, len - start));
      final removed = arr.items.sublist(start, start + del);
      final inserts = args.length > 2 ? args.sublist(2) : const <Object?>[];
      it.alloc(inserts.length);
      it.stepN(len ~/ 64);
      arr.items.replaceRange(start, start + del, inserts);
      return it.newArray(removed);
    });
    add('concat', 1, (arr, args) {
      final out = List<Object?>.of(arr.items);
      for (final x in args) {
        if (x is JsArray) {
          out.addAll(x.items);
        } else {
          out.add(x);
        }
      }
      it.stepN(out.length ~/ 64);
      return it.newArray(out);
    });
    add('join', 1, (arr, args) {
      final sep = a(args, 0) is JsUndefined ? ',' : it.toStr(a(args, 0));
      // Like engines do, an array already being joined (a cycle) contributes an empty string.
      if (_joining.any((x) => identical(x, arr))) return '';
      _joining.add(arr);
      try {
        final b = StringBuffer();
        for (var i = 0; i < arr.items.length; i++) {
          if (i > 0) b.write(sep);
          final v = arr.items[i];
          if (!isNullish(v)) b.write(it.toStr(v));
          if ((i & 63) == 0) it.allocString(b.length);
        }
        it.stepN(arr.items.length ~/ 16);
        it.allocString(b.length);
        return b.toString();
      } finally {
        _joining.removeLast();
      }
    });
    add('toString', 0, (arr, args) => it.callFunction(m['join'] as JsFunction, arr, const []));
    add('reverse', 0, (arr, args) {
      final r = arr.items.reversed.toList();
      arr.items
        ..clear()
        ..addAll(r);
      return arr;
    });
    add('indexOf', 1, (arr, args) {
      final x = a(args, 0);
      var from = _rel(a(args, 1), arr.items.length, 0);
      for (; from < arr.items.length; from++) {
        if (strictEquals(arr.items[from], x)) return from.toDouble();
      }
      it.stepN(arr.items.length ~/ 16);
      return -1.0;
    });
    add('lastIndexOf', 1, (arr, args) {
      final x = a(args, 0);
      var from = args.length > 1 ? it.toInteger(a(args, 1)) : arr.items.length - 1;
      if (from < 0) from += arr.items.length;
      for (var i = math.min(from, arr.items.length - 1); i >= 0; i--) {
        if (strictEquals(arr.items[i], x)) return i.toDouble();
      }
      return -1.0;
    });
    add('includes', 1, (arr, args) {
      final x = a(args, 0);
      it.stepN(arr.items.length ~/ 16);
      for (var i = _rel(a(args, 1), arr.items.length, 0); i < arr.items.length; i++) {
        if (sameValueZero(arr.items[i], x)) return true;
      }
      return false;
    });
    add('find', 1, (arr, args) {
      final i = each(arr, args, (r, v, i) => truthy(r));
      return i == null ? jsUndefined : arr.items[i as int];
    });
    add('findIndex', 1, (arr, args) => ((each(arr, args, (r, v, i) => truthy(r)) as int?) ?? -1).toDouble());
    add('findLast', 1, (arr, args) {
      final f = cb(a(args, 0));
      for (var i = arr.items.length - 1; i >= 0; i--) {
        if (i >= arr.items.length) continue;
        if (truthy(it.callFunction(f, a(args, 1), [arr.items[i], i.toDouble(), arr]))) return arr.items[i];
      }
      return jsUndefined;
    });
    add('findLastIndex', 1, (arr, args) {
      final f = cb(a(args, 0));
      for (var i = arr.items.length - 1; i >= 0; i--) {
        if (i >= arr.items.length) continue;
        if (truthy(it.callFunction(f, a(args, 1), [arr.items[i], i.toDouble(), arr]))) return i.toDouble();
      }
      return -1.0;
    });
    add('filter', 1, (arr, args) {
      final out = <Object?>[];
      each(arr, args, (r, v, i) {
        if (truthy(r)) out.add(v);
        return false;
      });
      return it.newArray(out);
    });
    add('map', 1, (arr, args) {
      final out = <Object?>[];
      each(arr, args, (r, v, i) {
        out.add(r);
        return false;
      });
      return it.newArray(out);
    });
    add('forEach', 1, (arr, args) {
      each(arr, args, (r, v, i) => false);
      return jsUndefined;
    });
    add('some', 1, (arr, args) => each(arr, args, (r, v, i) => truthy(r)) != null);
    add('every', 1, (arr, args) => each(arr, args, (r, v, i) => !truthy(r)) == null);
    Object? reduce(JsArray arr, List<Object?> args, bool right) {
      final f = cb(a(args, 0));
      final len = arr.items.length;
      var i = right ? len - 1 : 0;
      Object? acc;
      if (args.length >= 2) {
        acc = args[1];
      } else {
        if (len == 0) it.typeError('Reduce of empty array with no initial value');
        acc = arr.items[i];
        i += right ? -1 : 1;
      }
      for (; right ? i >= 0 : i < len; i += right ? -1 : 1) {
        if (i >= arr.items.length) break;
        acc = it.callFunction(f, jsUndefined, [acc, arr.items[i], i.toDouble(), arr]);
      }
      return acc;
    }

    add('reduce', 1, (arr, args) => reduce(arr, args, false));
    add('reduceRight', 1, (arr, args) => reduce(arr, args, true));
    add('sort', 1, (arr, args) {
      final cmpArg = a(args, 0);
      if (cmpArg is! JsUndefined && cmpArg is! JsFunction) {
        it.typeError('The comparison function must be either a function or undefined');
      }
      final defined = <Object?>[];
      var undefCount = 0;
      for (final x in arr.items) {
        if (x is JsUndefined) {
          undefCount++;
        } else {
          defined.add(x);
        }
      }
      int cmp(Object? x, Object? y) {
        it.step();
        if (cmpArg is JsFunction) {
          final n = it.toNumber(it.callFunction(cmpArg, jsUndefined, [x, y]));
          return n.isNaN ? 0 : n.sign.toInt();
        }
        return it.toStr(x).compareTo(it.toStr(y));
      }

      final sorted = _mergeSort(defined, cmp);
      arr.items
        ..clear()
        ..addAll(sorted)
        ..addAll(List<Object?>.filled(undefCount, jsUndefined));
      return arr;
    });
    add('flat', 0, (arr, args) {
      final d = a(args, 0) is JsUndefined ? 1 : it.toInteger(a(args, 0));
      final out = _flatten(arr.items, d, <Object?>[]);
      return it.newArray(out);
    });
    add('flatMap', 1, (arr, args) {
      final out = <Object?>[];
      each(arr, args, (r, v, i) {
        if (r is JsArray) {
          out.addAll(r.items);
        } else {
          out.add(r);
        }
        return false;
      });
      return it.newArray(out);
    });
    add('fill', 1, (arr, args) {
      final len = arr.items.length;
      final start = _rel(a(args, 1), len, 0);
      final end = _rel(a(args, 2), len, len);
      it.stepN((end - start) ~/ 64);
      for (var i = start; i < end; i++) {
        arr.items[i] = a(args, 0);
      }
      return arr;
    });
    add('at', 1, (arr, args) {
      var i = it.toInteger(a(args, 0));
      if (i < 0) i += arr.items.length;
      return i >= 0 && i < arr.items.length ? arr.items[i] : jsUndefined;
    });
    add('keys', 0, (arr, args) => it.newArray([for (var i = 0; i < arr.items.length; i++) i.toDouble()]));
    add('values', 0, (arr, args) => it.newArray(List<Object?>.of(arr.items)));
    add('entries', 0, (arr, args) => it.newArray([
          for (var i = 0; i < arr.items.length; i++) it.newArray([i.toDouble(), arr.items[i]]),
        ]));

    JsArray construct(List<Object?> args) {
      if (args.length == 1 && args[0] is double) {
        final n = args[0] as double;
        if (n < 0 || n != n.truncateToDouble() || n > 4294967295) it.throwError('RangeError', 'Invalid array length');
        it.alloc(n.toInt());
        return it.newArray(List<Object?>.filled(n.toInt(), jsUndefined, growable: true));
      }
      return it.newArray(List<Object?>.of(args));
    }

    final array = fn('Array', 1, (_, args) => construct(args), ctor: construct, check: (v) => v is JsArray);
    array.props['isArray'] = fn('isArray', 1, (_, args) => a(args, 0) is JsArray);
    array.props['of'] = fn('of', 0, (_, args) => it.newArray(List<Object?>.of(args)));
    array.props['from'] = fn('from', 1, (_, args) {
      final src = a(args, 0);
      final mapFn = a(args, 1);
      List<Object?> items;
      if (src is JsArray || src is String) {
        items = it.iterableToList(src, it.line);
      } else if (src is JsObject) {
        final len = it.toInteger(it.getProp(src, 'length', it.line));
        if (len < 0) {
          items = <Object?>[];
        } else {
          it.alloc(len);
          it.stepN(len ~/ 16);
          items = [for (var i = 0; i < len; i++) it.getProp(src, i.toDouble(), it.line)];
        }
      } else if (isNullish(src)) {
        it.typeError('${it.toStr(src)} is not iterable');
      } else {
        items = <Object?>[];
      }
      if (mapFn is! JsUndefined) {
        final f = cb(mapFn);
        for (var i = 0; i < items.length; i++) {
          items[i] = it.callFunction(f, jsUndefined, [items[i], i.toDouble()]);
        }
      }
      return it.newArray(items);
    });
    defCtor('Array', array, it.arrayMethods);
  }

  // ------------------------------------------------------------------ Math

  void _installMath() {
    final mathObj = JsObject();
    final p = mathObj.props;
    double n(List<Object?> args, int i) => it.toNumber(a(args, i));
    void f1(String name, double Function(double x) f) => p[name] = fn(name, 1, (_, args) => f(n(args, 0)));
    p['PI'] = math.pi;
    p['E'] = math.e;
    p['LN2'] = math.ln2;
    p['LN10'] = math.ln10;
    p['LOG2E'] = math.log2e;
    p['LOG10E'] = math.log10e;
    p['SQRT2'] = math.sqrt2;
    p['SQRT1_2'] = math.sqrt1_2;
    f1('abs', (x) => x.abs());
    f1('ceil', (x) => x.isFinite ? x.ceilToDouble() : x);
    f1('floor', (x) => x.isFinite ? x.floorToDouble() : x);
    f1('round', (x) {
      if (!x.isFinite) return x;
      final r = x.floorToDouble();
      return x - r >= 0.5 ? r + 1 : r;
    });
    f1('trunc', (x) => x.isFinite ? x.truncateToDouble() : x);
    f1('sign', (x) => x.isNaN ? double.nan : (x > 0 ? 1.0 : (x < 0 ? -1.0 : x)));
    f1('sqrt', (x) => math.sqrt(x));
    f1('cbrt', (x) => x < 0 ? -math.pow(-x, 1 / 3).toDouble() : math.pow(x, 1 / 3).toDouble());
    f1('exp', (x) => math.exp(x));
    f1('expm1', (x) => math.exp(x) - 1);
    f1('log', (x) => math.log(x));
    f1('log1p', (x) => math.log(1 + x));
    f1('log2', (x) => math.log(x) / math.ln2);
    f1('log10', (x) => math.log(x) / math.ln10);
    f1('sin', (x) => math.sin(x));
    f1('cos', (x) => math.cos(x));
    f1('tan', (x) => math.tan(x));
    f1('asin', (x) => math.asin(x));
    f1('acos', (x) => math.acos(x));
    f1('atan', (x) => math.atan(x));
    p['atan2'] = fn('atan2', 2, (_, args) => math.atan2(n(args, 0), n(args, 1)));
    p['pow'] = fn('pow', 2, (_, args) => jsPow(n(args, 0), n(args, 1)));
    p['hypot'] = fn('hypot', 2, (_, args) {
      var s = 0.0;
      for (var i = 0; i < args.length; i++) {
        final v = n(args, i);
        if (v.isInfinite) return double.infinity;
        s += v * v;
      }
      return math.sqrt(s);
    });
    p['max'] = fn('max', 2, (_, args) {
      var r = double.negativeInfinity;
      for (var i = 0; i < args.length; i++) {
        final v = n(args, i);
        if (v.isNaN) return double.nan;
        if (v > r) r = v;
      }
      return r;
    });
    p['min'] = fn('min', 2, (_, args) {
      var r = double.infinity;
      for (var i = 0; i < args.length; i++) {
        final v = n(args, i);
        if (v.isNaN) return double.nan;
        if (v < r) r = v;
      }
      return r;
    });
    p['random'] = fn('random', 0, (_, args) => _rnd.nextDouble());
    def('Math', mathObj);
  }

  // ------------------------------------------------------------------ JSON

  Object? _revive(JsFunction reviver, JsObject holder, String key) {
    final val = it.getProp(holder, key, it.line);
    if (val is JsArray) {
      for (var i = 0; i < val.items.length; i++) {
        final nv = _revive(reviver, val, '$i');
        val.items[i] = nv;
      }
    } else if (val is JsObject && val is! JsFunction) {
      for (final k in it.ownKeys(val)) {
        final nv = _revive(reviver, val, k);
        if (nv is JsUndefined) {
          val.props.remove(k);
        } else {
          val.props[k] = nv;
        }
      }
    }
    return it.callFunction(reviver, holder, [key, val]);
  }

  void _installJson() {
    final json = JsObject();
    json.props['stringify'] = fn('stringify', 3, (_, args) => jsonStringify(it, a(args, 0), a(args, 1), a(args, 2)) ?? jsUndefined);
    json.props['parse'] = fn('parse', 2, (_, args) {
      final v = jsonParse(it, it.toStr(a(args, 0)));
      final reviver = a(args, 1);
      if (reviver is JsFunction) {
        final root = it.newObject();
        root.props[''] = v;
        return _revive(reviver, root, '');
      }
      return v;
    });
    def('JSON', json);
  }

  // ------------------------------------------------------------------ RegExp

  void _installRegExp() {
    JsRegExp thisRe(Object? self) {
      if (self is JsRegExp) return self;
      it.typeError('RegExp method called on an incompatible receiver');
    }

    final m = it.regexpMethods;
    m['test'] = fn('test', 1, (self, args) => _exec(thisRe(self), it.toStr(a(args, 0))) != null);
    m['exec'] = fn('exec', 1, (self, args) => _exec(thisRe(self), it.toStr(a(args, 0))));
    m['toString'] = fn('toString', 0, (self, args) {
      final r = thisRe(self);
      return '/${r.source}/${r.flags}';
    });
    JsRegExp make(List<Object?> args) {
      final p = a(args, 0);
      final f = a(args, 1);
      if (p is JsRegExp) return it.makeRegExp(p.source, f is JsUndefined ? p.flags : it.toStr(f));
      return it.makeRegExp(p is JsUndefined ? '(?:)' : it.toStr(p), f is JsUndefined ? '' : it.toStr(f));
    }

    defCtor('RegExp', fn('RegExp', 2, (_, args) => make(args), ctor: make, check: (v) => v is JsRegExp), it.regexpMethods);
  }

  // ------------------------------------------------------------------ Date

  void _installDate() {
    JsDate thisDate(Object? self) {
      if (self is JsDate) return self;
      it.typeError('this is not a Date object.');
    }

    JsDate newDate(double t) {
      it.alloc(1);
      return JsDate(_timeClip(t));
    }

    DateTime? dt(JsDate d, bool utc) =>
        d.time.isNaN ? null : DateTime.fromMillisecondsSinceEpoch(d.time.toInt(), isUtc: utc);

    final m = it.dateMethods;
    void getter(String name, int Function(DateTime d) f, {bool utc = false}) {
      m[name] = fn(name, 0, (self, args) {
        final d = dt(thisDate(self), utc);
        return d == null ? double.nan : f(d).toDouble();
      });
    }

    for (final utc in [false, true]) {
      final u = utc ? 'UTC' : '';
      getter('get${u}FullYear', (d) => d.year, utc: utc);
      getter('get${u}Month', (d) => d.month - 1, utc: utc);
      getter('get${u}Date', (d) => d.day, utc: utc);
      getter('get${u}Day', (d) => d.weekday % 7, utc: utc);
      getter('get${u}Hours', (d) => d.hour, utc: utc);
      getter('get${u}Minutes', (d) => d.minute, utc: utc);
      getter('get${u}Seconds', (d) => d.second, utc: utc);
      getter('get${u}Milliseconds', (d) => d.millisecond, utc: utc);
    }
    getter('getTimezoneOffset', (d) => -d.timeZoneOffset.inMinutes);
    m['getTime'] = fn('getTime', 0, (self, args) => thisDate(self).time);
    m['valueOf'] = fn('valueOf', 0, (self, args) => thisDate(self).time);
    m['setTime'] = fn('setTime', 1, (self, args) {
      final d = thisDate(self);
      d.time = _timeClip(it.toNumber(a(args, 0)));
      return d.time;
    });
    m['toISOString'] = fn('toISOString', 0, (self, args) {
      final d = dt(thisDate(self), true);
      if (d == null) it.throwError('RangeError', 'Invalid time value');
      return d.toIso8601String();
    });
    m['toJSON'] = fn('toJSON', 1, (self, args) {
      final d = dt(thisDate(self), true);
      return d?.toIso8601String();
    });
    m['toUTCString'] = fn('toUTCString', 0, (self, args) {
      final d = dt(thisDate(self), true);
      if (d == null) return 'Invalid Date';
      return '${_weekdays[d.weekday % 7]}, ${_two(d.day)} ${_months[d.month - 1]} ${d.year} '
          '${_two(d.hour)}:${_two(d.minute)}:${_two(d.second)} GMT';
    });
    m['toGMTString'] = m['toUTCString'];
    String dateString(DateTime d) => '${_weekdays[d.weekday % 7]} ${_months[d.month - 1]} ${_two(d.day)} ${d.year}';
    m['toDateString'] = fn('toDateString', 0, (self, args) {
      final d = dt(thisDate(self), false);
      return d == null ? 'Invalid Date' : dateString(d);
    });
    String full(DateTime d) =>
        '${dateString(d)} ${_two(d.hour)}:${_two(d.minute)}:${_two(d.second)} GMT${_offsetText(d.timeZoneOffset)} (${d.timeZoneName})';
    m['toString'] = fn('toString', 0, (self, args) {
      final d = dt(thisDate(self), false);
      return d == null ? 'Invalid Date' : full(d);
    });

    double fromParts(List<Object?> args, bool utc) {
      final nums = [for (final x in args.take(7)) it.toNumber(x)];
      if (nums.any((x) => !x.isFinite)) return double.nan;
      var y = nums[0].truncate();
      if (y >= 0 && y <= 99) y += 1900;
      final parts = [y, nums.length > 1 ? nums[1].truncate() + 1 : 1, nums.length > 2 ? nums[2].truncate() : 1];
      final rest = [for (var i = 3; i < 7; i++) i < nums.length ? nums[i].truncate() : 0];
      final d = utc
          ? DateTime.utc(parts[0], parts[1], parts[2], rest[0], rest[1], rest[2], rest[3])
          : DateTime(parts[0], parts[1], parts[2], rest[0], rest[1], rest[2], rest[3]);
      return d.millisecondsSinceEpoch.toDouble();
    }

    JsDate construct(List<Object?> args) {
      if (args.isEmpty) return newDate(DateTime.now().millisecondsSinceEpoch.toDouble());
      if (args.length == 1) {
        final v = args[0];
        if (v is JsDate) return newDate(v.time);
        final p = it.toPrimitive(v);
        if (p is String) return newDate(parseJsDate(p));
        return newDate(it.toNumber(p));
      }
      return newDate(fromParts(args, false));
    }

    final date = fn('Date', 7, (_, args) {
      final d = dt(newDate(DateTime.now().millisecondsSinceEpoch.toDouble()), false)!;
      return full(d);
    }, ctor: construct, check: (v) => v is JsDate);
    date.props['now'] = fn('now', 0, (_, args) => DateTime.now().millisecondsSinceEpoch.toDouble());
    date.props['parse'] = fn('parse', 1, (_, args) => _timeClip(parseJsDate(it.toStr(a(args, 0)))));
    date.props['UTC'] = fn('UTC', 7, (_, args) => args.isEmpty ? double.nan : _timeClip(fromParts(args, true)));
    defCtor('Date', date, it.dateMethods);
  }

  // ------------------------------------------------------------------ Errors

  void _installErrors() {
    it.errorMethods['toString'] = fn('toString', 0, (self, args) {
      if (self is! JsObject) it.typeError('Error.prototype.toString called on a non-object');
      final name = it.toStr(it.getProp(self, 'name', it.line));
      final msg = it.toStr(it.getProp(self, 'message', it.line));
      if (msg.isEmpty) return name;
      if (name.isEmpty) return msg;
      return '$name: $msg';
    });
    for (final name in const ['Error', 'TypeError', 'RangeError', 'SyntaxError', 'ReferenceError', 'URIError', 'EvalError']) {
      JsError make(List<Object?> args) {
        final msg = a(args, 0);
        return it.makeError(name, msg is JsUndefined ? '' : it.toStr(msg));
      }

      defCtor(name, fn(name, 1, (_, args) => make(args), ctor: make, check: (v) => v is JsError && (name == 'Error' || v.errorName == name)),
          it.errorMethods);
    }
  }
}

// ------------------------------------------------------------------ exact decimal formatting

/// [x] (finite) as `m * 2^e` with an integer `m >= 0`.
(BigInt, int) _binaryParts(double x) {
  final bd = ByteData(8)..setFloat64(0, x.abs());
  final hi = bd.getUint32(0);
  final lo = bd.getUint32(4);
  final exp = (hi >> 20) & 0x7ff;
  final frac = (BigInt.from(hi & 0xfffff) << 32) | BigInt.from(lo);
  if (exp == 0) return (frac, -1074);
  return (frac | (BigInt.one << 52), exp - 1075);
}

/// round-half-up of `|x| * 10^shift` as an integer, computed exactly.
BigInt _scaledRound(double x, int shift) {
  final (m, e) = _binaryParts(x);
  var num = m;
  var den = BigInt.one;
  if (e >= 0) {
    num <<= e;
  } else {
    den <<= -e;
  }
  if (shift >= 0) {
    num *= BigInt.from(10).pow(shift);
  } else {
    den *= BigInt.from(10).pow(-shift);
  }
  return (num * BigInt.two + den) ~/ (den * BigInt.two);
}

/// `Number.prototype.toFixed` for any digit count (ECMAScript: ties pick the larger magnitude), for
/// finite `|x| < 1e21`.
String exactToFixed(double x, int digits) {
  final n = _scaledRound(x, digits).toString().padLeft(digits + 1, '0');
  final intPart = n.substring(0, n.length - digits);
  final fracPart = n.substring(n.length - digits);
  return '${x < 0 ? '-' : ''}$intPart${digits > 0 ? '.$fracPart' : ''}';
}

/// `Number.prototype.toPrecision` for any precision, computed exactly, for finite [x].
String exactToPrecision(double x, int p) {
  if (x == 0) return p == 1 ? '0' : '0.${'0' * (p - 1)}';
  final sign = x < 0 ? '-' : '';
  var e = (math.log(x.abs()) / math.ln10).floor();
  final lower = BigInt.from(10).pow(p - 1);
  final upper = BigInt.from(10).pow(p);
  var n = _scaledRound(x, p - 1 - e);
  for (var guard = 0; guard < 4; guard++) {
    if (n >= upper) {
      e++;
    } else if (n < lower) {
      e--;
    } else {
      break;
    }
    n = _scaledRound(x, p - 1 - e);
  }
  final digits = n.toString();
  if (e < -6 || e >= p) {
    final rest = digits.length > 1 ? '.${digits.substring(1)}' : '';
    return '$sign${digits[0]}${rest}e${e < 0 ? '-' : '+'}${e.abs()}';
  }
  if (e >= 0) {
    final intPart = digits.substring(0, e + 1);
    final frac = digits.substring(e + 1);
    return '$sign$intPart${frac.isEmpty ? '' : '.$frac'}';
  }
  return '${sign}0.${'0' * (-e - 1)}$digits';
}
