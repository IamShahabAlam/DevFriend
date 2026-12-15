import 'package:devfriend/core/platform/capability.dart';
import 'package:devfriend/core/platform/contracts/network_engine.dart';
import 'package:devfriend/features/network_lab/logic/bandwidth.dart';
import 'package:devfriend/features/network_lab/logic/net_draft.dart';
import 'package:devfriend/features/network_lab/logic/rules.dart';
import 'package:devfriend/features/network_lab/logic/speed_endpoints.dart';
import 'package:devfriend/features/network_lab/logic/speed_math.dart';
import 'package:flutter_test/flutter_test.dart';

const _allAvailable = NetworkEngineSupport(
  vpn: Capability.available,
  offline: Capability.available,
  shaping: Capability.available,
  latencyLossJitter: Capability.available,
  domainBlocking: Capability.available,
  dnsFailure: Capability.available,
  intermittent: Capability.available,
);

void main() {
  final now = DateTime.utc(2026, 12, 15, 12);
  const scoped = NetDraft(packages: ['com.example.target']);

  group('Presets (spec §6.3 exact values)', () {
    test('Normal = unlimited / 0 ms / 0% loss', () {
      final c = scoped.withPreset(NetPreset.normal).toConfig(null);
      expect(c.mode, NetworkMode.shape);
      expect(c.downKbps, isNull);
      expect(c.upKbps, isNull);
      expect(c.latencyMs, 0);
      expect(c.lossPercent, 0);
      expect(c.label, 'Normal');
    });

    test('Slow = 1.5 Mbps down / 0.5 up / 150 ms / 1%', () {
      final c = scoped.withPreset(NetPreset.slow).toConfig(null);
      expect([c.downKbps, c.upKbps, c.latencyMs, c.lossPercent], [1500, 500, 150, 1.0]);
      expect(c.label, 'Slow');
    });

    test('Very slow = 0.256 down / 0.128 up / 400 ms / 2%', () {
      final c = scoped.withPreset(NetPreset.verySlow).toConfig(null);
      expect([c.downKbps, c.upKbps, c.latencyMs, c.lossPercent], [256, 128, 400, 2.0]);
    });

    test('Offline blocks both directions', () {
      final c = scoped.withPreset(NetPreset.offline).toConfig(null);
      expect(c.mode, NetworkMode.offline);
      expect(c.downKbps, 0);
      expect(c.upKbps, 0);
    });

    test('presets keep scope, editing turns the draft Custom, and a preset clears Offline', () {
      final s = scoped.withPreset(NetPreset.slow);
      expect(s.packages, ['com.example.target']);
      final edited = s.copyWith(latencyMs: 200);
      expect(edited.preset, NetPreset.custom);
      expect(edited.label, 'Custom');
      expect(scoped.withPreset(NetPreset.offline).withPreset(NetPreset.slow).offline, isFalse);
    });

    test('session summary format', () {
      final c = const NetDraft(packages: ['a', 'b']).withPreset(NetPreset.slow).toConfig(null);
      expect(sessionSummary(c), 'Slow · 1.5/0.5 Mbps · +150 ms · 2 apps');
    });
  });

  group('Units and parsing', () {
    test('Kbps/Mbps decimal units', () {
      expect(Bandwidth.parse('1.5', RateUnit.mbps).kbps, 1500);
      expect(Bandwidth.parse('256', RateUnit.kbps).kbps, 256);
      expect(Bandwidth.parse('0.256 Mbps', RateUnit.kbps).kbps, 256);
      expect(Bandwidth.parse('512kbps', RateUnit.mbps).kbps, 512);
      expect(Bandwidth.parse('1,000', RateUnit.mbps).kbps, 1000000);
    });

    test('0 means block and is valid; unlimited is not a number', () {
      final z = Bandwidth.parse('0', RateUnit.mbps);
      expect(z.isValid, isTrue);
      expect(z.kbps, 0);
      expect(Bandwidth.label(0), 'Blocked');
      expect(Bandwidth.label(null), 'Unlimited');
      expect(Bandwidth.parse('unlimited', RateUnit.mbps).isValid, isFalse);
    });

    test('invalid input is rejected with a reason', () {
      expect(Bandwidth.parse('', RateUnit.mbps).error, isNotNull);
      expect(Bandwidth.parse('abc', RateUnit.mbps).error, isNotNull);
      expect(Bandwidth.parse('-1', RateUnit.mbps).error, contains('0 or more'));
      expect(Bandwidth.parse('1001', RateUnit.mbps).error, contains('1,000 Mbps'));
      expect(Bandwidth.parse('0.0001', RateUnit.mbps).error, isNotNull);
    });

    test('labels and pairs', () {
      expect(Bandwidth.label(1500), '1.5 Mbps');
      expect(Bandwidth.label(256), '256 Kbps');
      expect(Bandwidth.pair(1500, 500), '1.5/0.5 Mbps');
      expect(Bandwidth.pair(256, 128), '256/128 Kbps');
      expect(Bandwidth.pair(null, null), 'Unlimited');
    });
  });

  group('Percentage of baseline', () {
    test('25% means 25% remaining, not a 25% reduction', () {
      expect(Bandwidth.capFromPercent(10000, 25), 2500);
      expect(Bandwidth.capFromPercent(10000, 100), 10000);
      expect(Bandwidth.capFromPercent(10000, 0), 0);
      expect(Bandwidth.capFromPercent(10000, 150), 10000);
    });

    test('draft caps come from the stored baseline snapshot', () {
      final b = SpeedBaseline(downKbps: 40000, upKbps: 8000, measuredAt: now.subtract(const Duration(hours: 1)));
      final d = scoped.copyWith(bandwidthMode: BandwidthMode.percentage, downPercent: () => 25, upPercent: () => 50);
      expect(d.effectiveCaps(b), (10000, 4000));
      expect(d.validate(baseline: b, nowUtc: now), isEmpty);
      final c = d.toConfig(b);
      expect([c.downKbps, c.upKbps], [10000, 4000]);
    });

    test('24-hour freshness, stale needs explicit Manual acceptance, missing baseline blocks start', () {
      final fresh = SpeedBaseline(downKbps: 1000, measuredAt: now.subtract(const Duration(hours: 23, minutes: 59)));
      final stale = SpeedBaseline(downKbps: 1000, measuredAt: now.subtract(const Duration(hours: 24, minutes: 1)));
      expect(fresh.status(now), BaselineStatus.fresh);
      expect(stale.status(now), BaselineStatus.stale);
      expect(stale.usable(now), isFalse);
      expect(stale.asManual().status(now), BaselineStatus.manual);
      expect(stale.asManual().usable(now), isTrue);

      final d = scoped.copyWith(bandwidthMode: BandwidthMode.percentage, downPercent: () => 25);
      expect(d.validate(baseline: null, nowUtc: now).single, contains('baseline'));
      expect(d.validate(baseline: stale, nowUtc: now).single, contains('24 hours'));
      expect(d.validate(baseline: stale.asManual(), nowUtc: now), isEmpty);
    });

    test('baseline round-trips and rejects garbage', () {
      final b = SpeedBaseline(downKbps: 1, upKbps: 2, measuredAt: now, manual: true, source: 'x');
      final r = SpeedBaseline.fromMap(b.toMap())!;
      expect([r.downKbps, r.upKbps, r.manual, r.source, r.measuredAt], [1, 2, true, 'x', now]);
      expect(SpeedBaseline.fromMap({'downKbps': 1}), isNull);
      expect(SpeedBaseline.fromMap('nope'), isNull);
    });
  });

  group('Draft validation and capability gating', () {
    test('selected-app scope needs at least one app unless all apps', () {
      expect(const NetDraft().validate(baseline: null, nowUtc: now).first, contains('at least one'));
      expect(const NetDraft(allApps: true).validate(baseline: null, nowUtc: now), isEmpty);
      expect(const NetDraft(allApps: true).toConfig(null).packages, isEmpty);
    });

    test('unsupported features block start with the engine reason', () {
      const support = NetworkEngineSupport(
        vpn: Capability.available,
        offline: Capability.available,
        shaping: Capability.available,
        latencyLossJitter: Capability(CapabilityStatus.notSupported, reason: 'Delay queue not available'),
        domainBlocking: Capability.available,
        dnsFailure: Capability.available,
        intermittent: Capability.available,
      );
      final d = scoped.withPreset(NetPreset.slow);
      final p = d.validate(baseline: null, nowUtc: now, support: support);
      expect(p.single, contains('Delay queue not available'));
      expect(scoped.withPreset(NetPreset.offline).validate(baseline: null, nowUtc: now, support: support), isEmpty);
      expect(d.validate(baseline: null, nowUtc: now, support: _allAvailable), isEmpty);
      expect(scoped.validate(baseline: null, nowUtc: now, support: NetworkEngineSupport.unsupported).single, contains('Not supported'));
    });

    test('intermittent config and range checks', () {
      final d = scoped.copyWith(intermittentEnabled: true, connectedSec: 5, blockedSec: 3, repeat: () => 4);
      final c = d.toConfig(null);
      expect(c.mode, NetworkMode.intermittent);
      expect([c.intermittent!.connectedSeconds, c.intermittent!.blockedSeconds, c.intermittent!.repeat], [5, 3, 4]);
      expect(scoped.copyWith(intermittentEnabled: true, blockedSec: 601).validate(baseline: null, nowUtc: now), isNotEmpty);
      expect(scoped.copyWith(latencyMs: 2001).validate(baseline: null, nowUtc: now), isNotEmpty);
      expect(scoped.copyWith(jitterMs: 501).validate(baseline: null, nowUtc: now), isNotEmpty);
    });

    test('draft map round-trip and tolerant decode', () {
      final d = scoped.withPreset(NetPreset.slow).copyWith(rulesText: 'a.example.com', keepPreset: true, dnsFailure: DnsFailureMode.nxdomain);
      final r = NetDraft.fromMap(d.toMap());
      expect(r.toMap(), d.toMap());
      final junk = NetDraft.fromMap({'latencyMs': 99999, 'packages': [1, 'x'], 'preset': 'nope', 'dnsFailure': 7});
      expect(junk.latencyMs, 2000);
      expect(junk.packages, ['x']);
      expect(junk.dnsFailure, DnsFailureMode.none);
    });
  });

  group('Domain / CIDR rules', () {
    test('valid hostnames, IPs and CIDRs are normalised', () {
      expect(Rules.check('API.Example.com.').normalized, 'api.example.com');
      expect(Rules.check('192.0.2.5').normalized, '192.0.2.5/32');
      expect(Rules.check('10.0.0.0/8').normalized, '10.0.0.0/8');
      expect(Rules.check('2001:db8::1').normalized, '2001:db8::1/128');
      expect(Rules.check('2001:db8::/32').kind, RuleKind.cidr);
    });

    test('invalid rules are rejected with reasons', () {
      expect(Rules.check('https://example.com/path').error, contains('URL paths'));
      expect(Rules.check('*.example.com').error, contains('Wildcards'));
      expect(Rules.check('localhost').error, isNotNull);
      expect(Rules.check('-bad.example.com').error, isNotNull);
      expect(Rules.check('300.1.1.1').error, isNotNull);
      expect(Rules.check('10.0.0.0/33').error, contains('0-32'));
      expect(Rules.check('192.168.1.5/24').error, contains('192.168.1.0/24'));
      expect(Rules.check('0.0.0.0/0').error, contains('Offline'));
      expect(Rules.check('example.com:443').error, contains('port'));
    });

    test('multi-line parsing: comments, duplicates and line numbers', () {
      final r = Rules.parse('# block\napi.example.com\napi.example.com\n\n192.0.2.1\nbad_host!\n');
      expect(r.domains, ['api.example.com']);
      expect(r.cidrs, ['192.0.2.1/32']);
      expect(r.errors.keys, [6]);
      final c = scoped.copyWith(rulesText: 'a.example.com\n198.51.100.0/24').toConfig(null);
      expect(c.blockedDomains, ['a.example.com']);
      expect(c.blockedCidrs, ['198.51.100.0/24']);
    });
  });

  group('Speed math', () {
    test('jitter = mean absolute difference of consecutive samples', () {
      expect(SpeedMath.jitter([10, 20, 15, 15]), closeTo((10 + 5 + 0) / 3, 1e-9));
      expect(SpeedMath.jitter([42]), isNull);
      expect(SpeedMath.median([3, 1, 2]), 2);
      expect(SpeedMath.median([4, 1, 2, 3]), 2.5);
    });

    test('throughput excludes warm-up when enough data remains', () {
      // 1 MB per 100 ms after first byte at 50 ms.
      final samples = [for (var i = 0; i <= 20; i++) TransferSample(50000 + i * 100000, i * 1000000)];
      final t = SpeedMath.throughput(samples, warmup: const Duration(seconds: 1))!;
      expect(t.warmupExcluded, isTrue);
      expect(t.bitsPerSecond, closeTo(80e6, 1));
      final whole = SpeedMath.throughput(samples.take(5).toList(), warmup: const Duration(seconds: 1))!;
      expect(whole.warmupExcluded, isFalse);
      expect(whole.bitsPerSecond, closeTo(4000000 * 8 / 0.45, 1));
      expect(SpeedMath.throughput(const []), isNull);
      expect(SpeedMath.throughput(const [TransferSample(100, 0)]), isNull);
    });
  });

  group('Endpoints', () {
    test('validation', () {
      expect(SpeedTestProvider.validate(SpeedTestProvider.cloudflareDownload, download: true), isNull);
      expect(SpeedTestProvider.validate(SpeedTestProvider.cloudflareUpload, download: false), isNull);
      expect(SpeedTestProvider.validate('http://example.com/x', download: true), contains('https'));
      expect(SpeedTestProvider.validate('http://192.168.1.10:8080/down?bytes={bytes}', download: true), isNull);
      expect(SpeedTestProvider.validate('https://user:pw@example.com/', download: true), contains('credentials'));
      expect(SpeedTestProvider.validate('ftp://example.com/', download: true), isNotNull);
      expect(SpeedTestProvider.validate('example.com', download: true), isNotNull);
      expect(SpeedTestProvider.validate('https://x.example.com/up?b={bytes}', download: false), isNotNull);
    });

    test('provider adapter builds URIs', () {
      final p = SpeedTestProvider.fromSettings(SpeedTestProvider.cloudflareDownload, SpeedTestProvider.cloudflareUpload)!;
      expect(p.isCloudflare, isTrue);
      expect(p.downloadUri(25000000).toString(), 'https://speed.cloudflare.com/__down?bytes=25000000');
      expect(p.latencyUri.toString(), 'https://speed.cloudflare.com/__down?bytes=0');
      expect(p.uploadUri.toString(), 'https://speed.cloudflare.com/__up');
      expect(SpeedTestProvider.fromSettings('', ''), isNull);
      expect(SpeedTestProvider.fromSettings('https://a.example.com/file.bin', '')!.latencyUsesHead, isTrue);
      expect(const SpeedTestLimits().estimatedMaxBytes(upload: true), greaterThanOrEqualTo(50000000));
    });
  });
}
