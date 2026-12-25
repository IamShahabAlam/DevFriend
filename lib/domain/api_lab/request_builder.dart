/// Turns an [ApiRequest] plus its inheritance chain and variable scopes into a [PreparedRequest] and a
/// preflight report (spec §9.5, §9.6). The same function feeds the preflight preview and the actual send,
/// so what the user reviews is exactly what is sent.
library;

import 'dart:convert';

import 'http_types.dart';
import 'model.dart';
import 'variables.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Auth inheritance

class EffectiveAuth {
  const EffectiveAuth({this.auth, required this.source, this.ownerId, this.ownerKind = 'none'});

  /// null = no auth.
  final ApiAuth? auth;

  /// Human label: "This request", "Folder Users", "Collection Shop API", "None".
  final String source;
  final String? ownerId;

  /// request | folder | collection | none
  final String ownerKind;

  bool get inherited => ownerKind == 'folder' || ownerKind == 'collection';
}

bool _definesAuth(ApiAuth? a) => a != null && a.type != AuthTypes.inherit;

/// Nearest request -> folder -> ancestor folder -> collection. Explicit No Auth stops inheritance.
EffectiveAuth resolveEffectiveAuth(ApiRequest request, List<ApiFolder> foldersOuterToInner, ApiCollection? collection) {
  if (_definesAuth(request.auth)) {
    return EffectiveAuth(auth: request.auth!.type == AuthTypes.noauth ? null : request.auth, source: 'This request', ownerId: request.id, ownerKind: 'request');
  }
  for (final f in foldersOuterToInner.reversed) {
    if (_definesAuth(f.auth)) {
      return EffectiveAuth(auth: f.auth!.type == AuthTypes.noauth ? null : f.auth, source: 'Folder ${f.name}', ownerId: f.id, ownerKind: 'folder');
    }
  }
  if (collection != null && _definesAuth(collection.auth)) {
    return EffectiveAuth(auth: collection.auth!.type == AuthTypes.noauth ? null : collection.auth, source: 'Collection ${collection.name}', ownerId: collection.id, ownerKind: 'collection');
  }
  return const EffectiveAuth(source: 'None');
}

// ─────────────────────────────────────────────────────────────────────────────
// Preflight

enum IssueLevel { info, warning, confirm, block }

/// Issue codes; `confirm`-level issues and some blocks can be explicitly overridden.
class IssueCode {
  IssueCode._();
  static const unresolved = 'unresolved';
  static const invalidUrl = 'invalidUrl';
  static const invalidMethod = 'invalidMethod';
  static const headerInjection = 'headerInjection';
  static const invalidHeaderName = 'invalidHeaderName';
  static const unsupportedAuth = 'unsupportedAuth';
  static const oauthToken = 'oauthToken';
  static const missingSecretAuth = 'missingSecretAuth';
  static const authConflict = 'authConflict';
  static const missingFile = 'missingFile';
  static const plainHttp = 'plainHttp';
  static const localhost = 'localhost';
  static const noScheme = 'noScheme';
  static const bodyOnGet = 'bodyOnGet';
  static const invalidJson = 'invalidJson';
  static const duplicateHeaders = 'duplicateHeaders';
  static const multipartHeader = 'multipartHeader';
}

class PreflightIssue {
  const PreflightIssue(this.code, this.level, this.message);
  final String code;
  final IssueLevel level;
  final String message;
}

/// Explicit user decisions that unblock specific issues.
class PreflightOverrides {
  const PreflightOverrides({this.allowUnresolved = false, this.skipUnsupportedAuth = false, this.allowPlainHttp = false});
  final bool allowUnresolved;
  final bool skipUnsupportedAuth;
  final bool allowPlainHttp;
}

class PrepareOptions {
  const PrepareOptions({this.useCookies = false, this.cookieScope = 'default', this.oauthAccessToken, this.resolveFile, this.overrides = const PreflightOverrides()});
  final bool useCookies;
  final String cookieScope;

  /// Token for an effective OAuth 2.0 auth (from the secure token store); falls back to an imported
  /// `accessToken` parameter.
  final String? oauthAccessToken;

  /// Maps a stored `fileRef` to an absolute path, or null when the file is not available.
  final String? Function(String fileRef)? resolveFile;
  final PreflightOverrides overrides;
}

class Preflight {
  Preflight({required this.resolvedUrl, required this.variables, required this.auth, required this.issues, this.prepared, this.host, this.scheme});

