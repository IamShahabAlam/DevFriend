/// API Lab domain model (spec §4.2, §9). Pure Dart: no Flutter, Hive or I/O imports.
///
/// Entities are mutable (the editor works on a copy) and serialise to JSON-compatible maps. The persisted
/// form ("record") follows the shared convention: `id` UUID, `schema`, `createdAt`/`updatedAt` ISO-8601 UTC,
/// cross references by id. Secret values never appear in a record: they live in secure storage and the
/// record keeps a `secretRef` plus a masked hint (see `ApiSecrets` in `data/`).
library;

import '../../app/utils/custom_functions/ids.dart';

const int apiRecordSchema = 1;

String nowIso() => DateTime.now().toUtc().toIso8601String();

/// Converts Hive's `Map<dynamic, dynamic>` / `List<dynamic>` trees into JSON-typed values.
dynamic deepJson(dynamic v) {
  if (v is Map) return <String, dynamic>{for (final e in v.entries) e.key.toString(): deepJson(e.value)};
  if (v is List) return [for (final x in v) deepJson(x)];
  return v;
}

Map<String, dynamic> jsonMap(dynamic v) => v is Map ? deepJson(v) as Map<String, dynamic> : <String, dynamic>{};
List<dynamic> jsonList(dynamic v) => v is List ? deepJson(v) as List<dynamic> : const [];
String str(dynamic v, [String fallback = '']) => v == null ? fallback : (v is String ? v : v.toString());
String? strOrNull(dynamic v) => v == null ? null : str(v);
bool boolOf(dynamic v, [bool fallback = false]) => v is bool ? v : (v is String ? v == 'true' : fallback);
double numOf(dynamic v, [double fallback = 0]) => v is num ? v.toDouble() : (double.tryParse(str(v)) ?? fallback);

/// HTTP methods offered in the method picker. Custom token methods are also accepted.
const List<String> standardMethods = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS'];

/// Methods that are not idempotent/safe: highlighted in the runner preview (spec §9.9).
bool isNonIdempotent(String method) => const {'POST', 'PATCH', 'DELETE', 'PUT'}.contains(method.toUpperCase()) || !const {'GET', 'HEAD', 'OPTIONS', 'TRACE'}.contains(method.toUpperCase());

final RegExp _tokenRe = RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");

/// RFC 9110 token (valid method / header name).
bool isHttpToken(String s) => s.isNotEmpty && _tokenRe.hasMatch(s);

// ─────────────────────────────────────────────────────────────────────────────
// Rows

/// One key/value row: query parameter, path variable, header, urlencoded field or form-data part.
/// Order and duplicates are preserved; disabled rows are kept (spec §4.2 HeaderEntry).
class KvRow {
  KvRow({
    this.key = '',
    this.value = '',
    this.enabled = true,
    this.description,
    this.type,
    this.src,
    this.fileRef,
    this.fileName,
    this.contentType,
    Map<String, dynamic>? extra,
  }) : extra = extra ?? {};

  String key;
  String value;
  bool enabled;
  String? description;

  /// form-data only: `text` or `file`.
  String? type;

  /// form-data file: the original source path from an import (a reference only, never read automatically).
  String? src;

  /// form-data file / binary body: app-private copy chosen by the user (path relative to the documents dir).
  String? fileRef;
  String? fileName;

  /// form-data part content type.
  String? contentType;

  /// Unknown imported fields, preserved for export.
  Map<String, dynamic> extra;

  bool get isFile => type == 'file';

  Map<String, dynamic> toJson() => {
        'key': key,
        'value': value,
        'enabled': enabled,
        if (description != null) 'description': description,
        if (type != null) 'type': type,
        if (src != null) 'src': src,
        if (fileRef != null) 'fileRef': fileRef,
        if (fileName != null) 'fileName': fileName,
        if (contentType != null) 'contentType': contentType,
        if (extra.isNotEmpty) 'extra': extra,
      };

  factory KvRow.fromJson(dynamic j) {
    final m = jsonMap(j);
    return KvRow(
      key: str(m['key']),
      value: str(m['value']),
      enabled: boolOf(m['enabled'], true),
      description: strOrNull(m['description']),
      type: strOrNull(m['type']),
      src: strOrNull(m['src']),
      fileRef: strOrNull(m['fileRef']),
      fileName: strOrNull(m['fileName']),
      contentType: strOrNull(m['contentType']),
      extra: jsonMap(m['extra']),
    );
  }

  KvRow copy() => KvRow.fromJson(toJson());

  static List<KvRow> listFrom(dynamic v) => [for (final x in jsonList(v)) KvRow.fromJson(x)];
}

// ─────────────────────────────────────────────────────────────────────────────
// Body

enum BodyMode { none, raw, urlencoded, formdata, file, graphql }

BodyMode bodyModeFrom(String? s) => BodyMode.values.firstWhere((m) => m.name == s, orElse: () => BodyMode.none);

class ApiBody {
  ApiBody({
    this.mode = BodyMode.none,
    this.raw = '',
    this.language = 'json',
    List<KvRow>? urlencoded,
    List<KvRow>? formdata,
    this.fileSrc,
    this.fileRef,
    this.fileName,
    this.graphqlQuery = '',
    this.graphqlVariables = '',
    this.disabled = false,
    Map<String, dynamic>? extra,
  })  : urlencoded = urlencoded ?? [],
        formdata = formdata ?? [],
        extra = extra ?? {};

  BodyMode mode;
  String raw;

  /// Raw body language: json, text, xml, html, javascript.
  String language;
  List<KvRow> urlencoded;
  List<KvRow> formdata;

  /// Binary file body: imported source path (reference only) and the user-selected private copy.
  String? fileSrc;
  String? fileRef;
  String? fileName;
  String graphqlQuery;
  String graphqlVariables;

