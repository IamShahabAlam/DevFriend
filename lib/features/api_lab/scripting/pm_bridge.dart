/// The Postman-compatible `pm` object, `console` and the legacy `postman` stub, bound to one
/// [ScriptContext]. Variable writes are staged; the input scope maps are never modified.
library;

import 'dart:convert';

import 'chai_assertions.dart';
import 'js_inspect.dart';
import 'js_interpreter.dart';
import 'js_json.dart';
import 'js_values.dart';
import 'script_api.dart';
import 'script_catalog.dart';
import 'variable_template.dart';

/// Replaces secret values with a mask.
class Redactor {
  Redactor(Iterable<String> values) {
    for (final v in values) {
      add(v);
    }
  }

  static const String mask = '••••••';
  final List<String> _values = [];

  int get longest => _values.isEmpty ? 0 : _values.first.length;

  void add(String v) {
    if (v.isEmpty || _values.contains(v)) return;
    _values
      ..add(v)
      ..sort((a, b) => b.length.compareTo(a.length));
  }

  String apply(String s) {
    var out = s;
    for (final v in _values) {
      if (out.contains(v)) out = out.replaceAll(v, mask);
    }
    return out;
  }
}

class _ScopeView {
  _ScopeView(this.base, this.changes);
  final Map<String, String> base;
  final Map<String, String?> changes;

  String? get(String k) => changes.containsKey(k) ? changes[k] : base[k];

  Map<String, String> merged() {
    final m = <String, String>{...base};
    changes.forEach((k, v) {
      if (v == null) {
        m.remove(k);
      } else {
        m[k] = v;
      }
    });
    return m;
  }
}

class PmBridge {
  PmBridge(this.it, this.ctx, this.stage) : chai = Chai(it) {
    final secrets = <String>[];
    for (final scope in [ctx.scopes.globals, ctx.scopes.collection, ctx.scopes.environment, ctx.scopes.iterationData, ctx.scopes.local]) {
      scope.forEach((k, v) {
        if (ctx.secretKeys.contains(k)) secrets.add(v);
      });
    }
    redactor = Redactor(secrets);
    it.redact = redactor.apply;
  }

  final Interpreter it;
  final ScriptContext ctx;
  final ScriptStage stage;
  final Chai chai;
  late final Redactor redactor;

  final Map<String, String?> globalChanges = {};
  final Map<String, String?> collectionChanges = {};
  final Map<String, String?> environmentChanges = {};
  final Map<String, String?> localChanges = {};
  final List<ScriptTestResult> tests = [];
  final List<ScriptConsoleLine> console = [];
  int _consoleChars = 0;
  int _droppedLines = 0;
  bool _truncated = false;

  late final _ScopeView _globals = _ScopeView(ctx.scopes.globals, globalChanges);
  late final _ScopeView _collection = _ScopeView(ctx.scopes.collection, collectionChanges);
  late final _ScopeView _environment = _ScopeView(ctx.scopes.environment, environmentChanges);
  late final _ScopeView _iteration = _ScopeView(ctx.scopes.iterationData, <String, String?>{});
  late final _ScopeView _local = _ScopeView(ctx.scopes.local, localChanges);

  static Object? _a(List<Object?> args, int i) => i < args.length ? args[i] : jsUndefined;

  ScriptChanges get changes => ScriptChanges(
        globals: Map.unmodifiable(globalChanges),
        collection: Map.unmodifiable(collectionChanges),
        environment: Map.unmodifiable(environmentChanges),
        local: Map.unmodifiable(localChanges),
      );

  NativeFunction _fn(String name, int arity, NativeFn f) {
    final n = NativeFunction(name, arity, f);
    n.hostReadOnly = true;
    return n;
  }

  JsObject _host(Map<String, Object?> props) {
    final o = JsObject();
    o.props.addAll(props);
    o.hostReadOnly = true;
    return o;
  }

