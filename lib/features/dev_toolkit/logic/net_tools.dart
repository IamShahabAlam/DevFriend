import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// KIT-12/13/14 shared input validation. Only a single explicit host is ever contacted: no ranges,
/// no discovery, no port scanning.
class HostInput {
  const HostInput(this.host, {this.port, this.isIp = false});
  final String host;
  final int? port;
  final bool isIp;
}

class NetValidation {
  NetValidation._();

  static final _label = RegExp(r'^(?!-)[A-Za-z0-9-]{1,63}(?<!-)$');

  /// Accepts a hostname, IPv4 or IPv6 literal, optionally pasted as a URL (`https://host:8443/x`).
  /// Returns an error message or null.
  static String? hostError(String input) {
    final h = input.trim();
    if (h.isEmpty) return 'Enter a host name or IP address.';
    if (h.contains(RegExp(r'[\s/*?]'))) return 'Enter a single host, without spaces, paths or wildcards.';
    if (InternetAddress.tryParse(h) != null) return null;
    if (h.length > 253) return 'Host names are limited to 253 characters.';
    final labels = (h.endsWith('.') ? h.substring(0, h.length - 1) : h).split('.');
    for (final l in labels) {
      if (!_label.hasMatch(l)) {
        return l.isEmpty ? 'The host name has an empty label (".." or a leading dot).' : '"$l" is not a valid host name label (letters, digits and inner hyphens only).';
      }
    }
    if (RegExp(r'^\d+$').hasMatch(labels.last) && labels.length == 4) return 'This looks like an IPv4 address but is not valid.';
    return null;
  }

  /// Normalizes user input: strips a scheme, path, brackets and `:port`.
  static HostInput? parse(String input, {int? defaultPort}) {
    var s = input.trim();
    int? port;
    final uri = s.contains('://') ? Uri.tryParse(s) : null;
    if (uri != null && uri.host.isNotEmpty) {
      s = uri.host;
      port = uri.hasPort ? uri.port : null;
    } else if (s.startsWith('[') && s.contains(']')) {
      final end = s.indexOf(']');
      final rest = s.substring(end + 1);
      s = s.substring(1, end);
      if (rest.startsWith(':')) port = int.tryParse(rest.substring(1));
    } else if (s.indexOf(':') == s.lastIndexOf(':') && s.contains(':')) {
      final i = s.indexOf(':');
      port = int.tryParse(s.substring(i + 1));
      if (port == null) return null;
      s = s.substring(0, i);
    }
    if (hostError(s) != null) return null;
    return HostInput(s, port: port ?? defaultPort, isIp: InternetAddress.tryParse(s) != null);
  }

  static String? portError(String input) {
    final p = int.tryParse(input.trim());
    if (p == null) return 'Enter a port number.';
    if (p < 1 || p > 65535) return 'Ports range from 1 to 65535.';
    return null;
  }
}

/// Error categories shared by the network tools so DNS, connect, timeout and TLS failures are
/// distinguishable (KIT-13/14 acceptance).
enum NetFailure { dns, refused, unreachable, timeout, tls, protocol, cancelled, other }

extension NetFailureLabel on NetFailure {
  String get label => switch (this) {
        NetFailure.dns => 'DNS resolution failed',
        NetFailure.refused => 'Connection refused',
        NetFailure.unreachable => 'Network unreachable',
        NetFailure.timeout => 'Timed out',
        NetFailure.tls => 'TLS handshake failed',
        NetFailure.protocol => 'Protocol error',
        NetFailure.cancelled => 'Cancelled',
        NetFailure.other => 'Failed',
      };
}

class NetError implements Exception {
  const NetError(this.kind, this.message);
  final NetFailure kind;
  final String message;
  @override
  String toString() => '${kind.label}: $message';

