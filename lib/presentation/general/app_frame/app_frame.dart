import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../app/utils/custom_widgets/df_local.dart';
import '../splash/splash_overlay.dart';

/// Wraps every route (GetMaterialApp.builder) with app-wide behaviour:
///
/// * Tapping anywhere outside a focused text field unfocuses it, which closes the keyboard and any
///   suggestion list tied to the field (Autocomplete). A drag that starts outside, such as scrolling
///   the page, leaves the keyboard open. Dropdown and popup menus are modal routes and already close
///   on a tap outside.
/// * The animated splash over the first frames of a cold start ([showSplash]).
class AppFrame extends StatelessWidget {
  const AppFrame({super.key, required this.child, this.showSplash = true});

  final Widget child;
  final bool showSplash;

  @override
  Widget build(BuildContext context) {
    return DfLocal<AppFrameController>(
      create: () => AppFrameController(showSplash),
      builder: (c) => Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: c.onPointerDown,
        child: Actions(
          actions: {
            EditableTextTapUpOutsideIntent: CallbackAction<EditableTextTapUpOutsideIntent>(onInvoke: (i) {
              c.onTapUpOutside(i);
              return null;
            }),
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              child,
              if (c.splash) Positioned.fill(child: SplashOverlay(onDone: c.hideSplash)),
            ],
          ),
        ),
      ),
    );
  }
}

/// Local state of [AppFrame]: whether the splash is still showing, and recent pointer-downs.
class AppFrameController extends GetxController {
  AppFrameController(this.splash);

  /// True until the splash overlay reports it is done.
  bool splash;

  /// Where recent pointers went down, so a tap-up outside a field can tell a tap from a drag.
  final _downs = <int, Offset>{};

  void onPointerDown(PointerDownEvent e) {
    if (_downs.length > 8) _downs.remove(_downs.keys.first);
    _downs[e.pointer] = e.position;
  }

  void onTapUpOutside(EditableTextTapUpOutsideIntent intent) {
    final up = intent.pointerUpEvent;
    final down = _downs.remove(up.pointer);
    if (down != null && (up.position - down).distance > computeHitSlop(up.kind, null)) return; // a drag, not a tap
    intent.focusNode.unfocus();
  }

  void hideSplash() {
    splash = false;
    update();
  }
}