  /// Postman `body.disabled`.
  bool disabled;
  Map<String, dynamic> extra;

  /// Suggested Content-Type for the raw language (used only when the user has not set one).
  String? get suggestedContentType => switch (mode) {
        BodyMode.raw => switch (language) {
            'json' => 'application/json',
            'xml' => 'application/xml',
            'html' => 'text/html',
            'javascript' => 'application/javascript',
            _ => 'text/plain',
          },
        BodyMode.urlencoded => 'application/x-www-form-urlencoded',
        BodyMode.graphql => 'application/json',
        BodyMode.file => 'application/octet-stream',
        _ => null,
      };

  Map<String, dynamic> toJson() => {
        'mode': mode.name,
        if (raw.isNotEmpty) 'raw': raw,
        'language': language,
        if (urlencoded.isNotEmpty) 'urlencoded': [for (final r in urlencoded) r.toJson()],
        if (formdata.isNotEmpty) 'formdata': [for (final r in formdata) r.toJson()],
        if (fileSrc != null) 'fileSrc': fileSrc,
        if (fileRef != null) 'fileRef': fileRef,
        if (fileName != null) 'fileName': fileName,
        if (graphqlQuery.isNotEmpty) 'graphqlQuery': graphqlQuery,
        if (graphqlVariables.isNotEmpty) 'graphqlVariables': graphqlVariables,
        if (disabled) 'disabled': true,
        if (extra.isNotEmpty) 'extra': extra,
      };

  factory ApiBody.fromJson(dynamic j) {
    final m = jsonMap(j);
    return ApiBody(
      mode: bodyModeFrom(strOrNull(m['mode'])),
      raw: str(m['raw']),
      language: str(m['language'], 'json'),
      urlencoded: KvRow.listFrom(m['urlencoded']),
      formdata: KvRow.listFrom(m['formdata']),
      fileSrc: strOrNull(m['fileSrc']),
      fileRef: strOrNull(m['fileRef']),
      fileName: strOrNull(m['fileName']),
      graphqlQuery: str(m['graphqlQuery']),
      graphqlVariables: str(m['graphqlVariables']),
      disabled: boolOf(m['disabled']),
      extra: jsonMap(m['extra']),
    );
  }

  ApiBody copy() => ApiBody.fromJson(toJson());
}

// ─────────────────────────────────────────────────────────────────────────────
// Auth

class AuthTypes {
  AuthTypes._();
  static const inherit = 'inherit';
  static const noauth = 'noauth';
  static const basic = 'basic';
  static const bearer = 'bearer';
  static const apikey = 'apikey';
  static const oauth2 = 'oauth2';

  /// Executable in R1.
  static const supported = {noauth, basic, bearer, apikey, oauth2};

  /// Offered in the editor picker (inherit is represented by a null auth).
  static const editable = [inherit, noauth, basic, bearer, apikey, oauth2];

  static String label(String t) => switch (t) {
        inherit => 'Inherit from parent',
        noauth => 'No auth',
        basic => 'Basic',
        bearer => 'Bearer token',
        apikey => 'API key',
        oauth2 => 'OAuth 2.0',
        'digest' => 'Digest (not supported)',
        'awsv4' => 'AWS Signature v4 (not supported)',
        'ntlm' => 'NTLM (not supported)',
        'oauth1' => 'OAuth 1.0 (not supported)',
        'hawk' => 'Hawk (not supported)',
        'akamai' => 'Akamai EdgeGrid (not supported)',
        'edgegrid' => 'Akamai EdgeGrid (not supported)',
        'jwt' => 'JWT bearer (not supported)',
        'asap' => 'ASAP (not supported)',
        _ => '$t (not supported)',
      };

  /// Auth parameters whose values are secrets (persisted in secure storage only).
  static const secretParams = {
    'password',
    'token',
    'value',
    'clientSecret',
    'client_secret',
    'accessToken',
    'refreshToken',
    'secretKey',
    'sessionToken',
    'privateKey',
    'consumerSecret',
    'tokenSecret',
    'authKey',
    'secret',
  };

  static bool isSecretParam(String type, String param) {
    if (type == apikey) return param == 'value';
    return secretParams.contains(param);
  }
}

/// Request/folder/collection authentication. `null` on a request/folder means "inherit".
class ApiAuth {
  ApiAuth({required this.type, Map<String, String>? values, Map<String, String>? secretRefs, Map<String, String>? secretHints, Set<String>? missingSecrets, Map<String, dynamic>? extra})
      : values = values ?? {},
        secretRefs = secretRefs ?? {},
        secretHints = secretHints ?? {},
        missingSecrets = missingSecrets ?? {},
        extra = extra ?? {};

  String type;

  /// Parameter values in memory (secrets hydrated from secure storage by the repository).
  Map<String, String> values;

  /// Persisted secure-storage references, keyed by parameter name.
  Map<String, String> secretRefs;
  Map<String, String> secretHints;

  /// Parameters whose secret reference had no value in secure storage (e.g. after a backup restore).
  Set<String> missingSecrets;

  /// `rawParams`: the original imported parameter list (for faithful export of unsupported types and
  /// non-string params); other unknown fields.
  Map<String, dynamic> extra;

  bool get isSupported => AuthTypes.supported.contains(type);

  String v(String k, [String fallback = '']) => values[k] ?? fallback;

  /// Storage form without secret values (they are written by the repository before this is called).
  Map<String, dynamic> toJson({bool includeSecrets = false}) {
    final plain = <String, String>{};
    values.forEach((k, val) {
      if (includeSecrets || !AuthTypes.isSecretParam(type, k) || isPureReference(val) || val.isEmpty) plain[k] = val;
    });
    return {
      'type': type,
      'values': plain,
      if (secretRefs.isNotEmpty) 'secretRefs': secretRefs,
      if (secretHints.isNotEmpty) 'secretHints': secretHints,
      if (extra.isNotEmpty) 'extra': extra,
    };
  }

