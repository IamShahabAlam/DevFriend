/// Postman Collection v2.0 / v2.1 and environment/globals import and v2.1 export (spec §9.4). Pure Dart.
///
/// Detection is by structure/schema, never by file name. Unknown fields are preserved in `extra` maps and
/// written back on export. External ids are kept as metadata (`sourceId`) only.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'import_types.dart';
import 'model.dart';

const String postmanSchemaV21 = 'https://schema.getpostman.com/json/collection/v2.1.0/collection.json';

/// SHA-256 of the canonical JSON (duplicate detection by content, spec §9.4).
String contentHashOf(Object? json) => sha256.convert(utf8.encode(jsonEncode(json))).toString();

String _description(dynamic d) {
  if (d == null) return '';
  if (d is String) return d;
  if (d is Map) return str(d['content']);
  return d.toString();
}

/// `postman-2.1`, `postman-2.0`, or null when [json] is not a v2 collection.
String? postmanCollectionVersion(Map<String, dynamic> json) {
  final info = json['info'];
  if (info is! Map || json['item'] is! List) return null;
  final schema = str(info['schema']);
  if (schema.contains('v2.0')) return 'postman-2.0';
  return 'postman-2.1';
}

// ─────────────────────────────────────────────────────────────────────────────
// Collection import

class _Ctx {
  _Ctx(this.limits, this.cancel, this.collectionId, this.version);
  final ImportLimits limits;
  final ImportCancel? cancel;
  final String collectionId;
  final String version;
  final folders = <ApiFolder>[];
  final requests = <ApiRequest>[];
  final warnings = <ImportWarning>[];
}

/// Converts a Postman v2.0/v2.1 collection. Throws [ImportFormatException] / [ImportLimitException] /
/// [ImportCancelledException]; everything else becomes a warning.
ImportedCollection importPostmanCollection(Map<String, dynamic> json, {ImportLimits limits = const ImportLimits(), ImportCancel? cancel, String? fileName}) {
  if (json['requests'] is List && json['order'] is List) {
    throw ImportFormatException('This is a Postman Collection v1 file, which is not supported. In Postman, export the collection again as "Collection v2.1".');
  }
  final version = postmanCollectionVersion(json);
  if (version == null) throw ImportFormatException('Not a Postman collection (missing "info" or "item").');
  final info = jsonMap(json['info']);
  final c = ApiCollection(
    name: str(info['name'], fileName ?? 'Imported collection'),
    description: _description(info['description']),
    sourceFormat: version,
    sourceId: strOrNull(info['_postman_id']),
    contentHash: contentHashOf(json),
  );
  if (info['description'] is Map) c.infoExtra['descriptionMeta'] = jsonMap(info['description'])..remove('content');
  for (final e in info.entries) {
    if (!const {'name', 'description', '_postman_id', 'schema'}.contains(e.key)) c.infoExtra[e.key] = e.value;
  }
  final schema = str(info['schema']);
  final pre = <ImportWarning>[
    if (!schema.contains('getpostman.com') && !schema.contains('postman.com'))
      ImportWarning('No Postman schema URL found; the file was read as v2.1.', severity: ImportSeverity.info, where: c.name),
  ];
  return _importBody(json, c, version, limits, cancel, pre);
}

ImportedCollection _importBody(Map<String, dynamic> json, ApiCollection c, String version, ImportLimits limits, ImportCancel? cancel, List<ImportWarning> pre) {
  final ctx = _Ctx(limits, cancel, c.id, version)..warnings.addAll(pre);
  c.variables = _variables(json['variable'], ctx, c.name);
  c.auth = _auth(json['auth'], ctx, c.name);
  if (c.auth?.type == AuthTypes.inherit) c.auth = null;
  c.events = _events(json['event'], ctx, c.name);
  for (final e in json.entries) {
    if (!const {'info', 'item', 'auth', 'event', 'variable'}.contains(e.key)) c.extra[e.key] = e.value;
  }
  _items(jsonList(json['item']), null, 1, c.name, ctx);
  if (c.events.any((e) => e.hasCode) || ctx.folders.any((f) => f.hasScripts) || ctx.requests.any((r) => r.hasScripts)) {
    ctx.warnings.add(const ImportWarning('This collection contains scripts. They are stored but disabled: review them and enable scripts for this collection explicitly before they run.', severity: ImportSeverity.info));
  }
  return ImportedCollection(collection: c, folders: ctx.folders, requests: ctx.requests, warnings: ctx.warnings);
}

extension on ApiFolder {
  bool get hasScripts => events.any((e) => e.hasCode);
}