  /// Adds placeholders for the catalogued unsupported APIs below [prefix] to [o].
  void _poisonsFor(String prefix, JsObject o) {
    for (final p in unsupportedPmPaths) {
      if (!p.startsWith('$prefix.')) continue;
      final rest = p.substring(prefix.length + 1);
      if (!rest.contains('.')) o.props[rest] = Poison(p);
    }
  }

  void install() {
    it.globals.vars['pm'] = Binding(_buildPm(), isConst: true);
    it.globals.vars['console'] = Binding(_buildConsole(), isConst: true);
    it.globals.vars['postman'] = Binding(_LegacyPostman(), isConst: true);
  }

  // ------------------------------------------------------------------ console

  JsObject _buildConsole() {
    NativeFunction level(String name, ScriptConsoleLevel lvl) => _fn(name, 0, (_, args) {
          log(lvl, args);
          return jsUndefined;
        });
    return _host({
      'log': level('log', ScriptConsoleLevel.log),
      'info': level('info', ScriptConsoleLevel.info),
      'warn': level('warn', ScriptConsoleLevel.warn),
      'error': level('error', ScriptConsoleLevel.error),
      'debug': level('debug', ScriptConsoleLevel.log),
    });
  }

  void log(ScriptConsoleLevel level, List<Object?> args) {
    final limits = it.limits;
    if (console.length >= limits.maxConsoleLines || _consoleChars >= limits.maxOutputChars) {
      _droppedLines++;
      return;
    }
    final remaining = limits.maxOutputChars - _consoleChars;
    final budget = remaining + redactor.longest + 16;
    final text = args.map((x) => inspectValue(it, x, budget: budget, rawStrings: true)).join(' ');
    var line = redactor.apply(text);
    if (line.length > remaining) {
      line = '${line.substring(0, remaining)}…';
      _truncated = true;
    }
    console.add(ScriptConsoleLine(level, line));
    _consoleChars += line.length;
  }

  /// Console lines plus a marker when output was capped.
  List<ScriptConsoleLine> finishConsole() {
    if (_droppedLines > 0 || _truncated) {
      return [
        ...console,
        ScriptConsoleLine(
          ScriptConsoleLevel.warn,
          '[console output truncated${_droppedLines > 0 ? ': $_droppedLines more call(s) not shown' : ''}]',
        ),
      ];
    }
    return List.unmodifiable(console);
  }

  // ------------------------------------------------------------------ variables

  String _varString(Object? v) {
    if (v is String) return v;
    if (v is JsObject && v is! JsFunction) return jsonStringify(it, v) ?? it.toStr(v);
    return it.toStr(v);
  }

  String? _resolve(String k) =>
      _local.get(k) ?? _iteration.get(k) ?? _environment.get(k) ?? _collection.get(k) ?? _globals.get(k);

  String _replaceIn(Object? v, String? Function(String) lookup) {
    final s = it.toStr(v);
    try {
      final out = replaceVariables(s, lookup, maxLength: Interpreter.maxStringLength);
      it.allocString(out.length);
      return out;
    } on TemplateTooLong {
      throw ScriptAbort(ScriptOutcome.resourceLimit, 'replaceIn produced a string longer than ${Interpreter.maxStringLength} characters.');
    }
  }

  JsObject _toObject(Map<String, String> m) {
    final o = it.newObject();
    it.alloc(m.length);
    o.props.addAll(m);
    return o;
  }

  void _stage(_ScopeView view, String key, String? value) {
    if (value == null && !view.base.containsKey(key)) {
      view.changes.remove(key);
    } else {
      view.changes[key] = value;
    }
    if (value != null && ctx.secretKeys.contains(key)) redactor.add(value);
  }