  factory ApiAuth.fromJson(dynamic j) {
    final m = jsonMap(j);
    return ApiAuth(
      type: str(m['type'], AuthTypes.noauth),
      values: jsonMap(m['values']).map((k, v) => MapEntry(k, str(v))),
      secretRefs: jsonMap(m['secretRefs']).map((k, v) => MapEntry(k, str(v))),
      secretHints: jsonMap(m['secretHints']).map((k, v) => MapEntry(k, str(v))),
      extra: jsonMap(m['extra']),
    );
  }

  ApiAuth copy() => ApiAuth.fromJson(toJson(includeSecrets: true))
    ..missingSecrets = {...missingSecrets}
    ..secretRefs = {...secretRefs};

  static ApiAuth? fromJsonOrNull(dynamic j) => j is Map ? ApiAuth.fromJson(j) : null;
}

final RegExp _pureRefRe = RegExp(r'^\s*\{\{[^{}]+\}\}\s*$');

/// `{{token}}`: a variable reference, not a secret value itself.
bool isPureReference(String v) => _pureRefRe.hasMatch(v);

// ─────────────────────────────────────────────────────────────────────────────
// Variables

/// How a source wrote a variable value. `"001"`, `"false"`, `""`, a JSON `null` and an absent value stay
/// distinct: [string] keeps the text verbatim, [number]/[boolean]/[json] keep the literal for round trips,
/// [nullValue] and [missing] never resolve to an empty string.
class ValueKind {
  ValueKind._();
  static const string = 'string';
  static const number = 'number';
  static const boolean = 'boolean';
  static const json = 'json';
  static const nullValue = 'null';
  static const missing = 'missing';

  static bool hasNoValue(String kind) => kind == nullValue || kind == missing;
}

/// A variable in an environment, globals or collection (spec §4.2 VariableEntry).
class VariableEntry {
  VariableEntry({
    String? id,
    this.key = '',
    this.value = '',
    this.enabled = true,
    this.secret = false,
    this.secretRef,
    this.secretHint,
    this.secretMissing = false,
    this.type,
    this.description,
    this.valueKind = ValueKind.string,
    this.localValue,
    this.localRef,
    this.localHint,
    Map<String, dynamic>? extra,
  })  : id = id ?? Ids.uuid(),
        extra = extra ?? {};

  /// See [ValueKind]. Only non-string kinds are persisted.
  String valueKind;

  /// Device-only value of a variable shared from Postman (narrowest value of its own scope and key). Held in
  /// memory; persisted only in secure storage under [localRef]. Never uploaded, never replaced by a refresh.
  String? localValue;
  String? localRef;
  String? localHint;

  /// Set to remove the stored local value on the next persist (a null [localValue] alone never deletes it,
  /// because records read without hydration also have a null [localValue]).
  bool localCleared = false;

  bool get hasLocalValue => localValue != null || localRef != null;

  /// The shared value has no usable text (JSON null, absent, or a secret that cloud sync cannot return).
  bool get sharedValueUnavailable => ValueKind.hasNoValue(valueKind) || (secret && secretMissing);

  String id;
  String key;

  /// In-memory value (hydrated for secrets).
  String value;
  bool enabled;
  bool secret;
  String? secretRef;
  String? secretHint;

  /// A secret whose value is absent (not exported, or reference without a stored value). Never treated as
  /// an empty string by the resolver.
  bool secretMissing;

  /// Imported Postman type (`default`, `secret`, `any`, `string`...).
  String? type;
  String? description;
  Map<String, dynamic> extra;

  Map<String, dynamic> toJson({bool includeSecrets = false}) => {
        'id': id,
        'key': key,
        if (!secret || includeSecrets) 'value': value,
        'enabled': enabled,
        if (secret) 'secret': true,
        if (secretRef != null) 'secretRef': secretRef,
        if (secretHint != null) 'secretHint': secretHint,
        if (secretMissing && !includeSecrets) 'secretMissing': true,
        if (type != null) 'type': type,
        if (description != null) 'description': description,
        if (valueKind != ValueKind.string) 'valueKind': valueKind,
        if (localRef != null) 'localRef': localRef,
        if (localHint != null) 'localHint': localHint,
        if (includeSecrets && localValue != null) 'localValue': localValue,
        if (extra.isNotEmpty) 'extra': extra,
      };

  factory VariableEntry.fromJson(dynamic j) {
    final m = jsonMap(j);
    return VariableEntry(
      id: m['id'] is String && (m['id'] as String).isNotEmpty ? m['id'] as String : null,
      key: str(m['key']),
      value: str(m['value']),
      enabled: boolOf(m['enabled'], true),
      secret: boolOf(m['secret']),
      secretRef: strOrNull(m['secretRef']),
      secretHint: strOrNull(m['secretHint']),
      secretMissing: boolOf(m['secretMissing']),
      type: strOrNull(m['type']),
      description: strOrNull(m['description']),
      valueKind: str(m['valueKind'], ValueKind.string),
      localValue: strOrNull(m['localValue']),
      localRef: strOrNull(m['localRef']),
      localHint: strOrNull(m['localHint']),
      extra: jsonMap(m['extra']),
    );
  }

  VariableEntry copy() => VariableEntry.fromJson(toJson(includeSecrets: true))
    ..secretMissing = secretMissing
    ..secretRef = secretRef
    ..localCleared = localCleared;

