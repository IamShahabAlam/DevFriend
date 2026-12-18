import 'dart:async';

import 'package:flutter/services.dart';

import '../../../domain/platform/capability.dart';
import '../../../domain/platform/contracts/device_source.dart';
import '../../../domain/platform/contracts/inspector_engine.dart';
import '../../../domain/platform/contracts/location_engine.dart';
import '../../../domain/platform/contracts/network_engine.dart';

/// Converts a platform call into a typed [Result]; PlatformException codes become [Err.code].
Future<Result<void>> _guard(Future<void> Function() call) async {
  try {
    await call();
    return const Ok(null);
  } on PlatformException catch (e) {
    return Err(e.message ?? 'Platform error', code: e.code, details: e.details?.toString());
  } on MissingPluginException {
    return const Err('This capability is not available in this build.', code: 'NOT_IMPLEMENTED');
  }
}

Stream<T> _events<T>(String name, T Function(Map) parse) =>
    EventChannel(name).receiveBroadcastStream().where((e) => e is Map).map((e) => parse(e as Map)).asBroadcastStream();

// ───────────────────────────── Network ─────────────────────────────

class ChannelNetworkEngine implements NetworkEngine {
  static const _m = MethodChannel('devfriend/network');
  late final Stream<NetworkSessionEvent> _ev = _events('devfriend/network/events', NetworkSessionEvent.fromMap);

  @override
  Future<NetworkEngineSupport> support() async {
    try {
      return NetworkEngineSupport.fromMap((await _m.invokeMapMethod<String, dynamic>('support'))!);
    } on MissingPluginException {
      return NetworkEngineSupport.unsupported;
    }
  }

  @override
  Future<bool> prepare() async => await _m.invokeMethod<bool>('prepare') ?? false;

  @override
  Future<List<VisibleApp>> visibleApps() async => [for (final a in await _m.invokeListMethod<Map>('visibleApps') ?? const []) VisibleApp.fromMap(a)];

  @override
  Future<Result<void>> start(NetworkSimConfig config) => _guard(() => _m.invokeMethod('start', config.toMap()));

  @override
  Future<Result<void>> update(NetworkSimConfig config) => _guard(() => _m.invokeMethod('update', config.toMap()));

  @override
  Future<void> stop() async => _m.invokeMethod('stop');

  @override
  Future<NetworkSessionEvent> currentState() async {
    final m = await _m.invokeMapMethod<String, dynamic>('currentState');
    return m == null ? NetworkSessionEvent.idle : NetworkSessionEvent.fromMap(m);
  }

  @override
  Stream<NetworkSessionEvent> get events => _ev;

  @override
  Future<ConnectionInfo> connectionInfo() async => ConnectionInfo(await _m.invokeMapMethod<String, dynamic>('connectionInfo') ?? const {});

  @override
  Future<bool> openNetworkSettings() async => await _m.invokeMethod<bool>('openNetworkSettings') ?? false;
}

/// iOS / tests: no local VPN engine. Connection info still comes from Dart (connectivity_plus).
class UnsupportedNetworkEngine implements NetworkEngine {
  @override
  Future<NetworkEngineSupport> support() async => NetworkEngineSupport.unsupported;
  @override
  Future<bool> prepare() async => false;
  @override
  Future<List<VisibleApp>> visibleApps() async => const [];
  @override
  Future<Result<void>> start(NetworkSimConfig config) async => const Err('Network simulation requires Android.', code: 'NOT_SUPPORTED');
  @override
  Future<Result<void>> update(NetworkSimConfig config) async => const Err('Network simulation requires Android.', code: 'NOT_SUPPORTED');
  @override
  Future<void> stop() async {}
  @override
  Future<NetworkSessionEvent> currentState() async => NetworkSessionEvent.idle;
  @override
  Stream<NetworkSessionEvent> get events => const Stream.empty();
  @override
  Future<ConnectionInfo> connectionInfo() async => const ConnectionInfo({});
  @override
  Future<bool> openNetworkSettings() async => false;
}

// ───────────────────────────── Location ─────────────────────────────

class ChannelLocationEngine implements LocationEngine {
  static const _m = MethodChannel('devfriend/location');
  late final Stream<MockSessionEvent> _ev = _events('devfriend/location/events', MockSessionEvent.fromMap);

  @override
  Future<Capability> capability() async {
    try {
      return Capability.fromMap((await _m.invokeMapMethod<String, dynamic>('capability'))!);
    } on MissingPluginException {
      return const Capability(CapabilityStatus.notSupported, reason: 'Mock location is not available in this build.');
    }
  }