  /// Resolved, encoded URL (secrets in it are not masked here: mask with [redactUrl] before display/storage).
  final String resolvedUrl;
  final List<VarUse> variables;
  final EffectiveAuth auth;
  final List<PreflightIssue> issues;

  /// null when the request cannot be sent at all (invalid URL).
  final PreparedRequest? prepared;
  final String? host;
  final String? scheme;

  Iterable<PreflightIssue> get blocking => issues.where((i) => i.level == IssueLevel.block);
  Iterable<PreflightIssue> get confirmations => issues.where((i) => i.level == IssueLevel.confirm);
  bool get canSend => prepared != null && blocking.isEmpty && confirmations.isEmpty;
  List<VarUse> get unresolved => variables.where((v) => v.blocks).toList();
}

const _sensitiveHeaderWords = ['authorization', 'cookie', 'token', 'secret', 'password', 'api-key', 'apikey', 'x-api-key', 'session'];

bool isSensitiveHeader(String name) {
  final n = name.toLowerCase();
  return _sensitiveHeaderWords.any(n.contains);
}

/// Hex digit test for keeping existing percent-escapes (no double encoding).
bool _isHex(int c) => (c >= 48 && c <= 57) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102);

String _encode(String s, String allowed) {
  final b = StringBuffer();
  final bytes = utf8.encode(s);
  for (var i = 0; i < bytes.length; i++) {
    final c = bytes[i];
    final isUnreserved = (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 45 || c == 46 || c == 95 || c == 126;
    if (isUnreserved || (c < 128 && allowed.contains(String.fromCharCode(c)))) {
      b.writeCharCode(c);
    } else if (c == 37 && i + 2 < bytes.length && _isHex(bytes[i + 1]) && _isHex(bytes[i + 2])) {
      b.write('%'); // already-encoded sequence: keep as written
    } else {
      b.write('%${c.toRadixString(16).toUpperCase().padLeft(2, '0')}');
    }
  }
  return b.toString();
}

/// Encodes a query key/value: keeps `%XX`, sub-delims except `&`, `=`(keys) and `#`.
String encodeQueryComponent(String s, {bool isKey = false}) => _encode(s, isKey ? "!\$'()*+,;:@/?" : "!\$'()*+,;=:@/?");

/// Encodes URL text before the query (scheme/authority/path) without touching structure characters.
String encodeUrlBase(String s) => _encode(s, ":/?#[]@!\$&'()*+,;=");

String encodePathSegment(String s) => _encode(s, "!\$&'()*+,;=:@");

bool _isLoopback(String host) => host == 'localhost' || host == '127.0.0.1' || host == '::1' || host == '[::1]' || host.endsWith('.localhost');

/// Prepares [request] for sending. Never throws: every problem becomes an issue.
Preflight prepareRequest({
  required ApiRequest request,
  List<ApiFolder> folders = const [],
  ApiCollection? collection,
  required ResolutionContext context,
  PrepareOptions options = const PrepareOptions(),
}) {
  final issues = <PreflightIssue>[];
  final resolver = VariableResolver(context);
  final ov = options.overrides;
  String r(String s) => resolver.resolve(s).text;

  // Method
  final method = request.method.trim().toUpperCase();
  if (!isHttpToken(method)) issues.add(const PreflightIssue(IssueCode.invalidMethod, IssueLevel.block, 'The HTTP method is not a valid token.'));

  // URL base + path variables
  var base = r(request.url.trim());
  for (final pv in request.pathVars) {
    if (pv.key.isEmpty) continue;
    final value = r(pv.value);
    base = base.replaceAllMapped(RegExp('(?<=/):${RegExp.escape(pv.key)}(?=/|\$)'), (_) => encodePathSegment(value));
  }
  if (base.isNotEmpty && !RegExp(r'^[A-Za-z][A-Za-z0-9+.\-]*://').hasMatch(base)) {
    if (RegExp(r'^[A-Za-z][A-Za-z0-9+.\-]*:').hasMatch(base) && !base.contains('://') && !RegExp(r'^[^:/]+:\d').hasMatch(base)) {
      // e.g. file:, javascript:, data: – never sent.
    } else {
      base = 'https://$base';
      issues.add(const PreflightIssue(IssueCode.noScheme, IssueLevel.info, 'No scheme given: https:// is used. Type http:// explicitly for a plain-HTTP development server.'));
    }
  }
  final encodedBase = encodeUrlBase(base);
  final q = <String>[];
  for (final row in request.query.where((x) => x.enabled && x.key.isNotEmpty)) {
    final k = encodeQueryComponent(r(row.key), isKey: true);
    final v = r(row.value);
    q.add(v.isEmpty && row.extra['noEquals'] == true ? k : '$k=${encodeQueryComponent(v)}');
  }
  final url = q.isEmpty ? encodedBase : '$encodedBase?${q.join('&')}';

  Uri? uri;
  String? host;
  String? scheme;
  try {
    uri = Uri.parse(url);
    scheme = uri.scheme.toLowerCase();
    host = uri.host;
    if (scheme != 'http' && scheme != 'https') {
      issues.add(PreflightIssue(IssueCode.invalidUrl, IssueLevel.block, scheme.isEmpty ? 'Enter a URL starting with https:// or http://.' : 'Only http and https URLs can be sent ("$scheme:" is not allowed).'));
      uri = null;
    } else if (host.isEmpty) {
      issues.add(const PreflightIssue(IssueCode.invalidUrl, IssueLevel.block, 'The URL has no host.'));
      uri = null;
    }
  } on FormatException catch (e) {
    issues.add(PreflightIssue(IssueCode.invalidUrl, IssueLevel.block, 'The URL is not valid: ${e.message}'));
  }
  if (request.url.trim().isEmpty) {
    issues.removeWhere((i) => i.code == IssueCode.invalidUrl);
    issues.add(const PreflightIssue(IssueCode.invalidUrl, IssueLevel.block, 'Enter a request URL.'));
    uri = null;
  }
  if (uri != null && scheme == 'http' && !ov.allowPlainHttp) {
    issues.add(PreflightIssue(IssueCode.plainHttp, IssueLevel.confirm,
        'Plain HTTP to $host: headers, credentials and body travel unencrypted. Confirm only for a development endpoint you trust.'));
  }
  if (host != null && _isLoopback(host)) {
    issues.add(const PreflightIssue(IssueCode.localhost, IssueLevel.info,
        'localhost is this phone itself. To reach a server on your computer use its LAN IP address (same Wi-Fi). The Android emulator reaches the host computer at 10.0.2.2.'));
  } else if (host == '10.0.2.2') {
    issues.add(const PreflightIssue(IssueCode.localhost, IssueLevel.info, '10.0.2.2 is the host computer only from inside the Android emulator; on a real phone use the computer\'s LAN IP.'));
  }

  // Headers
  final headers = <MapEntry<String, String>>[];
  for (final h in request.headers.where((x) => x.enabled && x.key.trim().isNotEmpty)) {
    final k = r(h.key).trim();
    final v = r(h.value);
    if (k.contains('\r') || k.contains('\n') || v.contains('\r') || v.contains('\n')) {
      issues.add(PreflightIssue(IssueCode.headerInjection, IssueLevel.block, 'Header "${k.replaceAll(RegExp(r'[\r\n]'), '⏎')}" contains a line break (CR/LF), which is not allowed.'));
      continue;
    }
    if (!isHttpToken(k)) {
      issues.add(PreflightIssue(IssueCode.invalidHeaderName, IssueLevel.block, 'Header name "$k" contains characters that are not allowed.'));
      continue;
    }
    headers.add(MapEntry(k, v));
  }
  bool hasHeader(String name) => headers.any((h) => h.key.toLowerCase() == name.toLowerCase());
  final names = headers.map((h) => h.key.toLowerCase()).toList();
  final dups = names.where((n) => names.where((x) => x == n).length > 1).toSet();
  if (dups.isNotEmpty) {
    issues.add(PreflightIssue(IssueCode.duplicateHeaders, IssueLevel.info, 'Repeated headers (${dups.join(', ')}) are sent combined into one comma-separated field (RFC 9110 §5.3).'));
  }

  // Auth
  final eff = resolveEffectiveAuth(request, folders, collection);
  var finalUrl = url;
  final a = eff.auth;
  if (a != null) {
    if (!a.isSupported) {
      if (!ov.skipUnsupportedAuth) {
        issues.add(PreflightIssue(IssueCode.unsupportedAuth, IssueLevel.block,
            '${AuthTypes.label(a.type)} auth from ${eff.source} cannot be executed in this version. Configure a supported auth, add the header manually, or send without auth.'));
      }
    } else {
      for (final m in a.missingSecrets) {
        issues.add(PreflightIssue(IssueCode.missingSecretAuth, IssueLevel.block, 'Auth secret "$m" (${eff.source}) has no stored value. Enter it in the Auth tab.'));
      }
      void setHeader(String name, String value) {
        if (hasHeader(name)) {
          issues.add(PreflightIssue(IssueCode.authConflict, IssueLevel.warning, 'The request already has a "$name" header; ${AuthTypes.label(a.type)} auth from ${eff.source} was not applied to avoid sending two credentials.'));
          return;
        }
        if (value.contains('\r') || value.contains('\n')) {
          issues.add(const PreflightIssue(IssueCode.headerInjection, IssueLevel.block, 'An auth value contains a line break (CR/LF).'));
          return;
        }
        headers.add(MapEntry(name, value));
      }

      void addQuery(String k, String v) {
        final part = '${encodeQueryComponent(k, isKey: true)}=${encodeQueryComponent(v)}';
        if (Uri.tryParse(finalUrl)?.queryParametersAll.containsKey(k) ?? false) {
          issues.add(PreflightIssue(IssueCode.authConflict, IssueLevel.warning, 'The query already contains "$k"; the API key from ${eff.source} was not added.'));
          return;
        }
        finalUrl = finalUrl.contains('?') ? '$finalUrl&$part' : '$finalUrl?$part';
      }

      switch (a.type) {
        case AuthTypes.basic:
          setHeader('Authorization', 'Basic ${base64Encode(utf8.encode('${r(a.v('username'))}:${r(a.v('password'))}'))}');
        case AuthTypes.bearer:
          setHeader('Authorization', 'Bearer ${r(a.v('token'))}');
        case AuthTypes.apikey:
          final key = r(a.v('key'));
          final value = r(a.v('value'));
          if (key.isEmpty) {
            issues.add(const PreflightIssue(IssueCode.unsupportedAuth, IssueLevel.warning, 'API key auth has no key name; nothing was added.'));
          } else if (a.v('in', 'header') == 'query') {
            addQuery(key, value);
          } else if (!isHttpToken(key)) {
            issues.add(PreflightIssue(IssueCode.invalidHeaderName, IssueLevel.block, 'API key header name "$key" is not valid.'));
          } else {
            setHeader(key, value);
          }
        case AuthTypes.oauth2:
          final token = options.oauthAccessToken ?? (a.v('accessToken').isNotEmpty ? r(a.v('accessToken')) : null);
          if (token == null || token.isEmpty) {
            issues.add(PreflightIssue(IssueCode.oauthToken, IssueLevel.block, 'OAuth 2.0 (${eff.source}) has no access token yet. Get a token in the Auth tab first.'));
          } else if (a.v('addTokenTo', 'header') == 'queryParams') {
            addQuery('access_token', token);
          } else {
            final prefix = a.v('headerPrefix', 'Bearer');
            setHeader('Authorization', prefix.isEmpty ? token : '$prefix $token');
          }
      }
    }
  }

  // Body
  var body = const PreparedBody.none();
  final b = request.body;
  if (!b.disabled) {
    switch (b.mode) {
      case BodyMode.none:
        break;
      case BodyMode.raw:
        final text = r(b.raw);
        body = PreparedBody.text(text);
        if (b.language == 'json' && text.trim().isNotEmpty) {
          try {
            jsonDecode(text);
          } catch (_) {
            issues.add(const PreflightIssue(IssueCode.invalidJson, IssueLevel.warning, 'The JSON body is not valid JSON. It will be sent exactly as written.'));
          }
        }
      case BodyMode.urlencoded:
        body = PreparedBody.urlencoded([for (final row in b.urlencoded.where((x) => x.enabled && x.key.isNotEmpty)) MapEntry(r(row.key), r(row.value))]);
      case BodyMode.formdata:
        final fields = <MapEntry<String, String>>[];
        final files = <PreparedFilePart>[];
        for (final row in b.formdata.where((x) => x.enabled && x.key.isNotEmpty)) {
          if (row.isFile) {
            final path = row.fileRef == null ? null : options.resolveFile?.call(row.fileRef!);
            if (path == null) {
              issues.add(PreflightIssue(IssueCode.missingFile, IssueLevel.block,
                  'Form field "${row.key}" needs a file${row.src != null ? ' (imported reference: ${row.src})' : ''}. Choose the file in the Body tab.'));
            } else {
              files.add(PreparedFilePart(field: r(row.key), path: path, fileName: row.fileName, contentType: row.contentType));
            }
          } else {
            fields.add(MapEntry(r(row.key), r(row.value)));
          }
        }
        body = PreparedBody.multipart(fields, files);
        if (hasHeader('content-type')) {
          headers.removeWhere((h) => h.key.toLowerCase() == 'content-type');
          issues.add(const PreflightIssue(IssueCode.multipartHeader, IssueLevel.warning, 'The Content-Type header was removed: multipart requests need the boundary generated by the client.'));
        }
      case BodyMode.file:
        final path = b.fileRef == null ? null : options.resolveFile?.call(b.fileRef!);
        if (path == null) {
          issues.add(PreflightIssue(IssueCode.missingFile, IssueLevel.block, 'The binary body needs a file${b.fileSrc != null ? ' (imported reference: ${b.fileSrc})' : ''}. Choose the file in the Body tab.'));
        } else {
          body = PreparedBody.file(path);
        }
      case BodyMode.graphql:
        final query = r(b.graphqlQuery);
        final varsText = r(b.graphqlVariables).trim();
        Object? vars;
        if (varsText.isNotEmpty) {
          try {
            vars = jsonDecode(varsText);
          } catch (_) {
            issues.add(const PreflightIssue(IssueCode.invalidJson, IssueLevel.block, 'GraphQL variables are not valid JSON.'));
          }
        }
        body = PreparedBody.text(jsonEncode({'query': query, 'variables': ?vars}));
    }
    final ct = b.suggestedContentType;
    if (ct != null && body.kind != PreparedBodyKind.none && body.kind != PreparedBodyKind.multipart && !hasHeader('content-type')) {
      headers.add(MapEntry('Content-Type', ct));
    }
    if (body.kind != PreparedBodyKind.none && (method == 'GET' || method == 'HEAD')) {
      issues.add(PreflightIssue(IssueCode.bodyOnGet, IssueLevel.warning, 'A body is sent with $method; many servers ignore or reject it.'));
    }
  }

  // Variables
  final vars = resolver.uses.values.toList();
  final unresolved = vars.where((v) => v.blocks).toList();
  if (unresolved.isNotEmpty && !ov.allowUnresolved) {
    issues.add(PreflightIssue(IssueCode.unresolved, IssueLevel.block,
        'Unresolved variables: ${unresolved.map((u) => '{{${u.name}}} (${varStatusLabel(u.status).toLowerCase()})').join(', ')}. Set them in the environment or send the literal placeholders explicitly.'));
  }

  final prepared = uri == null
      ? null
      : PreparedRequest(
          method: method,
          url: finalUrl,
          headers: headers,
          body: body,
          timeout: Duration(milliseconds: request.settings.effectiveTimeoutMs),
          followRedirects: request.settings.followRedirects,
          maxRedirects: request.settings.maxRedirects,
          useCookies: options.useCookies,
          cookieScope: options.cookieScope,
        );
  return Preflight(resolvedUrl: finalUrl, variables: vars, auth: eff, issues: issues, prepared: prepared, host: host, scheme: scheme);
}

const _sensitiveQueryWords = ['token', 'key', 'secret', 'password', 'pass', 'auth', 'signature', 'sig', 'code', 'session'];

/// URL safe for history/reports: userinfo removed, sensitive query values replaced by `REDACTED`.
String redactUrl(String url) {
  final u = Uri.tryParse(url);
  if (u == null) return url.split('?').first;
  if (!u.hasQuery && u.userInfo.isEmpty) return url;
  final parts = <String>[];
  if (u.hasQuery) {
    for (final p in u.query.split('&')) {
      final eq = p.indexOf('=');
      final k = eq < 0 ? p : p.substring(0, eq);
      final lk = Uri.decodeQueryComponent(k).toLowerCase();
      parts.add(eq >= 0 && _sensitiveQueryWords.any(lk.contains) ? '$k=REDACTED' : p);
    }
  }
  final noUser = u.replace(userInfo: '');
  final s = noUser.hasQuery ? noUser.toString().split('?').first : noUser.toString();
  return parts.isEmpty ? s : '$s?${parts.join('&')}';
}

/// Splits a raw request URL for display into its origin (scheme and host, or a leading `{{variable}}`) and
/// its path with query. The path is what tells requests of one API apart.
(String origin, String path) splitDisplayUrl(String rawUrl) {
  final m = RegExp(r'^(?:[a-zA-Z][a-zA-Z0-9+.-]*://[^/?#]*|\{\{[^{}]*\}\}(?::\d+)?)').firstMatch(rawUrl);
  if (m != null) return (m.group(0)!, rawUrl.length == m.end ? '/' : rawUrl.substring(m.end));
  final slash = rawUrl.indexOf('/');
  // No scheme: "api.example.com/users" still starts with a host; "/users" is only a path.
  if (slash > 0) return (rawUrl.substring(0, slash), rawUrl.substring(slash));
  return ('', rawUrl);
}
