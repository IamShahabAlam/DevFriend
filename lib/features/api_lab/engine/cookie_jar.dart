/// In-memory cookie jar implementing the RFC 6265 subset the API Lab needs (spec §9.6): domain/path
/// matching, host-only cookies, Secure, Expires/Max-Age, replacement and bounded storage. Off by default and
/// isolated per scope (active environment / workspace). Nothing is persisted.
library;

final RegExp _ipv4Re = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');

bool _isIp(String host) => _ipv4Re.hasMatch(host) || host.contains(':');

class StoredCookie {
  StoredCookie({
    required this.name,
    required this.value,
    required this.domain,
    required this.hostOnly,
    required this.path,
    this.expires,
    this.secure = false,
    this.httpOnly = false,
    this.sameSite,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now().toUtc();

  final String name;
  final String value;

  /// Lower-case domain without a leading dot.
  final String domain;

  /// Sent only to exactly [domain] (no Domain attribute was given).
  final bool hostOnly;
  final String path;

  /// UTC expiry; null = session cookie.
  final DateTime? expires;
  final bool secure;
  final bool httpOnly;
  final String? sameSite;
  final DateTime createdAt;

  bool isExpired(DateTime now) => expires != null && !expires!.isAfter(now);

  StoredCookie _withCreated(DateTime created) => StoredCookie(
    name: name,
    value: value,
    domain: domain,
    hostOnly: hostOnly,
    path: path,
    expires: expires,
    secure: secure,
    httpOnly: httpOnly,
    sameSite: sameSite,
    createdAt: created,
  );

  @override
  String toString() => '$name=$value; Domain=$domain; Path=$path${secure ? '; Secure' : ''}';
}

/// RFC 6265 §5.1.4 default-path.
String defaultCookiePath(Uri uri) {
  final p = uri.path;
  if (p.isEmpty || !p.startsWith('/')) return '/';
  final last = p.lastIndexOf('/');
  if (last == 0) return '/';
  return p.substring(0, last);
}

/// RFC 6265 §5.1.3 domain-match.
bool cookieDomainMatches(String host, String domain) {
  final h = host.toLowerCase();
  final d = domain.toLowerCase();
  if (h == d) return true;
  if (_isIp(h)) return false;
  return h.endsWith('.$d');
}

/// RFC 6265 §5.1.4 path-match.
bool cookiePathMatches(String requestPath, String cookiePath) {
  final rp = requestPath.isEmpty ? '/' : requestPath;
  if (rp == cookiePath) return true;
  if (!rp.startsWith(cookiePath)) return false;
  if (cookiePath.endsWith('/')) return true;
  return rp.length > cookiePath.length && rp[cookiePath.length] == '/';
}

const List<String> _months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
final RegExp _dateDelims = RegExp(r'[\x09\x20-\x2F\x3B-\x40\x5B-\x60\x7B-\x7E]+');
final RegExp _timeRe = RegExp(r'^(\d{1,2}):(\d{1,2}):(\d{1,2})');
final RegExp _dayRe = RegExp(r'^(\d{1,2})(?:\D|$)');
final RegExp _yearRe = RegExp(r'^(\d{2,4})(?:\D|$)');

/// Lenient cookie-date parser (RFC 6265 §5.1.1). Returns UTC or null when invalid.
DateTime? parseCookieDate(String input) {
  int? hour, minute, second, day, month, year;
  for (final token in input.split(_dateDelims)) {
    if (token.isEmpty) continue;
    if (hour == null) {
      final m = _timeRe.firstMatch(token);
      if (m != null) {
        hour = int.parse(m.group(1)!);
        minute = int.parse(m.group(2)!);
        second = int.parse(m.group(3)!);
        continue;
      }
    }
    if (day == null) {
      final m = _dayRe.firstMatch(token);
      if (m != null && token.length <= 2) {
        day = int.parse(m.group(1)!);
        continue;
      }
    }
    if (month == null && token.length >= 3) {
      final i = _months.indexOf(token.substring(0, 3).toLowerCase());
      if (i >= 0) {
        month = i + 1;
        continue;
      }
    }
    if (year == null) {
      final m = _yearRe.firstMatch(token);
      if (m != null) {
        year = int.parse(m.group(1)!);
        continue;
      }
    }
  }
  if (hour == null || day == null || month == null || year == null) return null;
  if (year >= 70 && year <= 99) year += 1900;
  if (year >= 0 && year <= 69) year += 2000;
  if (day < 1 || day > 31 || year < 1601 || hour > 23 || minute! > 59 || second! > 59) return null;
  final d = DateTime.utc(year, month, day, hour, minute, second);
  if (d.day != day) return null; // e.g. 31 Feb
  return d;
}

/// Parses one `Set-Cookie` header received from [requestUri]. Returns null when the cookie must be
/// ignored (malformed, domain mismatch, public-suffix-like domain, Secure from an insecure origin).
StoredCookie? parseSetCookie(String header, Uri requestUri, {DateTime? now}) {
  final t = now ?? DateTime.now().toUtc();
  final parts = header.split(';');
  final nv = parts.first;
  final eq = nv.indexOf('=');
  if (eq <= 0) return null;
  final name = nv.substring(0, eq).trim();
  var value = nv.substring(eq + 1).trim();
  if (name.isEmpty) return null;
  if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) value = value.substring(1, value.length - 1);
  final host = requestUri.host.toLowerCase();
  if (host.isEmpty) return null;

  DateTime? expires;
  DateTime? maxAgeExpiry;
  var hasMaxAge = false;
  String? domainAttr;
  String? pathAttr;
  var secure = false;
  var httpOnly = false;
  String? sameSite;

  for (final raw in parts.skip(1)) {
    final a = raw.trim();
    if (a.isEmpty) continue;
    final i = a.indexOf('=');
    final key = (i < 0 ? a : a.substring(0, i)).trim().toLowerCase();
    final val = i < 0 ? '' : a.substring(i + 1).trim();
    switch (key) {
      case 'expires':
        final d = parseCookieDate(val);
        if (d != null) expires = d;
      case 'max-age':
        final n = int.tryParse(val);
        if (n != null && RegExp(r'^-?\d+$').hasMatch(val)) {
          hasMaxAge = true;
          maxAgeExpiry = n <= 0 ? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true) : t.add(Duration(seconds: n));
        }
      case 'domain':
        var d = val.toLowerCase();
        if (d.startsWith('.')) d = d.substring(1);
        if (d.isNotEmpty) domainAttr = d;
      case 'path':
        if (val.startsWith('/')) pathAttr = val;
      case 'secure':
        secure = true;
      case 'httponly':
        httpOnly = true;
      case 'samesite':
        sameSite = val;
    }
  }

