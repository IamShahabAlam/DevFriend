/// cURL command parser and sanitized cURL exporter (spec §9.4 "cURL", §9.2 API-15). Pure Dart.
///
/// The parser only *reads* the command text: nothing is executed, no shell expansion (`$VAR`, `$(...)`,
/// backticks) or command substitution is performed, `@file` references are recorded as required file
/// selections and never read, and insecure/proxy/certificate flags are flagged but never applied.
library;

import 'dart:convert';

import 'import_types.dart';
import 'model.dart';

/// Result of [parseCurl]. [request] is null when the text is not a usable cURL command (see [warnings]).
class CurlParseResult {
  CurlParseResult({this.request, List<ImportWarning>? warnings, List<String>? requiredFiles})
    : warnings = warnings ?? [],
      requiredFiles = requiredFiles ?? [];

  final ApiRequest? request;
  final List<ImportWarning> warnings;

  /// `@file` references from the command: the user must select these files explicitly before sending.
  final List<String> requiredFiles;

  bool get ok => request != null;
}

// ─────────────────────────────────────────────────────────────────────────────
// Tokenizer

class _Tokens {
  final List<String> tokens = [];
  bool expansionSeen = false;
  bool backtickSeen = false;
  String? stoppedAt; // shell operator that ended the command (pipe, redirect, ;, &&)
}

_Tokens _tokenize(String input) {
  final out = _Tokens();
  // Line continuations: POSIX backslash-newline and Windows cmd caret-newline.
  final s = input.replaceAll(RegExp(r'\\\r?\n'), ' ').replaceAll(RegExp(r'\^\r?\n'), ' ');
  final cur = StringBuffer();
  var inToken = false;
  var i = 0;

  void flush() {
    if (inToken) out.tokens.add(cur.toString());
    cur.clear();
    inToken = false;
  }

  while (i < s.length) {
    final c = s[i];
    if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
      flush();
      i++;
      continue;
    }
    if (!inToken && c == '#') {
      // Shell comment to end of line.
      while (i < s.length && s[i] != '\n') {
        i++;
      }
      continue;
    }
    if (c == '|' || c == ';' || c == '>' || c == '<' || (c == '&' && i + 1 < s.length && s[i + 1] == '&')) {
      flush();
      out.stoppedAt = c == '&' ? '&&' : c;
      break;
    }
    inToken = true;
    if (c == "'") {
      final end = s.indexOf("'", i + 1);
      if (end < 0) {
        cur.write(s.substring(i + 1));
        i = s.length;
      } else {
        cur.write(s.substring(i + 1, end));
        i = end + 1;
      }
      continue;
    }
    if (c == r'$' && i + 1 < s.length && s[i + 1] == "'") {
      // ANSI-C quoting.
      i += 2;
      while (i < s.length && s[i] != "'") {
        if (s[i] == r'\' && i + 1 < s.length) {
          final n = s[i + 1];
          i += 2;
          switch (n) {
            case 'n':
              cur.write('\n');
            case 't':
              cur.write('\t');
            case 'r':
              cur.write('\r');
            case '0':
              cur.write('\u0000');
            case 'x':
              final hex = RegExp(r'^[0-9a-fA-F]{1,2}').stringMatch(s.substring(i)) ?? '';
              if (hex.isEmpty) {
                cur.write(r'\x');
              } else {
                cur.writeCharCode(int.parse(hex, radix: 16));
                i += hex.length;
              }
            case 'u':
              final hex = RegExp(r'^[0-9a-fA-F]{1,4}').stringMatch(s.substring(i)) ?? '';
              if (hex.isEmpty) {
                cur.write(r'\u');
              } else {
                cur.writeCharCode(int.parse(hex, radix: 16));
                i += hex.length;
              }
            default:
              cur.write(n); // \\ \' \" and unknown escapes
          }
        } else {
          cur.write(s[i]);
          i++;
        }
      }
      i++; // closing quote
      continue;
    }
    if (c == '"') {
      i++;
      while (i < s.length && s[i] != '"') {
        final d = s[i];
        if (d == r'\' && i + 1 < s.length && r'$`"\'.contains(s[i + 1])) {
          cur.write(s[i + 1]);
          i += 2;
          continue;
        }
        if (d == r'$' && i + 1 < s.length && RegExp(r'[A-Za-z_{(]').hasMatch(s[i + 1])) out.expansionSeen = true;
        if (d == '`') out.backtickSeen = true;
        cur.write(d);
        i++;
      }
      i++; // closing quote
      continue;
    }
    if (c == r'\' && i + 1 < s.length) {
      cur.write(s[i + 1]);
      i += 2;
      continue;
    }
    if (c == r'$' && i + 1 < s.length && RegExp(r'[A-Za-z_{(]').hasMatch(s[i + 1])) out.expansionSeen = true;
    if (c == '`') out.backtickSeen = true;
    cur.write(c);
    i++;
  }
  flush();
  return out;
}