  static NetError classify(Object e, {String stage = 'connect'}) {
    if (e is NetError) return e;
    if (e is TimeoutException) return NetError(NetFailure.timeout, 'No response within the time limit during $stage.');
    if (e is HandshakeException) return NetError(NetFailure.tls, e.osError?.message ?? e.message);
    if (e is TlsException) return NetError(NetFailure.tls, e.osError?.message ?? e.message);
    if (e is SocketException) {
      final msg = '${e.message} ${e.osError?.message ?? ''}'.toLowerCase();
      final code = e.osError?.errorCode;
      if (msg.contains('host lookup') || msg.contains('no address associated') || msg.contains('nodename nor servname') || msg.contains('name or service not known')) {
        return NetError(NetFailure.dns, 'The host name could not be resolved.');
      }
      if (msg.contains('refused') || code == 111 || code == 61 || code == 10061) return const NetError(NetFailure.refused, 'The host answered but nothing is listening on that port.');
      if (msg.contains('unreachable') || code == 101 || code == 113 || code == 51 || code == 65) {
        return const NetError(NetFailure.unreachable, 'No route to the host (offline, or the network blocks it).');
      }
      if (msg.contains('timed out') || code == 110 || code == 60 || code == 10060) return NetError(NetFailure.timeout, 'No response within the time limit during $stage.');
      return NetError(NetFailure.other, e.osError?.message ?? e.message);
    }
    return NetError(NetFailure.other, '$e');
  }
}

/// Cooperative cancellation for the network tools. Registered callbacks close the socket or kill the
/// process in flight, so Cancel takes effect immediately instead of after the timeout.
class NetCancelToken {
  bool _cancelled = false;
  final _callbacks = <void Function()>[];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final cb in List.of(_callbacks)) {
      try {
        cb();
      } catch (_) {
        // Closing an already closed socket is harmless.
      }
    }
    _callbacks.clear();
  }

  /// Runs [cb] on cancel (immediately if already cancelled). Returns an unregister function.
  void Function() onCancel(void Function() cb) {
    if (_cancelled) {
      cb();
      return () {};
    }
    _callbacks.add(cb);
    return () => _callbacks.remove(cb);
  }

  /// Completes like [future], or with a "cancelled" [NetError] as soon as [cancel] is called. A value
  /// that arrives after cancellation goes to [onAbandoned] (e.g. to close a late socket).
  Future<T> guard<T>(Future<T> future, {void Function(T value)? onAbandoned}) {
    final c = Completer<T>();
    final unregister = onCancel(() {
      if (!c.isCompleted) c.completeError(const NetError(NetFailure.cancelled, 'Cancelled'));
    });
    future.then((v) {
      unregister();
      if (c.isCompleted) {
        onAbandoned?.call(v);
      } else {
        c.complete(v);
      }
    }, onError: (Object e, StackTrace st) {
      unregister();
      if (!c.isCompleted) c.completeError(e, st);
    });
    return c.future;
  }

  void throwIfCancelled() {
    if (_cancelled) throw const NetError(NetFailure.cancelled, 'Cancelled');
  }
}

// ─────────────────────────────── DNS (KIT-13) ───────────────────────────────

enum DnsType {
  a(1, 'A'),
  aaaa(28, 'AAAA'),
  cname(5, 'CNAME'),
  mx(15, 'MX'),
  txt(16, 'TXT'),
  ns(2, 'NS');

  const DnsType(this.code, this.label);
  final int code;
  final String label;

  static DnsType? fromCode(int c) {
    for (final t in values) {
      if (t.code == c) return t;
    }
    return null;
  }
}

class DnsRecord {
  const DnsRecord(this.name, this.type, this.ttl, this.data, {this.typeCode});
  final String name;
  final DnsType? type;
  final int? typeCode;
  final int? ttl; // seconds; null when the resolver API does not return it
  final String data;
  String get typeLabel => type?.label ?? 'TYPE$typeCode';
}

