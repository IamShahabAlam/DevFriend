import '../capability.dart';

/// Contract between Network Lab (Dart) and the Android local-VPN engine (Kotlin).
/// Channel: MethodChannel `devfriend/network`, EventChannel `devfriend/network/events`.
///
/// Semantics (spec §6.3): bandwidth in decimal kbps (1 Mbps = 1000 kbps); `null` = unlimited,
/// `0` = block that direction. Latency = added one-way delay ms (0-2000). Jitter 0-500 ms. Loss 0-100 %.

enum NetworkMode { shape, offline, intermittent }

enum DnsFailureMode { none, timeout, servfail, nxdomain }

class IntermittentConfig {
  const IntermittentConfig({required this.connectedSeconds, required this.blockedSeconds, this.repeat});
  final int connectedSeconds; // 1-600
  final int blockedSeconds; // 1-600
  final int? repeat; // null = until stopped

  Map<String, dynamic> toMap() => {'connectedSeconds': connectedSeconds, 'blockedSeconds': blockedSeconds, 'repeat': repeat};
  factory IntermittentConfig.fromMap(Map m) => IntermittentConfig(connectedSeconds: m['connectedSeconds'] as int, blockedSeconds: m['blockedSeconds'] as int, repeat: m['repeat'] as int?);
}

class NetworkSimConfig {
  const NetworkSimConfig({
    required this.mode,
    this.packages = const [],
    this.allApps = false,
    this.downKbps,
    this.upKbps,
    this.latencyMs = 0,
    this.jitterMs = 0,
    this.lossPercent = 0,
    this.intermittent,
    this.blockedDomains = const [],
    this.blockedCidrs = const [],
    this.dnsFailure = DnsFailureMode.none,
    this.label = 'Custom',
  });

  final NetworkMode mode;
  final List<String> packages; // selected app package names (default scope)
  final bool allApps; // explicit all-eligible-apps scope (DevFriend itself excluded)
  final int? downKbps;
  final int? upKbps;
  final int latencyMs;
  final int jitterMs;
  final double lossPercent;
  final IntermittentConfig? intermittent;
  final List<String> blockedDomains;
  final List<String> blockedCidrs;
  final DnsFailureMode dnsFailure;
  final String label;

  Map<String, dynamic> toMap() => {
        'mode': mode.name,
        'packages': packages,
        'allApps': allApps,
        'downKbps': downKbps,
        'upKbps': upKbps,
        'latencyMs': latencyMs,
        'jitterMs': jitterMs,
        'lossPercent': lossPercent,
        'intermittent': intermittent?.toMap(),
        'blockedDomains': blockedDomains,
        'blockedCidrs': blockedCidrs,
        'dnsFailure': dnsFailure.name,
        'label': label,
      };

  factory NetworkSimConfig.fromMap(Map m) => NetworkSimConfig(
        mode: NetworkMode.values.byName(m['mode'] as String),
        packages: List<String>.from(m['packages'] as List? ?? const []),
        allApps: m['allApps'] as bool? ?? false,
        downKbps: m['downKbps'] as int?,
        upKbps: m['upKbps'] as int?,
        latencyMs: m['latencyMs'] as int? ?? 0,
        jitterMs: m['jitterMs'] as int? ?? 0,
        lossPercent: (m['lossPercent'] as num? ?? 0).toDouble(),
        intermittent: m['intermittent'] == null ? null : IntermittentConfig.fromMap(m['intermittent'] as Map),
        blockedDomains: List<String>.from(m['blockedDomains'] as List? ?? const []),
        blockedCidrs: List<String>.from(m['blockedCidrs'] as List? ?? const []),
        dnsFailure: DnsFailureMode.values.byName(m['dnsFailure'] as String? ?? 'none'),
        label: m['label'] as String? ?? 'Custom',
      );
}

/// Engine feature support reported by the native side (what this build/device can actually do).
class NetworkEngineSupport {
  const NetworkEngineSupport({required this.vpn, required this.offline, required this.shaping, required this.latencyLossJitter, required this.domainBlocking, required this.dnsFailure, required this.intermittent});
  final Capability vpn; // VpnService available + consent state
  final Capability offline;
  final Capability shaping;
  final Capability latencyLossJitter;
  final Capability domainBlocking;
  final Capability dnsFailure;
  final Capability intermittent;

  factory NetworkEngineSupport.fromMap(Map m) => NetworkEngineSupport(
        vpn: Capability.fromMap(m['vpn'] as Map),
        offline: Capability.fromMap(m['offline'] as Map),
        shaping: Capability.fromMap(m['shaping'] as Map),
        latencyLossJitter: Capability.fromMap(m['latencyLossJitter'] as Map),
        domainBlocking: Capability.fromMap(m['domainBlocking'] as Map),
        dnsFailure: Capability.fromMap(m['dnsFailure'] as Map),
        intermittent: Capability.fromMap(m['intermittent'] as Map),
      );