// ─────────────────────────────────────────────────────────────────────────────
// Flags

/// Short flags that take an argument.
const _shortWithArg = 'XHdFubAemoxETwrcKUyYzCDPQ';

/// Short boolean flags we recognise (others are reported as unknown).
const _shortBool = 'sSvLGIkfi0123462NnqgjlOJRZ#';

const _longWithArg = {
  'request',
  'header',
  'data',
  'data-ascii',
  'data-raw',
  'data-binary',
  'data-urlencode',
  'form',
  'form-string',
  'user',
  'cookie',
  'url',
  'user-agent',
  'referer',
  'max-time',
  'connect-timeout',
  'output',
  'proxy',
  'proxy-user',
  'cacert',
  'capath',
  'cert',
  'key',
  'pass',
  'resolve',
  'unix-socket',
  'abstract-unix-socket',
  'upload-file',
  'write-out',
  'range',
  'cookie-jar',
  'config',
  'retry',
  'retry-delay',
  'retry-max-time',
  'interface',
  'local-port',
  'limit-rate',
  'max-filesize',
  'max-redirs',
  'proxy-header',
  'preproxy',
  'socks4',
  'socks4a',
  'socks5',
  'socks5-hostname',
  'cert-type',
  'key-type',
  'ciphers',
  'connect-to',
  'dns-servers',
  'doh-url',
  'oauth2-bearer',
  'aws-sigv4',
  'json',
  'url-query',
  'variable',
  'expand-url',
  'trace',
  'trace-ascii',
  'dump-header',
  'stderr',
  'proxy-cacert',
  'proxy-cert',
  'proxy-key',
  'pinnedpubkey',
  'crlfile',
  'netrc-file',
};

const _insecureOrTransport = {
  'insecure',
  'proxy',
  'proxy-user',
  'proxy-header',
  'proxy-insecure',
  'proxy-cacert',
  'proxy-cert',
  'proxy-key',
  'preproxy',
  'socks4',
  'socks4a',
  'socks5',
  'socks5-hostname',
  'noproxy',
  'proxytunnel',
  'cacert',
  'capath',
  'cert',
  'key',
  'pass',
  'cert-type',
  'key-type',
  'resolve',
  'unix-socket',
  'abstract-unix-socket',
  'connect-to',
  'dns-servers',
  'doh-url',
  'interface',
  'local-port',
  'ciphers',
  'pinnedpubkey',
  'crlfile',
  'ssl-no-revoke',
  'tlsv1',
  'tlsv1.0',
  'tlsv1.1',
  'tlsv1.2',
  'tlsv1.3',
  'sslv2',
  'sslv3',
  'ssl-allow-beast',
  'netrc',
  'netrc-file',
  'netrc-optional',
  'negotiate',
  'ntlm',
  'ntlm-wb',
  'digest',
  'anyauth',
  'aws-sigv4',
  'delegation',
  'location-trusted',
  'unrestricted-auth',
};

const _harmless = {
  'silent',
  'show-error',
  'verbose',
  'include',
  'fail',
  'fail-with-body',
  'no-progress-meter',
  'progress-bar',
  'output',
  'remote-name',
  'remote-name-all',
  'write-out',
  'compressed',
  'http1.0',
  'http1.1',
  'http2',
  'http2-prior-knowledge',
  'http3',
  'globoff',
  'no-buffer',
  'no-keepalive',
  'keepalive-time',
  'retry',
  'retry-delay',
  'retry-max-time',
  'retry-connrefused',
  'retry-all-errors',
  'trace',
  'trace-ascii',
  'stderr',
  'dump-header',
  'create-dirs',
  'limit-rate',
  'max-filesize',
  'remote-time',
  'ipv4',
  'ipv6',
  'path-as-is',
  'tcp-nodelay',
  'raw',
  'styled-output',
  'no-styled-output',
  'max-redirs',
  'cookie-jar',
  'config',
  'trace-time',
};

