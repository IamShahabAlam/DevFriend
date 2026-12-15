import '../../../core/platform/capability.dart';
import '../../../core/platform/contracts/network_engine.dart';
import 'bandwidth.dart';
import 'rules.dart';

/// Built-in presets (spec §6.3). Illustrative artificial profiles, not measured cellular standards.
enum NetPreset {
  normal('Normal'),
  slow('Slow'),
  verySlow('Very slow'),
  offline('Offline'),
  custom('Custom');

  const NetPreset(this.label);
  final String label;

  static NetPreset byNameOr(Object? name, NetPreset fallback) => NetPreset.values.firstWhere((p) => p.name == name, orElse: () => fallback);
}

enum BandwidthMode { absolute, percentage }

/// A capability-gated simulation feature, used to map draft settings to [NetworkEngineSupport].
enum NetFeature {
  shaping('Bandwidth caps'),
  latencyLossJitter('Latency, jitter and loss'),
  offline('Offline (block all)'),
  intermittent('Intermittent connectivity'),
  domainBlocking('Domain/IP blocking'),
  dnsFailure('DNS failure');

  const NetFeature(this.label);
  final String label;

  Capability of(NetworkEngineSupport s) => switch (this) {
        NetFeature.shaping => s.shaping,
        NetFeature.latencyLossJitter => s.latencyLossJitter,
        NetFeature.offline => s.offline,
        NetFeature.intermittent => s.intermittent,
        NetFeature.domainBlocking => s.domainBlocking,
        NetFeature.dnsFailure => s.dnsFailure,
      };
}

/// Whether a control backed by [c] may be edited. Setup-required features are editable (setup happens at Start).
bool controlEnabled(Capability c) => c.usable || c.status == CapabilityStatus.setupRequired;

/// Editable simulation settings (the "draft"). Presets and profiles edit the draft; only Start/Apply
/// sends it to the engine (spec §6.3). Persisted as "last valid settings"; never auto-started.
class NetDraft {
  const NetDraft({
    this.preset = NetPreset.normal,
    this.profileName,
    this.bandwidthMode = BandwidthMode.absolute,
    this.downKbps,
    this.upKbps,
    this.downPercent,
    this.upPercent,
    this.latencyMs = 0,
    this.jitterMs = 0,
    this.lossPercent = 0,
    this.offline = false,
    this.intermittentEnabled = false,
    this.connectedSec = 30,
    this.blockedSec = 10,
    this.repeat,
    this.allApps = false,
    this.packages = const [],
    this.appLabels = const {},
    this.rulesText = '',
    this.dnsFailure = DnsFailureMode.none,
  });

  static const schema = 1;
  static const defaults = NetDraft();

  final NetPreset preset;
  final String? profileName; // label while a loaded profile is unchanged
  final BandwidthMode bandwidthMode;
  final int? downKbps; // absolute mode; null = unlimited, 0 = block
  final int? upKbps;
  final double? downPercent; // percentage mode; null = not limited, 0-100 = % of baseline remaining
  final double? upPercent;
  final int latencyMs; // added one-way delay 0-2000 (not RTT)
  final int jitterMs; // 0-500
  final double lossPercent; // 0-100
  final bool offline; // block both directions of scoped traffic
  final bool intermittentEnabled;
  final int connectedSec; // 1-600
  final int blockedSec; // 1-600
  final int? repeat; // null = until stopped
  final bool allApps;
  final List<String> packages;
  final Map<String, String> appLabels; // package -> label (display only)
  final String rulesText; // one domain / IP / CIDR per line
  final DnsFailureMode dnsFailure;

  /// Applies a preset's values to the draft. Scope, rules and DNS settings are kept.
  NetDraft withPreset(NetPreset p) => switch (p) {
        NetPreset.normal => _shape(p, null, null, 0, 0, 0),
        NetPreset.slow => _shape(p, 1500, 500, 150, 0, 1),
        NetPreset.verySlow => _shape(p, 256, 128, 400, 0, 2),
        NetPreset.offline => copyWith(preset: p, offline: true, intermittentEnabled: false, clearProfile: true),
        NetPreset.custom => copyWith(preset: p, clearProfile: true),
      };

