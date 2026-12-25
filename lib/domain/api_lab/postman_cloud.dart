/// Postman cloud sync rules, independent of the transport (REST or MCP). Pure Dart: unit-tested.
///
/// - Fingerprints describe exactly the content that Postman stores for a resource, so "changed in Postman",
///   "changed on this phone" and "unchanged" are decided from the same projection on both sides.
/// - The publish payload uses the request endpoint's own model (`headerData`, `queryParams`, `dataMode`,
///   `rawModeData`...) and contains only the fields that changed: Postman's update merges the fields it
///   receives, so unrelated fields, examples and sibling requests are never touched.
/// - A publish is authorised by a one-shot [PublishApproval] bound to the account, destination, remote
///   version and the exact payload.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../app/utils/custom_functions/ids.dart';
import 'import_types.dart';
import 'model.dart';
import 'postman.dart';
import 'request_builder.dart' show redactUrl;

// ─────────────────────────────────────────────────────────────────────────────
// Regions, accounts, remote references

enum PostmanRegion { us, eu }

PostmanRegion regionFrom(String? s) => s == 'eu' ? PostmanRegion.eu : PostmanRegion.us;

extension PostmanRegionX on PostmanRegion {
  /// Documented Postman API origins. The API key is only ever sent to this exact origin.
  String get restOrigin => this == PostmanRegion.eu ? 'https://api.eu.postman.com' : 'https://api.postman.com';

  /// Remote MCP server (full tool set). The EU server documents API-key authentication only.
  String get mcpUrl => this == PostmanRegion.eu ? 'https://mcp.eu.postman.com/mcp' : 'https://mcp.postman.com/mcp';

  bool get supportsBrowserSignIn => this == PostmanRegion.us;
  String get label => this == PostmanRegion.eu ? 'EU' : 'US';
}

enum ConnectionMethod { browser, apiKey }

String connectionMethodLabel(ConnectionMethod m) => m == ConnectionMethod.browser ? 'Signed in with Postman' : 'Postman API key';

class RemoteUser {
  const RemoteUser({required this.id, this.username = '', this.fullName = '', this.email = '', this.teamName = ''});
  final String id;
  final String username;
  final String fullName;
  final String email;
  final String teamName;

  String get display => fullName.isNotEmpty ? fullName : (username.isNotEmpty ? username : 'Postman user $id');

  /// `GET /me` → `{user: {id, username, fullName, email, teamName...}}`.
  static RemoteUser fromMe(Map<String, dynamic> json) {
    final u = jsonMap(json['user']);
    final id = u['id'];
    if (id == null || str(id).isEmpty) throw const FormatException('The Postman account response has no user id.');
    return RemoteUser(
      id: id is num ? id.toInt().toString() : str(id),
      username: str(u['username']),
      fullName: str(u['fullName']),
      email: str(u['email']),
      teamName: str(u['teamName']),
    );
  }
}

class RemoteWorkspace {
  const RemoteWorkspace({required this.id, required this.name, this.type = '', this.visibility = ''});
  final String id;
  final String name;
  final String type;
  final String visibility;

  static RemoteWorkspace fromJson(Map<String, dynamic> m) => RemoteWorkspace(id: str(m['id']), name: str(m['name'], 'Workspace'), type: str(m['type']), visibility: str(m['visibility']));
}

/// A collection or environment in a listing.
class RemoteRef {
  const RemoteRef({required this.id, required this.name, this.updatedAt, this.uid});
  final String id;
  final String name;
  final String? updatedAt;
  final String? uid;

  static RemoteRef fromJson(Map<String, dynamic> m) => RemoteRef(id: str(m['id']), name: str(m['name'], 'Untitled'), updatedAt: strOrNull(m['updatedAt']), uid: strOrNull(m['uid']));
}

// ─────────────────────────────────────────────────────────────────────────────
// Fingerprints

String fingerprintOf(Object? json) => sha256.convert(utf8.encode(jsonEncode(json))).toString();

List<List<Object?>> _rows(List<KvRow> rows, {bool withEnabled = true}) => [
      for (final r in rows) [r.key, r.isFile ? null : r.value, if (withEnabled) r.enabled, if (r.type != null && r.type != 'text') r.type],
    ];

Object? _bodyComparable(ApiBody b) {
  if (b.extra['originalMode'] != null) return {'original': b.extra['originalMode']};
  return switch (b.mode) {
    BodyMode.none => null,
    BodyMode.raw => {'raw': b.raw, 'language': b.language, if (b.disabled) 'disabled': true},
    BodyMode.urlencoded => {'urlencoded': _rows(b.urlencoded), if (b.disabled) 'disabled': true},
    BodyMode.formdata => {'formdata': _rows(b.formdata), if (b.disabled) 'disabled': true},
    BodyMode.file => {'file': b.fileSrc, if (b.disabled) 'disabled': true},
    BodyMode.graphql => {'query': b.graphqlQuery, 'variables': b.graphqlVariables, if (b.disabled) 'disabled': true},
  };
}

Object? _authComparable(ApiAuth? a) {
  if (a == null) return null;
  final keys = a.values.keys.toList()..sort();
  return {'type': a.type, 'values': {for (final k in keys) k: a.values[k]}};
}

Map<String, String> _scripts(List<ApiEvent> events) {
  final out = <String, String>{};
  for (final e in events) {
    if (e.listen != ScriptListen.preRequest && e.listen != ScriptListen.test) continue;
    out[e.listen] = (out.containsKey(e.listen) ? '${out[e.listen]}\n' : '') + e.source;
  }
  return out;
}