class DnsAnswer {
  const DnsAnswer({
    required this.resolver,
    required this.records,
    required this.rcode,
    required this.elapsed,
    this.transport = 'UDP',
    this.truncatedRetried = false,
    this.authoritative = false,
    this.ttlAvailable = true,
  });
  final String resolver;
  final List<DnsRecord> records;
  final int rcode;
  final Duration elapsed;
  final String transport;
  final bool truncatedRetried;
  final bool authoritative;
  final bool ttlAvailable;

  String get rcodeLabel => DnsWire.rcodeLabel(rcode);
}

/// Minimal RFC 1035 wire-format client (UDP with TCP fallback on truncation). Used only toward a
/// resolver the user explicitly selected.
class DnsWire {
  DnsWire._();

  static String rcodeLabel(int r) => switch (r) {
        0 => 'NOERROR',
        1 => 'FORMERR (the resolver could not parse the query)',
        2 => 'SERVFAIL (the resolver failed)',
        3 => 'NXDOMAIN (the name does not exist)',
        4 => 'NOTIMP (query type not implemented)',
        5 => 'REFUSED (the resolver refused the query)',
        _ => 'RCODE $r',
      };

  static Uint8List buildQuery(int id, String name, DnsType type) {
    final b = BytesBuilder();
    b.add([id >> 8 & 0xff, id & 0xff, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0]); // RD=1, QDCOUNT=1
    final n = name.endsWith('.') ? name.substring(0, name.length - 1) : name;
    for (final label in n.split('.')) {
      if (label.isEmpty) continue;
      final bytes = ascii.encode(label);
      if (bytes.length > 63) throw const FormatException('Label too long');
      b.addByte(bytes.length);
      b.add(bytes);
    }
    b.addByte(0);
    b.add([type.code >> 8, type.code & 0xff, 0, 1]); // QTYPE, QCLASS=IN
    return b.toBytes();
  }

  static (String, int) _readName(Uint8List m, int offset) {
    final labels = <String>[];
    var pos = offset;
    var end = -1;
    var jumps = 0;
    while (true) {
      if (pos >= m.length) throw const FormatException('Name runs past the message');
      final len = m[pos];
      if (len == 0) {
        pos++;
        break;
      }
      if (len & 0xC0 == 0xC0) {
        if (pos + 1 >= m.length) throw const FormatException('Bad compression pointer');
        if (++jumps > 32) throw const FormatException('Compression loop');
        final ptr = ((len & 0x3F) << 8) | m[pos + 1];
        if (end < 0) end = pos + 2;
        pos = ptr;
        continue;
      }
      if (pos + 1 + len > m.length) throw const FormatException('Label runs past the message');
      labels.add(latin1.decode(m.sublist(pos + 1, pos + 1 + len)));
      pos += 1 + len;
    }
    return (labels.isEmpty ? '.' : labels.join('.'), end < 0 ? pos : end);
  }

  static int _u16(Uint8List m, int o) => (m[o] << 8) | m[o + 1];
  static int _u32(Uint8List m, int o) => (m[o] << 24) | (m[o + 1] << 16) | (m[o + 2] << 8) | m[o + 3];