  NetDraft _shape(NetPreset p, int? down, int? up, int lat, int jit, double loss) => NetDraft(
        preset: p,
        bandwidthMode: BandwidthMode.absolute,
        downKbps: down,
        upKbps: up,
        downPercent: downPercent,
        upPercent: upPercent,
        latencyMs: lat,
        jitterMs: jit,
        lossPercent: loss,
        offline: false,
        intermittentEnabled: false,
        connectedSec: connectedSec,
        blockedSec: blockedSec,
        repeat: repeat,
        allApps: allApps,
        packages: packages,
        appLabels: appLabels,
        rulesText: rulesText,
        dnsFailure: dnsFailure,
      );

  /// Scope settings are not part of a preset; everything else is "custom" once edited.
  NetDraft withScope({bool? allApps, List<String>? packages, Map<String, String>? appLabels}) =>
      copyWith(allApps: allApps, packages: packages, appLabels: appLabels, keepPreset: true);

  NetDraft copyWith({
    NetPreset? preset,
    BandwidthMode? bandwidthMode,
    int? Function()? downKbps,
    int? Function()? upKbps,
    double? Function()? downPercent,
    double? Function()? upPercent,
    int? latencyMs,
    int? jitterMs,
    double? lossPercent,
    bool? offline,
    bool? intermittentEnabled,
    int? connectedSec,
    int? blockedSec,
    int? Function()? repeat,
    bool? allApps,
    List<String>? packages,
    Map<String, String>? appLabels,
    String? rulesText,
    DnsFailureMode? dnsFailure,
    String? profileName,
    bool clearProfile = false,
    bool keepPreset = false,
  }) {
    // Any value edit (other than choosing a preset, scope or rules with keepPreset) turns the draft into "Custom".
    final edited = preset == null && !keepPreset;
    return NetDraft(
      preset: preset ?? (edited ? NetPreset.custom : this.preset),
      profileName: clearProfile || edited ? profileName : (profileName ?? this.profileName),
      bandwidthMode: bandwidthMode ?? this.bandwidthMode,
      downKbps: downKbps != null ? downKbps() : this.downKbps,
      upKbps: upKbps != null ? upKbps() : this.upKbps,
      downPercent: downPercent != null ? downPercent() : this.downPercent,
      upPercent: upPercent != null ? upPercent() : this.upPercent,
      latencyMs: latencyMs ?? this.latencyMs,
      jitterMs: jitterMs ?? this.jitterMs,
      lossPercent: lossPercent ?? this.lossPercent,
      offline: offline ?? this.offline,
      intermittentEnabled: intermittentEnabled ?? this.intermittentEnabled,
      connectedSec: connectedSec ?? this.connectedSec,
      blockedSec: blockedSec ?? this.blockedSec,
      repeat: repeat != null ? repeat() : this.repeat,
      allApps: allApps ?? this.allApps,
      packages: packages ?? this.packages,
      appLabels: appLabels ?? this.appLabels,
      rulesText: rulesText ?? this.rulesText,
      dnsFailure: dnsFailure ?? this.dnsFailure,
    );
  }

  /// Display label sent to the engine and shown in Active Sessions.
  String get label => profileName ?? preset.label;

  RuleSet get rules => Rules.parse(rulesText);

  bool get hasShaping =>
      !offline &&
      (bandwidthMode == BandwidthMode.absolute ? (downKbps != null || upKbps != null) : (downPercent != null || upPercent != null));
  bool get hasQuality => !offline && (latencyMs > 0 || jitterMs > 0 || lossPercent > 0);

  /// Features this draft actually uses (for capability gating at Start).
  Set<NetFeature> get usedFeatures {
    final r = rules;
    return {
      if (offline) NetFeature.offline,
      if (hasShaping) NetFeature.shaping,
      if (hasQuality) NetFeature.latencyLossJitter,
      if (!offline && intermittentEnabled) NetFeature.intermittent,
      if (!r.isEmpty) NetFeature.domainBlocking,
      if (dnsFailure != DnsFailureMode.none) NetFeature.dnsFailure,
    };
  }

