import 'dart:math' as math;

/// An 8-bit sRGB colour (alpha kept only when the source has meaningful alpha). Pure Dart, no Flutter.
class Rgb {
  const Rgb(this.r, this.g, this.b, [this.a = 255])
      : assert(r >= 0 && r <= 255 && g >= 0 && g <= 255 && b >= 0 && b <= 255 && a >= 0 && a <= 255);

  factory Rgb.fromArgb(int argb) => Rgb((argb >> 16) & 0xFF, (argb >> 8) & 0xFF, argb & 0xFF, (argb >> 24) & 0xFF);

  final int r;
  final int g;
  final int b;
  final int a;

  /// ARGB integer (always positive, 0xAARRGGBB).
  int get argb => ((a & 0xFF) << 24) | ((r & 0xFF) << 16) | ((g & 0xFF) << 8) | (b & 0xFF);

  /// Normalized `#RRGGBB` (upper case). This is the dedupe key for history.
  String get hex => '#${_h(r)}${_h(g)}${_h(b)}';

  /// `#RRGGBBAA` (CSS order) when alpha is meaningful.
  String get hexWithAlpha => '$hex${_h(a)}';

  String get rgbString => 'rgb($r, $g, $b)';

  String get rgbaString => 'rgba($r, $g, $b, ${_trim(a / 255, 3)})';

  Hsl get hsl => ColorMath.toHsl(this);

  Rgb get opaque => Rgb(r, g, b);

  static String _h(int v) => v.toRadixString(16).padLeft(2, '0').toUpperCase();

  @override
  bool operator ==(Object other) => other is Rgb && other.argb == argb;

  @override
  int get hashCode => argb.hashCode;

  @override
  String toString() => a == 255 ? hex : hexWithAlpha;
}

/// Hue 0-360 (degrees), saturation and lightness 0-1.
class Hsl {
  const Hsl(this.h, this.s, this.l);
  final double h;
  final double s;
  final double l;

  /// `hsl(210, 50%, 40%)` with whole-number rounding for display.
  String get display => 'hsl(${h.round() % 360}, ${(s * 100).round()}%, ${(l * 100).round()}%)';
}

String _trim(double v, int decimals) {
  final s = v.toStringAsFixed(decimals);
  return s.contains('.') ? s.replaceFirst(RegExp(r'\.?0+$'), '') : s;
}

/// Conversions and parsing between HEX / RGB / HSL.
class ColorMath {
  ColorMath._();

  static final _hexRe = RegExp(r'^#?([0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$');
  static final _rgbRe = RegExp(r'^rgba?\(\s*(\d{1,3})\s*[, ]\s*(\d{1,3})\s*[, ]\s*(\d{1,3})\s*(?:[,/]\s*([\d.]+%?)\s*)?\)$', caseSensitive: false);
  static final _hslRe = RegExp(r'^hsla?\(\s*([\d.]+)(?:deg)?\s*[, ]\s*([\d.]+)%\s*[, ]\s*([\d.]+)%\s*\)$', caseSensitive: false);

  /// Parses `#RGB`, `#RRGGBB`, `#RRGGBBAA` (CSS order), `RRGGBB`, `rgb(r, g, b)`, `rgba(...)` and
  /// `hsl(h, s%, l%)`. Returns null for anything else (never guesses).
  static Rgb? parse(String input) {
    final s = input.trim();
    if (s.isEmpty) return null;
    final hm = _hexRe.firstMatch(s);
    if (hm != null) {
      var h = hm.group(1)!;
      if (h.length == 3) h = h.split('').map((c) => '$c$c').join();
      final r = int.parse(h.substring(0, 2), radix: 16);
      final g = int.parse(h.substring(2, 4), radix: 16);
      final b = int.parse(h.substring(4, 6), radix: 16);
      final a = h.length == 8 ? int.parse(h.substring(6, 8), radix: 16) : 255;
      return Rgb(r, g, b, a);
    }
    final rm = _rgbRe.firstMatch(s);
    if (rm != null) {
      final v = [for (var i = 1; i <= 3; i++) int.parse(rm.group(i)!)];
      if (v.any((x) => x > 255)) return null;
      var a = 255;
      final as = rm.group(4);
      if (as != null) {
        final pct = as.endsWith('%');
        final n = double.tryParse(pct ? as.substring(0, as.length - 1) : as);
        if (n == null) return null;
        final f = pct ? n / 100 : n;
        if (f < 0 || f > 1) return null;
        a = (f * 255).round();
      }
      return Rgb(v[0], v[1], v[2], a);
    }
    final sm = _hslRe.firstMatch(s);
    if (sm != null) {
      final h = double.parse(sm.group(1)!);
      final sat = double.parse(sm.group(2)!);
      final l = double.parse(sm.group(3)!);
      if (sat > 100 || l > 100) return null;
      return fromHsl(Hsl(h % 360, sat / 100, l / 100));
    }
    return null;
  }

