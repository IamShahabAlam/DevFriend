import 'dart:async';

import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../../domain/platform/capability.dart';
import '../../../domain/platform/contracts/network_engine.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/service/getx_service/session_manager.dart';
import '../../repositories/network_lab/net_repositories.dart';
import '../../../domain/network_lab/net_draft.dart';

/// Outcome of a Start request, mapped to an honest UI state.
sealed class StartOutcome {
  const StartOutcome();
}

class StartOk extends StartOutcome {
  const StartOk();
}

class StartConsentDenied extends StartOutcome {
  const StartConsentDenied();
}

class StartFailed extends StartOutcome {
  const StartFailed(this.message, {this.code});
  final String message;
  final String? code;
}

/// Mirrors the authoritative native VPN session (spec §5). Registered with [SessionManager] so Home,
/// Active Sessions and Stop All can show and stop it. Persisted data is only used to detect that a
/// session DevFriend started is no longer running (Interrupted); it never produces Running.
class NetworkSessionController extends GetxService implements SessionController {
  NetworkSessionController(this.engine);

  static NetworkSessionController get to => Get.find();

  final NetworkEngine engine;
  final event = Rx<NetworkSessionEvent>(NetworkSessionEvent.idle);
  final lastEventAt = Rxn<DateTime>();

  /// Human explanation when the session is Interrupted (engine stopped without a user Stop).
  final interruptedReason = RxnString();

  StreamSubscription<NetworkSessionEvent>? _sub;
  NetPrefs? _prefs;

  static const title = 'Network simulation';

  @override
  SessionType get type => SessionType.network;

  Future<NetPrefs> get _p async => _prefs ??= await NetPrefs.open();

  bool get isActive => _activeStates.contains(event.value.state);
  bool get isInterrupted => interruptedReason.value != null;

  static const _activeStates = {NetworkEngineState.starting, NetworkEngineState.running, NetworkEngineState.paused, NetworkEngineState.stopping};

  @override
  void onInit() {
    super.onInit();
    _sub = engine.events.listen(_onEvent, onError: (Object e) => Logger.logs('Network engine event error: $e'));
  }

  @override
  void onClose() {
    _sub?.cancel();
    super.onClose();
  }

  Future<void> _onEvent(NetworkSessionEvent e) async {
    event.value = e;
    lastEventAt.value = DateTime.now();
    try {
      if (_activeStates.contains(e.state)) {
        interruptedReason.value = null;
        _report(e);
      } else if (e.state == NetworkEngineState.interrupted || e.state == NetworkEngineState.error) {
        interruptedReason.value = describeEngineError(e.error) ?? 'The network session stopped unexpectedly.';
        _report(e, interrupted: true);
      } else {
        // Idle reported by the engine itself (user Stop, notification Stop, cycles finished): trust it.
        interruptedReason.value = null;
        SessionManager.to.clear(SessionType.network);
        await (await _p).saveSessionMarker(null);
      }
    } catch (err) {
      Logger.logs('Network session event handling failed: $err');
    }
  }

  void _report(NetworkSessionEvent e, {bool interrupted = false, String? fallbackSummary, DateTime? fallbackStart}) {
    final state = interrupted
        ? SessionState.interrupted
        : switch (e.state) {
            NetworkEngineState.starting => SessionState.starting,
            NetworkEngineState.paused => SessionState.paused,
            NetworkEngineState.stopping => SessionState.stopping,
            _ => SessionState.running,
          };
    SessionManager.to.report(SessionInfo(
      type: SessionType.network,
      state: state,
      title: title,
      summary: e.config != null ? sessionSummary(e.config!) : (fallbackSummary ?? 'Configuration not reported by the engine'),
      startedAt: e.startedAtMs != null ? DateTime.fromMillisecondsSinceEpoch(e.startedAtMs!) : (fallbackStart ?? DateTime.now()),
      error: interrupted ? interruptedReason.value : null,
    ));
  }

  /// Re-reads the engine state (app resume / new process). Never reports Running from persisted data.
  @override
  Future<void> reconcile() async {
    final prefs = await _p;
    final marker = prefs.loadSessionMarker();
    NetworkSessionEvent e;
    try {
      e = await engine.currentState();
    } catch (err) {
      Logger.logs('Network currentState failed: $err');
      if (marker != null) {
        event.value = NetworkSessionEvent.idle;
        interruptedReason.value = 'DevFriend could not read the network engine state. Stop to clean up, then start again.';
        _report(NetworkSessionEvent.idle, interrupted: true, fallbackSummary: marker['summary'] as String?, fallbackStart: _markerStart(marker));
      }
      return;
    }
    event.value = e;
    lastEventAt.value = DateTime.now();
    if (_activeStates.contains(e.state)) {
      interruptedReason.value = null;
      _report(e);
      if (marker == null && e.config != null) await prefs.saveSessionMarker(_marker(e.config!, e.startedAtMs));
    } else if (e.state == NetworkEngineState.interrupted || e.state == NetworkEngineState.error) {
      interruptedReason.value = describeEngineError(e.error) ?? 'The network session stopped unexpectedly.';
      _report(e, interrupted: true, fallbackSummary: marker?['summary'] as String?, fallbackStart: _markerStart(marker));
    } else if (marker != null) {
      interruptedReason.value =
          'The network session DevFriend started is no longer running. Android may have stopped it, VPN permission may have been revoked, or the app process was closed.';
      _report(e, interrupted: true, fallbackSummary: marker['summary'] as String?, fallbackStart: _markerStart(marker));
    } else {
      interruptedReason.value = null;
      SessionManager.to.clear(SessionType.network);
    }
  }