void _items(List<dynamic> items, String? parentId, int depth, String path, _Ctx ctx) {
  if (depth > ctx.limits.maxDepth) {
    throw ImportLimitException('Folders are nested deeper than ${ctx.limits.maxDepth} levels ($path). Flatten the collection or export a sub-folder.');
  }
  var order = 0;
  for (final raw in items) {
    ctx.cancel?.check();
    if (raw is! Map) {
      ctx.warnings.add(ImportWarning('Skipped an item that is not an object.', where: path));
      continue;
    }
    final item = jsonMap(raw);
    final name = str(item['name'], item['item'] is List ? 'Folder' : 'Untitled request');
    if (item['item'] is List) {
      final f = ApiFolder(
        collectionId: ctx.collectionId,
        parentId: parentId,
        name: name,
        description: _description(item['description']),
        order: (order++).toDouble(),
        sourceId: strOrNull(item['id']) ?? strOrNull(item['_postman_id']),
      );
      f.auth = _auth(item['auth'], ctx, '$path / $name');
      f.events = _events(item['event'], ctx, '$path / $name');
      for (final e in item.entries) {
        if (!const {'name', 'description', 'item', 'auth', 'event', 'id', '_postman_id'}.contains(e.key)) f.extra[e.key] = e.value;
      }
      ctx.folders.add(f);
      _items(jsonList(item['item']), f.id, depth + 1, '$path / $name', ctx);
    } else {
      if (ctx.requests.length >= ctx.limits.maxRequests) {
        throw ImportLimitException('The collection has more than ${ctx.limits.maxRequests} requests. Split it into smaller collections (export folders separately) and import them one by one.');
      }
      final r = _request(item, name, '$path / $name', ctx)
        ..collectionId = ctx.collectionId
        ..folderId = parentId
        ..order = (order++).toDouble();
      ctx.requests.add(r);
    }
  }
}

ApiRequest _request(Map<String, dynamic> item, String name, String where, _Ctx ctx) {
  final r = ApiRequest(name: name, sourceId: strOrNull(item['id']) ?? strOrNull(item['_postman_id']));
  for (final e in item.entries) {
    if (!const {'name', 'id', '_postman_id', 'request', 'response', 'event'}.contains(e.key)) r.itemExtra[e.key] = e.value;
  }
  r.events = _events(item['event'], ctx, where);
  r.examples = [for (final x in jsonList(item['response'])) jsonMap(x)];
  final ppb = jsonMap(item['protocolProfileBehavior']);
  if (ppb['followRedirects'] is bool) r.settings.followRedirects = ppb['followRedirects'] as bool;
  if (ppb['maxRedirects'] is num) r.settings.maxRedirects = (ppb['maxRedirects'] as num).toInt().clamp(0, 10);

  final reqRaw = item['request'];
  if (reqRaw == null) {
    ctx.warnings.add(ImportWarning('Item has no request; imported as an empty GET request.', where: where));
    return r;
  }
  if (reqRaw is String) {
    r.setRawUrl(reqRaw);
    return r;
  }
  final req = jsonMap(reqRaw);
  for (final e in req.entries) {
    if (!const {'method', 'header', 'url', 'body', 'auth', 'description'}.contains(e.key)) r.requestExtra[e.key] = e.value;
  }
  r.method = str(req['method'], 'GET').toUpperCase();
  if (!isHttpToken(r.method)) {
    ctx.warnings.add(ImportWarning('Invalid HTTP method "${r.method}"; kept for editing but it cannot be sent.', where: where));
  }
  r.description = _description(req['description']);
  _url(req['url'], r, ctx, where);
  r.headers = _headers(req['header']);
  r.body = _body(req['body'], ctx, where);
  r.auth = _auth(req['auth'], ctx, where);
  if (r.auth?.type == AuthTypes.inherit) r.auth = null;
  return r;
}

void _url(dynamic u, ApiRequest r, _Ctx ctx, String where) {
  if (u == null) return;
  if (u is String) {
    r.setRawUrl(u);
    return;
  }
  final m = jsonMap(u);
  var raw = strOrNull(m['raw']);
  if (raw == null) {
    final protocol = strOrNull(m['protocol']);
    final host = m['host'] is List ? (m['host'] as List).map(str).join('.') : str(m['host']);
    final port = strOrNull(m['port']);
    final path = m['path'] is List ? (m['path'] as List).map((p) => p is Map ? str(p['value']) : str(p)).join('/') : str(m['path']);
    raw = '${protocol != null ? '$protocol://' : ''}$host${port != null ? ':$port' : ''}${path.isEmpty ? '' : '/$path'}';
  }
  final split = splitRawUrl(raw);
  r.url = split.base;
  r.fragment = strOrNull(m['hash']) ?? split.fragment;
  if (m['query'] is List) {
    r.query = [
      for (final q in jsonList(m['query']))
        if (q is Map)
          KvRow(
            key: str(q['key']),
            value: str(q['value']),
            enabled: !boolOf(q['disabled']),
            description: q['description'] == null ? null : _description(q['description']),
            extra: {
              for (final e in jsonMap(q).entries)
                if (!const {'key', 'value', 'disabled', 'description'}.contains(e.key)) e.key: e.value,
              if (q['value'] == null) 'nullValue': true,
            },
          ),
    ];
  } else {
    r.query = split.query;
  }
  final imported = [
    for (final v in jsonList(m['variable']))
      if (v is Map)
        KvRow(key: str(v['key'] ?? v['id']), value: str(v['value']), description: v['description'] == null ? null : _description(v['description']), extra: {
          for (final e in jsonMap(v).entries)
            if (!const {'key', 'value', 'description'}.contains(e.key)) e.key: e.value,
        }),
  ];
  final synced = syncPathVars(r.url, imported);
  // Keep imported path variables that are not (or no longer) in the URL so nothing is lost on export.
  r.pathVars = [...synced, ...imported.where((v) => !synced.any((s) => s.key == v.key))];
  for (final e in m.entries) {
    if (!const {'raw', 'protocol', 'host', 'path', 'port', 'query', 'variable', 'hash'}.contains(e.key)) r.urlExtra[e.key] = e.value;
  }
}