/// The content Postman stores for one request (identity, order, folder and DevFriend-only fields such as
/// native assertions, favourites or the local file chosen for an upload are excluded).
Map<String, dynamic> comparableRequest(ApiRequest r) {
  final scripts = _scripts(r.events);
  return {
    'name': r.name,
    'description': r.description,
    'method': r.method.toUpperCase(),
    'url': r.rawUrl,
    'query': _rows(r.query),
    'path': [for (final p in r.pathVars) [p.key, p.value]],
    'headers': _rows(r.headers),
    'body': _bodyComparable(r.body),
    'auth': _authComparable(r.auth),
    'prerequest': scripts[ScriptListen.preRequest] ?? '',
    'test': scripts[ScriptListen.test] ?? '',
  };
}

String requestFingerprint(ApiRequest r) => fingerprintOf(comparableRequest(r));

Map<String, dynamic> comparableFolder(ApiFolder f) {
  final scripts = _scripts(f.events);
  return {'name': f.name, 'description': f.description, 'auth': _authComparable(f.auth), 'prerequest': scripts[ScriptListen.preRequest] ?? '', 'test': scripts[ScriptListen.test] ?? ''};
}

String folderFingerprint(ApiFolder f) => fingerprintOf(comparableFolder(f));

/// Shared variable content (device-local values are never part of a fingerprint).
List<List<Object?>> _sharedVariables(List<VariableEntry> vars) => [
      for (final v in vars)
        if (v.extra['removedInPostman'] != true && v.extra['localOnly'] != true) [v.key, v.secret && v.secretMissing ? null : v.value, v.valueKind, v.enabled, v.secret],
    ];

Map<String, dynamic> comparableCollection(ApiCollection c) {
  final scripts = _scripts(c.events);
  return {
    'name': c.name,
    'description': c.description,
    'auth': _authComparable(c.auth),
    'variables': _sharedVariables(c.variables),
    'prerequest': scripts[ScriptListen.preRequest] ?? '',
    'test': scripts[ScriptListen.test] ?? '',
  };
}

String collectionFingerprint(ApiCollection c) => fingerprintOf(comparableCollection(c));

String environmentFingerprint(ApiEnvironment e) => fingerprintOf({'name': e.name, 'variables': _sharedVariables(e.variables)});

// ─────────────────────────────────────────────────────────────────────────────
// Request endpoint model → domain

List<KvRow> _modelRows(dynamic list, {bool form = false}) => [
      for (final x in jsonList(list))
        if (x is Map)
          KvRow(
            key: str(x['key']),
            value: x['value'] is String || x['value'] == null ? str(x['value']) : jsonEncode(x['value']),
            enabled: x['enabled'] != false && x['disabled'] != true,
            description: x['description'] == null || x['description'] == '' ? null : str(x['description'] is Map ? (x['description'] as Map)['content'] : x['description']),
            type: form ? strOrNull(x['type']) : null,
            src: form && x['type'] == 'file' ? (x['src'] is List ? (x['src'] as List).map(str).join(', ') : strOrNull(x['src']) ?? strOrNull(x['value'])) : null,
            contentType: strOrNull(x['contentType']),
          ),
    ];

String _guessLanguage(String raw) {
  final t = raw.trimLeft();
  if (t.startsWith('{') || t.startsWith('[')) return 'json';
  if (t.startsWith('<')) return 'xml';
  return 'text';
}

/// Converts the `data` of `GET /collections/{collectionId}/requests/{requestId}` (the request endpoint's
/// own model) into a request, so it can be compared with the copy synced from the collection.
ApiRequest requestFromPostmanModel(Map<String, dynamic> d) {
  final r = ApiRequest(name: str(d['name'], 'Untitled request'), sourceId: strOrNull(d['id']));
  final desc = d['description'];
  r.description = desc == null ? '' : (desc is Map ? str(desc['content']) : str(desc));
  r.method = str(d['method'], 'GET').toUpperCase();
  final url = str(d['url']);
  final split = splitRawUrl(url);
  r.url = split.base;
  r.fragment = split.fragment;
  r.query = d['queryParams'] is List ? _modelRows(d['queryParams']) : split.query;
  final pathVars = _modelRows(d['pathVariableData']);
  final synced = syncPathVars(r.url, pathVars);
  r.pathVars = [...synced, ...pathVars.where((v) => !synced.any((s) => s.key == v.key))];
  r.headers = d['headerData'] is List ? _modelRows(d['headerData']) : importPostmanHeaders(d['headers']);
  final body = ApiBody(disabled: d['dataDisabled'] == true);
  switch (str(d['dataMode'])) {
    case 'raw':
      body.mode = BodyMode.raw;
      body.raw = str(d['rawModeData']);
      final lang = str(jsonMap(jsonMap(d['dataOptions'])['raw'])['language']);
      body.language = lang.isNotEmpty ? lang : _guessLanguage(body.raw);
    case 'urlencoded':
      body.mode = BodyMode.urlencoded;
      body.urlencoded = _modelRows(d['data']);
    case 'formdata' || 'params':
      body.mode = BodyMode.formdata;
      body.formdata = _modelRows(d['data'], form: true);
    case 'binary' || 'file':
      body.mode = BodyMode.file;
      body.fileSrc = strOrNull(jsonMap(jsonMap(d['dataOptions'])['binary'])['src']) ?? strOrNull(d['rawModeData']);
    case 'graphql':
      body.mode = BodyMode.graphql;
      final g = jsonMap(d['graphqlModeData']);
      body.graphqlQuery = str(g['query']);
      body.graphqlVariables = g['variables'] is String ? g['variables'] as String : (g['variables'] == null ? '' : jsonEncode(g['variables']));
    case '':
      break;
    default:
      body.extra['originalMode'] = str(d['dataMode']);
  }
  r.body = body;
  r.auth = importPostmanAuth(d['auth']);
  r.events = importPostmanEvents(d['events']);
  final ppb = jsonMap(d['protocolProfileBehavior']);
  if (ppb['followRedirects'] is bool) r.settings.followRedirects = ppb['followRedirects'] as bool;
  if (ppb['maxRedirects'] is num) r.settings.maxRedirects = (ppb['maxRedirects'] as num).toInt().clamp(0, 10);
  return r;
}

