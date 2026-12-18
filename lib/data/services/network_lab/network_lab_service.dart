import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:get/get.dart';

import '../../../app/service/data_events.dart';
import '../../../app/service/service_handler/settings_store.dart';
import '../../../domain/platform/capability.dart';
import '../../../domain/platform/contracts/network_engine.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/service/getx_service/hive_service.dart';
import '../../repositories/network_lab/net_repositories.dart';
import '../../../domain/network_lab/bandwidth.dart';
import '../../../domain/network_lab/net_draft.dart';
import '../../../domain/network_lab/speed_endpoints.dart';

/// Internet reachability (spec §6.2): only "verified" after an explicit check against a named host.
enum ReachState { notChecked, checking, verified, noInternet, noConnection }

class Reachability {
  const Reachability(this.state, {this.host, this.at, this.detail});
  final ReachState state;
  final String? host;
  final DateTime? at;
  final String? detail;

  static const notChecked = Reachability(ReachState.notChecked);
}

class ConnectivitySwitch {
  const ConnectivitySwitch(this.at, this.from, this.to);
  final DateTime at;
  final String from;
  final String to;
}

/// Shared Network Lab state: draft, baseline, engine support, profiles, history, connectivity.
/// Boxes are opened lazily on first use ([ready]); nothing here starts a session or calls an endpoint.
class NetworkLabService extends GetxService {
  NetworkLabService(this.engine);

  static NetworkLabService get to => Get.find();

  final NetworkEngine engine;

  final draft = Rx<NetDraft>(NetDraft.defaults);
  final baseline = Rxn<SpeedBaseline>();
  final support = Rxn<NetworkEngineSupport>();
  final supportError = RxnString();
  final profiles = <NetProfile>[].obs;
  final history = <SpeedRecord>[].obs;
  final loaded = false.obs;
  final loadError = RxnString();

  // Connectivity (NET-11/12)
  final transports = <ConnectivityResult>[].obs;
  final info = Rxn<ConnectionInfo>();
  final reach = Rx<Reachability>(Reachability.notChecked);
  final switchLog = <ConnectivitySwitch>[].obs;
  static const maxSwitchLog = 50;

  late NetPrefs prefs;
  late NetProfilesRepository profilesRepo;
  late NetHistoryRepository historyRepo;

  Future<void>? _ready;
  StreamSubscription<List<ConnectivityResult>>? _connSub;
  StreamSubscription<Set<String>>? _dataSub;
  Timer? _saveDebounce;

  /// Opens the Network Lab boxes and loads state once. Safe to call repeatedly.
  Future<void> ready() => _ready ??= _load();

  Future<void> _load() async {
    try {
      prefs = await NetPrefs.open();
      profilesRepo = await NetProfilesRepository.open();
      historyRepo = await NetHistoryRepository.open();
      _reloadFromStorage();
      _dataSub ??= DataEvents.changes.listen((boxes) {
        if (boxes.contains(Boxes.networkProfiles) || boxes.contains(Boxes.networkHistory) || boxes.contains(Boxes.toolPreferences)) {
          _ready = null; // boxes may have been deleted/reopened: reopen lazily
          ready();
        }
      });
      loaded.value = true;
      loadError.value = null;
    } catch (e) {
      Logger.logs('Network Lab storage failed to load: $e');
      loadError.value = 'Saved network settings could not be loaded. Defaults are shown; see Settings > Storage.';
      _ready = null;
      loaded.value = true;
    }
  }

  void _reloadFromStorage() {
    draft.value = prefs.loadDraft();
    baseline.value = prefs.loadBaseline();
    profiles.assignAll(profilesRepo.list());
    history.assignAll(historyRepo.list());
  }

  @override
  void onClose() {
    _connSub?.cancel();
    _dataSub?.cancel();
    _saveDebounce?.cancel();
    super.onClose();
  }

  // ───────────── Draft ─────────────

