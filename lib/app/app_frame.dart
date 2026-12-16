import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../features/splash/splash_overlay.dart';

/// Wraps every route (GetMaterialApp.builder) with app-wide behaviour:
///
/// * Tapping anywhere outside a focused text field unfocuses it, which closes the keyboard and any
///   suggestion list tied to the field (Autocomplete). A drag that starts outside, such as scrolling
///   the page, leaves the keyboard open. Dropdown and popup menus are modal routes and already close
///   on a tap outside.
/// * The animated splash over the first frames of a cold start ([showSplash]).
class AppFrame extends StatefulWidget {
  const AppFrame({super.key, required this.child, this.showSplash = true});

  final Widget child;
  final bool showSplash;

  @override
  State<AppFrame> createState() => _AppFrameState();
}

class _AppFrameState extends State<AppFrame> {
  late bool _splash = widget.showSplash;

  /// Where recent pointers went down, so a tap-up outside a field can tell a tap from a drag.
  final _downs = <int, Offset>{};

  void _onPointerDown(PointerDownEvent e) {
    if (_downs.length > 8) _downs.remove(_downs.keys.first);
    _downs[e.pointer] = e.position;
  }

  void _onTapUpOutside(EditableTextTapUpOutsideIntent intent) {
    final up = intent.pointerUpEvent;
    final down = _downs.remove(up.pointer);
    if (down != null && (up.position - down).distance > computeHitSlop(up.kind, null)) return; // a drag, not a tap
    intent.focusNode.unfocus();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      child: Actions(
        actions: {
          EditableTextTapUpOutsideIntent: CallbackAction<EditableTextTapUpOutsideIntent>(onInvoke: (i) {
            _onTapUpOutside(i);
            return null;
          }),
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            widget.child,
            if (_splash) Positioned.fill(child: SplashOverlay(onDone: () => setState(() => _splash = false))),
          ],
        ),
      ),
    );
  }
}