// ─────────────────────────────────────────────────────────────────────────────
// Redacted, field-level diff

String _mask(String key, String value) => value.isNotEmpty && !isPureReference(value) && (isSensitiveFieldName(key)) ? secretHint(value) : value;

final RegExp _jsonSecretRe = RegExp(r'("(?:[^"]*(?:password|passwd|secret|token|api[_-]?key|authorization|credential)[^"]*)"\s*:\s*)"([^"]*)"', caseSensitive: false);

/// Masks values of secret-looking JSON keys in a body preview.
String redactBodyText(String text) => text.replaceAllMapped(_jsonSecretRe, (m) => isPureReference(m.group(2)!) ? m.group(0)! : '${m.group(1)}"${secretHint(m.group(2)!)}"');

String _clip(String s, [int max = 400]) => s.length <= max ? s : '${s.substring(0, max)}… (${s.length} characters)';

String _rowsText(List<KvRow> rows, {String sep = ': '}) {
  if (rows.isEmpty) return '(none)';
  return rows.map((r) => '${r.enabled ? '' : '(disabled) '}${r.key}$sep${r.isFile ? '[file ${r.src ?? r.fileName ?? ''}]' : _mask(r.key, r.value)}').join('\n');
}

String _bodyText(ApiBody b) {
  if (b.extra['originalMode'] != null) return 'Unsupported body mode "${b.extra['originalMode']}"';
  return switch (b.mode) {
    BodyMode.none => '(no body)',
    BodyMode.raw => 'Raw (${b.language})\n${_clip(redactBodyText(b.raw))}',
    BodyMode.urlencoded => 'URL-encoded\n${_rowsText(b.urlencoded, sep: '=')}',
    BodyMode.formdata => 'Form data\n${_rowsText(b.formdata, sep: '=')}',
    BodyMode.file => 'Binary file ${b.fileSrc ?? b.fileName ?? '(none)'}',
    BodyMode.graphql => 'GraphQL\n${_clip(b.graphqlQuery)}${b.graphqlVariables.isEmpty ? '' : '\nvariables: ${_clip(redactBodyText(b.graphqlVariables), 200)}'}',
  };
}

String _authText(ApiAuth? a) {
  if (a == null) return 'Inherit from parent';
  if (a.type == AuthTypes.noauth) return 'No auth';
  final keys = a.values.keys.toList()..sort();
  return '${AuthTypes.label(a.type)}\n${keys.map((k) {
    final v = a.values[k]!;
    return '$k: ${AuthTypes.isSecretParam(a.type, k) && v.isNotEmpty && !isPureReference(v) ? secretHint(v) : v}';
  }).join('\n')}';
}

String _scriptText(String s) {
  if (s.trim().isEmpty) return '(no script)';
  final lines = '\n'.allMatches(s).length + 1;
  return '$lines line${lines == 1 ? '' : 's'} of script';
}

/// One changed field in a review: display values are redacted (secrets masked, long text clipped).
class FieldChange {
  const FieldChange(this.field, this.before, this.after);
  final String field;
  final String before;
  final String after;
}

/// Display text of each comparable field.
Map<String, String> _fieldTexts(ApiRequest r) {
  final s = _scripts(r.events);
  return {
    'Name': r.name,
    'Description': r.description.isEmpty ? '(none)' : _clip(r.description, 200),
    'Method': r.method,
    'URL': redactUrl(r.rawUrl),
    'Query parameters': _rowsText(r.query, sep: '='),
    'Path variables': _rowsText(r.pathVars, sep: '='),
    'Headers': _rowsText(r.headers),
    'Body': _bodyText(r.body),
    'Auth': _authText(r.auth),
    'Pre-request script': _scriptText(s[ScriptListen.preRequest] ?? ''),
    'Post-response script': _scriptText(s[ScriptListen.test] ?? ''),
  };
}

const _fieldKeys = {
  'Name': 'name',
  'Description': 'description',
  'Method': 'method',
  'URL': 'url',
  'Query parameters': 'query',
  'Path variables': 'path',
  'Headers': 'headers',
  'Body': 'body',
  'Auth': 'auth',
  'Pre-request script': 'prerequest',
  'Post-response script': 'test',
};

/// Changed fields between [before] (null = new request) and [after], redacted for display.
List<FieldChange> requestDiff(ApiRequest? before, ApiRequest after) {
  final a = comparableRequest(after);
  final b = before == null ? null : comparableRequest(before);
  final at = _fieldTexts(after);
  final bt = before == null ? null : _fieldTexts(before);
  final out = <FieldChange>[];
  for (final e in _fieldKeys.entries) {
    final changed = b == null || jsonEncode(a[e.value]) != jsonEncode(b[e.value]);
    if (!changed) continue;
    if (b == null && (at[e.key] == '(none)' || at[e.key] == '(no script)' || at[e.key] == '(no body)')) continue;
    out.add(FieldChange(e.key, bt?[e.key] ?? '(new)', at[e.key]!));
  }
  return out;
}

/// Changed fields between two versions of a folder or collection record, redacted for display.
List<FieldChange> containerDiff({required String beforeName, required String afterName, required String beforeDescription, required String afterDescription, ApiAuth? beforeAuth, ApiAuth? afterAuth, required List<ApiEvent> beforeEvents, required List<ApiEvent> afterEvents}) {
  final bs = _scripts(beforeEvents);
  final as = _scripts(afterEvents);
  String text(String s) => s.isEmpty ? '(none)' : _clip(s, 200);
  return [
    if (beforeName != afterName) FieldChange('Name', beforeName, afterName),
    if (beforeDescription != afterDescription) FieldChange('Description', text(beforeDescription), text(afterDescription)),
    if (jsonEncode(_authComparable(beforeAuth)) != jsonEncode(_authComparable(afterAuth))) FieldChange('Auth', _authText(beforeAuth), _authText(afterAuth)),
    for (final (listen, label) in const [(ScriptListen.preRequest, 'Pre-request script'), (ScriptListen.test, 'Post-response script')])
      if ((bs[listen] ?? '') != (as[listen] ?? '')) FieldChange(label, _scriptText(bs[listen] ?? ''), _scriptText(as[listen] ?? '')),
  ];
}

