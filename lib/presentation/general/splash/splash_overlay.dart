import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:get/get.dart';

import '../../../app/config/tokens.dart';
import '../../../app/utils/custom_widgets/df_local.dart';
import '../../../app/utils/custom_widgets/df_logo.dart';

/// Animated splash shown once per cold start, above the app, after the native launch screen.
///
/// Its first frame is the native launch screen itself (the 96 dp mark centred on midnight navy), so
/// the hand-off is seamless. Then, in one quiet movement: the beacon sends out a single ring, the
/// mark rises a little, the wordmark and tagline fade in, and the whole layer fades away to reveal
/// Home, which has been building underneath. With reduce-motion on, it only holds and fades.
class SplashOverlay extends StatelessWidget {
  const SplashOverlay({super.key, required this.onDone});

  /// Called once the splash has faded out; the caller removes it.
  final VoidCallback onDone;

  /// Full length of the animation.
  static const duration = Duration(milliseconds: 1750);
  static const reducedDuration = Duration(milliseconds: 600);

  @override
  Widget build(BuildContext context) {
    final reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false; // read once, when the splash starts
    return DfLocal<SplashController>(
      create: () => SplashController(reduced: reduced, onDone: onDone),
      didUpdate: (c) => c.onDone = onDone,
      builder: (c) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: AnimatedBuilder(
          animation: c.anim,
          builder: (context, _) {
            // Reduce motion: show the finished lockup still, then fade.
            final rise = c.reduced ? 1.0 : c.rise.value;
            final title = c.reduced ? 1.0 : c.title.value;
            final tagline = c.reduced ? 1.0 : c.tagline.value;
            final exit = c.reduced ? Curves.easeOut.transform(((c.anim.value - 0.5) * 2).clamp(0.0, 1.0)) : c.exit.value;

            final scale = 1 - (1 - SplashController.restScale) * rise;
            final markTop = -SplashController.lift * rise; // offset of the mark's centre from the screen centre
            final textTop = markTop + SplashController.markSize * scale / 2 + SplashController.gap;

            return IgnorePointer(
              ignoring: exit > 0, // let touches through to Home while it fades in
              child: Opacity(
                opacity: 1 - exit,
                child: Material(
                  color: DfBrand.midnight,
                  child: Semantics(
                    label: 'DevFriend',
                    container: true,
                    excludeSemantics: true,
                    child: BlockSemantics(
                      child: Transform.scale(
                        scale: 1 + 0.04 * exit,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            Center(
                              child: Transform.translate(
                                offset: Offset(0, markTop),
                                child: Transform.scale(scale: scale, child: _Mark(size: SplashController.markSize, ripple: c.reduced ? 1 : c.ripple.value)),
                              ),
                            ),
                            Center(
                              child: Transform.translate(
                                offset: Offset(0, textTop),
                                child: FractionalTranslation(
                                  translation: const Offset(0, 0.5), // put the block's top edge at textTop
                                  child: _Wordmark(title: title, tagline: tagline),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Drives the splash timeline. It starts as soon as the overlay is inserted and calls [onDone] once,
/// when the timeline completes, unless the overlay was removed first.
class SplashController extends GetxController with GetSingleTickerProviderStateMixin {
  SplashController({required this.reduced, required this.onDone});

  static const markSize = 96.0; // matches the native launch mark (96 dp)
  static const lift = 40.0;
  static const restScale = 0.875;
  static const gap = 22.0;

  /// Reduce motion: hold the finished lockup, then fade.
  final bool reduced;
  VoidCallback onDone;

  late final AnimationController anim;

  // Phases of the timeline, as fractions of [SplashOverlay.duration].
  late final CurvedAnimation ripple;
  late final CurvedAnimation rise;
  late final CurvedAnimation title;
  late final CurvedAnimation tagline;
  late final CurvedAnimation exit;

  @override
  void onInit() {
    super.onInit();
    anim = AnimationController(vsync: this, duration: reduced ? SplashOverlay.reducedDuration : SplashOverlay.duration);
    ripple = CurvedAnimation(parent: anim, curve: const Interval(0.04, 0.50, curve: Curves.easeOutCubic));
    rise = CurvedAnimation(parent: anim, curve: const Interval(0.10, 0.48, curve: Curves.easeInOutCubic));
    title = CurvedAnimation(parent: anim, curve: const Interval(0.26, 0.54, curve: Curves.easeOutCubic));
    tagline = CurvedAnimation(parent: anim, curve: const Interval(0.36, 0.64, curve: Curves.easeOutCubic));
    exit = CurvedAnimation(parent: anim, curve: const Interval(0.78, 1.0, curve: Curves.easeInOutCubic));
    anim.forward().whenCompleteOrCancel(() {
      if (!isClosed) onDone();
    });
  }

  @override
  void onClose() {
    anim.dispose();
    super.onClose();
  }
}

/// The white arch with the cyan beacon, plus one expanding ring from the beacon.
class _Mark extends StatelessWidget {
  const _Mark({required this.size, required this.ripple});
  final double size;
  final double ripple;

  @override
  Widget build(BuildContext context) {
    final k = size / 120;
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        foregroundPainter: _BeaconPainter(center: DfBrand.beaconCenter * k, radius: DfBrand.beaconRadius * k, ripple: ripple),
        child: ExcludeSemantics(child: SvgPicture.string(DfBrand.archSvg, width: size, height: size)),
      ),
    );
  }
}

class _BeaconPainter extends CustomPainter {
  const _BeaconPainter({required this.center, required this.radius, required this.ripple});
  final Offset center;
  final double radius;
  final double ripple;

  @override
  void paint(Canvas canvas, Size size) {
    // A soft halo that swells and settles with the ring.
    final glow = Curves.easeOut.transform((1 - (ripple * 2 - 1).abs()).clamp(0.0, 1.0));
    if (glow > 0) {
      canvas.drawCircle(
        center,
        radius * (1.6 + 0.6 * glow),
        Paint()
          ..color = DfBrand.beacon.withValues(alpha: 0.18 * glow)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, radius * 0.9),
      );
    }
    // One ring travelling out from the beacon and fading.
    if (ripple > 0 && ripple < 1) {
      canvas.drawCircle(
        center,
        radius * (1 + 3.2 * ripple),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = DfBrand.beacon.withValues(alpha: 0.55 * (1 - ripple)),
      );
    }
    canvas.drawCircle(center, radius, Paint()..color = DfBrand.beacon);
  }

  @override
  bool shouldRepaint(_BeaconPainter old) => old.ripple != ripple || old.center != center || old.radius != radius;
}

class _Wordmark extends StatelessWidget {
  const _Wordmark({required this.title, required this.tagline});
  final double title;
  final double tagline;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      // Shrinks rather than overflows at 320 px wide and 200 % text.
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Opacity(
              opacity: title,
              child: Transform.translate(
                offset: Offset(0, 10 * (1 - title)),
                child: const Text(
                  'DevFriend',
                  style: TextStyle(fontFamily: DfTokens.fontFamily, fontSize: 28, fontWeight: FontWeight.w700, letterSpacing: -0.4, height: 1.2, color: DfBrand.markWhite),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Opacity(
              opacity: tagline,
              child: Transform.translate(
                offset: Offset(0, 8 * (1 - tagline)),
                child: Text(
                  'DEVELOPER TOOLKIT',
                  style: TextStyle(fontFamily: DfTokens.fontFamily, fontSize: 11, fontWeight: FontWeight.w500, letterSpacing: 2.4, height: 1.3, color: DfBrand.markWhite.withValues(alpha: 0.55)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
