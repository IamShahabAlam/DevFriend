import 'dart:convert';

import 'codec_tools.dart';

/// KIT-06 JWT inspection. Decoding only: the signature is NOT verified and a decoded token never
/// implies authorization.
enum JwtKind { jws, jwe }

enum ClaimTimeStatus { ok, expired, notYetValid, issuedInFuture }

class JwtTimeClaim {
  const JwtTimeClaim(this.name, this.label, this.raw, this.time);
  final String name; // exp / nbf / iat
  final String label;
  final Object? raw;
  final DateTime? time; // UTC; null when the claim is not a valid NumericDate
}

class JwtDecoded {
  JwtDecoded({
    required this.kind,
    required this.header,
    required this.headerJson,
    this.payload,
    this.payloadJson,
    this.payloadText,
    this.signatureLength = 0,
    this.timeClaims = const [],
    this.warnings = const [],
    this.status = const [],
  });

  final JwtKind kind;
  final Map<String, dynamic> header;
  final String headerJson; // pretty
  final Map<String, dynamic>? payload;
  final String? payloadJson; // pretty
  final String? payloadText; // non-JSON payload (rare, allowed by JWS)
  final int signatureLength; // bytes
  final List<JwtTimeClaim> timeClaims;
  final List<String> warnings;
  final List<ClaimTimeStatus> status;

  String? get algorithm => header['alg'] as String?;
  bool get expired => status.contains(ClaimTimeStatus.expired);
  bool get notYetValid => status.contains(ClaimTimeStatus.notYetValid);
}

class JwtError implements Exception {
  const JwtError(this.message);
  final String message;
  @override
  String toString() => message;
}

class JwtTools {
  JwtTools._();

  static const _pretty = JsonEncoder.withIndent('  ');

  /// Decodes [token] (optionally prefixed with `Bearer `). [now] is injectable for tests.
  static JwtDecoded decode(String token, {DateTime? now}) {
    var t = token.trim();
    if (t.toLowerCase().startsWith('bearer ')) t = t.substring(7).trim();
    if (t.isEmpty) throw const JwtError('Paste a JWT to decode.');
    if (RegExp(r'\s').hasMatch(t)) throw const JwtError('A JWT cannot contain spaces or line breaks.');
    final parts = t.split('.');
    if (parts.length == 5) return _jwe(parts);
    if (parts.length != 3) {
      throw JwtError('Malformed token: a signed JWT (JWS) has 3 parts separated by "." and an encrypted JWT (JWE) has 5; this has ${parts.length}.');
    }
    final header = _jsonObject(parts[0], 'header');
    if (header.containsKey('enc')) throw const JwtError('The header has "enc", which marks an encrypted token (JWE), but it has only 3 parts. The token is malformed.');
    final payloadBytes = _b64(parts[1], 'payload');
    Map<String, dynamic>? payload;
    String? payloadText;
    final text = Base64Tools.tryUtf8(payloadBytes);
    if (text == null) throw const JwtError('The payload is not UTF-8 text.');
    try {
      final v = jsonDecode(text);
      if (v is Map<String, dynamic>) {
        payload = v;
      } else {
        payloadText = text;
      }
    } on FormatException {
      payloadText = text;
    }
    final sig = parts[2].isEmpty ? <int>[] : _b64(parts[2], 'signature');
    final warnings = <String>[];
    final alg = header['alg'];
    if (alg == null) warnings.add('The header has no "alg" (algorithm).');
    if (alg is String && alg.toLowerCase() == 'none') warnings.add('alg is "none": the token is unsigned and must never be trusted.');
    if (sig.isEmpty && alg is String && alg.toLowerCase() != 'none') warnings.add('The signature part is empty although alg is "$alg".');
    if (payloadText != null) warnings.add('The payload is not a JSON object, so it has no standard claims.');

    final claims = <JwtTimeClaim>[];
    final status = <ClaimTimeStatus>[];
    final n = (now ?? DateTime.now()).toUtc();
    if (payload != null) {
      for (final (name, label) in const [('exp', 'Expires'), ('nbf', 'Not before'), ('iat', 'Issued at')]) {
        if (!payload.containsKey(name)) continue;
        final raw = payload[name];
        final time = _numericDate(raw);
        if (time == null) warnings.add('"$name" is not a valid NumericDate (seconds since 1970-01-01 UTC).');
        if (time != null && raw is num && raw.abs() > 1e11) warnings.add('"$name" looks like milliseconds; JWT dates must be in seconds.');
        claims.add(JwtTimeClaim(name, label, raw, time));
        if (time == null) continue;
        if (name == 'exp' && !n.isBefore(time)) status.add(ClaimTimeStatus.expired);
        if (name == 'nbf' && n.isBefore(time)) status.add(ClaimTimeStatus.notYetValid);
        if (name == 'iat' && time.isAfter(n.add(const Duration(minutes: 5)))) status.add(ClaimTimeStatus.issuedInFuture);
      }
    }
    return JwtDecoded(
      kind: JwtKind.jws,
      header: header,
      headerJson: _pretty.convert(header),
      payload: payload,
      payloadJson: payload == null ? null : _pretty.convert(payload),
      payloadText: payloadText,
      signatureLength: sig.length,
      timeClaims: claims,
      warnings: warnings,
      status: status,
    );
  }

  static JwtDecoded _jwe(List<String> parts) {
    final header = _jsonObject(parts[0], 'protected header');
    return JwtDecoded(
      kind: JwtKind.jwe,
      header: header,
      headerJson: _pretty.convert(header),
      warnings: [
        'This is an encrypted JWT (JWE, 5 parts). Its claims are encrypted and cannot be read without the recipient\'s key, which DevFriend does not support. Only the protected header is shown.',
        if (!header.containsKey('enc')) 'The protected header has no "enc" value, which a JWE requires.',
      ],
    );
  }

  static DateTime? _numericDate(Object? v) {
    if (v is! num || !v.isFinite) return null;
    final ms = (v * 1000).round();
    if (ms.abs() > 8640000000000000) return null;
    return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }

  static List<int> _b64(String part, String what) {
    if (part.isEmpty) throw JwtError('The $what part is empty.');
    try {
      // Compact serialization omits padding; tolerate it if present.
      return Base64Tools.decode(part.replaceAll('=', ''), urlSafe: true);
    } on Base64Error catch (e) {
      throw JwtError('The $what is not valid Base64URL: ${e.message}.');
    }
  }

  static Map<String, dynamic> _jsonObject(String part, String what) {
    final bytes = _b64(part, what);
    final text = Base64Tools.tryUtf8(bytes);
    if (text == null) throw JwtError('The $what is not UTF-8 text.');
    try {
      final v = jsonDecode(text);
      if (v is Map<String, dynamic>) return v;
      throw JwtError('The $what is JSON but not an object.');
    } on FormatException {
      throw JwtError('The $what is not valid JSON.');
    }
  }

  /// Human-readable relative time, e.g. "in 2 h 5 min" / "3 d ago".
  static String relative(DateTime t, DateTime now) {
    final d = t.difference(now);
    final abs = d.abs();
    String span;
    if (abs.inDays >= 1) {
      span = '${abs.inDays} d ${abs.inHours % 24} h';
    } else if (abs.inHours >= 1) {
      span = '${abs.inHours} h ${abs.inMinutes % 60} min';
    } else if (abs.inMinutes >= 1) {
      span = '${abs.inMinutes} min';
    } else {
      span = '${abs.inSeconds} s';
    }
    return d.isNegative ? '$span ago' : 'in $span';
  }
}