  /// Parses a response; throws [FormatException] on malformed data or an ID mismatch.
  static ({int rcode, bool truncated, bool authoritative, List<DnsRecord> answers}) parse(Uint8List m, int expectedId) {
    if (m.length < 12) throw const FormatException('Response too short');
    if (_u16(m, 0) != expectedId) throw const FormatException('Response ID does not match the query');
    final flags = _u16(m, 2);
    if (flags & 0x8000 == 0) throw const FormatException('Not a response');
    final qd = _u16(m, 4), an = _u16(m, 6);
    var pos = 12;
    for (var i = 0; i < qd; i++) {
      pos = _readName(m, pos).$2 + 4;
    }
    final answers = <DnsRecord>[];
    for (var i = 0; i < an; i++) {
      final (name, p) = _readName(m, pos);
      pos = p;
      if (pos + 10 > m.length) throw const FormatException('Record header runs past the message');
      final type = _u16(m, pos);
      final ttl = _u32(m, pos + 4);
      final rdlen = _u16(m, pos + 8);
      final rd = pos + 10;
      if (rd + rdlen > m.length) throw const FormatException('Record data runs past the message');
      final t = DnsType.fromCode(type);
      String data;
      switch (t) {
        case DnsType.a:
          data = rdlen == 4 ? InternetAddress.fromRawAddress(m.sublist(rd, rd + 4)).address : '(invalid A record)';
        case DnsType.aaaa:
          data = rdlen == 16 ? InternetAddress.fromRawAddress(m.sublist(rd, rd + 16), type: InternetAddressType.IPv6).address : '(invalid AAAA record)';
        case DnsType.cname || DnsType.ns:
          data = _readName(m, rd).$1;
        case DnsType.mx:
          data = '${_u16(m, rd)} ${_readName(m, rd + 2).$1}';
        case DnsType.txt:
          final parts = <String>[];
          var q = rd;
          while (q < rd + rdlen) {
            final l = m[q];
            parts.add(utf8.decode(m.sublist(q + 1, min(q + 1 + l, rd + rdlen)), allowMalformed: true));
            q += 1 + l;
          }
          data = parts.map((p) => '"$p"').join(' ');
        case null:
          data = '${rdlen}B of data';
      }
      answers.add(DnsRecord(name, t, ttl, data, typeCode: type));
      pos = rd + rdlen;
    }
    return (rcode: flags & 0x0F, truncated: flags & 0x0200 != 0, authoritative: flags & 0x0400 != 0, answers: answers);
  }

  /// Queries [resolver] (an IP literal) for [name]/[type]. UDP first (one retry), TCP if truncated.
  static Future<DnsAnswer> query(String resolver, String name, DnsType type, {int port = 53, Duration timeout = const Duration(seconds: 3), NetCancelToken? cancel}) async {
    final addr = InternetAddress.tryParse(resolver);
    if (addr == null) throw const NetError(NetFailure.other, 'The resolver must be an IP address.');
    final id = Random.secure().nextInt(0xFFFF);
    final q = buildQuery(id, name, type);
    final sw = Stopwatch()..start();
    Uint8List? resp;
    for (var attempt = 0; attempt < 2 && resp == null; attempt++) {
      cancel?.throwIfCancelled();
      resp = await _udp(addr, port, q, id, timeout, cancel);
    }
    cancel?.throwIfCancelled();
    if (resp == null) throw NetError(NetFailure.timeout, 'No answer from $resolver within ${timeout.inSeconds} s (2 attempts over UDP).');
    var parsed = parse(resp, id);
    var transport = 'UDP';
    var retried = false;
    if (parsed.truncated) {
      cancel?.throwIfCancelled();
      final tcp = await _tcp(addr, port, q, timeout, cancel);
      parsed = parse(tcp, id);
      transport = 'TCP (UDP answer was truncated)';
      retried = true;
    }
    return DnsAnswer(
      resolver: '$resolver${port == 53 ? '' : ':$port'}',
      records: parsed.answers,
      rcode: parsed.rcode,
      elapsed: sw.elapsed,
      transport: transport,
      truncatedRetried: retried,
      authoritative: parsed.authoritative,
    );
  }

  static Future<Uint8List?> _udp(InternetAddress addr, int port, Uint8List q, int id, Duration timeout, NetCancelToken? cancel) async {
    final sock = await RawDatagramSocket.bind(addr.type == InternetAddressType.IPv6 ? InternetAddress.anyIPv6 : InternetAddress.anyIPv4, 0);
    final c = Completer<Uint8List?>();
    final timer = Timer(timeout, () {
      if (!c.isCompleted) c.complete(null);
    });
    sock.listen((ev) {
      if (ev != RawSocketEvent.read) return;
      final d = sock.receive();
      if (d == null || d.address.address != addr.address || d.port != port) return; // ignore spoofed/stray packets
      if (d.data.length >= 2 && ((d.data[0] << 8) | d.data[1]) == id && !c.isCompleted) c.complete(d.data);
    });
    final unregister = cancel?.onCancel(() {
      if (!c.isCompleted) c.complete(null);
    });
    try {
      sock.send(q, addr, port);
      return await c.future;
    } finally {
      unregister?.call();
      timer.cancel();
      sock.close();
    }
  }