  /// Updates the draft and persists it (debounced) as the "last valid settings".
  void setDraft(NetDraft d) {
    draft.value = d;
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 300), _persistDraft);
  }

  Future<void> _persistDraft() async {
    try {
      if (_ready != null) await prefs.saveDraft(draft.value);
    } catch (e) {
      Logger.logs('Network draft save failed: $e');
    }
  }

  Future<void> flushDraft() async {
    _saveDebounce?.cancel();
    await _persistDraft();
  }

  void resetDraft() => setDraft(NetDraft.defaults.withScope(allApps: draft.value.allApps, packages: draft.value.packages, appLabels: draft.value.appLabels));

  // ───────────── Engine support ─────────────

  Future<void> refreshSupport() async {
    try {
      support.value = await engine.support();
      supportError.value = null;
    } catch (e) {
      Logger.logs('Network support() failed: $e');
      supportError.value = 'DevFriend could not read the network engine status.';
      support.value ??= const NetworkEngineSupport(
        vpn: Capability(CapabilityStatus.notSupported, reason: 'The network engine did not report its capabilities.'),
        offline: Capability(CapabilityStatus.notSupported),
        shaping: Capability(CapabilityStatus.notSupported),
        latencyLossJitter: Capability(CapabilityStatus.notSupported),
        domainBlocking: Capability(CapabilityStatus.notSupported),
        dnsFailure: Capability(CapabilityStatus.notSupported),
        intermittent: Capability(CapabilityStatus.notSupported),
      );
    }
  }

  Capability capability(NetFeature f) => support.value == null ? const Capability(CapabilityStatus.notSupported, reason: 'Checking engine support…') : f.of(support.value!);

  // ───────────── SpeedBaseline ─────────────

  Future<void> setBaseline(SpeedBaseline? b) async {
    baseline.value = b;
    await prefs.saveBaseline(b);
  }

  // ───────────── Profiles ─────────────

  Future<NetProfile> createProfile(String name, NetDraft d) async {
    final p = await profilesRepo.create(name, d);
    profiles.assignAll(profilesRepo.list());
    return p;
  }

  Future<void> updateProfile(String id, {String? name, NetDraft? d}) async {
    await profilesRepo.update(id, name: name, draft: d);
    profiles.assignAll(profilesRepo.list());
  }

  Future<void> duplicateProfile(String id) async {
    await profilesRepo.duplicate(id);
    profiles.assignAll(profilesRepo.list());
  }

  Future<void> deleteProfile(String id) async {
    await profilesRepo.delete(id);
    profiles.assignAll(profilesRepo.list());
  }

  /// Loads a profile into the draft. Never starts a session.
  void useProfile(NetProfile p) => setDraft(p.draft);

  // ───────────── History ─────────────

  Future<SpeedRecord> addHistory(SpeedRecord r) async {
    final saved = await historyRepo.add(r);
    history.assignAll(historyRepo.list());
    return saved;
  }

  Future<void> deleteHistory(String id) async {
    await historyRepo.delete(id);
    history.assignAll(historyRepo.list());
  }

  Future<void> clearHistory() async {
    await historyRepo.clear();
    history.clear();
  }

  SpeedRecord? get lastMeasurement => history.isEmpty ? null : history.first;

  // ───────────── Speed test endpoints ─────────────

  SpeedTestProvider? get provider => SpeedTestProvider.fromSettings(SettingsStore.to.speedTestDownloadUrl.value, SettingsStore.to.speedTestUploadUrl.value);

  bool get endpointsConfigured => SettingsStore.to.speedTestDownloadUrl.value.trim().isNotEmpty || SettingsStore.to.speedTestUploadUrl.value.trim().isNotEmpty;

  Future<void> saveEndpoints(String download, String upload) async {
    await SettingsStore.to.speedTestDownloadUrl.save(download.trim());
    await SettingsStore.to.speedTestUploadUrl.save(upload.trim());
  }

  // ───────────── Connectivity ─────────────

  /// Starts observing connectivity changes (idempotent, kept for the app lifetime once a NET screen opened).
  Future<void> startConnectivity() async {
    if (_connSub == null) {
      try {
        _connSub = Connectivity().onConnectivityChanged.listen(_onConnectivity, onError: (Object e) => Logger.logs('Connectivity stream error: $e'));
      } catch (e) {
        Logger.logs('Connectivity stream unavailable: $e');
      }
    }
    await refreshConnection();
  }

  Future<void> refreshConnection() async {
    try {
      final r = await Connectivity().checkConnectivity();
      if (transports.isNotEmpty && transportLabel(transports) != transportLabel(r)) _logSwitch(transports.toList(), r);
      transports.assignAll(r);
    } catch (e) {
      Logger.logs('checkConnectivity failed: $e');
    }
    try {
      info.value = await engine.connectionInfo();
    } catch (e) {
      Logger.logs('connectionInfo failed: $e');
      info.value = const ConnectionInfo({});
    }
    if (!hasConnection) reach.value = const Reachability(ReachState.noConnection);
  }

  void _onConnectivity(List<ConnectivityResult> r) {
    if (transportLabel(transports) != transportLabel(r)) {
      _logSwitch(transports.toList(), r);
      // The previous verification belonged to another network.
      reach.value = Reachability.notChecked;
    }
    transports.assignAll(r);
    if (!hasConnection) reach.value = const Reachability(ReachState.noConnection);
    engine.connectionInfo().then((i) => info.value = i).catchError((Object e) {
      Logger.logs('connectionInfo failed: $e');
      return const ConnectionInfo({});
    });
  }

  void _logSwitch(List<ConnectivityResult> from, List<ConnectivityResult> to) {
    switchLog.insert(0, ConnectivitySwitch(DateTime.now().toUtc(), transportLabel(from), transportLabel(to)));
    if (switchLog.length > maxSwitchLog) switchLog.removeRange(maxSwitchLog, switchLog.length);
  }

  bool get hasConnection => transports.isNotEmpty && transports.any((t) => t != ConnectivityResult.none);

  static String transportLabel(List<ConnectivityResult> r) {
    final names = [
      for (final t in r)
        if (t != ConnectivityResult.none)
          switch (t) {
            ConnectivityResult.wifi => 'Wi-Fi',
            ConnectivityResult.mobile => 'Cellular',
            ConnectivityResult.ethernet => 'Ethernet',
            ConnectivityResult.vpn => 'VPN',
            ConnectivityResult.bluetooth => 'Bluetooth',
            ConnectivityResult.satellite => 'Satellite',
            _ => 'Other',
          },
    ];
    if (r.isEmpty) return 'Unknown';
    return names.isEmpty ? 'No connection' : names.join(' + ');
  }

  /// Explicit reachability check against the configured speed-test host (user-triggered only).
  Future<void> checkReachability() async {
    final p = provider;
    if (p == null) return;
    reach.value = Reachability(ReachState.checking, host: p.host);
    final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 6), receiveTimeout: const Duration(seconds: 6), validateStatus: (s) => s != null && s < 500));
    try {
      if (p.latencyUsesHead) {
        await dio.headUri<void>(p.latencyUri);
      } else {
        await dio.getUri<void>(p.latencyUri, options: Options(responseType: ResponseType.plain));
      }
      reach.value = Reachability(ReachState.verified, host: p.host, at: DateTime.now().toUtc());
    } on DioException catch (e) {
      final detail = switch (e.type) {
        DioExceptionType.connectionTimeout || DioExceptionType.receiveTimeout => 'Timed out',
        DioExceptionType.badResponse => 'HTTP ${e.response?.statusCode}',
        DioExceptionType.badCertificate => 'TLS certificate rejected',
        _ => 'Unreachable',
      };
      reach.value = Reachability(ReachState.noInternet, host: p.host, at: DateTime.now().toUtc(), detail: detail);
    } catch (e) {
      reach.value = Reachability(ReachState.noInternet, host: p.host, at: DateTime.now().toUtc(), detail: '$e');
    } finally {
      dio.close(force: true);
    }
  }

  /// A completed speed test also verifies reachability of that host.
  void markVerified(String host) => reach.value = Reachability(ReachState.verified, host: host, at: DateTime.now().toUtc());

  Future<bool> openNetworkSettings() async {
    try {
      return await engine.openNetworkSettings();
    } catch (e) {
      Logger.logs('openNetworkSettings failed: $e');
      return false;
    }
  }
}