  JsObject _scopeObject(String api, _ScopeView view, {bool writable = true}) {
    final o = _host({
      'get': _fn('get', 1, (_, args) => view.get(it.toStr(_a(args, 0))) ?? jsUndefined),
      'has': _fn('has', 1, (_, args) => view.get(it.toStr(_a(args, 0))) != null),
      'toObject': _fn('toObject', 0, (_, args) => _toObject(view.merged())),
      'toJSON': _fn('toJSON', 0, (_, args) => _toObject(view.merged())),
      'replaceIn': _fn('replaceIn', 1, (_, args) => _replaceIn(_a(args, 0), view.get)),
    });
    if (writable) {
      o.props['set'] = _fn('set', 2, (_, args) {
        _stage(view, it.toStr(_a(args, 0)), _varString(_a(args, 1)));
        return jsUndefined;
      });
      o.props['unset'] = _fn('unset', 1, (_, args) {
        _stage(view, it.toStr(_a(args, 0)), null);
        return jsUndefined;
      });
      o.props['clear'] = _fn('clear', 0, (_, args) {
        for (final k in view.merged().keys.toList()) {
          _stage(view, k, null);
        }
        return jsUndefined;
      });
    }
    _poisonsFor(api, o);
    return o;
  }

  JsObject _variablesObject() {
    final o = _host({
      'get': _fn('get', 1, (_, args) => _resolve(it.toStr(_a(args, 0))) ?? jsUndefined),
      'has': _fn('has', 1, (_, args) => _resolve(it.toStr(_a(args, 0))) != null),
      'set': _fn('set', 2, (_, args) {
        _stage(_local, it.toStr(_a(args, 0)), _varString(_a(args, 1)));
        return jsUndefined;
      }),
      'unset': _fn('unset', 1, (_, args) {
        _stage(_local, it.toStr(_a(args, 0)), null);
        return jsUndefined;
      }),
      'replaceIn': _fn('replaceIn', 1, (_, args) => _replaceIn(_a(args, 0), _resolve)),
      'toObject': _fn('toObject', 0, (_, args) => _toObject({
            ..._globals.merged(),
            ..._collection.merged(),
            ..._environment.merged(),
            ..._iteration.merged(),
            ..._local.merged(),
          })),
    });
    return o;
  }

  // ------------------------------------------------------------------ request / response

  JsObject _headerList(String api, List<MapEntry<String, String>> headers) {
    MapEntry<String, String>? find(String name) {
      final n = name.toLowerCase();
      for (final h in headers) {
        if (h.key.toLowerCase() == n) return h;
      }
      return null;
    }

    JsObject entry(MapEntry<String, String> h) {
      final e = it.newObject();
      e.props['key'] = h.key;
      e.props['value'] = h.value;
      return e;
    }

    final o = _host({
      'get': _fn('get', 1, (_, args) => find(it.toStr(_a(args, 0)))?.value ?? jsUndefined),
      'has': _fn('has', 2, (_, args) {
        final h = find(it.toStr(_a(args, 0)));
        if (h == null) return false;
        return args.length < 2 || h.value == it.toStr(args[1]);
      }),
      'toObject': _fn('toObject', 0, (_, args) {
        final m = <String, String>{};
        for (final h in headers) {
          m[h.key] = h.value;
        }
        return _toObject(m);
      }),
      'all': _fn('all', 0, (_, args) => it.newArray([for (final h in headers) entry(h)])),
      'count': _fn('count', 0, (_, args) => headers.length.toDouble()),
      'each': _fn('each', 1, (_, args) {
        final f = _a(args, 0);
        if (f is! JsFunction) it.typeError('each expects a function');
        for (final h in headers) {
          it.callFunction(f, jsUndefined, [entry(h)]);
        }
        return jsUndefined;
      }),
    });
    _poisonsFor(api, o);
    return o;
  }

