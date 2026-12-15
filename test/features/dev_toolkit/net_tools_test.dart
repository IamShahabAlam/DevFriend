import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:devfriend/features/dev_toolkit/logic/net_tools.dart';
import 'package:flutter_test/flutter_test.dart';

/// All tests here are offline: canned DNS bytes and loopback servers on this machine only.

List<int> _name(String n) => [
      for (final l in n.split('.')) ...[l.length, ...ascii.encode(l)],
      0,
    ];

List<int> _u16(int v) => [v >> 8 & 0xff, v & 0xff];
List<int> _u32(int v) => [v >> 24 & 0xff, v >> 16 & 0xff, v >> 8 & 0xff, v & 0xff];

/// A response for `example.test` with the given answers (each record's owner is a pointer to the
/// question name at offset 12).
Uint8List _response(int id, List<(int type, int ttl, List<int> rdata)> answers, {int flags = 0x8180, String qname = 'example.test', int qtype = 1}) {
  final b = BytesBuilder()
    ..add(_u16(id))
    ..add(_u16(flags))
    ..add(_u16(1))
    ..add(_u16(answers.length))
    ..add(_u16(0))
    ..add(_u16(0))
    ..add(_name(qname))
    ..add(_u16(qtype))
    ..add(_u16(1));
  for (final (type, ttl, rdata) in answers) {
    b
      ..add([0xC0, 0x0C])
      ..add(_u16(type))
      ..add(_u16(1))
      ..add(_u32(ttl))
      ..add(_u16(rdata.length))
      ..add(rdata);
  }
  return b.toBytes();
}

