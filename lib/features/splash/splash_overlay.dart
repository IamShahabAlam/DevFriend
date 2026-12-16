import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../core/theme/tokens.dart';
import '../../core/widgets/df_logo.dart';

/// Animated splash shown once per cold start, above the app, after the native launch screen.
///
/// Its first frame is the native launch screen itself (the 96 dp mark centred on midnight navy), so
/// the hand-off is seamless. Then, in one quiet movement: the beacon sends out a single ring, the
/// mark rises a little, the wordmark and tagline fade in, and the whole layer fades away to reveal
/// Home, which has been building underneath. With reduce-motion on, it only holds and fades.
class SplashOverlay extends StatefulWidget {
  const SplashOverlay({super.key, required this.onDone});

  /// Called once the splash has faded out; the caller removes it.
  final VoidCallback onDone;

  /// Full length of the animation.
  static const duration = Duration(milliseconds: 1750);
  static const reducedDuration = Duration(milliseconds: 600);

  @override
  State<SplashOverlay> createState() => _SplashOverlayState();
}

class _SplashOverlayState extends State<SplashOverlay> with SingleTickerProviderStateMixin {
  static const _markSize = 96.0; // matches the native launch mark (96 dp)
  static const _lift = 40.0;
  static const _restScale = 0.875;
  static const _gap = 22.0;

  late final AnimationController _c = AnimationController(vsync: this);
  bool _started = false;
  bool _reduced = false;

  // Phases of the timeline, as fractions of [SplashOverlay.duration].
  late final _ripple = CurvedAnimation(parent: _c, curve: const Interval(0.04, 0.50, curve: Curves.easeOutCubic));
  late final _rise = CurvedAnimation(parent: _c, curve: const Interval(0.10, 0.48, curve: Curves.easeInOutCubic));
  late final _title = CurvedAnimation(parent: _c, curve: const Interval(0.26, 0.54, curve: Curves.easeOutCubic));
  late final _tagline = CurvedAnimation(parent: _c, curve: const Interval(0.36, 0.64, curve: Curves.easeOutCubic));
  late final _exit = CurvedAnimation(parent: _c, curve: const Interval(0.78, 1.0, curve: Curves.easeInOutCubic));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _reduced = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    _c.duration = _reduced ? SplashOverlay.reducedDuration : SplashOverlay.duration;
    _c.forward().whenCompleteOrCancel(() {
      if (mounted) widget.onDone();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) {
          // Reduce motion: show the finished lockup still, then fade.
          final rise = _reduced ? 1.0 : _rise.value;
          final title = _reduced ? 1.0 : _title.value;
          final tagline = _reduced ? 1.0 : _tagline.value;
          final exit = _reduced ? Curves.easeOut.transform(((_c.value - 0.5) * 2).clamp(0.0, 1.0)) : _exit.value;

          final scale = 1 - (1 - _restScale) * rise;
          final markTop = -_lift * rise; // offset of the mark's centre from the screen centre
          final textTop = markTop + _markSize * scale / 2 + _gap;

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
                              child: Transform.scale(scale: scale, child: _Mark(size: _markSize, ripple: _reduced ? 1 : _ripple.value)),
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
    );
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