  /// Effective caps in kbps for the current mode (`null` = unlimited, 0 = block).
  (int?, int?) effectiveCaps(SpeedBaseline? baseline) {
    if (offline) return (0, 0);
    if (bandwidthMode == BandwidthMode.absolute) return (downKbps, upKbps);
    int? pct(double? p, int? base) => p == null ? null : (base == null ? null : Bandwidth.capFromPercent(base, p));
    return (pct(downPercent, baseline?.downKbps), pct(upPercent, baseline?.upKbps));
  }

  /// Blocking problems that prevent Start (empty when the draft can be started).
  List<String> validate({required SpeedBaseline? baseline, required DateTime nowUtc, NetworkEngineSupport? support}) {
    final out = <String>[];
    if (!allApps && packages.isEmpty) out.add('Select at least one target app, or choose All eligible apps.');
    if (latencyMs < 0 || latencyMs > 2000) out.add('Added latency must be 0-2,000 ms.');
    if (jitterMs < 0 || jitterMs > 500) out.add('Jitter must be 0-500 ms.');
    if (lossPercent < 0 || lossPercent > 100) out.add('Packet loss must be 0-100%.');
    for (final v in [downKbps, upKbps]) {
      if (v != null && (v < 0 || v > Bandwidth.maxKbps)) out.add('Caps must be 0-1,000 Mbps.');
    }
    if (intermittentEnabled && !offline) {
      if (connectedSec < 1 || connectedSec > 600 || blockedSec < 1 || blockedSec > 600) out.add('Intermittent phases must be 1-600 seconds.');
      if (repeat != null && repeat! < 1) out.add('Repeat count must be at least 1.');
    }
    if (!offline && bandwidthMode == BandwidthMode.percentage && (downPercent != null || upPercent != null)) {
      final st = baseline?.status(nowUtc) ?? BaselineStatus.missing;
      if (st == BaselineStatus.missing) {
        out.add('Percentage caps need a baseline: run a speed test or enter a manual baseline.');
      } else if (st == BaselineStatus.stale) {
        out.add('The baseline is older than 24 hours: run a fresh speed test or accept it as Manual.');
      } else {
        if (downPercent != null && baseline!.downKbps == null) out.add('The baseline has no download value.');
        if (upPercent != null && baseline!.upKbps == null) out.add('The baseline has no upload value.');
      }
    }
    final r = rules;
    if (!r.isValid) out.add('Fix ${r.errors.length} invalid blocking rule(s).');
    if (support != null) {
      if (!controlEnabled(support.vpn)) out.add('Network simulation: ${support.vpn.status.label}. ${support.vpn.reason ?? ''}'.trim());
      for (final f in usedFeatures) {
        final c = f.of(support);
        if (!controlEnabled(c)) out.add('${f.label}: ${c.status.label}${c.reason == null ? '' : '. ${c.reason}'}');
      }
    }
    return out;
  }

  /// Engine config. Call only after [validate] returned no problems.
  NetworkSimConfig toConfig(SpeedBaseline? baseline) {
    final (down, up) = effectiveCaps(baseline);
    final r = rules;
    final mode = offline ? NetworkMode.offline : (intermittentEnabled ? NetworkMode.intermittent : NetworkMode.shape);
    return NetworkSimConfig(
      mode: mode,
      packages: allApps ? const [] : packages,
      allApps: allApps,
      downKbps: down,
      upKbps: up,
      latencyMs: offline ? 0 : latencyMs,
      jitterMs: offline ? 0 : jitterMs,
      lossPercent: offline ? 0 : lossPercent,
      intermittent: mode == NetworkMode.intermittent ? IntermittentConfig(connectedSeconds: connectedSec, blockedSeconds: blockedSec, repeat: repeat) : null,
      blockedDomains: r.domains,
      blockedCidrs: r.cidrs,
      dnsFailure: dnsFailure,
      label: label,
    );
  }

  /// Short summary of the advanced settings (shown while the section is collapsed).
  String advancedSummary(SpeedBaseline? baseline) {
    if (offline) return 'Offline: all scoped traffic blocked';
    final (d, u) = effectiveCaps(baseline);
    final parts = <String>[
      '↓ ${Bandwidth.label(d)} · ↑ ${Bandwidth.label(u)}',
      if (latencyMs > 0) '+$latencyMs ms',
      if (jitterMs > 0) '±$jitterMs ms',
      if (lossPercent > 0) '${Bandwidth.trim(lossPercent, maxDecimals: 1)}% loss',
      if (intermittentEnabled) '${connectedSec}s on / ${blockedSec}s off',
      if (rules.domains.length + rules.cidrs.length > 0) '${rules.domains.length + rules.cidrs.length} block rule(s)',
      if (dnsFailure != DnsFailureMode.none) 'DNS ${dnsFailure.name}',
    ];
    return parts.join(' · ');
  }