  static Future<Uint8List> _tcp(InternetAddress addr, int port, Uint8List q, Duration timeout, NetCancelToken? cancel) async {
    final s = await Socket.connect(addr, port, timeout: timeout);
    final unregister = cancel?.onCancel(s.destroy);
    try {
      s.add([q.length >> 8, q.length & 0xff, ...q]);
      await s.flush();
      final buf = BytesBuilder();
      int? need;
      await for (final chunk in s.timeout(timeout)) {
        buf.add(chunk);
        final all = buf.toBytes();
        if (need == null && all.length >= 2) need = (all[0] << 8) | all[1];
        if (need != null && all.length >= need + 2) return Uint8List.sublistView(all, 2, need + 2);
        if (all.length > 65537) break;
      }
      cancel?.throwIfCancelled();
      throw const NetError(NetFailure.protocol, 'The resolver closed the TCP connection before sending a full answer.');
    } finally {
      unregister?.call();
      s.destroy();
    }
  }

  /// A/AAAA through the operating system resolver. The OS API returns addresses only (no TTL, no
  /// record chain) and may answer from its cache or the hosts file.
  static Future<DnsAnswer> system(String name, DnsType type, {Duration timeout = const Duration(seconds: 5)}) async {
    if (type != DnsType.a && type != DnsType.aaaa) throw const NetError(NetFailure.other, 'The system resolver only answers A and AAAA.');
    final sw = Stopwatch()..start();
    try {
      final list = await InternetAddress.lookup(name, type: type == DnsType.a ? InternetAddressType.IPv4 : InternetAddressType.IPv6).timeout(timeout);
      return DnsAnswer(
        resolver: 'System resolver',
        records: [for (final a in list) DnsRecord(name, type, null, a.address)],
        rcode: 0,
        elapsed: sw.elapsed,
        transport: 'Operating system',
        ttlAvailable: false,
      );
    } on SocketException catch (e) {
      final err = NetError.classify(e, stage: 'lookup');
      if (err.kind == NetFailure.dns || err.kind == NetFailure.other) {
        throw NetError(NetFailure.dns, 'No ${type.label} records found, or the name does not exist (the system resolver does not say which).');
      }
      throw err;
    } on TimeoutException {
      throw NetError(NetFailure.timeout, 'The system resolver did not answer within ${timeout.inSeconds} s.');
    }
  }
}

// ─────────────────────────────── Ping (KIT-12) ───────────────────────────────

enum PingMethod {
  tcp('TCP connect'),
  https('HTTPS request'),
  icmp('ICMP echo (system ping)');

  const PingMethod(this.label);
  final String label;

  String get explanation => switch (this) {
        PingMethod.tcp => 'Time to open a TCP connection to the port (SYN → SYN-ACK). Not ICMP: firewalls may treat it differently.',
        PingMethod.https => 'Time from sending an HTTPS HEAD request to receiving the response headers, including DNS, TCP and TLS on the first attempt. Not ICMP.',
        PingMethod.icmp => 'Real ICMP echo using the operating system\'s ping program. Availability depends on the device.',
      };
}

class PingSample {
  const PingSample(this.attempt, {this.ms, this.error, this.detail});
  final int attempt;
  final double? ms;
  final NetError? error;
  final String? detail; // e.g. "HTTP 200", "ttl=117"
  bool get ok => ms != null;
}

class PingStats {
  const PingStats(this.sent, this.received, this.minMs, this.avgMs, this.maxMs);
  final int sent;
  final int received;
  final double? minMs, avgMs, maxMs;
  double get lossPercent => sent == 0 ? 0 : (sent - received) * 100 / sent;