const _shortToLong = {
  'X': 'request',
  'H': 'header',
  'd': 'data',
  'F': 'form',
  'u': 'user',
  'b': 'cookie',
  'A': 'user-agent',
  'e': 'referer',
  'm': 'max-time',
  'o': 'output',
  'x': 'proxy',
  'E': 'cert',
  'T': 'upload-file',
  'w': 'write-out',
  'r': 'range',
  'c': 'cookie-jar',
  'K': 'config',
  'U': 'proxy-user',
  'D': 'dump-header',
  's': 'silent',
  'S': 'show-error',
  'v': 'verbose',
  'L': 'location',
  'G': 'get',
  'I': 'head',
  'k': 'insecure',
  'f': 'fail',
  'i': 'include',
  'O': 'remote-name',
  'g': 'globoff',
  'N': 'no-buffer',
  '4': 'ipv4',
  '6': 'ipv6',
  '0': 'http1.0',
  'Z': 'parallel',
  'j': 'junk-session-cookies',
  'J': 'remote-header-name',
  'R': 'remote-time',
  'n': 'netrc',
  'q': 'disable',
  '#': 'progress-bar',
  'l': 'list-only',
  'C': 'continue-at',
  'P': 'ftp-port',
  'Q': 'quote',
  'y': 'speed-time',
  'Y': 'speed-limit',
  'z': 'time-cond',
  '1': 'tlsv1',
  '2': 'sslv2',
  '3': 'sslv3',
};

class _DataItem {
  _DataItem(this.kind, this.value);

  /// data (ascii), raw, binary, urlencode
  final String kind;
  final String value;
}

class _FormItem {
  _FormItem(this.value, {required this.literal});
  final String value;
  final bool literal; // --form-string
}

