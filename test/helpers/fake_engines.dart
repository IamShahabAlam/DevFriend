import 'dart:async';

import 'package:devfriend/presentation/general/init_bindings/init_bindings.dart';
import 'package:devfriend/domain/platform/capability.dart';
import 'package:devfriend/domain/platform/contracts/device_source.dart';
import 'package:devfriend/domain/platform/contracts/inspector_engine.dart';
import 'package:devfriend/domain/platform/contracts/location_engine.dart';
import 'package:devfriend/domain/platform/contracts/network_engine.dart';

/// Controllable fakes for widget/unit tests only. Production always uses the channel engines.
class FakeEngines {
  final network = FakeNetworkEngine();
  final location = FakeLocationEngine();
  final device = FakeDeviceSource();
  final inspector = FakeInspectorEngine();

  PlatformEngines toPlatformEngines() => PlatformEngines(network: network, location: location, device: device, inspector: inspector);
}

class FakeNetworkEngine implements NetworkEngine {
  final _ctrl = StreamController<NetworkSessionEvent>.broadcast();
  NetworkSessionEvent state = NetworkSessionEvent.idle;
  NetworkSimConfig? lastConfig;
  bool consent = true;
  Result<void> startResult = const Ok(null);
  NetworkEngineSupport supportValue = const NetworkEngineSupport(
    vpn: Capability.available,
    offline: Capability.available,
    shaping: Capability.available,
    latencyLossJitter: Capability.available,
    domainBlocking: Capability.available,
    dnsFailure: Capability.available,
    intermittent: Capability.available,
  );
  List<VisibleApp> apps = const [VisibleApp(packageName: 'com.example.target', label: 'Target App', versionName: '1.0')];
  ConnectionInfo info = const ConnectionInfo({'transport': 'wifi', 'validated': true, 'otherVpn': false});

  void emit(NetworkSessionEvent e) {
    state = e;
    _ctrl.add(e);
  }

  @override
  Future<NetworkEngineSupport> support() async => supportValue;
  @override
  Future<bool> prepare() async => consent;
  @override
  Future<List<VisibleApp>> visibleApps() async => apps;
  @override
  Future<Result<void>> start(NetworkSimConfig config) async {
    lastConfig = config;
    if (startResult is Ok) emit(NetworkSessionEvent(state: NetworkEngineState.running, sessionId: 's1', config: config, startedAtMs: DateTime.now().millisecondsSinceEpoch));
    return startResult;
  }

  @override
  Future<Result<void>> update(NetworkSimConfig config) async {
    lastConfig = config;
    emit(NetworkSessionEvent(state: NetworkEngineState.running, sessionId: 's1', config: config, startedAtMs: state.startedAtMs));
    return const Ok(null);
  }

  @override
  Future<void> stop() async => emit(NetworkSessionEvent.idle);
  @override
  Future<NetworkSessionEvent> currentState() async => state;
  @override
  Stream<NetworkSessionEvent> get events => _ctrl.stream;
  @override
  Future<ConnectionInfo> connectionInfo() async => info;
  @override
  Future<bool> openNetworkSettings() async => true;
}

class FakeLocationEngine implements LocationEngine {
  final _ctrl = StreamController<MockSessionEvent>.broadcast();
  MockSessionEvent state = MockSessionEvent.idle;
  Capability cap = Capability.available;
  RoutePlayback? lastRoute;
  MockFix? lastFix;

  void emit(MockSessionEvent e) {
    state = e;
    _ctrl.add(e);
  }

  @override
  Future<Capability> capability() async => cap;
  @override
  Future<bool> openDeveloperOptions() async => true;
  @override
  Future<Result<void>> startStatic(MockFix fix, {int intervalSec = 1}) async {
    lastFix = fix;
    emit(MockSessionEvent(state: MockState.staticRunning, sessionId: 'l1', position: fix, startedAtMs: DateTime.now().millisecondsSinceEpoch));
    return const Ok(null);
  }

  @override
  Future<Result<void>> updateStatic(MockFix fix) async {
    lastFix = fix;
    emit(MockSessionEvent(state: MockState.staticRunning, sessionId: 'l1', position: fix, startedAtMs: state.startedAtMs));
    return const Ok(null);
  }

  @override
  Future<Result<void>> startRoute(RoutePlayback playback) async {
    lastRoute = playback;
    emit(MockSessionEvent(state: MockState.moving, sessionId: 'l2', traveledM: 0, startedAtMs: DateTime.now().millisecondsSinceEpoch, speedKmh: playback.speedKmh));
    return const Ok(null);
  }