  @override
  Future<bool> openDeveloperOptions() async => await _m.invokeMethod<bool>('openDeveloperOptions') ?? false;
  @override
  Future<Result<void>> startStatic(MockFix fix, {int intervalSec = 1}) => _guard(() => _m.invokeMethod('startStatic', {'fix': fix.toMap(), 'intervalSec': intervalSec}));
  @override
  Future<Result<void>> updateStatic(MockFix fix) => _guard(() => _m.invokeMethod('updateStatic', fix.toMap()));
  @override
  Future<Result<void>> startRoute(RoutePlayback playback) => _guard(() => _m.invokeMethod('startRoute', playback.toMap()));
  @override
  Future<void> pause() async => _m.invokeMethod('pause');
  @override
  Future<void> resume() async => _m.invokeMethod('resume');
  @override
  Future<void> setSpeed(double speedKmh) async => _m.invokeMethod('setSpeed', speedKmh);
  @override
  Future<void> pauseFeed(int seconds) async => _m.invokeMethod('pauseFeed', seconds);
  @override
  Future<void> jumpTo(double lat, double lon) async => _m.invokeMethod('jumpTo', {'lat': lat, 'lon': lon});
  @override
  Future<void> stop() async => _m.invokeMethod('stop');
  @override
  Future<MockSessionEvent> currentState() async {
    final m = await _m.invokeMapMethod<String, dynamic>('currentState');
    return m == null ? MockSessionEvent.idle : MockSessionEvent.fromMap(m);
  }

  @override
  Stream<MockSessionEvent> get events => _ev;
}

class UnsupportedLocationEngine implements LocationEngine {
  static const _reason = 'iOS does not allow apps to change the system location. Use route preview and GPX export for Xcode location simulation.';
  @override
  Future<Capability> capability() async => const Capability(CapabilityStatus.notSupported, reason: _reason);
  @override
  Future<bool> openDeveloperOptions() async => false;
  @override
  Future<Result<void>> startStatic(MockFix fix, {int intervalSec = 1}) async => const Err(_reason, code: 'NOT_SUPPORTED');
  @override
  Future<Result<void>> updateStatic(MockFix fix) async => const Err(_reason, code: 'NOT_SUPPORTED');
  @override
  Future<Result<void>> startRoute(RoutePlayback playback) async => const Err(_reason, code: 'NOT_SUPPORTED');
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<void> setSpeed(double speedKmh) async {}
  @override
  Future<void> pauseFeed(int seconds) async {}
  @override
  Future<void> jumpTo(double lat, double lon) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<MockSessionEvent> currentState() async => MockSessionEvent.idle;
  @override
  Stream<MockSessionEvent> get events => const Stream.empty();
}

// ───────────────────────────── Device ─────────────────────────────

class ChannelDeviceSource implements DeviceSource {
  static const _m = MethodChannel('devfriend/device');

  @override
  Future<List<DeviceSection>> snapshot(List<String> sectionIds) async {
    final raw = await _m.invokeMapMethod<String, dynamic>('snapshot', sectionIds) ?? const {};
    return [
      for (final id in sectionIds)
        if (raw[id] is List) DeviceSection(id, [for (final f in raw[id] as List) DeviceField.fromMap(f as Map)]),
    ];
  }

  @override
  Future<List<InstalledApp>> installedApps() async => [for (final a in await _m.invokeListMethod<Map>('installedApps') ?? const []) InstalledApp.fromMap(a)];

  @override
  Future<bool> openSettings(SettingsTarget target, {String? packageName}) async {
    try {
      return await _m.invokeMethod<bool>('openSettings', {'target': target.name, 'packageName': packageName}) ?? false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<List<Map<String, dynamic>>> sensors() async =>
      [for (final s in await _m.invokeListMethod<Map>('sensors') ?? const []) s.cast<String, dynamic>()];
}

// ───────────────────────────── Inspector ─────────────────────────────

class ChannelInspectorEngine implements InspectorEngine {
  static const _m = MethodChannel('devfriend/inspector');
  late final Stream<InspectorEvent> _ev = _events('devfriend/inspector/events', InspectorEvent.fromMap);

  @override
  Future<InspectorSupport> support() async {
    try {
      return InspectorSupport.fromMap((await _m.invokeMapMethod<String, dynamic>('support'))!);
    } on MissingPluginException {
      return InspectorSupport.unsupported;
    }
  }

  @override
  Future<bool> requestOverlayPermission() async => await _m.invokeMethod<bool>('requestOverlayPermission') ?? false;
  @override
  Future<Result<void>> start(OverlayOptions options) => _guard(() => _m.invokeMethod('start', options.toMap()));
  @override
  Future<Result<void>> requestCapture() => _guard(() => _m.invokeMethod('requestCapture'));
  @override
  Future<void> stop() async => _m.invokeMethod('stop');
  @override
  Future<InspectorEvent> currentState() async {
    final m = await _m.invokeMapMethod<String, dynamic>('currentState');
    return m == null ? InspectorEvent.idle : InspectorEvent.fromMap(m);
  }

  @override
  Future<List<int>> drainPickedColors() async => (await _m.invokeListMethod<int>('drainPickedColors')) ?? const [];
  @override
  Stream<InspectorEvent> get events => _ev;
}

class UnsupportedInspectorEngine implements InspectorEngine {
  @override
  Future<InspectorSupport> support() async => InspectorSupport.unsupported;
  @override
  Future<bool> requestOverlayPermission() async => false;
  @override
  Future<Result<void>> start(OverlayOptions options) async => const Err('Floating tools require Android.', code: 'NOT_SUPPORTED');
  @override
  Future<Result<void>> requestCapture() async => const Err('Screen capture requires Android.', code: 'NOT_SUPPORTED');
  @override
  Future<void> stop() async {}
  @override
  Future<InspectorEvent> currentState() async => InspectorEvent.idle;
  @override
  Future<List<int>> drainPickedColors() async => const [];
  @override
  Stream<InspectorEvent> get events => const Stream.empty();
}
