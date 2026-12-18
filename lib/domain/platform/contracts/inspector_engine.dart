import '../capability.dart';

/// Contract between UI Inspector (Dart) and the Android floating overlay + MediaProjection service.
/// Channel: MethodChannel `devfriend/inspector`, EventChannel `devfriend/inspector/events`.
/// The floating toolbox is drawn natively (TYPE_APPLICATION_OVERLAY) so it works over other apps.

enum OverlayTool { ruler, picker, grid, magnifier, reference }

class InspectorSupport {
  const InspectorSupport({required this.overlay, required this.capture});
  final Capability overlay; // SYSTEM_ALERT_WINDOW granted?
  final Capability capture; // MediaProjection supported / consent needed each session

  factory InspectorSupport.fromMap(Map m) => InspectorSupport(overlay: Capability.fromMap(m['overlay'] as Map), capture: Capability.fromMap(m['capture'] as Map));

  static const unsupported = InspectorSupport(
    overlay: Capability(CapabilityStatus.notSupported, reason: 'iOS does not allow floating tools over other apps. Use Open Screenshot instead.'),
    capture: Capability(CapabilityStatus.notSupported),
  );
}

class OverlayOptions {
  const OverlayOptions({
    this.initialTool = OverlayTool.ruler,
    this.gridSpacingDp = 8,
    this.gridColumns = 4,
    this.gridColor = 0x66FF3B6E,
    this.gridOpacity = 0.4,
    this.magnification = 4,
    this.referenceImagePath,
    this.referenceOpacity = 0.5,
  });
  final OverlayTool initialTool;
  final int gridSpacingDp;
  final int gridColumns;
  final int gridColor; // ARGB
  final double gridOpacity;
  final int magnification; // 2-8
  final String? referenceImagePath; // app-private copy
  final double referenceOpacity;

  Map<String, dynamic> toMap() => {
        'initialTool': initialTool.name,
        'gridSpacingDp': gridSpacingDp,
        'gridColumns': gridColumns,
        'gridColor': gridColor,
        'gridOpacity': gridOpacity,
        'magnification': magnification,
        'referenceImagePath': referenceImagePath,
        'referenceOpacity': referenceOpacity,
      };
}

enum OverlayState { idle, running, minimized, captureActive, interrupted, error }

class InspectorEvent {
  const InspectorEvent({required this.state, this.tool, this.pickedColor, this.measurement, this.error, this.startedAtMs});
  final OverlayState state;
  final OverlayTool? tool;
  final int? pickedColor; // ARGB of a sampled pixel (sent when the user taps "Pick")
  final Map<String, dynamic>? measurement; // {dxPx, dyPx, widthPx, heightPx, density}
  final String? error; // CAPTURE_UNAVAILABLE, OVERLAY_REVOKED, CAPTURE_DENIED ...
  final int? startedAtMs; // wall-clock start of the native session (epoch ms), when running

  factory InspectorEvent.fromMap(Map m) => InspectorEvent(
        state: OverlayState.values.byName(m['state'] as String),
        tool: m['tool'] == null ? null : OverlayTool.values.byName(m['tool'] as String),
        pickedColor: m['pickedColor'] as int?,
        measurement: (m['measurement'] as Map?)?.cast<String, dynamic>(),
        error: m['error'] as String?,
        startedAtMs: (m['startedAtMs'] as num?)?.toInt(),
      );

  static const idle = InspectorEvent(state: OverlayState.idle);
}

abstract class InspectorEngine {
  Future<InspectorSupport> support();

  /// Opens the "Display over other apps" settings page for DevFriend.
  Future<bool> requestOverlayPermission();

  Future<Result<void>> start(OverlayOptions options);

  /// Requests MediaProjection consent for color picking / live magnifier (per session).
  Future<Result<void>> requestCapture();

  Future<void> stop();

  Future<InspectorEvent> currentState();

  /// Colors picked in the overlay while the app was in the background (drained on resume).
  Future<List<int>> drainPickedColors();

  Stream<InspectorEvent> get events;
}