/// Parses a cURL command into a request preview. Never executes anything.
CurlParseResult parseCurl(String command) {
  final warnings = <ImportWarning>[];
  final files = <String>[];
  var text = command.trim();
  // Tolerate a pasted shell prompt.
  text = text.replaceFirst(RegExp(r'^(\$|>|PS [^>]*>)\s+'), '');
  if (text.isEmpty) {
    return CurlParseResult(warnings: [const ImportWarning('Paste a cURL command.', severity: ImportSeverity.error)]);
  }
  final tk = _tokenize(text);
  final t = tk.tokens;
  if (t.isEmpty || !RegExp(r'^curl(\.exe)?$', caseSensitive: false).hasMatch(t.first.split(RegExp(r'[/\\]')).last)) {
    return CurlParseResult(
      warnings: [
        const ImportWarning(
          'This does not look like a cURL command (it must start with "curl").',
          severity: ImportSeverity.error,
        ),
      ],
    );
  }
  if (tk.expansionSeen || tk.backtickSeen) {
    warnings.add(
      const ImportWarning(
        r'Shell expansion ($VAR, ${...}, $(...) or backticks) is never performed. Those parts were kept as literal text: replace them with values or {{variables}}.',
      ),
    );
  }
  if (tk.stoppedAt != null) {
    warnings.add(
      ImportWarning(
        'Parsing stopped at the shell operator "${tk.stoppedAt}": pipes, redirects and chained commands are ignored.',
      ),
    );
  }

  String? method;
  String? url;
  final extraUrls = <String>[];
  final headers = <KvRow>[];
  final data = <_DataItem>[];
  final forms = <_FormItem>[];
  String? user;
  var followRedirects = false;
  var getMode = false;
  var head = false;
  int? maxTimeMs;
  int? connectTimeoutMs;
  String? uploadFile;
  var sawCompressed = false;
  final ignored = <String>{};

  void flagUnsafe(String flag) => warnings.add(
    ImportWarning(
      '"$flag" is flagged and not applied: DevFriend never weakens TLS, uses proxies or alternative transports from an imported command.',
    ),
  );

  int? seconds(String v, String flag) {
    final d = double.tryParse(v.trim());
    if (d == null || d <= 0) {
      warnings.add(ImportWarning('Ignored invalid $flag value "$v".'));
      return null;
    }
    final ms = (d * 1000).round();
    final clamped = ms.clamp(RequestSettings.minTimeoutMs, RequestSettings.maxTimeoutMs);
    if (clamped != ms) {
      warnings.add(
        ImportWarning('$flag ${v}s was clamped to the supported 1-300 s range.', severity: ImportSeverity.info),
      );
    }
    return clamped;
  }

  void handle(String name, String? arg, String display) {
    switch (name) {
      case 'request':
        method = arg!.trim().toUpperCase();
      case 'header':
        final h = arg!;
        final colon = h.indexOf(':');
        if (colon < 0) {
          if (h.trimRight().endsWith(';')) {
            headers.add(KvRow(key: h.trim().substring(0, h.trim().length - 1).trim(), value: ''));
          } else if (h.startsWith('@')) {
            files.add(h.substring(1));
            warnings.add(ImportWarning('Header file "${h.substring(1)}" is not read; add those headers manually.'));
          } else {
            warnings.add(ImportWarning('Ignored malformed header "$h".'));
          }
        } else {
          final k = h.substring(0, colon).trim();
          final v = h.substring(colon + 1).trim();
          if (v.isEmpty) {
            warnings.add(
              ImportWarning(
                '"$k:" removes a default header in curl; it was not converted.',
                severity: ImportSeverity.info,
              ),
            );
          } else {
            headers.add(KvRow(key: k, value: v));
          }
        }
      case 'data' || 'data-ascii':
        data.add(_DataItem('data', arg!));
      case 'data-raw':
        data.add(_DataItem('raw', arg!));
      case 'data-binary':
        data.add(_DataItem('binary', arg!));
      case 'data-urlencode':
        data.add(_DataItem('urlencode', arg!));
      case 'json':
        data.add(_DataItem('raw', arg!));
        if (!headers.any((h) => h.key.toLowerCase() == 'content-type')) {
          headers.add(KvRow(key: 'Content-Type', value: 'application/json'));
        }
        if (!headers.any((h) => h.key.toLowerCase() == 'accept')) {
          headers.add(KvRow(key: 'Accept', value: 'application/json'));
        }
      case 'form':
        forms.add(_FormItem(arg!, literal: false));
      case 'form-string':
        forms.add(_FormItem(arg!, literal: true));
      case 'user':
        user = arg;
      case 'oauth2-bearer':
        headers.add(KvRow(key: 'Authorization', value: 'Bearer ${arg!}'));
      case 'cookie':
        if (arg!.contains('=')) {
          headers.add(KvRow(key: 'Cookie', value: arg));
        } else {
          warnings.add(ImportWarning('Cookie file "$arg" is not read; add a Cookie header manually.'));
        }
      case 'url':
        if (url == null) {
          url = arg;
        } else {
          extraUrls.add(arg!);
        }
      case 'url-query':
        data.add(_DataItem('urlquery', arg!));
      case 'user-agent':
        headers.add(KvRow(key: 'User-Agent', value: arg!));
      case 'referer':
        headers.add(KvRow(key: 'Referer', value: arg!));
      case 'location':
        followRedirects = true;
      case 'get':
        getMode = true;
      case 'head':
        head = true;
      case 'max-time':
        maxTimeMs = seconds(arg!, display);
      case 'connect-timeout':
        connectTimeoutMs = seconds(arg!, display);
      case 'upload-file':
        uploadFile = arg;
      case 'compressed':
        sawCompressed = true;
      default:
        if (_insecureOrTransport.contains(name)) {
          flagUnsafe(display);
        } else if (_harmless.contains(name)) {
          ignored.add(display);
        } else {
          warnings.add(ImportWarning('Unsupported option "$display" was ignored.'));
        }
    }
  }

  var i = 1;
  var endOfOptions = false;
  while (i < t.length) {
    final tok = t[i];
    if (!endOfOptions && tok == '--') {
      endOfOptions = true;
      i++;
      continue;
    }
    if (!endOfOptions && tok.startsWith('--') && tok.length > 2) {
      var name = tok.substring(2);
      String? arg;
      final eq = name.indexOf('=');
      if (eq > 0 && _longWithArg.contains(name.substring(0, eq))) {
        arg = name.substring(eq + 1);
        name = name.substring(0, eq);
      }
      if (name.startsWith('no-') && !_harmless.contains(name) && !_insecureOrTransport.contains(name)) {
        ignored.add(tok);
        i++;
        continue;
      }
      if (_longWithArg.contains(name) && arg == null) {
        if (i + 1 >= t.length) {
          warnings.add(ImportWarning('Option "$tok" is missing its value.'));
          break;
        }
        arg = t[i + 1];
        i++;
      }
      handle(name, arg, tok);
      i++;
      continue;
    }
    if (!endOfOptions && tok.startsWith('-') && tok.length > 1) {
      var j = 1;
      while (j < tok.length) {
        final ch = tok[j];
        final long = _shortToLong[ch];
        if (_shortWithArg.contains(ch)) {
          String? arg;
          if (j + 1 < tok.length) {
            arg = tok.substring(j + 1);
          } else if (i + 1 < t.length) {
            arg = t[i + 1];
            i++;
          } else {
            warnings.add(ImportWarning('Option "-$ch" is missing its value.'));
          }
          if (arg != null) handle(long ?? ch, arg, '-$ch');
          break;
        }
        if (_shortBool.contains(ch) || long != null) {
          handle(long ?? ch, null, '-$ch');
        } else {
          warnings.add(ImportWarning('Unsupported option "-$ch" was ignored.'));
        }
        j++;
      }
      i++;
      continue;
    }
    if (url == null) {
      url = tok;
    } else {
      extraUrls.add(tok);
    }
    i++;
  }

  if (ignored.isNotEmpty) {
    warnings.add(
      ImportWarning('Output/diagnostic options ignored: ${ignored.join(', ')}.', severity: ImportSeverity.info),
    );
  }
  if (sawCompressed) {
    warnings.add(
      const ImportWarning('--compressed: responses are decompressed automatically.', severity: ImportSeverity.info),
    );
  }
  if (extraUrls.isNotEmpty) {
    warnings.add(ImportWarning('Only the first URL is used; ignored: ${extraUrls.join(', ')}.'));
  }
  if (url == null || url!.trim().isEmpty) {
    return CurlParseResult(
      warnings: [
        ...warnings,
        const ImportWarning('No URL found in the command.', severity: ImportSeverity.error),
      ],
      requiredFiles: files,
    );
  }

  var rawUrl = url!.trim();
  if (!RegExp(r'^[A-Za-z][A-Za-z0-9+.\-]*://').hasMatch(rawUrl) && !rawUrl.startsWith('{{')) {
    rawUrl = 'http://$rawUrl';
    warnings.add(
      const ImportWarning(
        'The URL has no scheme; curl defaults to http://, which was added.',
        severity: ImportSeverity.info,
      ),
    );
  }

  final req = ApiRequest(name: 'Imported request');
  req.setRawUrl(rawUrl);
  req.headers = headers;
  req.settings.followRedirects = followRedirects;
  if (!followRedirects) {
    warnings.add(
      const ImportWarning(
        'No -L flag: redirects will not be followed, as in curl. Change this in Settings.',
        severity: ImportSeverity.info,
      ),
    );
  }
  final timeout = maxTimeMs ?? connectTimeoutMs;
  if (timeout != null) req.settings.timeoutMs = timeout;

  if (user != null) {
    final u = user!;
    final colon = u.indexOf(':');
    req.auth = ApiAuth(
      type: AuthTypes.basic,
      values: {'username': colon < 0 ? u : u.substring(0, colon), 'password': colon < 0 ? '' : u.substring(colon + 1)},
    );
    if (colon < 0) {
      warnings.add(const ImportWarning('-u has no password (curl would prompt for it). Enter it in the Auth tab.'));
    }
  }

  String? contentType() {
    for (final h in req.headers) {
      if (h.key.toLowerCase() == 'content-type') return h.value.toLowerCase();
    }
    return null;
  }

  // URL query additions (--url-query) and -G data.
  final queryItems = data.where((d) => d.kind == 'urlquery').toList();
  data.removeWhere((d) => d.kind == 'urlquery');
  for (final q in queryItems) {
    req.query.addAll(_queryRowsFrom(_DataItem('urlencode', q.value), warnings, files));
  }

  var hasBody = false;
  if (forms.isNotEmpty) {
    hasBody = true;
    if (data.isNotEmpty) {
      warnings.add(const ImportWarning('Both -d and -F were given (curl rejects this); the form fields were used.'));
    }
    req.body.mode = BodyMode.formdata;
    for (final f in forms) {
      req.body.formdata.add(_formRow(f, warnings, files));
    }
    final ctIdx = req.headers.indexWhere(
      (h) => h.key.toLowerCase() == 'content-type' && h.value.toLowerCase().startsWith('multipart/'),
    );
    if (ctIdx >= 0 && !req.headers[ctIdx].value.contains('boundary=')) {
      req.headers.removeAt(ctIdx);
      warnings.add(
        const ImportWarning(
          'Removed the manual multipart Content-Type header: the boundary is set automatically.',
          severity: ImportSeverity.info,
        ),
      );
    }
  } else if (data.isNotEmpty && getMode) {
    for (final d in data) {
      req.query.addAll(_queryRowsFrom(d, warnings, files));
    }
  } else if (data.isNotEmpty) {
    hasBody = true;
    final fileItems = data.where((d) => d.kind != 'raw' && d.kind != 'urlencode' && d.value.startsWith('@')).toList();
    if (fileItems.length == 1 && data.length == 1) {
      final path = fileItems.single.value.substring(1);
      files.add(path);
      req.body
        ..mode = BodyMode.file
        ..fileSrc = path
        ..fileName = path.split(RegExp(r'[/\\]')).last;
      warnings.add(
        ImportWarning(
          'The body comes from the file "$path". Select the file before sending; DevFriend never reads paths from a command.',
        ),
      );
    } else {
      for (final f in fileItems) {
        final path = f.value.substring(1);
        files.add(path);
        warnings.add(ImportWarning('Data from the file "$path" was not read and is missing from the body.'));
      }
      final rest = data.where((d) => !fileItems.contains(d)).toList();
      final ct = contentType();
      final joined = rest.map((d) => d.kind == 'urlencode' ? _encodeUrlencodeItem(d.value) : d.value).join('&');
      final looksJson = _looksJson(joined);
      final isForm = ct == null ? !looksJson : ct.contains('x-www-form-urlencoded');
      if (isForm && rest.every((d) => d.kind == 'urlencode' || d.value.contains('=') || d.value.isEmpty)) {
        req.body.mode = BodyMode.urlencoded;
        for (final d in rest) {
          req.body.urlencoded.addAll(_queryRowsFrom(d, warnings, files, decode: true));
        }
        if (ct != null) {
          req.headers.removeWhere(
            (h) => h.key.toLowerCase() == 'content-type' && h.value.toLowerCase().contains('x-www-form-urlencoded'),
          );
        }
      } else {
        req.body
          ..mode = BodyMode.raw
          ..raw = joined
          ..language = ct == null
              ? (looksJson ? 'json' : 'text')
              : ct.contains('json')
              ? 'json'
              : ct.contains('xml')
              ? 'xml'
              : ct.contains('html')
              ? 'html'
              : 'text';
        if (ct == null && looksJson) {
          warnings.add(
            const ImportWarning(
              'The data looks like JSON but no Content-Type was given (curl would send application/x-www-form-urlencoded). Add a Content-Type header if the server needs one.',
              severity: ImportSeverity.info,
            ),
          );
        }
      }
    }
  }
  if (uploadFile != null) {
    files.add(uploadFile!);
    hasBody = true;
    req.body
      ..mode = BodyMode.file
      ..fileSrc = uploadFile
      ..fileName = uploadFile!.split(RegExp(r'[/\\]')).last;
    warnings.add(ImportWarning('The upload file "$uploadFile" must be selected before sending.'));
  }

  req.method = method ?? (head ? 'HEAD' : (uploadFile != null ? 'PUT' : (hasBody ? 'POST' : 'GET')));
  if (!isHttpToken(req.method)) {
    warnings.add(
      ImportWarning('"${req.method}" is not a valid HTTP method; GET was used.', severity: ImportSeverity.error),
    );
    req.method = 'GET';
  }
  req.name = '${req.method} ${_pathOf(req.url)}';
  return CurlParseResult(request: req, warnings: warnings, requiredFiles: files);
}