/// One row of a three-way comparison (last verified copy, this phone, Postman now).
class ThreeWayRow {
  const ThreeWayRow(this.field, this.base, this.local, this.remote);
  final String field;
  final String base;
  final String local;
  final String remote;
  bool get localChanged => local != base;
  bool get remoteChanged => remote != base;
}

List<ThreeWayRow> threeWayRows(ApiRequest? base, ApiRequest local, ApiRequest remote) {
  final bt = base == null ? null : _fieldTexts(base);
  final lt = _fieldTexts(local);
  final rt = _fieldTexts(remote);
  return [
    for (final f in _fieldKeys.keys)
      if (lt[f] != rt[f] || (bt != null && (bt[f] != lt[f] || bt[f] != rt[f]))) ThreeWayRow(f, bt?[f] ?? '(unknown)', lt[f]!, rt[f]!),
  ];
}

// ─────────────────────────────────────────────────────────────────────────────
// Publish payload

/// Methods accepted by the request endpoints.
const Set<String> postmanRequestMethods = {'GET', 'PUT', 'POST', 'PATCH', 'DELETE', 'COPY', 'HEAD', 'OPTIONS', 'LINK', 'UNLINK', 'PURGE', 'LOCK', 'UNLOCK', 'PROPFIND', 'VIEW'};

/// What the write operation accepts beyond its documented fields (from the MCP input schema; the REST
/// contract documents `description`, `url` and `rawModeData` as nullable).
class PayloadCaps {
  const PayloadCaps({this.nullableDescription = true, this.nullableDataMode = false, this.nullableAuth = false, this.events = true});
  final bool nullableDescription;

  /// Removing a body entirely needs `dataMode: null`.
  final bool nullableDataMode;

  /// Switching to "inherit from parent" needs `auth: null`.
  final bool nullableAuth;
  final bool events;
}

class PublishPlan {
  PublishPlan({required this.payload, required this.changes, required this.blockers, required this.notes}) : payloadHash = fingerprintOf(payload);

  /// Body of the create/update call (request endpoint model, changed fields only for an update).
  final Map<String, dynamic> payload;
  final List<FieldChange> changes;

  /// Reasons the save would be unsafe or lossy: publishing is refused while any exists.
  final List<String> blockers;

  /// DevFriend-only data that stays on the phone (assertions, timeout, chosen local files...).
  final List<String> notes;
  final String payloadHash;

  bool get canPublish => blockers.isEmpty;
}

List<Map<String, dynamic>> _payloadRows(List<KvRow> rows, {bool form = false, bool enabled = true}) => [
      for (final r in rows)
        {
          'key': r.key,
          'value': form && r.isFile ? (r.src ?? '') : r.value,
          if (r.description != null && r.description!.isNotEmpty) 'description': r.description,
          if (enabled) 'enabled': r.enabled,
          if (form) 'type': r.isFile ? 'file' : 'text',
        },
    ];

