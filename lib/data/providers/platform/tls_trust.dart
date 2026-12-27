import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

/// Outcome of asking the operating system about a server's certificate chain.
class TlsTrustResult {
  const TlsTrustResult.trusted(this.issuers, {this.certificate, this.dnsNames = const []}) : trusted = true;
  const TlsTrustResult.rejected() : trusted = false, issuers = const [], certificate = null, dnsNames = const [];

  final bool trusted;

  /// Issuer certificates (DER, without the server's own) of the chain the system validated.
  final List<Uint8List> issuers;

  /// The server's own certificate (DER) that was validated.
  final Uint8List? certificate;

  /// The DNS names [certificate] is valid for. The system did not compare them with the host.
  final List<String> dnsNames;
}

/// Asks the operating system whether it trusts a server's certificate chain.
abstract class TlsTrust {
  /// Null when the system cannot be asked (another platform, server unreachable).
  Future<TlsTrustResult?> check(String host, int port);
}

/// Channel `devfriend/tls_trust` (Android: `bridge/TlsTrustBridge.kt`).
///
/// Dart on Android trusts only the files in `/system/etc/security/cacerts` and needs the server to send every
/// intermediate certificate. Android's own trust manager also knows the updatable root store, and a missing
/// intermediate can be downloaded from the address named in the certificate, as browsers do. A download is
/// only a candidate: it counts only when Android validates the complete chain up to one of its roots.
///
/// iOS is not implemented: there Dart already verifies with the system's Security framework.
class ChannelTlsTrust implements TlsTrust {
  const ChannelTlsTrust({this.download = downloadIssuer});

  static const _channel = MethodChannel('devfriend/tls_trust');
  static const _maxDownloads = 3;

  final Future<Uint8List?> Function(Uri url) download;

  @override
  Future<TlsTrustResult?> check(String host, int port) async {
    try {
      final chain = await _channel.invokeListMethod<Uint8List>('presented', {'host': host, 'port': port, 'timeoutMs': 10000});
      if (chain == null || chain.isEmpty) return null;
      final extra = <Uint8List>[];
      while (true) {
        final r = await _channel.invokeMapMethod<String, Object?>('validate', {'host': host, 'chain': chain, 'extra': extra});
        if (r == null) return null;
        if (r['trusted'] == true) {
          return TlsTrustResult.trusted((r['issuers'] as List).cast<Uint8List>(), certificate: chain.first, dnsNames: (r['dnsNames'] as List? ?? const []).cast<String>());
        }
        final url = Uri.tryParse(r['issuerUrl'] as String? ?? '');
        if (url == null || url.host.isEmpty || extra.length >= _maxDownloads) return const TlsTrustResult.rejected();
        final issuer = await download(url);
        if (issuer == null) return const TlsTrustResult.rejected();
        extra.add(issuer);
      }
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static const _maxBytes = 64 * 1024;

  /// Downloads an issuer certificate. The address comes from an unverified certificate, so it may only reach
  /// a public address on the standard port, without redirects, and the size is limited.
  static Future<Uint8List?> downloadIssuer(Uri url) async {
    if (url.scheme != 'http' || url.port != 80 || url.userInfo.isNotEmpty) return null;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5)
      ..findProxy = ((_) => 'DIRECT')
      // Connects to the address that was checked, so a second lookup cannot return a different one.
      ..connectionFactory = (uri, _, _) async {
        final found = (await InternetAddress.lookup(uri.host)).where(isPublicAddress);
        if (found.isEmpty) throw const SocketException('Not a public address');
        return Socket.startConnect(found.first, uri.port);
      };
    try {
      return await () async {
        final request = await client.getUrl(url);
        request.followRedirects = false;
        final response = await request.close();
        if (response.statusCode != 200) return null;
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response) {
          bytes.add(chunk);
          if (bytes.length > _maxBytes) return null;
        }
        return bytes.takeBytes();
      }().timeout(const Duration(seconds: 10));
    } on IOException {
      return null;
    } on TimeoutException {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  static bool isPublicAddress(InternetAddress a) {
    if (a.isLoopback || a.isLinkLocal || a.isMulticast) return false;
    var b = a.rawAddress;
    if (b.length == 16) {
      final mapped = b.take(10).every((x) => x == 0) && b[10] == 0xff && b[11] == 0xff;
      // Global unicast (2000::/3), or an IPv4 address inside an IPv6 one (mapped, or NAT64 on mobile networks).
      final nat64 = b[0] == 0 && b[1] == 0x64 && b[2] == 0xff && b[3] == 0x9b && b.skip(4).take(8).every((x) => x == 0);
      if (!mapped && !nat64) return b[0] & 0xe0 == 0x20;
      b = b.sublist(12);
    }
    return switch ((b[0], b[1])) {
      (0 || 10 || 127, _) => false,
      (100, >= 64 && < 128) => false,
      (169, 254) => false,
      (172, >= 16 && < 32) => false,
      (192, 168) => false,
      (>= 224, _) => false,
      _ => true,
    };
  }
}
