import 'dart:io' show InternetAddress, InternetAddressType;
import 'dart:typed_data';

/// Domain / IP / CIDR blocking rule validation (spec §6.4: explicit hostnames or CIDR/IP addresses).
enum RuleKind { domain, cidr }

class RuleCheck {
  const RuleCheck._(this.input, this.kind, this.normalized, this.error);
  factory RuleCheck.ok(String input, RuleKind kind, String normalized) => RuleCheck._(input, kind, normalized, null);
  factory RuleCheck.fail(String input, String error) => RuleCheck._(input, null, null, error);

  final String input;
  final RuleKind? kind;
  final String? normalized; // lower-case host, or canonical "address/prefix"
  final String? error;
  bool get isValid => error == null;
}

/// Parsed rule list: valid domains, valid CIDRs and per-line errors (1-based line numbers).
class RuleSet {
  const RuleSet(this.domains, this.cidrs, this.errors);
  final List<String> domains;
  final List<String> cidrs;
  final Map<int, String> errors;
  bool get isValid => errors.isEmpty;
  bool get isEmpty => domains.isEmpty && cidrs.isEmpty;
}

class Rules {
  Rules._();

  static const maxRules = 200;
  static final _label = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');

  /// Validates one rule line. IP addresses become /32 or /128 CIDRs.
  static RuleCheck check(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return RuleCheck.fail(raw, 'Empty rule');
    if (s.contains('://') || s.contains('/') && !RegExp(r'^[0-9a-fA-F:.]+/\d{1,3}$').hasMatch(s)) {
      return RuleCheck.fail(raw, 'Enter a hostname or IP/CIDR only. URL paths cannot be blocked without decrypting HTTPS.');
    }
    if (s.contains('*')) return RuleCheck.fail(raw, 'Wildcards are not supported. Enter an explicit hostname.');
    if (s.contains('/')) return _cidr(raw, s);
    final ip = InternetAddress.tryParse(s);
    if (ip != null) return RuleCheck.ok(raw, RuleKind.cidr, '${ip.address}/${ip.type == InternetAddressType.IPv4 ? 32 : 128}');
    return _domain(raw, s);
  }

  static RuleCheck _domain(String raw, String s) {
    var h = s.toLowerCase();
    if (h.endsWith('.')) h = h.substring(0, h.length - 1);
    if (h.contains(':')) return RuleCheck.fail(raw, 'Remove the port; rules match hosts, not ports.');
    if (h.length > 253) return RuleCheck.fail(raw, 'Hostname is longer than 253 characters');
    final labels = h.split('.');
    if (labels.length < 2) return RuleCheck.fail(raw, 'Enter a full hostname, e.g. api.example.com');
    for (final l in labels) {
      if (!_label.hasMatch(l)) return RuleCheck.fail(raw, 'Invalid hostname label "$l"');
    }
    if (RegExp(r'^[0-9]+$').hasMatch(labels.last)) return RuleCheck.fail(raw, 'Invalid IP address or hostname');
    return RuleCheck.ok(raw, RuleKind.domain, h);
  }

  static RuleCheck _cidr(String raw, String s) {
    final parts = s.split('/');
    final ip = InternetAddress.tryParse(parts[0]);
    if (ip == null) return RuleCheck.fail(raw, 'Invalid IP address in CIDR');
    final v4 = ip.type == InternetAddressType.IPv4;
    final max = v4 ? 32 : 128;
    final prefix = int.tryParse(parts[1]);
    if (prefix == null || prefix < 0 || prefix > max) return RuleCheck.fail(raw, 'Prefix must be 0-$max');
    if (prefix == 0) return RuleCheck.fail(raw, 'A /0 rule would block all traffic. Use the Offline preset instead.');
    final bytes = ip.rawAddress;
    final masked = List<int>.of(bytes);
    for (var bit = prefix; bit < max; bit++) {
      masked[bit ~/ 8] &= ~(0x80 >> (bit % 8)) & 0xff;
    }
    var hostBits = false;
    for (var i = 0; i < bytes.length; i++) {
      if (bytes[i] != masked[i]) hostBits = true;
    }
    final net = InternetAddress.fromRawAddress(Uint8List.fromList(masked), type: ip.type);
    if (hostBits) return RuleCheck.fail(raw, 'Host bits are set. Did you mean ${net.address}/$prefix?');
    return RuleCheck.ok(raw, RuleKind.cidr, '${net.address}/$prefix');
  }

  /// Parses a multi-line rule list (one rule per line; blank lines and `#` comments ignored).
  /// Duplicates are removed.
  static RuleSet parse(String text) {
    final domains = <String>{};
    final cidrs = <String>{};
    final errors = <int, String>{};
    final lines = text.split('\n');
    var count = 0;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final c = check(line);
      if (!c.isValid) {
        errors[i + 1] = c.error!;
        continue;
      }
      if (++count > maxRules) {
        errors[i + 1] = 'At most $maxRules rules';
        continue;
      }
      (c.kind == RuleKind.domain ? domains : cidrs).add(c.normalized!);
    }
    return RuleSet(domains.toList(), cidrs.toList(), errors);
  }
}