void main() {
  group('DNS wire format (KIT-13)', () {
    test('query encoding', () {
      final q = DnsWire.buildQuery(0x1234, 'example.com.', DnsType.a);
      expect(q, [0x12, 0x34, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0, 7, ...ascii.encode('example'), 3, ...ascii.encode('com'), 0, 0, 1, 0, 1]);
      expect(DnsWire.buildQuery(1, 'example.com', DnsType.mx).sublist(q.length - 4), [0, 15, 0, 1]);
      expect(() => DnsWire.buildQuery(1, '${'a' * 64}.test', DnsType.a), throwsFormatException);
    });

    test('decodes a canned answer with A, AAAA, CNAME, MX and TXT records', () {
      final resp = _response(0xBEEF, [
        (1, 300, [192, 0, 2, 1]),
        (28, 300, [0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]),
        (5, 60, _name('cdn.example.net')),
        (15, 3600, [0, 10, ..._name('mail.example.test')]),
        (16, 120, [11, ...ascii.encode('v=spf1 -all'), 3, ...ascii.encode('abc')]),
        (99, 5, [1, 2, 3]),
      ]);
      final r = DnsWire.parse(resp, 0xBEEF);
      expect(r.rcode, 0);
      expect(r.truncated, isFalse);
      expect([for (final a in r.answers) (a.name, a.typeLabel, a.ttl, a.data)], [
        ('example.test', 'A', 300, '192.0.2.1'),
        ('example.test', 'AAAA', 300, '2001:db8::1'),
        ('example.test', 'CNAME', 60, 'cdn.example.net'),
        ('example.test', 'MX', 3600, '10 mail.example.test'),
        ('example.test', 'TXT', 120, '"v=spf1 -all" "abc"'),
        ('example.test', 'TYPE99', 5, '3B of data'),
      ]);
    });

    test('flags, rcodes and malformed messages', () {
      final nx = DnsWire.parse(_response(7, const [], flags: 0x8183), 7);
      expect(nx.rcode, 3);
      expect(DnsWire.rcodeLabel(3), startsWith('NXDOMAIN'));
      expect(DnsWire.rcodeLabel(2), startsWith('SERVFAIL'));
      expect(DnsWire.parse(_response(7, const [], flags: 0x8380), 7).truncated, isTrue);
      expect(DnsWire.parse(_response(7, const [], flags: 0x8580), 7).authoritative, isTrue);
      expect(() => DnsWire.parse(_response(7, const []), 8), throwsFormatException, reason: 'ID mismatch');
      expect(() => DnsWire.parse(_response(7, const [], flags: 0x0100), 7), throwsFormatException, reason: 'not a response');
      expect(() => DnsWire.parse(Uint8List.fromList([0, 7, 0x81]), 7), throwsFormatException);
      final cut = _response(7, [(1, 300, [192, 0, 2, 1])]);
      expect(() => DnsWire.parse(Uint8List.sublistView(cut, 0, cut.length - 2), 7), throwsFormatException);
      // A compression pointer that points to itself must not loop forever.
      final loop = BytesBuilder()
        ..add(_u16(7))
        ..add(_u16(0x8180))
        ..add(_u16(1))
        ..add(_u16(0))
        ..add(_u16(0))
        ..add(_u16(0))
        ..add([0xC0, 12, 0, 1, 0, 1]);
      expect(() => DnsWire.parse(loop.toBytes(), 7), throwsFormatException);
    });

    test('queries a loopback resolver over UDP', () async {
      final server = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      server.listen((e) {
        if (e != RawSocketEvent.read) return;
        final d = server.receive();
        if (d == null) return;
        final id = (d.data[0] << 8) | d.data[1];
        server.send(_response(id, [(1, 42, [192, 0, 2, 7])]), d.address, d.port);
      });
      final a = await DnsWire.query('127.0.0.1', 'example.test', DnsType.a, port: server.port);
      expect(a.records.single.data, '192.0.2.7');
      expect(a.records.single.ttl, 42);
      expect(a.transport, 'UDP');
      expect(a.resolver, '127.0.0.1:${server.port}');
    });

    test('a silent resolver times out; cancel stops the wait immediately', () async {
      final server = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      await expectLater(
        DnsWire.query('127.0.0.1', 'example.test', DnsType.a, port: server.port, timeout: const Duration(milliseconds: 150)),
        throwsA(isA<NetError>().having((e) => e.kind, 'kind', NetFailure.timeout)),
      );
      final token = NetCancelToken();
      final sw = Stopwatch()..start();
      Future<void>.delayed(const Duration(milliseconds: 100), token.cancel);
      await expectLater(
        DnsWire.query('127.0.0.1', 'example.test', DnsType.a, port: server.port, timeout: const Duration(seconds: 10), cancel: token),
        throwsA(isA<NetError>().having((e) => e.kind, 'kind', NetFailure.cancelled)),
      );
      expect(sw.elapsed, lessThan(const Duration(seconds: 3)));
    });

    test('the resolver must be an IP address', () async {
      await expectLater(DnsWire.query('dns.example.test', 'example.test', DnsType.a), throwsA(isA<NetError>()));
      await expectLater(DnsWire.system('example.test', DnsType.mx), throwsA(isA<NetError>()));
    });
  });

  group('Host validation', () {
    test('accepts one host, IP or pasted URL; rejects ranges and junk', () {
      expect(NetValidation.hostError('example.test'), isNull);
      expect(NetValidation.hostError('192.0.2.10'), isNull);
      expect(NetValidation.hostError('2001:db8::1'), isNull);
      expect(NetValidation.hostError(''), isNotNull);
      expect(NetValidation.hostError('a b'), isNotNull);
      expect(NetValidation.hostError('192.0.2.0/24'), isNotNull);
      expect(NetValidation.hostError('*.example.test'), isNotNull);
      expect(NetValidation.hostError('a..b'), isNotNull);
      expect(NetValidation.hostError('-bad.test'), isNotNull);
      expect(NetValidation.hostError('256.1.1.1'), isNotNull);
      final u = NetValidation.parse('https://api.example.test:8443/v1')!;
      expect((u.host, u.port, u.isIp), ('api.example.test', 8443, false));
      final v6 = NetValidation.parse('[2001:db8::1]:53')!;
      expect((v6.host, v6.port, v6.isIp), ('2001:db8::1', 53, true));
      expect(NetValidation.parse('example.test', defaultPort: 443)!.port, 443);
      expect(NetValidation.parse('example.test:abc'), isNull);
      expect(NetValidation.portError('0'), isNotNull);
      expect(NetValidation.portError('65536'), isNotNull);
      expect(NetValidation.portError('443'), isNull);
    });
  });

  group('Error labelling', () {
    test('DNS, refused, unreachable, timeout and TLS failures are distinguishable', () {
      expect(NetError.classify(const SocketException('Failed host lookup: x')).kind, NetFailure.dns);
      expect(NetError.classify(const SocketException('x', osError: OSError('Connection refused', 111))).kind, NetFailure.refused);
      expect(NetError.classify(const SocketException('x', osError: OSError('No connection could be made', 10061))).kind, NetFailure.refused);
      expect(NetError.classify(const SocketException('x', osError: OSError('Network is unreachable', 101))).kind, NetFailure.unreachable);
      expect(NetError.classify(TimeoutException('t')).kind, NetFailure.timeout);
      expect(NetError.classify(const HandshakeException('CERTIFICATE_VERIFY_FAILED')).kind, NetFailure.tls);
      expect(NetError.classify(StateError('?')).kind, NetFailure.other);
      expect({for (final f in NetFailure.values) f.label}.length, NetFailure.values.length);
    });
  });

  group('Ping (KIT-12)', () {
    test('methods say what they measure', () {
      expect(PingMethod.tcp.label, 'TCP connect');
      expect(PingMethod.tcp.explanation, contains('Not ICMP'));
      expect(PingMethod.https.label, 'HTTPS request');
      expect(PingMethod.https.explanation, contains('Not ICMP'));
      expect(PingMethod.icmp.label, contains('ICMP'));
      expect(PingTools.maxAttempts, 10);
    });

    test('system ping output parsing and arguments', () {
      const out = 'PING example.test (192.0.2.1) 56(84) bytes of data.\n64 bytes from 192.0.2.1: icmp_seq=1 ttl=117 time=12.3 ms\n';
      final s = PingTools.parseIcmp(out, 1)!;
      expect(s.ms, 12.3);
      expect(s.detail, 'ttl=117');
      expect(PingTools.parseIcmp('1 packets transmitted, 0 received, 100% packet loss', 1), isNull);
      expect(PingTools.icmpArgs('example.test'), ['-c', '1', '-W', '3', '-n', 'example.test']);
    });

    test('statistics', () {
      final st = PingStats.of(const [PingSample(1, ms: 10), PingSample(2, ms: 30), PingSample(3, error: NetError(NetFailure.timeout, 't')), PingSample(4, ms: 20)]);
      expect((st.sent, st.received, st.minMs, st.avgMs, st.maxMs, st.lossPercent), (4, 3, 10.0, 20.0, 30.0, 25.0));
      expect(PingStats.of(const []).lossPercent, 0);
      expect(PingStats.of(const [PingSample(1, error: NetError(NetFailure.dns, 'x'))]).avgMs, isNull);
    });

    test('TCP connect to a loopback listener succeeds; a closed port is refused', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((s) => s.destroy());
      final ok = await PingTools.tcp('127.0.0.1', server.port, 1);
      expect(ok.ok, isTrue, reason: '${ok.error}');
      expect(ok.detail, contains('127.0.0.1'));
      final port = server.port;
      await server.close();
      final refused = await PingTools.tcp('127.0.0.1', port, 2, timeout: const Duration(seconds: 2));
      expect(refused.ok, isFalse);
      expect(refused.error!.kind, anyOf(NetFailure.refused, NetFailure.timeout));
    });
  });

  group('TLS checker (KIT-14)', () {
    const fixtures = 'test/features/dev_toolkit/fixtures/tls';
    late InternetAddress loopback;

    setUpAll(() async {
      loopback = (await InternetAddress.lookup('localhost')).first;
    });

    Future<SecureServerSocket> serve(String cert, String key) async {
      final ctx = SecurityContext()
        ..useCertificateChain('$fixtures/$cert')
        ..usePrivateKey('$fixtures/$key');
      final server = await SecureServerSocket.bind(loopback, 0, ctx);
      server.listen((s) => s.destroy(), onError: (_) {});
      return server;
    }

    SecurityContext trustTestCa() => SecurityContext(withTrustedRoots: false)..setTrustedCertificates('$fixtures/ca.pem');

    test('a valid certificate from a trusted CA is reported as trusted', () async {
      final server = await serve('leaf.pem', 'leaf.key');
      addTearDown(server.close);
      final r = await TlsChecker.check('localhost', server.port, context: trustTestCa());
      expect(r.failure, isNull);
      expect(r.trusted, isTrue);
      expect(r.cert!.subject, contains('CN=localhost'));
      expect(r.cert!.issuer, contains('DevFriend Test CA'));
      expect(r.cert!.daysToExpiry(DateTime.now().toUtc()), greaterThan(30000));
    });

    test('an untrusted chain is rejected, with the certificate captured for diagnosis only', () async {
      final server = await serve('leaf.pem', 'leaf.key');
      addTearDown(server.close);
      final r = await TlsChecker.check('localhost', server.port, context: SecurityContext(withTrustedRoots: false));
      expect(r.trusted, isFalse);
      expect(r.failure!.kind, NetFailure.tls);
      expect(r.cert?.subject, contains('localhost'));
      expect(TlsChecker.diagnose(r, DateTime.now().toUtc()).join(), contains('not trusted'));
    });

    test('an expired certificate is rejected and explained', () async {
      final server = await serve('expired.pem', 'expired.key');
      addTearDown(server.close);
      final r = await TlsChecker.check('localhost', server.port, context: trustTestCa());
      expect(r.trusted, isFalse);
      expect(r.failure!.kind, NetFailure.tls);
      expect(r.cert!.expired(DateTime.now().toUtc()), isTrue);
      expect(TlsChecker.diagnose(r, DateTime.now().toUtc()).join(), contains('expired'));
    });

    test('a port without TLS, a closed port and a DNS failure get different labels', () async {
      final plain = await ServerSocket.bind(loopback, 0);
      plain.listen((s) {
        s.write('HTTP/1.0 400 Bad Request\r\n\r\n');
        s.destroy();
      });
      final noTls = await TlsChecker.check('localhost', plain.port, timeout: const Duration(seconds: 3));
      expect(noTls.trusted, isFalse);
      expect(noTls.failure!.kind, isNot(NetFailure.dns));
      final port = plain.port;
      await plain.close();
      final closed = await TlsChecker.check('localhost', port, timeout: const Duration(seconds: 2));
      expect(closed.failure!.kind, anyOf(NetFailure.refused, NetFailure.timeout));
      final dns = await TlsChecker.check('nonexistent.invalid', 443, timeout: const Duration(seconds: 3));
      expect(dns.failure!.kind, anyOf(NetFailure.dns, NetFailure.timeout));
    });

    test('cancel ends a stalled handshake immediately', () async {
      // A listener that accepts but never answers the ClientHello.
      final silent = await ServerSocket.bind(loopback, 0);
      final held = <Socket>[];
      silent.listen(held.add);
      addTearDown(() async {
        for (final s in held) {
          s.destroy();
        }
        await silent.close();
      });
      final token = NetCancelToken();
      Future<void>.delayed(const Duration(milliseconds: 200), token.cancel);
      final sw = Stopwatch()..start();
      final r = await TlsChecker.check('localhost', silent.port, timeout: const Duration(seconds: 20), cancel: token);
      expect(r.failure!.kind, NetFailure.cancelled);
      expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test('diagnostics from captured certificate data', () {
      final now = DateTime.utc(2026, 6, 1);
      CertInfo cert(String subject, String issuer, DateTime from, DateTime to) => CertInfo(subject: subject, issuer: issuer, notBefore: from, notAfter: to, sha1: 'AA');
      TlsReport rep(CertInfo? c, {String host = 'app.example.test', NetFailure kind = NetFailure.tls}) => TlsReport(host: host, port: 443, trusted: false, cert: c, failure: NetError(kind, 'x'));
      final valid = (DateTime.utc(2026), DateTime.utc(2027));
      expect(TlsChecker.diagnose(rep(cert('CN=app.example.test', 'CN=app.example.test', valid.$1, valid.$2)), now).join(), contains('self-signed'));
      expect(TlsChecker.diagnose(rep(cert('CN=other.test', 'CN=CA', valid.$1, valid.$2)), now).join(), contains('other.test'));
      expect(TlsChecker.diagnose(rep(cert('CN=*.example.test', 'CN=CA', valid.$1, valid.$2)), now).join(), contains('not trusted'));
      expect(TlsChecker.diagnose(rep(cert('CN=app.example.test', 'CN=CA', DateTime.utc(2027), DateTime.utc(2028))), now).join(), contains('not valid until'));
      expect(TlsChecker.diagnose(rep(null), now).single, contains('No certificate'));
      expect(TlsChecker.diagnose(rep(null, kind: NetFailure.dns), now), isEmpty);
      final c = cert('CN=a', 'CN=b', DateTime.utc(2026), DateTime.utc(2026, 6, 11));
      expect(c.daysToExpiry(now), 10);
      expect(c.expired(now), isFalse);
    });
  });
}
