import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../config/tokens.dart';

/// DevFriend brand artwork, copied unchanged from the brand kit into `assets/brand/`.
///
/// The main logo is the brand-midnight mark: a white arch and a cyan beacon on midnight navy. It is
/// also the launcher icon and the native launch-screen mark. The stacked lockups use the app-theme
/// variants (blue arch on light, soft blue arch on dark), so pick the one for the active theme.
abstract final class DfBrand {
  static const mark = 'assets/brand/devfriend-app-icon-brand-midnight.svg';
  static const stackedLight = 'assets/brand/devfriend-stacked-app-light.svg';
  static const stackedDark = 'assets/brand/devfriend-stacked-app-dark.svg';

  /// Width / height of the stacked lockup artwork (viewBox 380 x 212).
  static const stackedAspectRatio = 380 / 212;

  // Brand-kit colours, not theme colours: the launch screen is midnight navy in light and dark mode
  // (android `df_splash_background`, the iOS LaunchScreen storyboard), so the animated splash that
  // follows it uses the same fixed values.
  static const midnight = Color(0xFF0B1220);
  static const beacon = Color(0xFF22D3EE);
  static const markWhite = Color(0xFFFFFFFF);

  /// The arch of the mark alone (viewBox 120 x 120, the beacon left out), as the native launch
  /// screen draws it, so the splash can animate the beacon separately.
  static const archSvg = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 120">'
      '<path d="M24 26C24 22.6863 26.6863 20 30 20H52C75.196 20 94 38.804 94 62V64C94 67.3137 91.3137 70 88 70H76'
      'C72.6863 70 70 67.3137 70 64V62C70 49.8497 60.1503 40 48 40H44V84C44 87.3137 41.3137 90 38 90H30'
      'C26.6863 90 24 87.3137 24 84V26Z" fill="#FFFFFF"/></svg>';

  /// Beacon centre and radius in the 120 x 120 mark grid.
  static const beaconCenter = Offset(74, 86);
  static const beaconRadius = 12.0;
}

/// The main DevFriend logo: the brand-midnight tile, rounded like the launcher icon.
class DfLogo extends StatelessWidget {
  const DfLogo({super.key, this.size = 40, this.semanticLabel = 'DevFriend logo'});

  final double size;

  /// Pass null when the logo sits next to the app name and would only repeat it.
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(size * 0.24);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: size,
      height: size,
      clipBehavior: Clip.antiAlias,
      // The navy tile almost matches the dark background, so outline it there to keep its shape.
      foregroundDecoration: dark ? BoxDecoration(borderRadius: radius, border: Border.all(color: context.df.border)) : null,
      decoration: BoxDecoration(borderRadius: radius),
      child: SvgPicture.asset(
        DfBrand.mark,
        width: size,
        height: size,
        semanticsLabel: semanticLabel,
        excludeFromSemantics: semanticLabel == null,
      ),
    );
  }
}

/// Stacked DevFriend lockup (mark above the wordmark) in the variant that matches the active theme.
/// It shrinks to fit narrow layouts and never grows past [maxWidth].
class DfLogoLockup extends StatelessWidget {
  const DfLogoLockup({super.key, this.maxWidth = 220, this.semanticLabel = 'DevFriend'});

  final double maxWidth;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: AspectRatio(
        aspectRatio: DfBrand.stackedAspectRatio,
        child: SvgPicture.asset(
          dark ? DfBrand.stackedDark : DfBrand.stackedLight,
          fit: BoxFit.contain,
          semanticsLabel: semanticLabel,
          excludeFromSemantics: semanticLabel == null,
        ),
      ),
    );
  }
}
