import 'dart:async';

import 'package:get/get.dart';

import '../../utils/custom_functions/logger.dart';

/// Native session types (spec §5): at most one active session per type.
enum SessionType { network, location, inspector }

enum SessionState { starting, running, paused, stopping, interrupted }

/// Snapshot of a session reported by its module (which mirrors the authoritative native service).
class SessionInfo {
  SessionInfo({required this.type, required this.state, required this.title, required this.summary, required this.startedAt, this.error});

  final SessionType type;
  final SessionState state;
  final String title; // e.g. "Network simulation"
  final String summary; // e.g. "Slow · 1.5/0.5 Mbps · 2 apps"
  final DateTime startedAt;
  final String? error;

  Duration get elapsed => DateTime.now().difference(startedAt);
}

/// A module that owns a native session registers a controller so Home, Active Sessions and
/// Stop All can show and stop it without knowing module internals.
abstract class SessionController {
  SessionType get type;

  /// Stops the native session. Must be idempotent and safe to call repeatedly.
  Future<void> stop();

  /// Re-reads the actual native state (on app resume / new process) and reports it via
  /// [SessionManager.report]. Never reports Running from persisted data alone.
  Future<void> reconcile();
}

class SessionManager extends GetxService {
  static SessionManager get to => Get.find();

  final sessions = <SessionType, SessionInfo>{}.obs;
  final _controllers = <SessionType, SessionController>{};

  void register(SessionController c) => _controllers[c.type] = c;

  void report(SessionInfo info) => sessions[info.type] = info;

  void clear(SessionType type) => sessions.remove(type);

  bool isActive(SessionType type) => sessions.containsKey(type);

  List<SessionInfo> get active => sessions.values.toList();

  Future<void> reconcileAll() async {
    for (final c in _controllers.values) {
      try {
        await c.reconcile();
      } catch (e) {
        Logger.logs('Reconcile ${c.type} failed: $e');
      }
    }
  }

  Future<String?> stop(SessionType type) async {
    final c = _controllers[type];
    if (c == null) {
      clear(type);
      return null;
    }
    try {
      await c.stop();
      return null;
    } catch (e) {
      Logger.logs('Stop $type failed: $e');
      return '$e';
    }
  }

  /// Stop All / Restore Normal: stops every DevFriend-owned session; returns cleanup errors (if any).
  Future<List<String>> stopAll() async {
    final errors = <String>[];
    for (final type in SessionType.values) {
      final err = await stop(type);
      if (err != null) errors.add('${type.name}: $err');
    }
    return errors;
  }
}