List<KvRow> _headers(dynamic h) {
  if (h is String) {
    return [
      for (final line in const LineSplitter().convert(h))
        if (line.trim().isNotEmpty)
          line.contains(':') ? KvRow(key: line.substring(0, line.indexOf(':')).trim(), value: line.substring(line.indexOf(':') + 1).trim()) : KvRow(key: line.trim()),
    ];
  }
  return [
    for (final x in jsonList(h))
      if (x is Map)
        KvRow(
          key: str(x['key']),
          value: str(x['value']),
          enabled: !boolOf(x['disabled']),
          description: x['description'] == null ? null : _description(x['description']),
          extra: {
            for (final e in jsonMap(x).entries)
              if (!const {'key', 'value', 'disabled', 'description'}.contains(e.key)) e.key: e.value,
          },
        ),
  ];
}

ApiBody _body(dynamic b, _Ctx ctx, String where) {
  if (b is! Map) return ApiBody();
  final m = jsonMap(b);
  final mode = str(m['mode']);
  final body = ApiBody(disabled: boolOf(m['disabled']));
  for (final e in m.entries) {
    if (!const {'mode', 'raw', 'urlencoded', 'formdata', 'file', 'graphql', 'disabled'}.contains(e.key)) body.extra[e.key] = e.value;
  }
  List<KvRow> rows(dynamic list) => [
        for (final x in jsonList(list))
          if (x is Map)
            KvRow(
              key: str(x['key']),
              value: x['value'] is String || x['value'] == null ? str(x['value']) : jsonEncode(x['value']),
              enabled: !boolOf(x['disabled']),
              description: x['description'] == null ? null : _description(x['description']),
              type: strOrNull(x['type']),
              src: x['src'] is List ? (x['src'] as List).map(str).join(', ') : strOrNull(x['src']),
              contentType: strOrNull(x['contentType']),
              extra: {
                for (final e in jsonMap(x).entries)
                  if (!const {'key', 'value', 'disabled', 'description', 'type', 'src', 'contentType'}.contains(e.key)) e.key: e.value,
                if (x['src'] is List) 'srcList': x['src'],
              },
            ),
      ];
  switch (mode) {
    case 'raw':
      body.mode = BodyMode.raw;
      body.raw = str(m['raw']);
      final lang = str(jsonMap(jsonMap(m['options'])['raw'])['language']);
      body.language = lang.isNotEmpty ? lang : _guessLanguage(body.raw);
    case 'urlencoded':
      body.mode = BodyMode.urlencoded;
      body.urlencoded = rows(m['urlencoded']);
    case 'formdata':
      body.mode = BodyMode.formdata;
      body.formdata = rows(m['formdata']);
      for (final f in body.formdata.where((f) => f.isFile)) {
        ctx.warnings.add(ImportWarning('Form field "${f.key}" references a file${f.src == null || f.src!.isEmpty ? '' : ' (${f.src})'}. Files are not read automatically: choose it in the request before sending.', severity: ImportSeverity.info, where: where));
      }
    case 'file':
      body.mode = BodyMode.file;
      final file = jsonMap(m['file']);
      body.fileSrc = strOrNull(file['src']);
      if (file.containsKey('content')) body.extra['fileContent'] = file['content'];
      ctx.warnings.add(ImportWarning('Binary body references a file${body.fileSrc == null ? '' : ' (${body.fileSrc})'}. Choose it in the request before sending.', severity: ImportSeverity.info, where: where));
    case 'graphql':
      body.mode = BodyMode.graphql;
      final g = jsonMap(m['graphql']);
      body.graphqlQuery = str(g['query']);
      body.graphqlVariables = g['variables'] is String ? g['variables'] as String : (g['variables'] == null ? '' : jsonEncode(g['variables']));
    case '':
      break;
    default:
      body.extra['originalMode'] = mode;
      for (final k in const ['raw', 'urlencoded', 'formdata', 'file', 'graphql']) {
        if (m.containsKey(k)) body.extra['original_$k'] = m[k];
      }
      ctx.warnings.add(ImportWarning('Body mode "$mode" is not supported; it is preserved for export but not sent.', where: where));
  }
  return body;
}