  static PingStats of(List<PingSample> s) {
    final ok = s.where((e) => e.ok).map((e) => e.ms!).toList();
    if (ok.isEmpty) return PingStats(s.length, 0, null, null, null);
    return PingStats(s.length, ok.length, ok.reduce(min), ok.reduce((a, b) => a + b) / ok.length, ok.reduce(max));
  }
}

class PingTools {
  PingTools._();

  static const maxAttempts = 10;

  static Future<PingSample> tcp(String host, int port, int attempt, {Duration timeout = const Duration(seconds: 3), NetCancelToken? cancel}) async {
    final sw = Stopwatch()..start();
    void Function()? unregister;
    try {
      final task = await Socket.startConnect(host, port);
      unregister = cancel?.onCancel(task.cancel);
      final s = await task.socket.timeout(timeout, onTimeout: () {
        task.cancel();
        throw TimeoutException('connect', timeout);
      });
      final ms = sw.elapsedMicroseconds / 1000;
      final remote = s.remoteAddress.address;
      s.destroy();
      return PingSample(attempt, ms: ms, detail: 'connected to $remote:$port');
    } catch (e) {
      if (cancel?.isCancelled ?? false) return PingSample(attempt, error: const NetError(NetFailure.cancelled, 'Cancelled'));
      return PingSample(attempt, error: NetError.classify(e));
    } finally {
      unregister?.call();
    }
  }

  static Future<PingSample> https(HttpClient client, String host, int port, int attempt, {Duration timeout = const Duration(seconds: 5), NetCancelToken? cancel}) async {
    final sw = Stopwatch()..start();
    final unregister = cancel?.onCancel(() => client.close(force: true));
    try {
      final req = await client.headUrl(Uri(scheme: 'https', host: host, port: port == 443 ? null : port, path: '/')).timeout(timeout);
      req.followRedirects = false;
      final res = await req.close().timeout(timeout);
      final ms = sw.elapsedMicroseconds / 1000;
      await res.drain<void>().catchError((_) {});
      return PingSample(attempt, ms: ms, detail: 'HTTP ${res.statusCode}');
    } catch (e) {
      if (cancel?.isCancelled ?? false) return PingSample(attempt, error: const NetError(NetFailure.cancelled, 'Cancelled'));
      return PingSample(attempt, error: NetError.classify(e, stage: 'HTTPS request'));
    } finally {
      unregister?.call();
    }
  }

  /// Arguments for the system ping binary (validated host, no shell).
  static List<String> icmpArgs(String host, {int timeoutSeconds = 3, bool ipv6 = false}) => [
        if (ipv6) '-6',
        '-c',
        '1',
        '-W',
        '$timeoutSeconds',
        '-n',
        host,
      ];

  static final _timeRe = RegExp(r'time[=<]\s*([0-9.]+)\s*ms');
  static final _ttlRe = RegExp(r'ttl=(\d+)', caseSensitive: false);

  /// Parses one `ping -c 1` run. Returns null when the output has no reply line.
  static PingSample? parseIcmp(String stdout, int attempt) {
    final m = _timeRe.firstMatch(stdout);
    if (m == null) return null;
    final ttl = _ttlRe.firstMatch(stdout)?.group(1);
    return PingSample(attempt, ms: double.tryParse(m.group(1)!), detail: ttl == null ? null : 'ttl=$ttl');
  }