  static const unsupported = NetworkEngineSupport(
    vpn: Capability(CapabilityStatus.notSupported, reason: 'Local VPN network simulation is available on Android only.'),
    offline: Capability(CapabilityStatus.notSupported),
    shaping: Capability(CapabilityStatus.notSupported),
    latencyLossJitter: Capability(CapabilityStatus.notSupported),
    domainBlocking: Capability(CapabilityStatus.notSupported),
    dnsFailure: Capability(CapabilityStatus.notSupported),
    intermittent: Capability(CapabilityStatus.notSupported),
  );
}

enum NetworkEngineState { idle, starting, running, paused, stopping, interrupted, error }

/// Engine status event (also returned by [NetworkEngine.currentState] for reconciliation).
class NetworkSessionEvent {
  const NetworkSessionEvent({
    required this.state,
    this.sessionId,
    this.config,
    this.phase,
    this.phaseRemainingSec,
    this.cycle,
    this.bytesUp = 0,
    this.bytesDown = 0,
    this.packetsDropped = 0,
    this.observedDownKbps,
    this.observedUpKbps,
    this.error,
    this.startedAtMs,
  });

  final NetworkEngineState state;
  final String? sessionId;
  final NetworkSimConfig? config;
  final String? phase; // 'connected' | 'blocked' for intermittent
  final int? phaseRemainingSec;
  final int? cycle;
  final int bytesUp;
  final int bytesDown;
  final int packetsDropped;
  final double? observedDownKbps; // measured through the engine (observations, not targets)
  final double? observedUpKbps;
  final String? error; // e.g. VPN_REVOKED, VPN_CONFLICT, START_FAILED: message
  final int? startedAtMs; // epoch ms

  factory NetworkSessionEvent.fromMap(Map m) => NetworkSessionEvent(
        state: NetworkEngineState.values.byName(m['state'] as String),
        sessionId: m['sessionId'] as String?,
        config: m['config'] == null ? null : NetworkSimConfig.fromMap(m['config'] as Map),
        phase: m['phase'] as String?,
        phaseRemainingSec: m['phaseRemainingSec'] as int?,
        cycle: m['cycle'] as int?,
        bytesUp: (m['bytesUp'] as num? ?? 0).toInt(),
        bytesDown: (m['bytesDown'] as num? ?? 0).toInt(),
        packetsDropped: (m['packetsDropped'] as num? ?? 0).toInt(),
        observedDownKbps: (m['observedDownKbps'] as num?)?.toDouble(),
        observedUpKbps: (m['observedUpKbps'] as num?)?.toDouble(),
        error: m['error'] as String?,
        startedAtMs: m['startedAtMs'] as int?,
      );

  static const idle = NetworkSessionEvent(state: NetworkEngineState.idle);
}

class VisibleApp {
  const VisibleApp({required this.packageName, required this.label, this.versionName, this.isSystem = false, this.icon});
  final String packageName;
  final String label;
  final String? versionName;
  final bool isSystem;
  final List<int>? icon; // PNG bytes (small), optional

  factory VisibleApp.fromMap(Map m) => VisibleApp(
        packageName: m['packageName'] as String,
        label: m['label'] as String,
        versionName: m['versionName'] as String?,
        isSystem: m['isSystem'] as bool? ?? false,
        icon: (m['icon'] as List?)?.cast<int>(),
      );
}

/// Current connection details from ConnectivityManager / LinkProperties (fields absent when not permitted).
class ConnectionInfo {
  const ConnectionInfo(this.fields);
  final Map<String, dynamic> fields; // transport, validated, metered, vpnActive, otherVpn, interfaceName,
  // addresses (List), dnsServers (List), gateway, ssid, linkDownKbps, linkUpKbps, signalDbm ...

  String get transport => fields['transport'] as String? ?? 'none';
  bool get validated => fields['validated'] as bool? ?? false;
  bool get otherVpnActive => fields['otherVpn'] as bool? ?? false;
}

abstract class NetworkEngine {
  Future<NetworkEngineSupport> support();

  /// Shows the system VPN consent dialog if needed. Returns true when consent is held.
  Future<bool> prepare();

  Future<List<VisibleApp>> visibleApps();

  Future<Result<void>> start(NetworkSimConfig config);

  /// Applies a new config to the running session (restarts the interface if atomic update is unsupported).
  Future<Result<void>> update(NetworkSimConfig config);

  /// Idempotent.
  Future<void> stop();

  Future<NetworkSessionEvent> currentState();

  Stream<NetworkSessionEvent> get events;

  Future<ConnectionInfo> connectionInfo();

  /// Opens system network settings (Wi-Fi / internet panel) for manual switching (NET-11).
  Future<bool> openNetworkSettings();
}