String _guessLanguage(String raw) {
  final t = raw.trimLeft();
  if (t.startsWith('{') || t.startsWith('[')) return 'json';
  if (t.startsWith('<')) return 'xml';
  return 'text';
}

ApiAuth? _auth(dynamic a, _Ctx ctx, String where) {
  if (a is! Map) return null;
  final m = jsonMap(a);
  final type = str(m['type'], AuthTypes.noauth);
  if (type == AuthTypes.noauth) return ApiAuth(type: AuthTypes.noauth);
  final auth = ApiAuth(type: type);
  final params = m[type];
  final rawParams = <Map<String, dynamic>>[];
  if (params is List) {
    for (final p in params) {
      if (p is! Map) continue;
      final pm = jsonMap(p);
      final key = str(pm['key']);
      final val = pm['value'];
      if (val is String || val is num || val is bool || val == null) {
        auth.values[key] = str(val);
        final copy = Map<String, dynamic>.from(pm);
        if (AuthTypes.isSecretParam(type, key) && !isPureReference(str(val))) copy.remove('value');
        rawParams.add(copy);
      } else {
        rawParams.add(pm); // structured param (e.g. token request params): preserved as-is
      }
    }
  } else if (params is Map) {
    // v2.0 object form.
    for (final e in jsonMap(params).entries) {
      final val = e.value;
      if (val is String || val is num || val is bool || val == null) {
        auth.values[e.key] = str(val);
        rawParams.add({'key': e.key, if (!AuthTypes.isSecretParam(type, e.key) || isPureReference(str(val))) 'value': val, 'type': 'string'});
      } else {
        rawParams.add({'key': e.key, 'value': val, 'type': 'any'});
      }
    }
  }
  auth.extra['rawParams'] = rawParams;
  for (final e in m.entries) {
    if (e.key != 'type' && e.key != type) auth.extra.putIfAbsent('other', () => <String, dynamic>{})[e.key] = e.value;
  }
  if (type == AuthTypes.apikey && !auth.values.containsKey('in')) auth.values['in'] = 'header';
  if (!auth.isSupported) {
    ctx.warnings.add(ImportWarning('${AuthTypes.label(type)} auth is preserved for export but cannot be executed. Configure a supported auth or add the header manually.', where: where));
  } else if (type == AuthTypes.oauth2) {
    final grant = auth.v('grant_type', 'authorization_code');
    if (!const {'client_credentials', 'authorization_code', 'authorization_code_with_pkce'}.contains(grant)) {
      ctx.warnings.add(ImportWarning('OAuth 2.0 grant "$grant" is not supported for getting new tokens; an existing access token can still be used.', where: where));
    }
  }
  return auth;
}

List<ApiEvent> _events(dynamic ev, _Ctx ctx, String where) {
  final out = <ApiEvent>[];
  for (final e in jsonList(ev)) {
    if (e is! Map) continue;
    final m = jsonMap(e);
    final script = jsonMap(m['script']);
    final exec = script['exec'];
    final source = exec is List ? exec.map(str).join('\n') : str(exec);
    final event = ApiEvent(
      listen: str(m['listen'], ScriptListen.test),
      source: source,
      scriptId: strOrNull(script['id']),
      scriptType: strOrNull(script['type']),
      disabled: boolOf(m['disabled']),
    );
    for (final x in m.entries) {
      if (!const {'listen', 'script', 'disabled'}.contains(x.key)) event.extra[x.key] = x.value;
    }
    final scriptOther = {
      for (final x in script.entries)
        if (!const {'exec', 'id', 'type'}.contains(x.key)) x.key: x.value,
    };
    if (scriptOther.isNotEmpty) event.extra['scriptExtra'] = scriptOther;
    if (exec is String) event.extra['execString'] = true;
    if (script['src'] != null) {
      ctx.warnings.add(ImportWarning('A script references an external source (${script['src']}); remote scripts are never fetched.', where: where));
    }
    if (event.listen != ScriptListen.preRequest && event.listen != ScriptListen.test) {
      ctx.warnings.add(ImportWarning('Script event "${event.listen}" is preserved but never run.', where: where));
    }
    out.add(event);
  }
  return out;
}

_Ctx _helperCtx() => _Ctx(const ImportLimits(), null, '', 'postman-2.1');