  static Future<PingSample> icmp(String host, int attempt, {int timeoutSeconds = 3, NetCancelToken? cancel}) async {
    if (NetValidation.hostError(host) != null) return PingSample(attempt, error: const NetError(NetFailure.other, 'Invalid host'));
    final v6 = InternetAddress.tryParse(host)?.type == InternetAddressType.IPv6;
    void Function()? unregister;
    Process? proc;
    try {
      proc = await Process.start(v6 ? 'ping6' : 'ping', icmpArgs(host, timeoutSeconds: timeoutSeconds), runInShell: false);
      final p = proc;
      unregister = cancel?.onCancel(() => p.kill());
      final outF = p.stdout.transform(const SystemEncoding().decoder).join();
      final errF = p.stderr.transform(const SystemEncoding().decoder).join();
      await p.exitCode.timeout(Duration(seconds: timeoutSeconds + 3));
      if (cancel?.isCancelled ?? false) return PingSample(attempt, error: const NetError(NetFailure.cancelled, 'Cancelled'));
      final out = await outF;
      final parsed = parseIcmp(out, attempt);
      if (parsed != null) return parsed;
      final err = (await errF).trim();
      if (err.toLowerCase().contains('unknown host') || err.toLowerCase().contains('name or service')) {
        return PingSample(attempt, error: const NetError(NetFailure.dns, 'The host name could not be resolved.'));
      }
      if (err.toLowerCase().contains('permission') || err.toLowerCase().contains('operation not permitted')) {
        return PingSample(attempt, error: const NetError(NetFailure.other, 'The system does not allow this app to send ICMP.'));
      }
      return PingSample(attempt, error: NetError(NetFailure.timeout, err.isNotEmpty ? err : 'No echo reply within $timeoutSeconds s.'));
    } on ProcessException {
      return PingSample(attempt, error: const NetError(NetFailure.other, 'The system ping program is not available on this device.'));
    } on TimeoutException {
      proc?.kill();
      return PingSample(attempt, error: const NetError(NetFailure.timeout, 'No echo reply in time.'));
    } finally {
      unregister?.call();
    }
  }
}

// ─────────────────────────────── TLS (KIT-14) ───────────────────────────────

class CertInfo {
  const CertInfo({required this.subject, required this.issuer, required this.notBefore, required this.notAfter, required this.sha1, this.sha256});
  final String subject;
  final String issuer;
  final DateTime notBefore;
  final DateTime notAfter;
  final String sha1;
  final String? sha256;

  int daysToExpiry(DateTime now) => notAfter.difference(now).inHours ~/ 24;
  bool expired(DateTime now) => now.isAfter(notAfter);
  bool notYetValid(DateTime now) => now.isBefore(notBefore);
  bool get selfSigned => subject == issuer;

  static CertInfo from(X509Certificate c) {
    String hex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join(':').toUpperCase();
    return CertInfo(subject: c.subject, issuer: c.issuer, notBefore: c.startValidity.toUtc(), notAfter: c.endValidity.toUtc(), sha1: hex(c.sha1));
  }
}

class TlsReport {
  const TlsReport({
    required this.host,
    required this.port,
    required this.trusted,
    this.cert,
    this.protocol,
    this.cipher,
    this.address,
    this.failure,
    this.elapsed,
  });
  final String host;
  final int port;

  /// True only when the platform completed a fully validated handshake (chain + hostname).
  final bool trusted;
  final CertInfo? cert; // peer certificate; on failure, captured for diagnostics only
  final String? protocol;
  final String? cipher;
  final String? address;
  final NetError? failure;
  final Duration? elapsed;
}

class TlsChecker {
  TlsChecker._();