  String get scopeLabel => allApps ? 'All eligible apps' : '${packages.length} app${packages.length == 1 ? '' : 's'}';

  Map<String, dynamic> toMap() => {
        'schema': schema,
        'preset': preset.name,
        'profileName': profileName,
        'bandwidthMode': bandwidthMode.name,
        'downKbps': downKbps,
        'upKbps': upKbps,
        'downPercent': downPercent,
        'upPercent': upPercent,
        'latencyMs': latencyMs,
        'jitterMs': jitterMs,
        'lossPercent': lossPercent,
        'offline': offline,
        'intermittentEnabled': intermittentEnabled,
        'connectedSec': connectedSec,
        'blockedSec': blockedSec,
        'repeat': repeat,
        'allApps': allApps,
        'packages': packages,
        'appLabels': appLabels,
        'rulesText': rulesText,
        'dnsFailure': dnsFailure.name,
      };

  /// Tolerant decode: unknown/invalid fields fall back to defaults and values are clamped to range.
  factory NetDraft.fromMap(Map<dynamic, dynamic> m) {
    int? kbps(Object? v) => v is num ? v.toInt().clamp(0, Bandwidth.maxKbps) : null;
    double? pct(Object? v) => v is num ? v.toDouble().clamp(0, 100) : null;
    int clampInt(Object? v, int lo, int hi, int def) => v is num ? v.toInt().clamp(lo, hi) : def;
    return NetDraft(
      preset: NetPreset.byNameOr(m['preset'], NetPreset.custom),
      profileName: m['profileName'] as String?,
      bandwidthMode: m['bandwidthMode'] == 'percentage' ? BandwidthMode.percentage : BandwidthMode.absolute,
      downKbps: kbps(m['downKbps']),
      upKbps: kbps(m['upKbps']),
      downPercent: pct(m['downPercent']),
      upPercent: pct(m['upPercent']),
      latencyMs: clampInt(m['latencyMs'], 0, 2000, 0),
      jitterMs: clampInt(m['jitterMs'], 0, 500, 0),
      lossPercent: (pct(m['lossPercent']) ?? 0),
      offline: m['offline'] == true,
      intermittentEnabled: m['intermittentEnabled'] == true,
      connectedSec: clampInt(m['connectedSec'], 1, 600, 30),
      blockedSec: clampInt(m['blockedSec'], 1, 600, 10),
      repeat: m['repeat'] is num ? (m['repeat'] as num).toInt().clamp(1, 100000) : null,
      allApps: m['allApps'] == true,
      packages: m['packages'] is List ? List<String>.from((m['packages'] as List).whereType<String>()) : const [],
      appLabels: m['appLabels'] is Map ? {for (final e in (m['appLabels'] as Map).entries) if (e.key is String && e.value is String) e.key as String: e.value as String} : const {},
      rulesText: m['rulesText'] is String ? m['rulesText'] as String : '',
      dnsFailure: DnsFailureMode.values.firstWhere((d) => d.name == m['dnsFailure'], orElse: () => DnsFailureMode.none),
    );
  }
}

/// "Slow · 1.5/0.5 Mbps · 2 apps" (Active Sessions summary) from an engine config.
String sessionSummary(NetworkSimConfig c) {
  final rate = c.mode == NetworkMode.offline ? 'Offline' : Bandwidth.pair(c.downKbps, c.upKbps);
  final scope = c.allApps ? 'All eligible apps' : '${c.packages.length} app${c.packages.length == 1 ? '' : 's'}';
  final parts = [c.label, if (rate != c.label) rate, if (c.latencyMs > 0) '+${c.latencyMs} ms', if (c.mode == NetworkMode.intermittent) 'intermittent', scope];
  return parts.join(' · ');
}