/// Auth block in Postman format (`{type, <type>: [...]}`) as used by collections and the request endpoints.
/// null = inherit.
ApiAuth? importPostmanAuth(dynamic a) {
  final auth = _auth(a, _helperCtx(), '');
  return auth?.type == AuthTypes.inherit ? null : auth;
}

/// Postman `event` / `events` list (scripts are stored, never run here).
List<ApiEvent> importPostmanEvents(dynamic ev) => _events(ev, _helperCtx(), '');

/// Header list (`[{key, value, disabled}]` or the legacy string form).
List<KvRow> importPostmanHeaders(dynamic h) => _headers(h);

/// Header, query and form names whose values are treated as secrets in exports, diffs and logs.
bool isSensitiveFieldName(String name) => _sensitiveName(name);

/// Text and [ValueKind] of a JSON value, without trimming or coercion (`"001"` stays a string, `1` a number).
(String, String) typedValue(dynamic v) {
  if (v == null) return ('', ValueKind.nullValue);
  if (v is String) return (v, ValueKind.string);
  if (v is num) return (jsonEncode(v), ValueKind.number);
  if (v is bool) return (v.toString(), ValueKind.boolean);
  return (jsonEncode(v), ValueKind.json);
}

/// Picks the exported value of a Postman variable: explicit current/local value first, then the
/// shared/initial value. A present JSON null and an absent value are reported as such, never as `""`.
(String, String) _pickValue(Map<String, dynamic> v) {
  for (final k in const ['currentValue', 'current_value', 'sessionValue', 'localValue']) {
    if (v[k] != null) return typedValue(v[k]);
  }
  String? nullKey;
  for (final k in const ['value', 'initialValue', 'initial_value', 'sharedValue']) {
    if (v[k] != null) return typedValue(v[k]);
    if (v.containsKey(k)) nullKey ??= k;
  }
  return ('', nullKey != null ? ValueKind.nullValue : ValueKind.missing);
}

/// Restores the JSON literal of an exported value according to its [ValueKind].
dynamic variableLiteral(VariableEntry v) {
  switch (v.valueKind) {
    case ValueKind.nullValue:
      return null;
    case ValueKind.number:
      return num.tryParse(v.value) ?? v.value;
    case ValueKind.boolean:
      return v.value == 'true' ? true : (v.value == 'false' ? false : v.value);
    case ValueKind.json:
      try {
        return jsonDecode(v.value);
      } on FormatException {
        return v.value;
      }
    default:
      return v.value;
  }
}

List<VariableEntry> _variables(dynamic list, _Ctx? ctx, String where, {List<ImportWarning>? sink}) {
  final out = <VariableEntry>[];
  final warn = sink ?? ctx?.warnings ?? <ImportWarning>[];
  for (final x in jsonList(list)) {
    if (x is! Map) continue;
    final m = jsonMap(x);
    final key = str(m['key'] ?? m['id']);
    final type = strOrNull(m['type']);
    // Postman Vault references (`source.provider`) and `secret: true` entries are secrets whose values cloud
    // sync and exports cannot return: the reference is kept and the user sets a local value.
    final vault = m['source'] is Map;
    final secret = type == 'secret' || m['secret'] == true || vault;
    final (value, kind) = _pickValue(m);
    final enabled = m.containsKey('enabled') ? boolOf(m['enabled'], true) : !boolOf(m['disabled']);
    final v = VariableEntry(
      key: key,
      value: value,
      valueKind: kind,
      enabled: enabled,
      secret: secret,
      secretMissing: secret && (ValueKind.hasNoValue(kind) || value.isEmpty),
      type: type,
      description: m['description'] == null ? null : _description(m['description']),
      extra: {
        for (final e in m.entries)
          if (!const {'key', 'value', 'enabled', 'disabled', 'type', 'description', 'currentValue', 'current_value', 'sessionValue', 'localValue', 'initialValue', 'initial_value', 'sharedValue', 'secret'}.contains(e.key)) e.key: e.value,
        if (m['secret'] == true) 'secretFlag': true,
      },
    );
    if (vault && v.secretMissing) {
      warn.add(ImportWarning('"$key" is a Postman Vault secret. Its value never leaves Postman: set a local value on this phone before sending.', where: where));
    } else if (v.secretMissing) {
      warn.add(ImportWarning('Secret "$key" has no value in the export. Fill it in before sending.', where: where));
    } else if (ValueKind.hasNoValue(kind)) {
      final why = kind == ValueKind.nullValue ? 'its value is null' : 'no value was exported';
      warn.add(ImportWarning('Variable "$key" is kept but $why. Requests that use it are blocked until you set a value.', severity: ImportSeverity.info, where: where));
    }
    out.add(v);
  }
  final seen = <String>{};
  for (final v in out.where((v) => v.enabled)) {
    if (!seen.add(v.key)) warn.add(ImportWarning('Variable "${v.key}" is defined more than once; the last enabled entry is used.', where: where));
  }
  return out;
}