  /// Normalized `#RRGGBB` for any parseable input (alpha dropped), or null.
  static String? normalizeHex(String input) => parse(input)?.hex;

  static Hsl toHsl(Rgb c) {
    final r = c.r / 255, g = c.g / 255, b = c.b / 255;
    final mx = math.max(r, math.max(g, b));
    final mn = math.min(r, math.min(g, b));
    final l = (mx + mn) / 2;
    final d = mx - mn;
    if (d == 0) return Hsl(0, 0, l);
    final s = d / (1 - (2 * l - 1).abs());
    double h;
    if (mx == r) {
      h = ((g - b) / d) % 6;
    } else if (mx == g) {
      h = (b - r) / d + 2;
    } else {
      h = (r - g) / d + 4;
    }
    h *= 60;
    if (h < 0) h += 360;
    return Hsl(h, s.clamp(0, 1).toDouble(), l);
  }

  static Rgb fromHsl(Hsl hsl, {int alpha = 255}) {
    final c = (1 - (2 * hsl.l - 1).abs()) * hsl.s;
    final hp = (hsl.h % 360) / 60;
    final x = c * (1 - (hp % 2 - 1).abs());
    double r = 0, g = 0, b = 0;
    if (hp < 1) {
      r = c;
      g = x;
    } else if (hp < 2) {
      r = x;
      g = c;
    } else if (hp < 3) {
      g = c;
      b = x;
    } else if (hp < 4) {
      g = x;
      b = c;
    } else if (hp < 5) {
      r = x;
      b = c;
    } else {
      r = c;
      b = x;
    }
    final m = hsl.l - c / 2;
    int ch(double v) => ((v + m) * 255).round().clamp(0, 255);
    return Rgb(ch(r), ch(g), ch(b), alpha);
  }
}

/// WCAG 2.x relative luminance and contrast ratio.
class Wcag {
  Wcag._();

  static double _lin(int c8) {
    final c = c8 / 255;
    return c <= 0.04045 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
  }

  /// Relative luminance (0 black .. 1 white) of an opaque sRGB colour.
  static double luminance(Rgb c) => 0.2126 * _lin(c.r) + 0.7152 * _lin(c.g) + 0.0722 * _lin(c.b);

  /// Contrast ratio 1..21. Order of the arguments does not matter.
  static double ratio(Rgb a, Rgb b) {
    final la = luminance(a), lb = luminance(b);
    final hi = math.max(la, lb), lo = math.min(la, lb);
    return (hi + 0.05) / (lo + 0.05);
  }

  /// Composites a translucent foreground over an opaque background (alpha matters for text colours).
  static Rgb composite(Rgb fg, Rgb bg) {
    if (fg.a == 255) return fg.opaque;
    final a = fg.a / 255;
    int mix(int f, int b) => (f * a + b * (1 - a)).round().clamp(0, 255);
    return Rgb(mix(fg.r, bg.r), mix(fg.g, bg.g), mix(fg.b, bg.b));
  }

  static ContrastResult evaluate(Rgb foreground, Rgb background) {
    final bg = background.opaque;
    final fg = composite(foreground, bg);
    return ContrastResult(ratio(fg, bg));
  }
}

/// Threshold results. WCAG thresholds are not rounded: 4.499:1 fails AA normal text.
class ContrastResult {
  const ContrastResult(this.ratio);
  final double ratio;

  // Tiny epsilon absorbs floating-point noise only (e.g. 21.000000000000004), never real rounding.
  static const _eps = 1e-9;
  bool _atLeast(double t) => ratio + _eps >= t;

  bool get aaNormal => _atLeast(4.5);
  bool get aaLarge => _atLeast(3);
  bool get aaaNormal => _atLeast(7);
  bool get aaaLarge => _atLeast(4.5);
  bool get nonText => _atLeast(3);

  /// Display value truncated (not rounded up) to two decimals so a failing 4.499 never shows "4.50".
  String get display {
    final t = ((ratio + _eps) * 100).floor() / 100;
    final s = t.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
    return '$s:1';
  }
}