bool _looksJson(String s) {
  final t = s.trim();
  if (!(t.startsWith('{') || t.startsWith('['))) return false;
  try {
    jsonDecode(t);
    return true;
  } catch (_) {
    return t.startsWith('{'); // intentionally invalid JSON still reads as JSON
  }
}

String _pathOf(String base) {
  final noScheme = base.replaceFirst(RegExp(r'^[A-Za-z][A-Za-z0-9+.\-]*://'), '');
  final slash = noScheme.indexOf('/');
  return slash < 0 ? '/' : noScheme.substring(slash);
}

String _safeDecode(String s) {
  try {
    return Uri.decodeQueryComponent(s);
  } catch (_) {
    return s;
  }
}

String _encodeUrlencodeItem(String v) {
  final eq = v.indexOf('=');
  if (eq < 0) return Uri.encodeQueryComponent(v);
  if (eq == 0) return Uri.encodeQueryComponent(v.substring(1));
  return '${v.substring(0, eq)}=${Uri.encodeQueryComponent(v.substring(eq + 1))}';
}

/// Rows from a data item. For body rows (`decode` = true) values are stored decoded (the engine encodes
/// on send); query rows keep the written encoding.
List<KvRow> _queryRowsFrom(_DataItem d, List<ImportWarning> warnings, List<String> files, {bool decode = false}) {
  if (d.kind == 'urlencode') {
    final v = d.value;
    final at = v.indexOf('@');
    final eq = v.indexOf('=');
    if (at >= 0 && (eq < 0 || at < eq)) {
      final path = v.substring(at + 1);
      files.add(path);
      warnings.add(ImportWarning('--data-urlencode content from the file "$path" was not read.'));
      return [
        KvRow(key: v.substring(0, at), value: '', extra: {'fileSrc': path}),
      ];
    }
    if (eq < 0) {
      return [
        KvRow(key: decode ? v : Uri.encodeQueryComponent(v), value: '', extra: {'noEquals': true}),
      ];
    }
    final name = v.substring(0, eq);
    final content = v.substring(eq + 1);
    if (name.isEmpty) {
      return [
        KvRow(key: decode ? content : Uri.encodeQueryComponent(content), value: '', extra: {'noEquals': true}),
      ];
    }
    return [KvRow(key: name, value: decode ? content : Uri.encodeQueryComponent(content))];
  }
  if (d.value.startsWith('@') && d.kind != 'raw') {
    final path = d.value.substring(1);
    files.add(path);
    warnings.add(ImportWarning('Data from the file "$path" was not read.'));
    return [];
  }
  final rows = parseQueryString(d.value);
  if (!decode) return rows;
  for (final r in rows) {
    r.key = _safeDecode(r.key);
    r.value = _safeDecode(r.value);
  }
  return rows;
}