// ─────────────────────────────────────────────────────────────────────────────
// Environments / globals

/// `environment`, `globals`, or null when [json] is not a Postman environment/globals export.
String? postmanVariableScope(Map<String, dynamic> json) {
  if (json['values'] is! List) return null;
  final scope = str(json['_postman_variable_scope']);
  if (scope == 'globals') return 'globals';
  if (scope == 'environment' || json['name'] != null) return 'environment';
  return null;
}

ImportedEnvironment importPostmanEnvironment(Map<String, dynamic> json, {String? fileName}) {
  final scope = postmanVariableScope(json);
  if (scope == null) throw ImportFormatException('Not a Postman environment or globals file (missing "values").');
  final warnings = <ImportWarning>[];
  final name = str(json['name'], scope == 'globals' ? 'Globals' : (fileName ?? 'Imported environment'));
  final env = ApiEnvironment(
    name: name,
    kind: scope,
    sourceId: strOrNull(json['id']),
    contentHash: contentHashOf(json),
    variables: _variables(json['values'], null, name, sink: warnings),
  );
  for (final e in json.entries) {
    if (!const {'id', 'name', 'values'}.contains(e.key)) env.extra[e.key] = e.value;
  }
  final disabled = env.variables.where((v) => !v.enabled).length;
  if (disabled > 0) warnings.add(ImportWarning('$disabled disabled variable${disabled == 1 ? '' : 's'} imported (kept, not used for resolution).', severity: ImportSeverity.info, where: name));
  return ImportedEnvironment(environment: env, warnings: warnings);
}

// ─────────────────────────────────────────────────────────────────────────────
// Export (v2.1)

const Set<String> _sensitiveHeaderNames = {'authorization', 'proxy-authorization', 'cookie', 'set-cookie', 'x-api-key', 'x-auth-token', 'api-key', 'apikey'};

bool _sensitiveName(String n) {
  final l = n.toLowerCase();
  return _sensitiveHeaderNames.contains(l) || l.contains('token') || l.contains('secret') || l.contains('password');
}

Map<String, dynamic>? exportAuth(ApiAuth? a, {bool includeSecrets = false}) {
  if (a == null) return null;
  if (a.type == AuthTypes.noauth) return {'type': 'noauth'};
  final params = <Map<String, dynamic>>[];
  final raw = [for (final p in jsonList(a.extra['rawParams'])) jsonMap(p)];
  final written = <String>{};
  String valueFor(String k) {
    final v = a.values[k] ?? '';
    if (!includeSecrets && AuthTypes.isSecretParam(a.type, k) && !isPureReference(v)) return '';
    return v;
  }

  for (final p in raw) {
    final k = str(p['key']);
    if (a.values.containsKey(k)) {
      params.add({...p, 'key': k, 'value': valueFor(k), 'type': p['type'] ?? 'string'});
      written.add(k);
    } else if (p.containsKey('value') && p['value'] is! String) {
      params.add(p);
      written.add(k);
    } else if (!AuthTypes.isSecretParam(a.type, k)) {
      params.add(p);
      written.add(k);
    }
  }
  for (final e in a.values.entries) {
    if (!written.contains(e.key)) params.add({'key': e.key, 'value': valueFor(e.key), 'type': 'string'});
  }
  return {'type': a.type, a.type: params, ...jsonMap(a.extra['other'])};
}

List<Map<String, dynamic>> _exportEvents(List<ApiEvent> events) => [
      for (final e in events)
        {
          ...{
            for (final x in e.extra.entries)
              if (x.key != 'scriptExtra' && x.key != 'execString') x.key: x.value,
          },
          'listen': e.listen,
          'script': {
            if (e.scriptId != null) 'id': e.scriptId,
            'type': e.scriptType ?? 'text/javascript',
            'exec': e.source.isEmpty ? <String>[] : e.source.split('\n'),
            ...jsonMap(e.extra['scriptExtra']),
          },
          if (e.disabled) 'disabled': true,
        },
    ];

Map<String, dynamic> _kv(KvRow r, {bool sensitive = false, bool includeSecrets = false, bool form = false}) {
  final value = sensitive && !includeSecrets && !isPureReference(r.value) && r.value.isNotEmpty ? '' : r.value;
  final extra = Map<String, dynamic>.from(r.extra)
    ..remove('noEquals')
    ..remove('nullValue')
    ..remove('srcList');
  return {
    ...extra,
    'key': r.key,
    if (!(r.extra['nullValue'] == true && r.value.isEmpty)) 'value': value,
    if (form && r.type != null) 'type': r.type,
    if (form && r.isFile) 'src': r.extra['srcList'] ?? r.src ?? r.fileName,
    if (r.contentType != null) 'contentType': r.contentType,
    if (r.description != null) 'description': r.description,
    if (!r.enabled) 'disabled': true,
  };
}