  DateTime? _markerStart(Map<String, dynamic>? m) => m == null ? null : DateTime.tryParse('${m['startedAt']}')?.toLocal();

  Map<String, dynamic> _marker(NetworkSimConfig c, int? startedAtMs) => {
        'startedAt': (startedAtMs != null ? DateTime.fromMillisecondsSinceEpoch(startedAtMs) : DateTime.now()).toUtc().toIso8601String(),
        'summary': sessionSummary(c),
      };

  /// Start flow: VPN consent (prepare) → start(config). Consent is requested only from the user's Start.
  Future<StartOutcome> start(NetworkSimConfig config) async {
    try {
      final consent = await engine.prepare();
      if (!consent) return const StartConsentDenied();
      final r = await engine.start(config);
      if (r is Err<void>) return StartFailed(describeEngineError('${r.code ?? 'START_FAILED'}: ${r.message}') ?? r.message, code: r.code);
      await (await _p).saveSessionMarker(_marker(config, null));
      interruptedReason.value = null;
      final e = await engine.currentState();
      if (e.state != NetworkEngineState.idle) await _onEvent(e);
      return const StartOk();
    } on PlatformException catch (e) {
      Logger.logs('Network start failed: ${e.code} ${e.message}');
      return StartFailed(describeEngineError('${e.code}: ${e.message}') ?? 'The network engine could not start.', code: e.code);
    } catch (e) {
      Logger.logs('Network start failed: $e');
      return StartFailed('The network engine could not start: $e');
    }
  }

  /// Applies a new config to the running session (engine may restart the interface).
  Future<Result<void>> apply(NetworkSimConfig config) async {
    try {
      final r = await engine.update(config);
      if (r is Ok<void>) await (await _p).saveSessionMarker(_marker(config, event.value.startedAtMs));
      if (r is Err<void>) return Err(describeEngineError('${r.code ?? 'UPDATE_FAILED'}: ${r.message}') ?? r.message, code: r.code);
      return r;
    } catch (e) {
      Logger.logs('Network update failed: $e');
      return Err('The change could not be applied: $e', code: 'UPDATE_FAILED');
    }
  }

  /// Idempotent: safe from the session screen, Active Sessions, Stop All and repeated taps.
  @override
  Future<void> stop() async {
    Object? error;
    try {
      await engine.stop();
    } catch (e) {
      error = e;
      Logger.logs('Network stop failed: $e');
    }
    await (await _p).saveSessionMarker(null);
    interruptedReason.value = null;
    try {
      final e = await engine.currentState();
      event.value = e;
      if (_activeStates.contains(e.state)) {
        _report(e);
      } else {
        SessionManager.to.clear(SessionType.network);
      }
    } catch (e) {
      event.value = NetworkSessionEvent.idle;
      SessionManager.to.clear(SessionType.network);
    }
    if (error != null) throw error;
  }

  /// Clears an Interrupted state after the user has seen it (also stops anything left, idempotently).
  Future<void> dismissInterrupted() => stop();
}

/// Maps engine error strings ("CODE: message") to concise user-facing text.
String? describeEngineError(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  final idx = raw.indexOf(':');
  final code = (idx > 0 ? raw.substring(0, idx) : raw).trim();
  final msg = idx > 0 ? raw.substring(idx + 1).trim() : '';
  final detail = msg.isEmpty || msg == 'null' ? '' : ' ($msg)';
  return switch (code) {
    'VPN_CONFLICT' => 'Another VPN is active. DevFriend will not replace it silently: disconnect it in system settings, then start again.$detail',
    'VPN_REVOKED' => 'VPN permission was revoked or another VPN took over, so the simulation stopped.$detail',
    'CONSENT_DENIED' || 'PERMISSION_DENIED' => 'VPN permission was not granted. No session was started.$detail',
    'NO_UPSTREAM' => 'No upstream network is available, so traffic could not be forwarded. The simulation stopped.$detail',
    'NOT_SUPPORTED' => 'Network simulation is not supported on this device.$detail',
    'NOT_IMPLEMENTED' => 'The network engine is not available in this build.$detail',
    'START_FAILED' => 'The network engine could not start.$detail',
    'UPDATE_FAILED' => 'The change could not be applied.$detail',
    _ => msg.isEmpty ? raw : '$msg ($code)',
  };
}