  /// Performs a normally validated TLS handshake. `onBadCertificate` is used only to capture the
  /// presented certificate for display and ALWAYS returns false, so an invalid certificate is never
  /// accepted. [context] lets tests trust a local test CA.
  static Future<TlsReport> check(String host, int port, {Duration timeout = const Duration(seconds: 8), SecurityContext? context, NetCancelToken? cancel}) async {
    final sw = Stopwatch()..start();
    CertInfo? rejected;
    InternetAddress? address;
    final unregisters = <void Function()>[];
    try {
      cancel?.throwIfCancelled();
      // Resolve first so DNS failures are reported as DNS, not as connect errors.
      final ip = InternetAddress.tryParse(host);
      if (ip != null) {
        address = ip;
      } else {
        try {
          final lookup = InternetAddress.lookup(host);
          final list = await (cancel == null ? lookup : cancel.guard(lookup)).timeout(timeout);
          if (list.isEmpty) throw const NetError(NetFailure.dns, 'The host name has no addresses.');
          address = list.first;
        } on SocketException {
          throw const NetError(NetFailure.dns, 'The host name could not be resolved.');
        } on TimeoutException {
          throw const NetError(NetFailure.timeout, 'DNS lookup timed out.');
        }
      }
      cancel?.throwIfCancelled();
      Socket raw;
      try {
        final task = await Socket.startConnect(address, port);
        if (cancel != null) unregisters.add(cancel.onCancel(task.cancel));
        raw = await task.socket.timeout(timeout, onTimeout: () {
          task.cancel();
          throw TimeoutException('connect', timeout);
        });
      } catch (e) {
        cancel?.throwIfCancelled();
        throw NetError.classify(e, stage: 'TCP connect');
      }
      if (cancel != null) unregisters.add(cancel.onCancel(raw.destroy));
      final SecureSocket s;
      try {
        final handshake = SecureSocket.secure(
          raw,
          host: host, // SNI and hostname verification use the name the user entered
          context: context,
          onBadCertificate: (cert) {
            rejected = CertInfo.from(cert);
            return false; // never accept: diagnostics only
          },
        );
        s = await (cancel == null ? handshake : cancel.guard(handshake, onAbandoned: (SecureSocket late) => late.destroy())).timeout(timeout);
      } catch (e) {
        raw.destroy();
        cancel?.throwIfCancelled();
        if (e is TimeoutException) throw const NetError(NetFailure.timeout, 'The TLS handshake did not finish in time.');
        throw NetError.classify(e, stage: 'TLS handshake');
      }
      final peer = s.peerCertificate;
      final report = TlsReport(
        host: host,
        port: port,
        trusted: true,
        cert: peer == null ? null : CertInfo.from(peer),
        protocol: s.selectedProtocol,
        address: address.address,
        elapsed: sw.elapsed,
      );
      s.destroy();
      return report;
    } on NetError catch (e) {
      return TlsReport(host: host, port: port, trusted: false, cert: rejected, address: address?.address, failure: e, elapsed: sw.elapsed);
    } catch (e) {
      final failure = (cancel?.isCancelled ?? false) ? const NetError(NetFailure.cancelled, 'Cancelled') : NetError.classify(e);
      return TlsReport(host: host, port: port, trusted: false, cert: rejected, address: address?.address, failure: failure, elapsed: sw.elapsed);
    } finally {
      for (final u in unregisters) {
        u();
      }
    }
  }

  /// Plain-language reason for a rejected certificate, based on what was captured.
  static List<String> diagnose(TlsReport r, DateTime now) {
    final out = <String>[];
    final c = r.cert;
    if (r.failure?.kind != NetFailure.tls) return out;
    if (c == null) {
      out.add('No certificate was received, so the failure happened before or instead of certificate validation (e.g. protocol mismatch or no TLS on this port).');
      return out;
    }
    if (c.expired(now)) out.add('The certificate expired on ${c.notAfter.toIso8601String()}.');
    if (c.notYetValid(now)) out.add('The certificate is not valid until ${c.notBefore.toIso8601String()}.');
    if (c.selfSigned) out.add('The certificate is self-signed (subject equals issuer), so no trusted authority vouches for it.');
    final cn = RegExp(r'CN=([^,/]+)').firstMatch(c.subject)?.group(1)?.trim();
    if (cn != null && !_hostMatches(cn, r.host)) {
      out.add('The certificate is issued to "$cn", which may not match "${r.host}" (the subject alternative names are not exposed by the platform, so this is indicative).');
    }
    if (out.isEmpty) out.add('The certificate chain is not trusted by this device (unknown or private issuer, or an incomplete chain).');
    return out;
  }

  static bool _hostMatches(String pattern, String host) {
    final p = pattern.toLowerCase(), h = host.toLowerCase();
    if (p == h) return true;
    if (p.startsWith('*.')) {
      final rest = p.substring(2);
      final dot = h.indexOf('.');
      return dot > 0 && h.substring(dot + 1) == rest;
    }
    return false;
  }
}
