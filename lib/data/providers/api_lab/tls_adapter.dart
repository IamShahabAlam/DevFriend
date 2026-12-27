/// The HTTP transport of every API Lab client.
///
/// Certificates are always verified: chain, host name and dates. Dart alone cannot verify some servers the phone does trust: it does not see Android's
/// updatable root store and does not fetch an intermediate certificate the server forgot to send. When a
/// handshake fails for exactly that reason, the operating system is asked. If it validates the chain, the
/// issuers it validated are added for that one origin and the connection is made again, fully verified.
///
/// Dart's TLS library also refuses to match a wildcard certificate (`*.example.com`) with a host name that has an
/// underscore (`my_api.example.com`), which browsers and curl accept. Only for such hosts, the name is compared
/// here by the same wildcard rule, and only the exact certificate the system validated is accepted.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart' show listEquals;

import '../platform/tls_trust.dart';

/// A Dio for API Lab requests, with [TlsTrustAdapter] as its transport.
Dio apiLabDio() => Dio()..httpClientAdapter = TlsTrustAdapter();

class TlsTrustAdapter implements HttpClientAdapter {
  TlsTrustAdapter({TlsTrust trust = const ChannelTlsTrust(), HttpClientAdapter? primary, this.maxAge = const Duration(minutes: 30)})
    : _trust = trust,
      _primary = primary ?? IOHttpClientAdapter();

  final TlsTrust _trust;
  final HttpClientAdapter _primary;

  /// The system is asked again after this time, so a root it stops trusting is dropped here too.
  final Duration maxAge;

  final _verified = <String, ({HttpClientAdapter adapter, DateTime until})>{};
  final _checks = <String, Future<HttpClientAdapter?>>{};

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final uri = options.uri;
    if (uri.scheme != 'https') return _primary.fetch(options, requestStream, cancelFuture);
    final origin = '${uri.host}:${uri.port}';
    final known = _verified[origin];
    if (known != null && !DateTime.now().isBefore(known.until)) _forget(origin);
    final used = _verified[origin]?.adapter ?? _primary;
    try {
      return await used.fetch(options, requestStream, cancelFuture);
    } on HandshakeException catch (e) {
      if (!isUnknownIssuer(e) && !(isHostMismatch(e) && uri.host.contains('_'))) rethrow;
      // The handshake comes before the request, so nothing was sent and the body stream is still unread.
      if (identical(used, _verified[origin]?.adapter)) _forget(origin);
      var cancelled = false;
      cancelFuture?.whenComplete(() => cancelled = true).ignore();
      // A parallel request may have finished the same check meanwhile.
      final adapter = _verified[origin]?.adapter ?? await (_checks[origin] ??= _check(origin, uri.host, uri.port));
      if (cancelled) throw DioException.requestCancelled(requestOptions: options, reason: 'cancelled');
      if (adapter == null) rethrow;
      return adapter.fetch(options, requestStream, cancelFuture);
    }
  }

  Future<HttpClientAdapter?> _check(String origin, String host, int port) async {
    final TlsTrustResult? result;
    try {
      result = await _trust.check(host, port);
    } finally {
      _checks.remove(origin)?.ignore();
    }
    if (result == null || !result.trusted || result.issuers.isEmpty) return null;
    final underscore = host.contains('_');
    final certificate = result.certificate;
    if (underscore && (certificate == null || !result.dnsNames.any((n) => certificateNameMatches(n, host)))) return null;
    final context = SecurityContext(withTrustedRoots: true)..setTrustedCertificatesBytes(utf8.encode(result.issuers.map(_pem).join()));
    final adapter = IOHttpClientAdapter(
      createHttpClient: () {
        final client = HttpClient(context: context)..idleTimeout = const Duration(seconds: 3);
        if (underscore) client.badCertificateCallback = (c, h, p) => h == host && p == port && _isCurrent(c) && listEquals(c.der, certificate);
        return client;
      },
    );
    _verified[origin] = (adapter: adapter, until: DateTime.now().add(maxAge));
    return adapter;
  }

  static bool _isCurrent(X509Certificate c) {
    final now = DateTime.now();
    return !now.isBefore(c.startValidity) && !now.isAfter(c.endValidity);
  }

  /// Requests still running on the old connection finish normally.
  void _forget(String origin) => _verified.remove(origin)?.adapter.close();

  @override
  void close({bool force = false}) {
    _primary.close(force: force);
    for (final v in _verified.values) {
      v.adapter.close(force: force);
    }
    _verified.clear();
  }

  static String _pem(Uint8List der) => '-----BEGIN CERTIFICATE-----\n${base64.encode(der)}\n-----END CERTIFICATE-----\n';
}

String _reason(TlsException e) => '${e.message} ${e.osError?.message ?? ''}'.toLowerCase();

/// True when verification failed only because no trusted issuer was found. Expired, mismatched and self-signed
/// certificates are final: the system is never asked about them.
bool isUnknownIssuer(TlsException e) {
  final m = _reason(e);
  return m.contains('unable to get local issuer') ||
      m.contains('unable to get issuer') ||
      m.contains('unable to verify the first certificate') ||
      m.contains('self signed certificate in certificate chain');
}

bool isHostMismatch(TlsException e) => _reason(e).contains('hostname mismatch');

/// RFC 6125 matching of a certificate DNS name: exact, or `*` for exactly one whole leftmost label below a domain
/// of at least two labels. Unlike Dart's TLS library, a label may contain underscores.
bool certificateNameMatches(String pattern, String host) {
  final p = pattern.toLowerCase();
  final h = host.toLowerCase();
  if (h.split('.').any((label) => !RegExp(r'^[a-z0-9_-]+$').hasMatch(label))) return false;
  if (!p.startsWith('*.')) return p == h;
  final parent = p.substring(2);
  final dot = h.indexOf('.');
  return !parent.contains('*') && parent.contains('.') && dot > 0 && h.substring(dot + 1) == parent;
}

/// What went wrong in a TLS handshake and what to do about it.
String describeTlsFailure(TlsException e, String host) {
  final m = _reason(e);
  if (m.contains('certificate has expired')) {
    return 'The certificate of $host has expired. Renew it on the server, or check the date on this phone.';
  }
  if (m.contains('not yet valid')) return 'The certificate of $host is not valid yet. Check the date on this phone.';
  if (isHostMismatch(e) || m.contains('ip address mismatch')) return 'The server\'s certificate was issued for another host name, not $host.';
  if (isUnknownIssuer(e)) {
    return 'The certificate of $host was not issued by an authority this phone trusts. The server may use a private or company authority, or a proxy may be intercepting the connection.';
  }
  if (m.contains('self signed')) return 'The certificate of $host is self-signed, so its identity cannot be verified.';
  if (m.contains('wrong_version_number') || m.contains('http_request')) return '$host did not answer with TLS on this port. Check the port, or use http:// if the server has no HTTPS.';
  if (m.contains('connection terminated') || m.contains('connection reset')) return '$host closed the connection during the TLS handshake. If this port serves plain HTTP, use http:// instead.';
  final detail = RegExp(r'([A-Z][A-Z0-9]*_[A-Z0-9_]+(?:: [^(]+)?)').firstMatch(e.osError?.message ?? '')?.group(1)?.trim();
  return 'TLS handshake with $host failed: ${detail ?? e.message}.';
}
