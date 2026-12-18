import 'dart:async';

import 'package:flutter/widgets.dart' hide OverlayState;
import 'package:get/get.dart';

import '../../../domain/platform/contracts/inspector_engine.dart';
import '../../../app/utils/custom_functions/logger.dart';
import '../../../app/service/getx_service/session_manager.dart';
import '../../repositories/ui_inspector/ui_store.dart';

/// Human labels for overlay tools.
String overlayToolLabel(OverlayTool t) => switch (t) {
      OverlayTool.ruler => 'Ruler',
      OverlayTool.picker => 'Color picker',
      OverlayTool.grid => 'Grid',
      OverlayTool.magnifier => 'Magnifier',
      OverlayTool.reference => 'Reference',
    };

/// Tools that need user-approved screen capture (MediaProjection); ruler, grid and reference do not.
bool overlayToolNeedsCapture(OverlayTool t) => t == OverlayTool.picker || t == OverlayTool.magnifier;

/// User-facing text for native error codes.
String inspectorErrorText(String? code) => switch (code) {
      null => '',
      'OVERLAY_REVOKED' => 'The "Display over other apps" permission was turned off, so the floating toolbox stopped.',
      'OVERLAY_PERMISSION' => 'Allow "Display over other apps" for DevFriend first.',
      'CAPTURE_DENIED' => 'Screen capture was not allowed. Ruler, grid and reference still work.',
      'CAPTURE_STOPPED' => 'Screen capture ended (the system or the user stopped it). Allow it again to pick colours.',
      'CAPTURE_UNAVAILABLE' => 'Capture unavailable for this screen.',
      'PROTECTED_CONTENT' => 'Protected content: this screen cannot be captured, so no colour is reported.',
      'NOT_RUNNING' => 'The floating toolbox is not running.',
      'NO_ACTIVITY' => 'Open DevFriend to allow screen capture.',
      'START_FAILED' => 'The floating toolbox could not start.',
      _ => code,
    };

/// The UI Inspector's native session (spec §5): mirrors the authoritative Android overlay service in
/// [SessionManager], merges colours picked in the overlay, and reconciles on resume.
class InspectorSessionController extends GetxService with WidgetsBindingObserver implements SessionController {
  InspectorSessionController(this.engine);

  static InspectorSessionController get to => Get.find();

  final InspectorEngine engine;
  final state = InspectorEvent.idle.obs;
  StreamSubscription<InspectorEvent>? _sub;
  DateTime? _startedAt;

  @override
  SessionType get type => SessionType.inspector;

  bool get isActive => _active(state.value.state);

  static bool _active(OverlayState s) => s == OverlayState.running || s == OverlayState.minimized || s == OverlayState.captureActive;

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
    try {
      _sub = engine.events.listen(_onEvent, onError: (Object e) => Logger.logs('Inspector events error: $e'));
    } catch (e) {
      Logger.logs('Inspector events unavailable: $e');
    }
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    _sub?.cancel();
    super.onClose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      reconcile();
    }
  }

  void _onEvent(InspectorEvent e) {
    _apply(e);
    if (e.pickedColor != null) drainColors();
  }

  void _apply(InspectorEvent e) {
    state.value = e;
    final sm = SessionManager.to;
    if (_active(e.state)) {
      _startedAt = e.startedAtMs != null ? DateTime.fromMillisecondsSinceEpoch(e.startedAtMs!) : (_startedAt ?? DateTime.now());
      final tool = e.tool == null ? 'Toolbox' : overlayToolLabel(e.tool!);
      final capture = e.state == OverlayState.captureActive ? ' · screen capture on' : '';
      final mini = e.state == OverlayState.minimized ? ' · minimized' : '';
      sm.report(SessionInfo(
        type: SessionType.inspector,
        state: SessionState.running,
        title: 'Floating inspector',
        summary: '$tool$capture$mini',
        startedAt: _startedAt!,
        error: e.error == null ? null : inspectorErrorText(e.error),
      ));
    } else if (e.state == OverlayState.interrupted || e.state == OverlayState.error) {
      sm.report(SessionInfo(
        type: SessionType.inspector,
        state: SessionState.interrupted,
        title: 'Floating inspector',
        summary: e.error == null ? 'Stopped unexpectedly' : inspectorErrorText(e.error),
        startedAt: _startedAt ?? DateTime.now(),
        error: inspectorErrorText(e.error),
      ));
    } else {
      _startedAt = null;
      sm.clear(SessionType.inspector);
    }
  }

  /// Colours picked in the overlay are queued natively; merge them into the history.
  Future<int> drainColors() async {
    try {
      final picked = await engine.drainPickedColors();
      if (picked.isEmpty) return 0;
      return await UiInspectorStore.to.mergePicked(picked);
    } catch (e) {
      Logger.logs('drainPickedColors failed: $e');
      return 0;
    }
  }

  /// After `start` returns, the native service comes up asynchronously. Waits (bounded) until the engine
  /// reports an active overlay; returns false when it did not come up (the caller shows the real state).
  Future<bool> handleStarted(OverlayTool tool, {Duration timeout = const Duration(seconds: 3)}) async {
    await reconcile();
    if (isActive) return true;
    try {
      await state.stream.firstWhere((e) => _active(e.state) || e.state == OverlayState.error || e.state == OverlayState.interrupted).timeout(timeout);
    } on TimeoutException {
      await reconcile();
    } catch (e) {
      Logger.logs('Inspector start wait: $e');
    }
    return isActive;
  }

  @override
  Future<void> stop() async {
    try {
      await engine.stop();
    } finally {
      // Re-read the native state; never assume Stop succeeded.
      await reconcile();
    }
  }

  @override
  Future<void> reconcile() async {
    try {
      final s = await engine.currentState();
      _apply(s);
    } catch (e) {
      Logger.logs('Inspector reconcile failed: $e');
    }
    await drainColors();
  }
}