/// Builds the create (no [base]) or update payload for [draft]. [base] is the last verified Postman copy.
PublishPlan buildPublishPlan({required ApiRequest draft, ApiRequest? base, PayloadCaps caps = const PayloadCaps()}) {
  final create = base == null;
  final now = comparableRequest(draft);
  final was = base == null ? null : comparableRequest(base);
  bool changed(String k) => create || jsonEncode(now[k]) != jsonEncode(was![k]);
  final p = <String, dynamic>{};
  final blockers = <String>[];
  final notes = <String>[];

  if (create || changed('name')) {
    if (draft.name.trim().isEmpty) blockers.add('Give the request a name before saving it to Postman.');
    p['name'] = draft.name;
  }
  if (changed('description') && !(create && draft.description.isEmpty)) {
    p['description'] = draft.description.isEmpty ? (caps.nullableDescription ? null : '') : draft.description;
  }
  if (create || changed('method')) {
    final m = draft.method.toUpperCase();
    if (!postmanRequestMethods.contains(m)) blockers.add('Postman does not accept the method "$m" through its API.');
    p['method'] = m;
  }
  if (create || changed('url') || changed('query')) {
    p['url'] = draft.rawUrl;
    p['queryParams'] = _payloadRows(draft.query);
  }
  if (changed('path') && draft.pathVars.any((v) => v.value.isNotEmpty)) {
    blockers.add('Path variable values cannot be written through the Postman API. Use {{variables}} in the URL or edit the values in Postman.');
  }
  if (changed('headers') && !(create && draft.headers.isEmpty)) {
    if (draft.headers.any((h) => !h.enabled)) {
      blockers.add('Disabled headers cannot be written through the Postman API (they would become enabled). Delete or enable them before saving to Postman.');
    }
    p['headerData'] = _payloadRows(draft.headers, enabled: false);
  }
  final b = draft.body;
  if (changed('body') && !(create && b.mode == BodyMode.none)) {
    if (b.extra['originalMode'] != null) {
      blockers.add('The body mode "${b.extra['originalMode']}" is not supported here; saving would lose it.');
    } else if (b.disabled) {
      blockers.add('A disabled body cannot be written through the Postman API.');
    } else {
      switch (b.mode) {
        case BodyMode.none:
          if (caps.nullableDataMode) {
            p['dataMode'] = null;
          } else {
            blockers.add('Removing the body cannot be written through the Postman API. Remove it in Postman instead.');
          }
        case BodyMode.raw:
          p['dataMode'] = 'raw';
          p['rawModeData'] = b.raw;
          p['dataOptions'] = {
            'raw': {'language': b.language},
          };
        case BodyMode.urlencoded:
          p['dataMode'] = 'urlencoded';
          p['data'] = _payloadRows(b.urlencoded);
        case BodyMode.formdata:
          if (b.formdata.any((r) => r.isFile && (r.src ?? '').isEmpty)) {
            blockers.add('A form field uses a file chosen on this phone. Files are never uploaded, so Postman would get an empty file reference.');
          }
          p['dataMode'] = 'formdata';
          p['data'] = _payloadRows(b.formdata, form: true);
        case BodyMode.file:
          blockers.add('Binary file bodies cannot be published: files on this phone are never uploaded.');
        case BodyMode.graphql:
          p['dataMode'] = 'graphql';
          p['graphqlModeData'] = {'query': b.graphqlQuery, 'variables': b.graphqlVariables};
      }
    }
  }
  if (changed('auth') && !(create && draft.auth == null)) {
    final a = draft.auth;
    if (a == null) {
      if (caps.nullableAuth) {
        p['auth'] = null;
      } else {
        blockers.add('Switching to "Inherit from parent" cannot be written through the Postman API. Change it in Postman instead.');
      }
    } else {
      for (final e in a.values.entries) {
        if (!AuthTypes.isSecretParam(a.type, e.key) || e.value.isEmpty || isPureReference(e.value)) continue;
        if (base?.auth?.type == a.type && base?.auth?.values[e.key] == e.value) continue; // already stored in Postman
        blockers.add('The auth field "${e.key}" holds a secret typed on this phone. Secrets are never uploaded: use a {{variable}} instead.');
      }
      if (a.missingSecrets.isNotEmpty) blockers.add('The auth secret is missing on this phone; saving would erase it in Postman.');
      p['auth'] = exportAuth(a, includeSecrets: true);
    }
  }
  if (caps.events) {
    final events = <Map<String, dynamic>>[];
    for (final listen in const [ScriptListen.preRequest, ScriptListen.test]) {
      if (!changed(listen)) continue;
      final src = now[listen] as String;
      if (create && src.trim().isEmpty) continue;
      events.add({
        'listen': listen,
        'script': {'type': 'text/javascript', 'exec': src.isEmpty ? <String>[] : src.split('\n')},
      });
    }
    if (events.isNotEmpty) p['events'] = events;
  } else if (changed(ScriptListen.preRequest) || changed(ScriptListen.test)) {
    blockers.add('Scripts cannot be written through this connection.');
  }

  if (draft.assertions.isNotEmpty) notes.add('Native assertions are DevFriend-only and stay on this phone.');
  if (draft.settings.timeoutMs != null) notes.add('The request timeout is a DevFriend setting and stays on this phone.');
  if (base != null && (base.settings.followRedirects != draft.settings.followRedirects || base.settings.maxRedirects != draft.settings.maxRedirects)) {
    notes.add('Redirect settings are not written through the Postman API; they stay on this phone.');
  }
  if (draft.body.formdata.any((r) => r.isFile && r.fileRef != null) || draft.body.fileRef != null) notes.add('Files chosen on this phone are never uploaded.');
  if (!create && p.isEmpty && blockers.isEmpty) blockers.add('There are no changes to save to Postman.');

  final changes = requestDiff(base, draft);
  return PublishPlan(payload: p, changes: changes, blockers: blockers, notes: notes);
}

// ─────────────────────────────────────────────────────────────────────────────
// Approval

/// The single operation a user confirmed. It authorises exactly one call for this account, destination,
/// remote version and payload; anything that changes invalidates it, and it cannot be reused.
class PublishApproval {
  PublishApproval({
    required this.accountId,
    required this.workspaceId,
    required this.collectionRemoteId,
    required this.folderRemoteId,
    required this.requestRemoteId,
    required this.payloadHash,
    required this.draftHash,
    required this.remoteHash,
    required this.localRequestId,
  }) : id = Ids.uuid();

  final String id;
  final String accountId;
  final String workspaceId;
  final String collectionRemoteId;
  final String? folderRemoteId;

  /// null = create a new request.
  final String? requestRemoteId;
  final String payloadHash;
  final String draftHash;

  /// Fingerprint of the remote request checked before confirmation (null for a create).
  final String? remoteHash;
  final String localRequestId;
  bool _used = false;

  bool get isCreate => requestRemoteId == null;
  bool get used => _used;

  /// Marks the approval as spent. Returns false if it was already used (double tap, replay).
  bool consume() {
    if (_used) return false;
    _used = true;
    return true;
  }