  static List<VariableEntry> listFrom(dynamic v) => [for (final x in jsonList(v)) VariableEntry.fromJson(x)];
}

// ─────────────────────────────────────────────────────────────────────────────
// Scripts, assertions, settings

class ScriptListen {
  ScriptListen._();
  static const preRequest = 'prerequest';
  static const test = 'test';
}

/// A Postman event (pre-request or test/post-response script). Stored, shown and exported as-is; never
/// executed on import (spec §9.8).
class ApiEvent {
  ApiEvent({required this.listen, this.source = '', this.scriptId, this.scriptType, this.disabled = false, Map<String, dynamic>? extra}) : extra = extra ?? {};

  String listen;
  String source;
  String? scriptId;
  String? scriptType;
  bool disabled;
  Map<String, dynamic> extra;

  bool get isPreRequest => listen == ScriptListen.preRequest;
  bool get isTest => listen == ScriptListen.test;
  bool get hasCode => source.trim().isNotEmpty;

  Map<String, dynamic> toJson() => {
        'listen': listen,
        'source': source,
        if (scriptId != null) 'scriptId': scriptId,
        if (scriptType != null) 'scriptType': scriptType,
        if (disabled) 'disabled': true,
        if (extra.isNotEmpty) 'extra': extra,
      };

  factory ApiEvent.fromJson(dynamic j) {
    final m = jsonMap(j);
    return ApiEvent(
      listen: str(m['listen'], ScriptListen.test),
      source: str(m['source']),
      scriptId: strOrNull(m['scriptId']),
      scriptType: strOrNull(m['scriptType']),
      disabled: boolOf(m['disabled']),
      extra: jsonMap(m['extra']),
    );
  }

  static List<ApiEvent> listFrom(dynamic v) => [for (final x in jsonList(v)) ApiEvent.fromJson(x)];
}

enum AssertionType { statusEquals, statusRange, responseTimeBelow, headerExists, headerEquals, jsonPathExists, jsonPathEquals, jsonPathType, bodyContains }

AssertionType assertionTypeFrom(String? s) => AssertionType.values.firstWhere((t) => t.name == s, orElse: () => AssertionType.statusEquals);

/// Native (no JavaScript) assertion stored with the request (spec §9.8).
class AssertionDef {
  AssertionDef({String? id, required this.type, this.target = '', this.expected = '', this.expected2 = '', this.enabled = true}) : id = id ?? Ids.uuid();

  String id;
  AssertionType type;

  /// Header name or JSON path, depending on [type].
  String target;

  /// Expected value: status code, range start, milliseconds, header value, JSON literal/text or type name.
  String expected;

  /// Range end for [AssertionType.statusRange].
  String expected2;
  bool enabled;

  Map<String, dynamic> toJson() => {'id': id, 'type': type.name, 'target': target, 'expected': expected, 'expected2': expected2, 'enabled': enabled};

  factory AssertionDef.fromJson(dynamic j) {
    final m = jsonMap(j);
    return AssertionDef(
      id: strOrNull(m['id']),
      type: assertionTypeFrom(strOrNull(m['type'])),
      target: str(m['target']),
      expected: str(m['expected']),
      expected2: str(m['expected2']),
      enabled: boolOf(m['enabled'], true),
    );
  }

  static List<AssertionDef> listFrom(dynamic v) => [for (final x in jsonList(v)) AssertionDef.fromJson(x)];
}

class RequestSettings {
  RequestSettings({this.timeoutMs, this.followRedirects = true, this.maxRedirects = 10});

  /// null = default (30 s). Valid range 1-300 s.
  int? timeoutMs;
  bool followRedirects;
  int maxRedirects;

  static const defaultTimeoutMs = 30000;
  static const minTimeoutMs = 1000;
  static const maxTimeoutMs = 300000;

  int get effectiveTimeoutMs => (timeoutMs ?? defaultTimeoutMs).clamp(minTimeoutMs, maxTimeoutMs);

  Map<String, dynamic> toJson() => {if (timeoutMs != null) 'timeoutMs': timeoutMs, 'followRedirects': followRedirects, 'maxRedirects': maxRedirects};