  @override
  Future<void> pause() async => emit(MockSessionEvent(state: MockState.paused, sessionId: state.sessionId, traveledM: state.traveledM, startedAtMs: state.startedAtMs));
  @override
  Future<void> resume() async => emit(MockSessionEvent(state: MockState.moving, sessionId: state.sessionId, traveledM: state.traveledM, startedAtMs: state.startedAtMs));
  @override
  Future<void> setSpeed(double speedKmh) async {}
  @override
  Future<void> pauseFeed(int seconds) async => emit(MockSessionEvent(state: MockState.feedPaused, sessionId: state.sessionId, startedAtMs: state.startedAtMs));
  @override
  Future<void> jumpTo(double lat, double lon) async {}
  @override
  Future<void> stop() async => emit(MockSessionEvent.idle);
  @override
  Future<MockSessionEvent> currentState() async => state;
  @override
  Stream<MockSessionEvent> get events => _ctrl.stream;
}

class FakeDeviceSource implements DeviceSource {
  final opened = <SettingsTarget>[];
  bool settingsResolvable = true;

  @override
  Future<List<DeviceSection>> snapshot(List<String> sectionIds) async => [
        for (final id in sectionIds)
          DeviceSection(id, [
            if (id == 'system') ...const [
              DeviceField(key: 'device.manufacturer', label: 'Manufacturer', value: 'TestCo'),
              DeviceField(key: 'device.model', label: 'Model', value: 'Test Phone'),
              DeviceField(key: 'os.version', label: 'Android version', value: '15'),
            ],
            if (id == 'battery') const DeviceField(key: 'battery.level', label: 'Charge', value: 80, unit: '%'),
            if (id == 'memory') ...const [
              DeviceField(key: 'memory.total', label: 'Total RAM', value: 8000000000, unit: 'bytes'),
              DeviceField(key: 'memory.available', label: 'Available RAM', value: 3000000000, unit: 'bytes'),
            ],
            if (id == 'storage') ...const [
              DeviceField(key: 'storage.total', label: 'Total', value: 128000000000, unit: 'bytes'),
              DeviceField(key: 'storage.available', label: 'Available', value: 42000000000, unit: 'bytes'),
            ],
            if (id == 'identifiers') const DeviceField(key: 'id.imei', label: 'IMEI', source: FieldSource.restricted, sensitive: true, note: 'Not available to ordinary apps'),
          ]),
      ];

  @override
  Future<List<InstalledApp>> installedApps() async => const [InstalledApp(packageName: 'com.example.target', label: 'Target App', versionName: '1.0', targetSdk: 35)];

  @override
  Future<bool> openSettings(SettingsTarget target, {String? packageName}) async {
    opened.add(target);
    return settingsResolvable;
  }

  @override
  Future<List<Map<String, dynamic>>> sensors() async => [
        {'type': 'accelerometer', 'name': 'Test Accelerometer', 'vendor': 'TestCo', 'available': true},
      ];
}

class FakeInspectorEngine implements InspectorEngine {
  final _ctrl = StreamController<InspectorEvent>.broadcast();
  InspectorEvent state = InspectorEvent.idle;
  InspectorSupport supportValue = const InspectorSupport(overlay: Capability.available, capture: Capability(CapabilityStatus.setupRequired, reason: 'Screen capture consent is requested per session.'));
  List<int> pending = [];

  void emit(InspectorEvent e) {
    state = e;
    _ctrl.add(e);
  }

  @override
  Future<InspectorSupport> support() async => supportValue;
  @override
  Future<bool> requestOverlayPermission() async => true;
  @override
  Future<Result<void>> start(OverlayOptions options) async {
    emit(InspectorEvent(state: OverlayState.running, tool: options.initialTool));
    return const Ok(null);
  }

  @override
  Future<Result<void>> requestCapture() async {
    emit(InspectorEvent(state: OverlayState.captureActive, tool: state.tool));
    return const Ok(null);
  }

  @override
  Future<void> stop() async => emit(InspectorEvent.idle);
  @override
  Future<InspectorEvent> currentState() async => state;
  @override
  Future<List<int>> drainPickedColors() async {
    final p = pending;
    pending = [];
    return p;
  }

  @override
  Stream<InspectorEvent> get events => _ctrl.stream;
}