/// Structured Postman URL from a raw base (`{{baseUrl}}/users/:id`, `https://host:8080/a/b`).
Map<String, dynamic> structuredUrl(ApiRequest r, {bool includeSecrets = false}) {
  final raw = r.rawUrl;
  var rest = r.url;
  String? protocol;
  final sm = RegExp(r'^([A-Za-z][A-Za-z0-9+.\-]*)://').firstMatch(rest);
  if (sm != null) {
    protocol = sm.group(1);
    rest = rest.substring(sm.end);
  }
  final slash = rest.indexOf('/');
  final authority = slash < 0 ? rest : rest.substring(0, slash);
  final pathPart = slash < 0 ? '' : rest.substring(slash + 1);
  String hostPart = authority;
  String? port;
  final pm = RegExp(r':(\d+|\{\{[^{}]+\}\})$').firstMatch(authority);
  if (pm != null) {
    port = pm.group(1);
    hostPart = authority.substring(0, pm.start);
  }
  final host = hostPart.isEmpty ? <String>[] : (hostPart.startsWith('{{') && hostPart.endsWith('}}') ? [hostPart] : hostPart.split('.'));
  return {
    ...r.urlExtra,
    'raw': raw,
    'protocol': ?protocol,
    if (host.isNotEmpty) 'host': host,
    'port': ?port,
    if (slash >= 0) 'path': pathPart.split('/'),
    if (r.query.isNotEmpty) 'query': [for (final q in r.query) _kv(q, sensitive: _sensitiveName(q.key), includeSecrets: includeSecrets)],
    if (r.pathVars.isNotEmpty) 'variable': [for (final v in r.pathVars) _kv(v)],
    if (r.fragment != null) 'hash': r.fragment,
  };
}

Map<String, dynamic>? _exportBody(ApiBody b, {bool includeSecrets = false}) {
  final base = <String, dynamic>{...b.extra}
    ..remove('fileContent')
    ..remove('originalMode');
  for (final k in b.extra.keys.where((k) => k.startsWith('original_')).toList()) {
    base.remove(k);
  }
  if (b.extra['originalMode'] != null) {
    return {
      ...base,
      'mode': b.extra['originalMode'],
      for (final k in b.extra.keys.where((k) => k.startsWith('original_'))) k.substring('original_'.length): b.extra[k],
    };
  }
  switch (b.mode) {
    case BodyMode.none:
      return null;
    case BodyMode.raw:
      final opts = jsonMap(base['options']);
      opts['raw'] = {...jsonMap(opts['raw']), 'language': b.language};
      return {...base, 'mode': 'raw', 'raw': b.raw, 'options': opts, if (b.disabled) 'disabled': true};
    case BodyMode.urlencoded:
      return {...base, 'mode': 'urlencoded', 'urlencoded': [for (final r in b.urlencoded) _kv(r, sensitive: _sensitiveName(r.key), includeSecrets: includeSecrets)], if (b.disabled) 'disabled': true};
    case BodyMode.formdata:
      return {...base, 'mode': 'formdata', 'formdata': [for (final r in b.formdata) _kv(r, sensitive: _sensitiveName(r.key), includeSecrets: includeSecrets, form: true)], if (b.disabled) 'disabled': true};
    case BodyMode.file:
      return {
        ...base,
        'mode': 'file',
        'file': {'src': b.fileSrc ?? b.fileName, if (b.extra.containsKey('fileContent')) 'content': b.extra['fileContent']},
        if (b.disabled) 'disabled': true,
      };
    case BodyMode.graphql:
      return {...base, 'mode': 'graphql', 'graphql': {'query': b.graphqlQuery, 'variables': b.graphqlVariables}, if (b.disabled) 'disabled': true};
  }
}

Map<String, dynamic> _sanitizeExample(Map<String, dynamic> ex) {
  final copy = jsonMap(ex);
  List<dynamic> clean(dynamic headers) => [
        for (final h in jsonList(headers))
          if (h is Map && _sensitiveName(str(h['key']))) {...jsonMap(h), 'value': ''} else h,
      ];
  if (copy['header'] is List) copy['header'] = clean(copy['header']);
  final orig = copy['originalRequest'];
  if (orig is Map) {
    final o = jsonMap(orig);
    if (o['header'] is List) o['header'] = clean(o['header']);
    if (o['auth'] is Map) o.remove('auth');
    copy['originalRequest'] = o;
  }
  return copy;
}