  /// Whether the current state still matches what the user confirmed.
  String? invalidReason({required String accountId, required String draftHash, required String payloadHash}) {
    if (_used) return 'This confirmation was already used.';
    if (accountId != this.accountId) return 'The Postman account changed after you confirmed.';
    if (draftHash != this.draftHash || payloadHash != this.payloadHash) return 'The request changed after you confirmed.';
    return null;
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Sync summary

const syncKinds = ['collections', 'requests', 'environments', 'globals'];

String syncKindLabel(String k) => switch (k) {
      'collections' => 'Collections',
      'requests' => 'Requests',
      'environments' => 'Environments',
      'globals' => 'Globals',
      _ => k,
    };

class SyncTally {
  int imported = 0;
  int updated = 0;
  int unchanged = 0;
  int skipped = 0;
  int failed = 0;

  int get total => imported + updated + unchanged + skipped + failed;

  void add(SyncTally o) {
    imported += o.imported;
    updated += o.updated;
    unchanged += o.unchanged;
    skipped += o.skipped;
    failed += o.failed;
  }

  Map<String, dynamic> toJson() => {'imported': imported, 'updated': updated, 'unchanged': unchanged, 'skipped': skipped, 'failed': failed};

  static SyncTally fromJson(dynamic j) {
    final m = jsonMap(j);
    int n(String k) => (m[k] is num) ? (m[k] as num).toInt() : 0;
    return SyncTally()
      ..imported = n('imported')
      ..updated = n('updated')
      ..unchanged = n('unchanged')
      ..skipped = n('skipped')
      ..failed = n('failed');
  }
}

/// A resource that could not be read. [retryable] failures are retried by "Retry failed" (only those).
class SyncFailure {
  const SyncFailure({required this.kind, required this.name, required this.reason, this.remoteId, this.workspaceId, this.retryable = true});
  final String kind;
  final String name;
  final String reason;
  final String? remoteId;
  final String? workspaceId;
  final bool retryable;

  Map<String, dynamic> toJson() => {'kind': kind, 'name': name, 'reason': reason, 'remoteId': ?remoteId, 'workspaceId': ?workspaceId, 'retryable': retryable};

  static SyncFailure fromJson(dynamic j) {
    final m = jsonMap(j);
    return SyncFailure(kind: str(m['kind']), name: str(m['name']), reason: str(m['reason']), remoteId: strOrNull(m['remoteId']), workspaceId: strOrNull(m['workspaceId']), retryable: boolOf(m['retryable'], true));
  }
}

class SyncSummary {
  SyncSummary({Map<String, SyncTally>? byKind, List<SyncFailure>? failures, List<String>? notes, this.conflicts = 0, this.removedRemotely = 0, this.missingValues = 0, String? startedAt, this.finishedAt, this.cancelled = false})
      : byKind = byKind ?? {for (final k in syncKinds) k: SyncTally()},
        failures = failures ?? [],
        notes = notes ?? [],
        startedAt = startedAt ?? nowIso();

  final Map<String, SyncTally> byKind;
  final List<SyncFailure> failures;
  final List<String> notes;
  int conflicts;
  int removedRemotely;

  /// Variables that need a local value on this phone (vault, desktop-only, null or missing values).
  int missingValues;
  final String startedAt;
  String? finishedAt;
  bool cancelled;

  SyncTally tally(String kind) => byKind.putIfAbsent(kind, SyncTally.new);
  bool get partial => failures.isNotEmpty || cancelled;
  bool get ok => !partial;

  Map<String, dynamic> toJson() => {
        'byKind': {for (final e in byKind.entries) e.key: e.value.toJson()},
        'failures': [for (final f in failures) f.toJson()],
        'notes': notes,
        'conflicts': conflicts,
        'removedRemotely': removedRemotely,
        'missingValues': missingValues,
        'startedAt': startedAt,
        'finishedAt': ?finishedAt,
        if (cancelled) 'cancelled': true,
      };

  static SyncSummary fromJson(dynamic j) {
    final m = jsonMap(j);
    int n(String k) => (m[k] is num) ? (m[k] as num).toInt() : 0;
    return SyncSummary(
      byKind: {for (final e in jsonMap(m['byKind']).entries) e.key: SyncTally.fromJson(e.value)},
      failures: [for (final f in jsonList(m['failures'])) SyncFailure.fromJson(f)],
      notes: [for (final x in jsonList(m['notes'])) str(x)],
      conflicts: n('conflicts'),
      removedRemotely: n('removedRemotely'),
      missingValues: n('missingValues'),
      startedAt: strOrNull(m['startedAt']),
      finishedAt: strOrNull(m['finishedAt']),
      cancelled: boolOf(m['cancelled']),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Merge of a downloaded collection into its local copy

/// Device-local values, ids and secret references survive a refresh of the shared values. A local value
/// whose key disappeared from Postman is kept (flagged) instead of being erased.
({List<VariableEntry> variables, List<String> staleRefs}) carryLocalValues(List<VariableEntry> fresh, List<VariableEntry> old) {
  final unused = [...old];
  final stale = <String>[];
  for (final v in fresh) {
    final i = unused.indexWhere((o) => o.key == v.key);
    if (i < 0) continue;
    final o = unused.removeAt(i);
    v.id = o.id;
    v.localValue = o.localValue;
    v.localRef = o.localRef;
    v.localHint = o.localHint;
    v.localCleared = o.localCleared;
    if (v.secret && !v.secretMissing) {
      v.secretRef = o.secretRef;
    } else if (o.secretRef != null) {
      stale.add(o.secretRef!);
    }
    if (v.secret && v.secretMissing && o.secret && o.secretRef != null && !o.secretMissing) {
      // A secret whose value cloud sync cannot return keeps the value entered on this phone.
      v
        ..secretRef = o.secretRef
        ..secretHint = o.secretHint
        ..value = o.value
        ..secretMissing = false;
    }
  }
  final kept = <VariableEntry>[];
  for (final o in unused) {
    if (o.hasLocalValue) {
      o
        ..valueKind = ValueKind.missing
        ..value = '';
      if (o.extra['localOnly'] != true) o.extra['removedInPostman'] = true;
      kept.add(o);
    } else if (o.secretRef != null) {
      stale.add(o.secretRef!);
    }
    if (o.secretRef != null && o.hasLocalValue) stale.add(o.secretRef!);
  }
  for (final k in kept) {
    k.secretRef = null;
  }
  return (variables: [...fresh, ...kept], staleRefs: stale);
}

/// Keeps DevFriend-only data of a local request when its Postman content is replaced.
ApiRequest carryLocalRequestFields(ApiRequest remote, ApiRequest local) {
  remote
    ..id = local.id
    ..favorite = local.favorite
    ..assertions = local.assertions
    ..scriptsEnabled = local.scriptsEnabled
    ..createdAt = local.createdAt;
  remote.settings.timeoutMs = local.settings.timeoutMs;
  void files(List<KvRow> into, List<KvRow> from) {
    for (final r in into.where((r) => r.isFile)) {
      final m = from.firstWhereOrNullLocal((o) => o.isFile && o.key == r.key && o.fileRef != null);
      if (m != null) {
        r
          ..fileRef = m.fileRef
          ..fileName = m.fileName;
      }
    }
  }

  files(remote.body.formdata, local.body.formdata);
  if (remote.body.mode == BodyMode.file && local.body.fileRef != null) {
    remote.body
      ..fileRef = local.body.fileRef
      ..fileName = local.body.fileName;
  }
  if (remote.auth != null && local.auth != null && remote.auth!.type == local.auth!.type) {
    for (final e in local.auth!.secretRefs.entries) {
      if (remote.auth!.values.containsKey(e.key)) remote.auth!.secretRefs[e.key] = e.value;
    }
  }
  return remote;
}

extension _FirstWhere<T> on Iterable<T> {
  T? firstWhereOrNullLocal(bool Function(T) test) {
    for (final x in this) {
      if (test(x)) return x;
    }
    return null;
  }
}

class CollectionMerge {
  late ApiCollection collection;
  final folders = <ApiFolder>[];
  final requests = <ApiRequest>[];

  /// Last verified Postman copy per local request id (no secret values).
  final baselines = <String, Map<String, dynamic>>{};

  /// Postman copy of requests in conflict, kept for the three-way comparison. Includes secret auth values:
  /// the repository moves them to secure storage before writing the record.
  final pendingRemote = <String, Map<String, dynamic>>{};
  final requestTally = SyncTally();
  final staleSecretRefs = <String>[];
  final warnings = <ImportWarning>[];
  bool collectionNew = false;
  bool collectionUpdated = false;
  int conflicts = 0;
  int removedRemotely = 0;
}

/// Merges a freshly downloaded collection ([remote], fresh local ids) into the local copy linked to it.
/// Clean local records follow Postman; records changed on this phone are kept and, when Postman changed
/// too, marked as conflicts; records missing from Postman are kept and marked, never deleted.
CollectionMerge mergeCloudCollection({
  required ImportedCollection remote,
  required CloudLink collectionLink,
  ApiCollection? local,
  List<ApiFolder> localFolders = const [],
  List<ApiRequest> localRequests = const [],
}) {
  final out = CollectionMerge();
  final now = nowIso();
  CloudLink link(String kind, String remoteId, String? parent) => CloudLink(
        accountId: collectionLink.accountId,
        workspaceId: collectionLink.workspaceId,
        region: collectionLink.region,
        kind: kind,
        remoteId: remoteId,
        collectionRemoteId: collectionLink.remoteId,
        parentRemoteId: parent,
        verifiedAt: now,
      );

  // Collection metadata.
  final rc = remote.collection;
  final remoteMeta = collectionFingerprint(rc);
  if (local == null) {
    rc
      ..scriptsEnabled = false
      ..sourceFormat = 'postman-cloud'
      ..contentHash = null
      ..cloud = (collectionLink.copy()
        ..remoteHash = remoteMeta
        ..baseHash = remoteMeta
        ..localHash = remoteMeta
        ..verifiedAt = now);
    out.collection = rc;
    out.collectionNew = true;
  } else {
    final l = local.cloud!;
    final localChanged = l.hasLocalChanges;
    final remoteChanged = l.remoteHash != remoteMeta;
    if (!remoteChanged) {
      out.collection = local
        ..cloud = (l
          ..remoteUpdatedAt = collectionLink.remoteUpdatedAt
          ..state = l.state == CloudState.remoteDeleted ? CloudState.synced : l.state
          ..verifiedAt = now);
    } else if (!localChanged) {
      final carried = carryLocalValues(rc.variables, local.variables);
      out.staleSecretRefs.addAll(carried.staleRefs);
      if (rc.auth != null && local.auth != null && rc.auth!.type == local.auth!.type) {
        for (final e in local.auth!.secretRefs.entries) {
          if (rc.auth!.values.containsKey(e.key)) rc.auth!.secretRefs[e.key] = e.value;
        }
      }
      rc
        ..id = local.id
        ..variables = carried.variables
        ..scriptsEnabled = local.scriptsEnabled
        ..sourceFormat = 'postman-cloud'
        ..contentHash = null
        ..createdAt = local.createdAt
        ..cloud = (collectionLink.copy()
          ..remoteHash = remoteMeta
          ..baseHash = remoteMeta
          ..localHash = remoteMeta
          ..verifiedAt = now);
      out.collection = rc;
      out.collectionUpdated = true;
    } else {
      out.collection = local
        ..cloud = (l
          ..state = CloudState.conflict
          ..pendingRemoteHash = remoteMeta
          ..verifiedAt = now);
      out.conflicts++;
      out.warnings.add(ImportWarning('Collection settings changed in Postman and on this phone; the phone copy was kept.', where: local.name));
    }
  }
  final colId = out.collection.id;

  // Folders.
  final localFolderByRemote = {
    for (final f in localFolders)
      if (f.cloud != null) f.cloud!.remoteId: f,
  };
  final freshToRemote = {
    for (final f in remote.folders)
      if (f.sourceId != null) f.id: f.sourceId!,
  };
  final idMap = <String, String>{};
  for (final f in remote.folders) {
    final rid = f.sourceId;
    if (rid == null) continue;
    idMap[f.id] = localFolderByRemote[rid]?.id ?? f.id;
  }
  final seenFolders = <String>{};
  for (final f in remote.folders) {
    final rid = f.sourceId;
    if (rid == null) {
      out.warnings.add(ImportWarning('A folder without a Postman id was skipped.', where: f.name));
      continue;
    }
    seenFolders.add(rid);
    final parentRemote = f.parentId == null ? null : freshToRemote[f.parentId];
    final parentLocal = f.parentId == null ? null : idMap[f.parentId];
    final rh = folderFingerprint(f);
    final lf = localFolderByRemote[rid];
    if (lf == null || !lf.cloud!.hasLocalChanges) {
      if (lf != null && lf.auth != null && f.auth != null && lf.auth!.type == f.auth!.type) {
        for (final e in lf.auth!.secretRefs.entries) {
          if (f.auth!.values.containsKey(e.key)) f.auth!.secretRefs[e.key] = e.value;
        }
      }
      f
        ..id = lf?.id ?? f.id
        ..collectionId = colId
        ..parentId = parentLocal
        ..createdAt = lf?.createdAt ?? f.createdAt
        ..cloud = (link('folder', rid, parentRemote)
          ..remoteHash = rh
          ..baseHash = rh
          ..localHash = rh);
      out.folders.add(f);
    } else {
      final remoteChanged = lf.cloud!.remoteHash != rh;
      lf
        ..collectionId = colId
        ..parentId = parentLocal
        ..order = f.order
        ..cloud = (lf.cloud!
          ..parentRemoteId = parentRemote
          ..state = remoteChanged ? CloudState.conflict : lf.cloud!.state
          ..pendingRemoteHash = remoteChanged ? rh : lf.cloud!.pendingRemoteHash
          ..verifiedAt = now);
      if (remoteChanged) out.conflicts++;
      out.folders.add(lf);
    }
  }
  for (final lf in localFolders) {
    final l = lf.cloud;
    if (l == null || seenFolders.contains(l.remoteId)) continue;
    if (l.state != CloudState.remoteDeleted) out.removedRemotely++;
    l.state = CloudState.remoteDeleted;
    out.folders.add(lf);
  }

  // Requests.
  final localRequestByRemote = {
    for (final r in localRequests)
      if (r.cloud != null) r.cloud!.remoteId: r,
  };
  final seenRequests = <String>{};
  for (final r in remote.requests) {
    final rid = r.sourceId;
    if (rid == null) {
      out.requestTally.skipped++;
      out.warnings.add(ImportWarning('A request without a Postman id was skipped.', where: r.name));
      continue;
    }
    seenRequests.add(rid);
    final parentRemote = r.folderId == null ? null : freshToRemote[r.folderId];
    final folderLocal = r.folderId == null ? null : idMap[r.folderId];
    final rh = requestFingerprint(r);
    final lr = localRequestByRemote[rid];
    r
      ..collectionId = colId
      ..folderId = folderLocal;
    if (lr == null) {
      r.cloud = link('request', rid, parentRemote)
        ..remoteHash = rh
        ..baseHash = rh
        ..localHash = rh;
      out.requests.add(r);
      out.baselines[r.id] = r.toJson();
      out.requestTally.imported++;
      continue;
    }
    final l = lr.cloud!;
    final localChanged = l.hasLocalChanges;
    final remoteChanged = l.remoteHash != rh;
    if (!remoteChanged) {
      out.requestTally.unchanged++;
      final moved = lr.folderId != folderLocal || lr.order != r.order;
      final wasDeleted = l.state == CloudState.remoteDeleted;
      if (wasDeleted) l.state = CloudState.synced;
      if (!localChanged && moved) {
        lr
          ..folderId = folderLocal
          ..order = r.order;
      }
      l.parentRemoteId = parentRemote;
      if (moved || wasDeleted) out.requests.add(lr);
      continue;
    }
    if (!localChanged) {
      final merged = carryLocalRequestFields(r, lr)
        ..collectionId = colId
        ..folderId = folderLocal
        ..cloud = (link('request', rid, parentRemote)
          ..remoteHash = rh
          ..baseHash = rh
          ..localHash = rh);
      out.requests.add(merged);
      out.baselines[merged.id] = merged.toJson();
      out.requestTally.updated++;
      continue;
    }
    l
      ..state = CloudState.conflict
      ..pendingRemoteHash = rh
      ..verifiedAt = now;
    out.pendingRemote[lr.id] = (r.copy()..id = lr.id).toJson(includeSecrets: true);
    out.requests.add(lr);
    out.requestTally.skipped++;
    out.conflicts++;
  }
  for (final lr in localRequests) {
    final l = lr.cloud;
    if (l == null || seenRequests.contains(l.remoteId)) continue;
    if (l.state != CloudState.remoteDeleted) {
      out.removedRemotely++;
      l.state = CloudState.remoteDeleted;
      out.requests.add(lr);
    }
  }
  return out;
}

/// Refreshes the shared values of a linked environment or globals record while keeping every local value.
({ApiEnvironment env, bool changed, List<String> staleRefs}) mergeCloudEnvironment({required ApiEnvironment remote, required CloudLink link, ApiEnvironment? local}) {
  final rh = environmentFingerprint(remote);
  if (local != null && local.cloud?.remoteHash == rh) {
    local.cloud!
      ..state = CloudState.synced
      ..remoteUpdatedAt = link.remoteUpdatedAt
      ..verifiedAt = nowIso();
    return (env: local, changed: false, staleRefs: const <String>[]);
  }
  final carried = carryLocalValues(remote.variables, local?.variables ?? const []);
  remote
    ..id = local?.id ?? remote.id
    ..variables = carried.variables
    ..contentHash = null
    ..createdAt = local?.createdAt ?? remote.createdAt
    ..cloud = (link.copy()
      ..remoteHash = rh
      ..baseHash = rh
      ..localHash = rh
      ..verifiedAt = nowIso());
  return (env: remote, changed: true, staleRefs: carried.staleRefs);
}

/// Variables of [vars] that need a value on this phone before requests using them can be sent.
int variablesNeedingLocalValue(List<VariableEntry> vars) => vars.where((v) => v.enabled && v.localValue == null && v.localRef == null && v.sharedValueUnavailable).length;