  JsObject _url(String raw) {
    final uri = Uri.tryParse(raw);
    final query = <MapEntry<String, String>>[];
    if (uri != null && uri.hasQuery) {
      for (final part in uri.query.split('&')) {
        if (part.isEmpty) continue;
        final i = part.indexOf('=');
        String dec(String s) {
          try {
            return Uri.decodeQueryComponent(s);
          } on Object {
            return s;
          }
        }

        query.add(i < 0 ? MapEntry(dec(part), '') : MapEntry(dec(part.substring(0, i)), dec(part.substring(i + 1))));
      }
    }
    final queryList = _headerList('pm.request.url.query', query);
    final o = _host({
      'toString': _fn('toString', 0, (_, args) => raw),
      'getHost': _fn('getHost', 0, (_, args) => uri?.host ?? ''),
      'getPath': _fn('getPath', 0, (_, args) => uri == null ? '' : (uri.path.isEmpty ? '/' : uri.path)),
      'getQueryString': _fn('getQueryString', 0, (_, args) => uri?.query ?? ''),
      'getPathWithQuery': _fn('getPathWithQuery', 0, (_, args) {
        if (uri == null) return '';
        final p = uri.path.isEmpty ? '/' : uri.path;
        return uri.hasQuery ? '$p?${uri.query}' : p;
      }),
      'protocol': uri?.scheme ?? '',
      'host': it.newArray([for (final h in (uri?.host ?? '').split('.')) if (h.isNotEmpty) h]),
      'path': it.newArray([for (final p in uri?.pathSegments ?? const <String>[]) p]),
      'port': uri != null && uri.hasPort ? '${uri.port}' : jsUndefined,
      'query': queryList,
    });
    _poisonsFor('pm.request.url', o);
    return o;
  }

  JsObject _request() {
    final r = ctx.request;
    final body = r.body;
    Object? bodyObj = jsUndefined;
    if (body != null) {
      final b = _host({
        'mode': 'raw',
        'raw': body,
        'toString': _fn('toString', 0, (_, args) => body),
        'isEmpty': _fn('isEmpty', 0, (_, args) => body.isEmpty),
      });
      _poisonsFor('pm.request.body', b);
      bodyObj = b;
    }
    final o = _host({
      'method': r.method,
      'url': _url(r.url),
      'headers': _headerList('pm.request.headers', r.headers),
      'body': bodyObj,
      'name': ctx.requestName,
      'id': ctx.requestId,
    });
    _poisonsFor('pm.request', o);
    return o;
  }

  Object? _response() {
    final r = ctx.response;
    if (stage == ScriptStage.preRequest || r == null) {
      return Poison('pm.response', runtimeMessage: 'pm.response is not available in pre-request scripts.');
    }
    final host = ResponseHost(chai, r);
    host.props.addAll({
      'code': r.code.toDouble(),
      'status': r.status,
      'responseTime': r.responseTimeMs.toDouble(),
      'responseSize': utf8.encode(r.bodyText).length.toDouble(),
      'headers': _headerList('pm.response.headers', r.headers),
      'text': _fn('text', 0, (_, args) => r.bodyText),
      'json': _fn('json', 0, (_, args) => jsonParse(it, r.bodyText, errorName: 'JSONError')),
      'reason': _fn('reason', 0, (_, args) => r.status),
    });
    return host;
  }

  Map<String, String> _cookies() {
    final out = <String, String>{};
    void addPair(String pair) {
      final i = pair.indexOf('=');
      if (i <= 0) return;
      out[pair.substring(0, i).trim()] = pair.substring(i + 1).trim();
    }

    final r = ctx.response;
    if (stage == ScriptStage.postResponse && r != null) {
      for (final h in r.headers) {
        if (h.key.toLowerCase() == 'set-cookie') addPair(h.value.split(';').first);
      }
    } else {
      for (final h in ctx.request.headers) {
        if (h.key.toLowerCase() == 'cookie') {
          for (final p in h.value.split(';')) {
            addPair(p);
          }
        }
      }
    }
    return out;
  }