Map<String, dynamic> exportRequestItem(ApiRequest r, {bool includeSecrets = false}) {
  final ppb = jsonMap(r.itemExtra['protocolProfileBehavior']);
  if (!r.settings.followRedirects || ppb.containsKey('followRedirects')) ppb['followRedirects'] = r.settings.followRedirects;
  if (r.settings.maxRedirects != 10 || ppb.containsKey('maxRedirects')) ppb['maxRedirects'] = r.settings.maxRedirects;
  final body = _exportBody(r.body, includeSecrets: includeSecrets);
  final auth = exportAuth(r.auth, includeSecrets: includeSecrets);
  return {
    ...r.itemExtra,
    if (ppb.isNotEmpty) 'protocolProfileBehavior': ppb,
    'id': ?r.sourceId,
    'name': r.name,
    if (r.events.isNotEmpty) 'event': _exportEvents(r.events),
    'request': {
      ...r.requestExtra,
      'method': r.method,
      'header': [for (final h in r.headers) _kv(h, sensitive: _sensitiveName(h.key), includeSecrets: includeSecrets)],
      'body': ?body,
      'url': structuredUrl(r, includeSecrets: includeSecrets),
      'auth': ?auth,
      if (r.description.isNotEmpty) 'description': r.description,
    },
    'response': [for (final e in r.examples) includeSecrets ? e : _sanitizeExample(e)],
  };
}

/// Exports a collection as Postman v2.1 JSON. Secret values (auth secrets, secret variables, sensitive
/// header values) are omitted unless [includeSecrets]; `{{variable}}` references are kept.
Map<String, dynamic> exportPostmanCollection(ApiCollection c, List<ApiFolder> folders, List<ApiRequest> requests, {bool includeSecrets = false}) {
  final childFolders = <String?, List<ApiFolder>>{};
  final childRequests = <String?, List<ApiRequest>>{};
  for (final f in folders.where((f) => f.collectionId == c.id)) {
    childFolders.putIfAbsent(f.parentId, () => []).add(f);
  }
  for (final r in requests.where((r) => r.collectionId == c.id)) {
    childRequests.putIfAbsent(r.folderId, () => []).add(r);
  }

  List<Map<String, dynamic>> items(String? parentId, int depth) {
    if (depth > 60) return const [];
    final entries = <(double, Map<String, dynamic>)>[
      for (final f in childFolders[parentId] ?? const <ApiFolder>[])
        (
          f.order,
          {
            ...f.extra,
            'id': ?f.sourceId,
            'name': f.name,
            if (f.description.isNotEmpty) 'description': f.description,
            'item': items(f.id, depth + 1),
            'auth': ?exportAuth(f.auth, includeSecrets: includeSecrets),
            if (f.events.isNotEmpty) 'event': _exportEvents(f.events),
          }
        ),
      for (final r in childRequests[parentId] ?? const <ApiRequest>[]) (r.order, exportRequestItem(r, includeSecrets: includeSecrets)),
    ];
    entries.sort((a, b) => a.$1.compareTo(b.$1));
    return [for (final e in entries) e.$2];
  }

  final descriptionMeta = jsonMap(c.infoExtra['descriptionMeta']);
  final infoExtra = Map<String, dynamic>.from(c.infoExtra)..remove('descriptionMeta');
  return {
    'info': {
      ...infoExtra,
      '_postman_id': c.sourceId ?? c.id,
      'name': c.name,
      if (c.description.isNotEmpty) 'description': descriptionMeta.isEmpty ? c.description : {...descriptionMeta, 'content': c.description},
      'schema': postmanSchemaV21,
    },
    'item': items(null, 0),
    'auth': ?exportAuth(c.auth, includeSecrets: includeSecrets),
    if (c.events.isNotEmpty) 'event': _exportEvents(c.events),
    if (c.variables.isNotEmpty) 'variable': [for (final v in c.variables) _exportVariable(v, includeSecrets: includeSecrets, collection: true)],
    ...c.extra,
  };
}

Map<String, dynamic> _exportVariable(VariableEntry v, {bool includeSecrets = false, bool collection = false}) => {
      ...(Map<String, dynamic>.from(v.extra)..remove('secretFlag')),
      'key': v.key,
      if (v.valueKind != ValueKind.missing) 'value': v.secret && !includeSecrets ? '' : variableLiteral(v),
      if (v.extra['secretFlag'] == true) 'secret': true,
      'type': v.secret ? 'secret' : (v.type == 'secret' ? 'default' : (v.type ?? 'default')),
      if (collection) ...{if (!v.enabled) 'disabled': true} else 'enabled': v.enabled,
      if (v.description != null) 'description': v.description,
    };

/// Postman environment / globals export (secrets omitted unless [includeSecrets]).
Map<String, dynamic> exportPostmanEnvironment(ApiEnvironment e, {bool includeSecrets = false}) => {
      ...e.extra,
      'id': e.sourceId ?? e.id,
      'name': e.name,
      'values': [for (final v in e.variables) _exportVariable(v, includeSecrets: includeSecrets)],
      '_postman_variable_scope': e.isGlobals ? 'globals' : 'environment',
      '_postman_exported_at': nowIso(),
      '_postman_exported_using': 'DevFriend',
    };