  factory RequestSettings.fromJson(dynamic j) {
    final m = jsonMap(j);
    return RequestSettings(
      timeoutMs: m['timeoutMs'] is num ? (m['timeoutMs'] as num).toInt() : null,
      followRedirects: boolOf(m['followRedirects'], true),
      maxRedirects: m['maxRedirects'] is num ? (m['maxRedirects'] as num).toInt().clamp(0, 10) : 10,
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Raw URL <-> structured query synchronisation

/// A raw URL split into base (scheme/host/path, may contain `{{vars}}` and `:pathVars`), query rows and
/// fragment. Query rows keep duplicates and their written encoding (spec §9.5: avoid double encoding).
class SplitUrl {
  SplitUrl(this.base, this.query, this.fragment);
  final String base;
  final List<KvRow> query;
  final String? fragment;
}

/// Splits on the first `?` that is not inside a `{{...}}` reference.
SplitUrl splitRawUrl(String raw) {
  var depth = 0;
  var q = -1;
  var h = -1;
  for (var i = 0; i < raw.length; i++) {
    if (raw.startsWith('{{', i)) {
      depth++;
      i++;
      continue;
    }
    if (raw.startsWith('}}', i) && depth > 0) {
      depth--;
      i++;
      continue;
    }
    if (depth > 0) continue;
    if (raw[i] == '?' && q < 0 && h < 0) q = i;
    if (raw[i] == '#' && h < 0) {
      h = i;
      break;
    }
  }
  final end = h >= 0 ? h : raw.length;
  final base = q >= 0 ? raw.substring(0, q) : raw.substring(0, end);
  final qs = q >= 0 ? raw.substring(q + 1, end) : null;
  final frag = h >= 0 ? raw.substring(h + 1) : null;
  return SplitUrl(base, qs == null ? [] : parseQueryString(qs), frag);
}

/// Parses `a=1&b&a=2` into rows without decoding (values are kept as written).
List<KvRow> parseQueryString(String qs) {
  if (qs.isEmpty) return [];
  final out = <KvRow>[];
  for (final part in qs.split('&')) {
    if (part.isEmpty) continue;
    final eq = part.indexOf('=');
    out.add(eq < 0 ? KvRow(key: part, value: '', extra: {'noEquals': true}) : KvRow(key: part.substring(0, eq), value: part.substring(eq + 1)));
  }
  return out;
}

/// Raw URL for display/export: base + enabled query rows (+ fragment). Disabled rows are not in the raw.
String composeRawUrl(String base, List<KvRow> query, {String? fragment}) {
  final enabled = query.where((r) => r.enabled).toList();
  final b = StringBuffer(base);
  if (enabled.isNotEmpty) {
    b.write('?');
    b.write(enabled.map((r) => r.value.isEmpty && r.extra['noEquals'] == true ? r.key : '${r.key}=${r.value}').join('&'));
  }
  if (fragment != null && fragment.isNotEmpty) b.write('#$fragment');
  return b.toString();
}

/// Merges a freshly typed raw URL into existing rows: enabled rows are replaced by the parsed query in
/// order, disabled rows are kept (appended at their relative positions at the end).
List<KvRow> mergeQueryFromRaw(List<KvRow> existing, List<KvRow> parsed) {
  final disabled = existing.where((r) => !r.enabled).toList();
  final out = <KvRow>[];
  for (var i = 0; i < parsed.length; i++) {
    // Keep descriptions/extra of the row at the same position when the key matches.
    final enabledOld = existing.where((r) => r.enabled).toList();
    if (i < enabledOld.length && enabledOld[i].key == parsed[i].key) {
      out.add(enabledOld[i]
        ..value = parsed[i].value
        ..extra.remove('noEquals'));
      if (parsed[i].extra['noEquals'] == true) enabledOld[i].extra['noEquals'] = true;
    } else {
      out.add(parsed[i]);
    }
  }
  return [...out, ...disabled];
}

final RegExp _pathVarRe = RegExp(r'(?<=/):([A-Za-z_][A-Za-z0-9_\-.]*)');

/// `:name` path segments in a URL base (Postman path variables).
List<String> pathVariableNames(String base) {
  final noScheme = base.replaceFirst(RegExp(r'^[A-Za-z][A-Za-z0-9+.\-]*://'), '');
  final slash = noScheme.indexOf('/');
  if (slash < 0) return const [];
  return _pathVarRe.allMatches(noScheme.substring(slash)).map((m) => m.group(1)!).toList();
}

/// Keeps path-variable rows in sync with the `:name` segments of the URL (existing values preserved).
List<KvRow> syncPathVars(String base, List<KvRow> existing) {
  final names = pathVariableNames(base);
  return [
    for (final n in names) existing.firstWhere((r) => r.key == n, orElse: () => KvRow(key: n)),
  ];
}

// ─────────────────────────────────────────────────────────────────────────────
// Cloud link

/// Sync state of a cloud-linked record as last verified (local edits are detected separately by comparing
/// the record's fingerprint with [CloudLink.baseHash]).
class CloudState {
  CloudState._();
  static const synced = 'synced';

  /// Changed in Postman and on this phone since the last verified copy: nothing is overwritten.
  static const conflict = 'conflict';

  /// No longer in a complete remote listing. The local copy is kept.
  static const remoteDeleted = 'remoteDeleted';
}

/// Link between a local record and one Postman resource. Created only from an authenticated cloud response
/// for the same account and workspace, never inferred from a name or an id inside an imported file.
class CloudLink {
  CloudLink({
    required this.accountId,
    required this.workspaceId,
    required this.kind,
    required this.remoteId,
    this.region = 'us',
    this.collectionRemoteId,
    this.parentRemoteId,
    this.remoteUpdatedAt,
    this.remoteHash,
    this.baseHash,
    this.localHash,
    this.state = CloudState.synced,
    this.pendingRemoteHash,
    String? linkedAt,
    String? verifiedAt,
  })  : linkedAt = linkedAt ?? nowIso(),
        verifiedAt = verifiedAt ?? nowIso();

  static const source = 'postman';

  /// Postman user id of the account the resource was read with.
  String accountId;
  String workspaceId;

  /// `collection`, `folder`, `request`, `environment` or `globals`.
  String kind;

  /// Postman id (`globals`: the workspace id).
  String remoteId;
  String region;
  String? collectionRemoteId;

  /// Remote id of the containing folder (null = collection root).
  String? parentRemoteId;
  String? remoteUpdatedAt;

  /// Fingerprint of the last verified remote content.
  String? remoteHash;

  /// Fingerprint of the local record when it last matched the remote content.
  String? baseHash;

  /// Fingerprint of the current local record, refreshed on every local save (secrets included, so it is
  /// computed where they are in memory). Differs from [baseHash] when there are unpublished local changes.
  String? localHash;
  String state;

  /// Fingerprint of a remote version that arrived while the local copy had changes.
  String? pendingRemoteHash;
  String linkedAt;
  String verifiedAt;

  Map<String, dynamic> toJson() => {
        'source': source,
        'accountId': accountId,
        'workspaceId': workspaceId,
        'kind': kind,
        'remoteId': remoteId,
        'region': region,
        'collectionRemoteId': ?collectionRemoteId,
        'parentRemoteId': ?parentRemoteId,
        'remoteUpdatedAt': ?remoteUpdatedAt,
        'remoteHash': ?remoteHash,
        'baseHash': ?baseHash,
        'localHash': ?localHash,
        'state': state,
        'pendingRemoteHash': ?pendingRemoteHash,
        'linkedAt': linkedAt,
        'verifiedAt': verifiedAt,
      };

  static CloudLink? fromJsonOrNull(dynamic j) {
    if (j is! Map) return null;
    final m = jsonMap(j);
    if (str(m['remoteId']).isEmpty || str(m['accountId']).isEmpty) return null;
    return _fromMap(m);
  }

  static CloudLink _fromMap(Map<String, dynamic> m) {
    return CloudLink(
      accountId: str(m['accountId']),
      workspaceId: str(m['workspaceId']),
      kind: str(m['kind']),
      remoteId: str(m['remoteId']),
      region: str(m['region'], 'us'),
      collectionRemoteId: strOrNull(m['collectionRemoteId']),
      parentRemoteId: strOrNull(m['parentRemoteId']),
      remoteUpdatedAt: strOrNull(m['remoteUpdatedAt']),
      remoteHash: strOrNull(m['remoteHash']),
      baseHash: strOrNull(m['baseHash']),
      localHash: strOrNull(m['localHash']),
      state: str(m['state'], CloudState.synced),
      pendingRemoteHash: strOrNull(m['pendingRemoteHash']),
      linkedAt: strOrNull(m['linkedAt']),
      verifiedAt: strOrNull(m['verifiedAt']),
    );
  }

  /// Also copies a link still being created (no remote id yet).
  CloudLink copy() => _fromMap(jsonMap(toJson()));

  /// `accountId/workspaceId`: the isolation key of imported cloud data.
  String get scopeKey => '$accountId/$workspaceId';

  /// Unpublished local changes since the last verified copy.
  bool get hasLocalChanges => localHash != null && baseHash != null && localHash != baseHash;
}

// ─────────────────────────────────────────────────────────────────────────────
// Request, folder, collection

class ApiRequest {
  ApiRequest({
    String? id,
    this.collectionId,
    this.folderId,
    this.name = 'New request',
    this.description = '',
    this.method = 'GET',
    this.url = '',
    this.fragment,
    List<KvRow>? query,
    List<KvRow>? pathVars,
    List<KvRow>? headers,
    ApiBody? body,
    this.auth,
    List<ApiEvent>? events,
    List<Map<String, dynamic>>? examples,
    List<AssertionDef>? assertions,
    RequestSettings? settings,
    this.order = 0,
    this.favorite = false,
    this.sourceId,
    this.scriptsEnabled = false,
    this.cloud,
    Map<String, dynamic>? itemExtra,
    Map<String, dynamic>? requestExtra,
    Map<String, dynamic>? urlExtra,
    String? createdAt,
    String? updatedAt,
  })  : id = id ?? Ids.uuid(),
        query = query ?? [],
        pathVars = pathVars ?? [],
        headers = headers ?? [],
        body = body ?? ApiBody(),
        events = events ?? [],
        examples = examples ?? [],
        assertions = assertions ?? [],
        settings = settings ?? RequestSettings(),
        itemExtra = itemExtra ?? {},
        requestExtra = requestExtra ?? {},
        urlExtra = urlExtra ?? {},
        createdAt = createdAt ?? nowIso(),
        updatedAt = updatedAt ?? nowIso();

  String id;

  /// null for a standalone (unsaved / quick) request.
  String? collectionId;

  /// null = collection root.
  String? folderId;
  String name;
  String description;
  String method;

  /// Raw URL without the query string (scheme, host, path; may contain `{{vars}}` and `:pathVars`).
  String url;
  String? fragment;
  List<KvRow> query;
  List<KvRow> pathVars;
  List<KvRow> headers;
  ApiBody body;

  /// null = inherit from folder/collection.
  ApiAuth? auth;
  List<ApiEvent> events;

  /// Postman saved response examples, preserved verbatim for export.
  List<Map<String, dynamic>> examples;
  List<AssertionDef> assertions;
  RequestSettings settings;

  /// Position among siblings (folders and requests share one ordering space).
  double order;
  bool favorite;

  /// External id (Postman item id), metadata only: never used as identity.
  String? sourceId;

  /// Script consent for a standalone request (collection requests use the collection's consent).
  bool scriptsEnabled;

  /// Postman link (null = local only).
  CloudLink? cloud;
  Map<String, dynamic> itemExtra;
  Map<String, dynamic> requestExtra;
  Map<String, dynamic> urlExtra;
  String createdAt;
  String updatedAt;

  String get rawUrl => composeRawUrl(url, query, fragment: fragment);

  /// Applies a raw URL typed by the user: base, query rows (disabled rows kept), fragment, path vars.
  void setRawUrl(String raw) {
    final s = splitRawUrl(raw.trim());
    url = s.base;
    fragment = s.fragment;
    query = mergeQueryFromRaw(query, s.query);
    pathVars = syncPathVars(url, pathVars);
  }

  bool get hasScripts => events.any((e) => e.hasCode);

  Map<String, dynamic> toJson({bool includeSecrets = false}) => {
        'id': id,
        'schema': apiRecordSchema,
        'kind': 'request',
        'collectionId': collectionId,
        'folderId': folderId,
        'name': name,
        if (description.isNotEmpty) 'description': description,
        'method': method,
        'url': url,
        if (fragment != null) 'fragment': fragment,
        'query': [for (final r in query) r.toJson()],
        if (pathVars.isNotEmpty) 'pathVars': [for (final r in pathVars) r.toJson()],
        'headers': [for (final r in headers) r.toJson()],
        'body': body.toJson(),
        'auth': auth?.toJson(includeSecrets: includeSecrets),
        if (events.isNotEmpty) 'events': [for (final e in events) e.toJson()],
        if (examples.isNotEmpty) 'examples': examples,
        if (assertions.isNotEmpty) 'assertions': [for (final a in assertions) a.toJson()],
        'settings': settings.toJson(),
        'order': order,
        if (favorite) 'favorite': true,
        if (sourceId != null) 'sourceId': sourceId,
        if (scriptsEnabled) 'scriptsEnabled': true,
        if (cloud != null) 'cloud': cloud!.toJson(),
        if (itemExtra.isNotEmpty) 'itemExtra': itemExtra,
        if (requestExtra.isNotEmpty) 'requestExtra': requestExtra,
        if (urlExtra.isNotEmpty) 'urlExtra': urlExtra,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
      };

  factory ApiRequest.fromJson(dynamic j) {
    final m = jsonMap(j);
    return ApiRequest(
      id: m['id'] is String ? m['id'] as String : null,
      collectionId: strOrNull(m['collectionId']),
      folderId: strOrNull(m['folderId']),
      name: str(m['name'], 'Untitled request'),
      description: str(m['description']),
      method: str(m['method'], 'GET').toUpperCase(),
      url: str(m['url']),
      fragment: strOrNull(m['fragment']),
      query: KvRow.listFrom(m['query']),
      pathVars: KvRow.listFrom(m['pathVars']),
      headers: KvRow.listFrom(m['headers']),
      body: m['body'] is Map ? ApiBody.fromJson(m['body']) : ApiBody(),
      auth: ApiAuth.fromJsonOrNull(m['auth']),
      events: ApiEvent.listFrom(m['events']),
      examples: [for (final e in jsonList(m['examples'])) jsonMap(e)],
      assertions: AssertionDef.listFrom(m['assertions']),
      settings: RequestSettings.fromJson(m['settings']),
      order: numOf(m['order']),
      favorite: boolOf(m['favorite']),
      sourceId: strOrNull(m['sourceId']),
      scriptsEnabled: boolOf(m['scriptsEnabled']),
      cloud: CloudLink.fromJsonOrNull(m['cloud']),
      itemExtra: jsonMap(m['itemExtra']),
      requestExtra: jsonMap(m['requestExtra']),
      urlExtra: jsonMap(m['urlExtra']),
      createdAt: strOrNull(m['createdAt']),
      updatedAt: strOrNull(m['updatedAt']),
    );
  }

  /// Deep copy including in-memory secret values and secret bookkeeping.
  ApiRequest copy() {
    final c = ApiRequest.fromJson(toJson(includeSecrets: true));
    if (auth != null) c.auth = auth!.copy();
    return c;
  }
}

class ApiFolder {
  ApiFolder({
    String? id,
    required this.collectionId,
    this.parentId,
    this.name = 'New folder',
    this.description = '',
    this.auth,
    List<ApiEvent>? events,
    this.order = 0,
    this.sourceId,
    this.cloud,
    Map<String, dynamic>? extra,
    String? createdAt,
    String? updatedAt,
  })  : id = id ?? Ids.uuid(),
        events = events ?? [],
        extra = extra ?? {},
        createdAt = createdAt ?? nowIso(),
        updatedAt = updatedAt ?? nowIso();

  String id;
  String collectionId;

  /// null = collection root.
  String? parentId;
  String name;
  String description;

  /// null = inherit.
  ApiAuth? auth;
  List<ApiEvent> events;
  double order;
  String? sourceId;
  CloudLink? cloud;
  Map<String, dynamic> extra;
  String createdAt;
  String updatedAt;

  Map<String, dynamic> toJson({bool includeSecrets = false}) => {
        'id': id,
        'schema': apiRecordSchema,
        'kind': 'folder',
        'collectionId': collectionId,
        'parentId': parentId,
        'name': name,
        if (description.isNotEmpty) 'description': description,
        'auth': auth?.toJson(includeSecrets: includeSecrets),
        if (events.isNotEmpty) 'events': [for (final e in events) e.toJson()],
        'order': order,
        if (sourceId != null) 'sourceId': sourceId,
        if (cloud != null) 'cloud': cloud!.toJson(),
        if (extra.isNotEmpty) 'extra': extra,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
      };

  factory ApiFolder.fromJson(dynamic j) {
    final m = jsonMap(j);
    return ApiFolder(
      id: m['id'] is String ? m['id'] as String : null,
      collectionId: str(m['collectionId']),
      parentId: strOrNull(m['parentId']),
      name: str(m['name'], 'Folder'),
      description: str(m['description']),
      auth: ApiAuth.fromJsonOrNull(m['auth']),
      events: ApiEvent.listFrom(m['events']),
      order: numOf(m['order']),
      sourceId: strOrNull(m['sourceId']),
      cloud: CloudLink.fromJsonOrNull(m['cloud']),
      extra: jsonMap(m['extra']),
      createdAt: strOrNull(m['createdAt']),
      updatedAt: strOrNull(m['updatedAt']),
    );
  }

  ApiFolder copy() {
    final c = ApiFolder.fromJson(toJson(includeSecrets: true));
    if (auth != null) c.auth = auth!.copy();
    return c;
  }
}

class ApiCollection {
  ApiCollection({
    String? id,
    this.name = 'New collection',
    this.description = '',
    List<VariableEntry>? variables,
    this.auth,
    List<ApiEvent>? events,
    this.scriptsEnabled = false,
    this.sourceFormat = 'native',
    this.sourceId,
    this.contentHash,
    this.cloud,
    Map<String, dynamic>? infoExtra,
    Map<String, dynamic>? extra,
    String? createdAt,
    String? updatedAt,
  })  : id = id ?? Ids.uuid(),
        variables = variables ?? [],
        events = events ?? [],
        infoExtra = infoExtra ?? {},
        extra = extra ?? {},
        createdAt = createdAt ?? nowIso(),
        updatedAt = updatedAt ?? nowIso();

  String id;
  String name;
  String description;
  List<VariableEntry> variables;

  /// Collection-level auth; null = no auth.
  ApiAuth? auth;
  List<ApiEvent> events;

  /// Explicit per-collection consent to execute scripts (default off for imports, spec §9.8).
  bool scriptsEnabled;

  /// `postman-2.1`, `postman-2.0`, `openapi-3.0`, `openapi-3.1`, `swagger-2.0`, `curl`, `native`.
  String sourceFormat;
  String? sourceId;

  /// Hash of the imported source content (duplicate detection).
  String? contentHash;

  /// Postman link (null = local or file import).
  CloudLink? cloud;

  /// Unknown `info` fields and top-level fields from the source, preserved for export.
  Map<String, dynamic> infoExtra;
  Map<String, dynamic> extra;
  String createdAt;
  String updatedAt;

  Map<String, dynamic> toJson({bool includeSecrets = false}) => {
        'id': id,
        'schema': apiRecordSchema,
        'kind': 'collection',
        'name': name,
        if (description.isNotEmpty) 'description': description,
        'variables': [for (final v in variables) v.toJson(includeSecrets: includeSecrets)],
        'auth': auth?.toJson(includeSecrets: includeSecrets),
        if (events.isNotEmpty) 'events': [for (final e in events) e.toJson()],
        'scriptsEnabled': scriptsEnabled,
        'sourceFormat': sourceFormat,
        if (sourceId != null) 'sourceId': sourceId,
        if (contentHash != null) 'contentHash': contentHash,
        if (cloud != null) 'cloud': cloud!.toJson(),
        if (infoExtra.isNotEmpty) 'infoExtra': infoExtra,
        if (extra.isNotEmpty) 'extra': extra,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
      };

  factory ApiCollection.fromJson(dynamic j) {
    final m = jsonMap(j);
    return ApiCollection(
      id: m['id'] is String ? m['id'] as String : null,
      name: str(m['name'], 'Collection'),
      description: str(m['description']),
      variables: VariableEntry.listFrom(m['variables']),
      auth: ApiAuth.fromJsonOrNull(m['auth']),
      events: ApiEvent.listFrom(m['events']),
      scriptsEnabled: boolOf(m['scriptsEnabled']),
      sourceFormat: str(m['sourceFormat'], 'native'),
      sourceId: strOrNull(m['sourceId']),
      contentHash: strOrNull(m['contentHash']),
      cloud: CloudLink.fromJsonOrNull(m['cloud']),
      infoExtra: jsonMap(m['infoExtra']),
      extra: jsonMap(m['extra']),
      createdAt: strOrNull(m['createdAt']),
      updatedAt: strOrNull(m['updatedAt']),
    );
  }

  ApiCollection copy() {
    final c = ApiCollection.fromJson(toJson(includeSecrets: true));
    c.variables = [for (final v in variables) v.copy()];
    if (auth != null) c.auth = auth!.copy();
    return c;
  }
}

/// An environment or the workspace globals (`kind` = `environment` | `globals`).
class ApiEnvironment {
  ApiEnvironment({String? id, this.name = 'New environment', List<VariableEntry>? variables, this.kind = 'environment', this.sourceId, this.contentHash, this.cloud, Map<String, dynamic>? extra, String? createdAt, String? updatedAt})
      : id = id ?? Ids.uuid(),
        variables = variables ?? [],
        extra = extra ?? {},
        createdAt = createdAt ?? nowIso(),
        updatedAt = updatedAt ?? nowIso();

  String id;
  String name;
  List<VariableEntry> variables;
  String kind;
  String? sourceId;
  String? contentHash;

  /// Postman link (null = local or file import).
  CloudLink? cloud;
  Map<String, dynamic> extra;
  String createdAt;
  String updatedAt;

  bool get isGlobals => kind == 'globals';

  Map<String, dynamic> toJson({bool includeSecrets = false}) => {
        'id': id,
        'schema': apiRecordSchema,
        'kind': kind,
        'name': name,
        'variables': [for (final v in variables) v.toJson(includeSecrets: includeSecrets)],
        if (sourceId != null) 'sourceId': sourceId,
        if (contentHash != null) 'contentHash': contentHash,
        if (cloud != null) 'cloud': cloud!.toJson(),
        if (extra.isNotEmpty) 'extra': extra,
        'createdAt': createdAt,
        'updatedAt': updatedAt,
      };

  factory ApiEnvironment.fromJson(dynamic j) {
    final m = jsonMap(j);
    return ApiEnvironment(
      id: m['id'] is String ? m['id'] as String : null,
      name: str(m['name'], 'Environment'),
      variables: VariableEntry.listFrom(m['variables']),
      kind: str(m['kind'], 'environment'),
      sourceId: strOrNull(m['sourceId']),
      contentHash: strOrNull(m['contentHash']),
      cloud: CloudLink.fromJsonOrNull(m['cloud']),
      extra: jsonMap(m['extra']),
      createdAt: strOrNull(m['createdAt']),
      updatedAt: strOrNull(m['updatedAt']),
    );
  }

  ApiEnvironment copy() {
    final c = ApiEnvironment.fromJson(toJson(includeSecrets: true));
    c.variables = [for (final v in variables) v.copy()];
    return c;
  }
}

/// Masked hint for a secret value (never reveals more than the last 2 characters of long values).
String secretHint(String value) {
  if (value.isEmpty) return '(empty)';
  if (value.length >= 12) return '••••${value.substring(value.length - 2)}';
  return '••••';
}