KvRow _formRow(_FormItem f, List<ImportWarning> warnings, List<String> files) {
  final eq = f.value.indexOf('=');
  if (eq < 0) {
    warnings.add(ImportWarning('Ignored malformed form field "${f.value}".'));
    return KvRow(key: f.value, value: '', type: 'text', enabled: false);
  }
  final name = f.value.substring(0, eq);
  var rest = f.value.substring(eq + 1);
  if (f.literal) return KvRow(key: name, value: rest, type: 'text');
  String? type;
  String? fileName;
  // Parameters after ';' (type=, filename=) apply to file and text parts.
  final parts = rest.split(';');
  rest = parts.first;
  for (final p in parts.skip(1)) {
    final kv = p.split('=');
    if (kv.length < 2) continue;
    final k = kv.first.trim().toLowerCase();
    final v = kv.sublist(1).join('=').trim().replaceAll('"', '');
    if (k == 'type') type = v;
    if (k == 'filename') fileName = v;
  }
  if (rest.startsWith('@') || rest.startsWith('<')) {
    final path = rest.substring(1);
    files.add(path);
    warnings.add(ImportWarning('Form field "$name" uses the file "$path": select it before sending.'));
    return KvRow(
      key: name,
      value: '',
      type: 'file',
      src: path,
      fileName: fileName ?? path.split(RegExp(r'[/\\]')).last,
      contentType: type,
    );
  }
  return KvRow(key: name, value: rest, type: 'text', contentType: type);
}