  var hostOnly = true;
  var domain = host;
  if (domainAttr != null) {
    if (_isIp(host)) {
      if (domainAttr != host) return null;
    } else {
      if (!cookieDomainMatches(host, domainAttr)) return null;
      // Single-label domains ("com", "local") behave like public suffixes: reject unless exactly the host.
      if (!domainAttr.contains('.') && domainAttr != host) return null;
      hostOnly = false;
      domain = domainAttr;
    }
  }
  if (secure && requestUri.scheme != 'https') return null;

  return StoredCookie(
    name: name,
    value: value,
    domain: domain,
    hostOnly: hostOnly,
    path: pathAttr ?? defaultCookiePath(requestUri),
    expires: hasMaxAge ? maxAgeExpiry : expires,
    secure: secure,
    httpOnly: httpOnly,
    sameSite: sameSite,
    createdAt: t,
  );
}

/// One isolated, bounded, in-memory jar.
class ApiCookieJar {
  ApiCookieJar({DateTime Function()? clock, this.maxCookies = 3000, this.maxPerDomain = 50})
    : _clock = clock ?? (() => DateTime.now().toUtc());

  final DateTime Function() _clock;
  final int maxCookies;
  final int maxPerDomain;
  final List<StoredCookie> _cookies = [];

  /// Stores the `Set-Cookie` headers received from [uri]. Expired cookies delete their stored counterpart.
  void storeFrom(Uri uri, List<String> setCookieHeaders) {
    final now = _clock();
    for (final h in setCookieHeaders) {
      final c = parseSetCookie(h, uri, now: now);
      if (c == null) continue;
      final i = _cookies.indexWhere((x) => x.name == c.name && x.domain == c.domain && x.path == c.path);
      if (c.isExpired(now)) {
        if (i >= 0) _cookies.removeAt(i);
        continue;
      }
      if (i >= 0) {
        _cookies[i] = c._withCreated(_cookies[i].createdAt);
      } else {
        _cookies.add(c);
      }
      _enforceLimits(c.domain);
    }
  }

  void _enforceLimits(String domain) {
    final same = _cookies.where((c) => c.domain == domain).toList()..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    for (var i = 0; i < same.length - maxPerDomain; i++) {
      _cookies.remove(same[i]);
    }
    if (_cookies.length > maxCookies) {
      _cookies.sort((a, b) => a.createdAt.compareTo(b.createdAt));
      _cookies.removeRange(0, _cookies.length - maxCookies);
    }
  }

  void _purge() {
    final now = _clock();
    _cookies.removeWhere((c) => c.isExpired(now));
  }

  /// Cookies that apply to [uri], most specific path first.
  List<StoredCookie> cookiesFor(Uri uri) {
    _purge();
    final host = uri.host.toLowerCase();
    final path = uri.path.isEmpty ? '/' : uri.path;
    final out =
        _cookies.where((c) {
          if (c.hostOnly ? host != c.domain : !cookieDomainMatches(host, c.domain)) return false;
          if (!cookiePathMatches(path, c.path)) return false;
          if (c.secure && uri.scheme != 'https') return false;
          return true;
        }).toList()..sort((a, b) {
          final byPath = b.path.length.compareTo(a.path.length);
          return byPath != 0 ? byPath : a.createdAt.compareTo(b.createdAt);
        });
    return out;
  }

  /// `Cookie` header value for [uri], or null when no cookie applies.
  String? cookieHeaderFor(Uri uri) {
    final list = cookiesFor(uri);
    if (list.isEmpty) return null;
    return list.map((c) => '${c.name}=${c.value}').join('; ');
  }

  List<StoredCookie> all() {
    _purge();
    return List.unmodifiable(_cookies);
  }

  void remove({required String name, required String domain, String? path}) =>
      _cookies.removeWhere((c) => c.name == name && c.domain == domain && (path == null || c.path == path));

  void clear() => _cookies.clear();

  bool get isEmpty => all().isEmpty;
}

/// Jars isolated per scope (active environment id or `default`). In memory only.
class CookieJars {
  CookieJars({DateTime Function()? clock}) : _clock = clock;

  final DateTime Function()? _clock;
  final Map<String, ApiCookieJar> _jars = {};

  ApiCookieJar forScope(String scope) => _jars.putIfAbsent(scope, () => ApiCookieJar(clock: _clock));

  Iterable<String> get scopes => _jars.keys;

  void clearScope(String scope) => _jars[scope]?.clear();

  void clearAll() => _jars.clear();
}