  JsObject _cookiesObject() {
    final cookies = _cookies();
    final o = _host({
      'get': _fn('get', 1, (_, args) => cookies[it.toStr(_a(args, 0))] ?? jsUndefined),
      'has': _fn('has', 1, (_, args) => cookies.containsKey(it.toStr(_a(args, 0)))),
      'toObject': _fn('toObject', 0, (_, args) => _toObject(cookies)),
    });
    _poisonsFor('pm.cookies', o);
    return o;
  }

  // ------------------------------------------------------------------ tests

  String _describeThrown(Object? v) {
    if (v is JsError) return v.errorName == 'AssertionError' ? v.message : '${v.errorName}: ${v.message}';
    return inspectValue(it, v, rawStrings: true, budget: 2000);
  }

  void _recordTest(String name, JsThrow? failure) {
    final safeName = redactor.apply(name);
    if (failure == null) {
      tests.add(ScriptTestResult(safeName, ScriptTestStatus.passed));
      return;
    }
    final v = failure.value;
    final assertion = v is JsError && v.errorName == 'AssertionError';
    tests.add(ScriptTestResult(
      safeName,
      assertion ? ScriptTestStatus.failed : ScriptTestStatus.error,
      message: redactor.apply(_describeThrown(v)),
    ));
  }

  NativeFunction _testFn() {
    final f = _fn('test', 2, (_, args) {
      final name = it.toStr(_a(args, 0));
      final body = _a(args, 1);
      if (body is! JsFunction) {
        tests.add(ScriptTestResult(redactor.apply(name), ScriptTestStatus.error, message: 'pm.test needs a test function'));
        return jsUndefined;
      }
      it.step();
      JsThrow? failure;
      try {
        if (body.arity >= 1) {
          Object? doneErr = jsUndefined;
          final done = _fn('done', 1, (_, dargs) {
            doneErr = _a(dargs, 0);
            return jsUndefined;
          });
          it.callFunction(body, jsUndefined, [done]);
          if (truthy(doneErr)) failure = JsThrow(doneErr, it.line);
        } else {
          it.callFunction(body, jsUndefined, const []);
        }
      } on JsThrow catch (e) {
        failure = e;
      } on ScriptAbort catch (e) {
        // Unsupported API, timeout or resource limit: the test is an error and the whole script stops.
        tests.add(ScriptTestResult(redactor.apply(name), ScriptTestStatus.error, message: redactor.apply(e.message)));
        rethrow;
      }
      _recordTest(name, failure);
      return jsUndefined;
    });
    _poisonsFor('pm.test', f);
    return f;
  }

  // ------------------------------------------------------------------ pm

  JsObject _buildPm() {
    final execution = _host({});
    _poisonsFor('pm.execution', execution);
    final iteration = _scopeObject('pm.iterationData', _iteration, writable: false);
    final info = _host({
      'eventName': stage == ScriptStage.preRequest ? 'prerequest' : 'test',
      'iteration': ctx.iteration.toDouble(),
      'iterationCount': ctx.iterationCount.toDouble(),
      'requestName': ctx.requestName,
      'requestId': ctx.requestId,
    });
    final pm = _host({
      'variables': _variablesObject(),
      'environment': _scopeObject('pm.environment', _environment),
      'collectionVariables': _scopeObject('pm.collectionVariables', _collection),
      'globals': _scopeObject('pm.globals', _globals),
      'iterationData': iteration,
      'request': _request(),
      'response': _response(),
      'info': info,
      'cookies': _cookiesObject(),
      'execution': execution,
      'test': _testFn(),
      'expect': _fn('expect', 2, (_, args) {
        final msg = _a(args, 1);
        return chai.expect(_a(args, 0), message: msg is JsUndefined ? null : it.toStr(msg));
      }),
    });
    _poisonsFor('pm', pm);
    return pm;
  }
}

/// Legacy `postman.*` API: every member is unsupported (e.g. `postman.setNextRequest`).
class _LegacyPostman extends JsObject {
  _LegacyPostman() {
    hostReadOnly = true;
  }

  @override
  Object? hostGet(String key) => Poison('postman.$key');
}