// ─────────────────────────────────────────────────────────────────────────────
// Export

const _sensitiveHeaderNames = {'authorization', 'proxy-authorization', 'cookie', 'x-api-key', 'x-auth-token'};

/// True for headers whose values are credentials (exact names, or names containing token/secret/key/password).
bool isSensitiveHeaderName(String name) {
  final n = name.toLowerCase();
  return _sensitiveHeaderNames.contains(n) ||
      n.contains('token') ||
      n.contains('secret') ||
      n.contains('password') ||
      RegExp(r'(^|[-_])(api)?key($|[-_])').hasMatch(n) ||
      n.contains('apikey');
}

/// POSIX single-quote quoting: `it's` -> `'it'\''s'`.
String shellQuote(String s) => "'${s.replaceAll("'", r"'\''")}'";

/// Generates a cURL command for [r] (API-15).
///
/// With [sanitize] (default) secret values that are not pure `{{variable}}` references, and values of
/// sensitive headers, are replaced by `<redacted>`. Auth is exported only for the supported types that map
/// to plain HTTP (Basic `-u`, Bearer and OAuth 2.0 access token as an Authorization header, API key as a
/// header or query parameter); inherited auth (null) and unsupported types are omitted because curl has no
/// equivalent and a comment would not be valid inside the command. File parts use the file name only
/// (`@name`) since private paths are not meaningful elsewhere.
String exportCurl(ApiRequest r, {bool sanitize = true}) {
  String secret(String v) => !sanitize || v.isEmpty || isPureReference(v) ? v : '<redacted>';
  final parts = <String>['curl'];
  final method = r.method.toUpperCase();
  final hasBody = !r.body.disabled && r.body.mode != BodyMode.none;
  if (method == 'HEAD') {
    parts.add('--head');
  } else if (method != 'GET' || hasBody) {
    parts.add('-X $method');
  }

  final query = [for (final q in r.query) q.copy()];
  final headers = <MapEntry<String, String>>[];
  for (final h in r.headers.where((h) => h.enabled && h.key.isNotEmpty)) {
    headers.add(MapEntry(h.key, isSensitiveHeaderName(h.key) ? secret(h.value) : h.value));
  }
  bool hasHeader(String n) => headers.any((h) => h.key.toLowerCase() == n.toLowerCase());

  String? userArg;
  final a = r.auth;
  if (a != null) {
    switch (a.type) {
      case AuthTypes.basic:
        userArg = '${a.v('username')}:${secret(a.v('password'))}';
      case AuthTypes.bearer:
        if (!hasHeader('authorization')) headers.add(MapEntry('Authorization', 'Bearer ${secret(a.v('token'))}'));
      case AuthTypes.apikey:
        final key = a.v('key');
        if (key.isNotEmpty) {
          if (a.v('in', 'header') == 'query') {
            query.add(KvRow(key: key, value: secret(a.v('value'))));
          } else if (!hasHeader(key)) {
            headers.add(MapEntry(key, secret(a.v('value'))));
          }
        }
      case AuthTypes.oauth2:
        final tok = a.v('accessToken');
        if (tok.isNotEmpty && !hasHeader('authorization')) {
          final prefix = a.v('headerPrefix', 'Bearer');
          headers.add(MapEntry('Authorization', '${prefix.isEmpty ? '' : '$prefix '}${secret(tok)}'));
        }
      default:
        break; // inherit, noauth and unsupported types: nothing to export
    }
  }

  parts.add(shellQuote(composeRawUrl(r.url, query, fragment: r.fragment)));

  final bodyArgs = <String>[];
  if (hasBody) {
    final b = r.body;
    switch (b.mode) {
      case BodyMode.raw:
        if (!hasHeader('content-type') && b.suggestedContentType != null) {
          headers.add(MapEntry('Content-Type', b.suggestedContentType!));
        }
        bodyArgs.add('--data-raw ${shellQuote(b.raw)}');
      case BodyMode.urlencoded:
        for (final f in b.urlencoded.where((f) => f.enabled)) {
          bodyArgs.add('--data-urlencode ${shellQuote('${f.key}=${f.value}')}');
        }
      case BodyMode.formdata:
        for (final f in b.formdata.where((f) => f.enabled)) {
          if (f.isFile) {
            final name = f.fileName ?? (f.src ?? 'file').split(RegExp(r'[/\\]')).last;
            bodyArgs.add('-F ${shellQuote('${f.key}=@$name${f.contentType != null ? ';type=${f.contentType}' : ''}')}');
          } else {
            bodyArgs.add('--form-string ${shellQuote('${f.key}=${f.value}')}');
          }
        }
      case BodyMode.file:
        final name = b.fileName ?? (b.fileSrc ?? 'body.bin').split(RegExp(r'[/\\]')).last;
        bodyArgs.add('--data-binary ${shellQuote('@$name')}');
      case BodyMode.graphql:
        if (!hasHeader('content-type')) headers.add(const MapEntry('Content-Type', 'application/json'));
        Object? vars;
        if (b.graphqlVariables.trim().isNotEmpty) {
          try {
            vars = jsonDecode(b.graphqlVariables);
          } catch (_) {
            vars = null;
          }
        }
        bodyArgs.add('--data-raw ${shellQuote(jsonEncode({'query': b.graphqlQuery, 'variables': ?vars}))}');
      case BodyMode.none:
        break;
    }
  }

  for (final h in headers) {
    parts.add('-H ${shellQuote('${h.key}: ${h.value}')}');
  }
  if (userArg != null) parts.add('-u ${shellQuote(userArg)}');
  parts.addAll(bodyArgs);
  if (r.settings.followRedirects) parts.add('-L');
  if (r.settings.timeoutMs != null) {
    parts.add('--max-time ${(r.settings.effectiveTimeoutMs / 1000).toStringAsFixed(0)}');
  }
  return parts.join(' \\\n  ');
}
