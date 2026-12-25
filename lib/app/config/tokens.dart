import 'package:flutter/material.dart';

/// DevFriend design tokens (design-tokens.json + spec §3.3). Never hard-code colors in features:
/// use `context.df` (see [DfColors]) or the Material [ColorScheme].
class DfTokens {
  DfTokens._();

  // Spacing: 8-point rhythm with 4-point steps.
  static const double s4 = 4, s8 = 8, s12 = 12, s16 = 16, s20 = 20, s24 = 24, s32 = 32;

  // Radii.
  static const double rSmall = 8, rMedium = 12, rLarge = 16, rXLarge = 20;

  /// Minimum interactive size (48 dp Android / 44 pt iOS; 48 used everywhere for simplicity).
  static const double minTouch = 48;

  /// Painted height of buttons. The tap area around them still reaches [minTouch].
  static const double control = 40;

  /// Max content width on tablets/landscape so cards don't stretch edge to edge.
  static const double maxContentWidth = 720;

  static const String fontFamily = 'Inter';
  static const String monoFamily = 'JetBrainsMono';
}

/// Semantic colors that Material's ColorScheme does not cover (status + per-module accents).
@immutable
class DfColors extends ThemeExtension<DfColors> {
  const DfColors({
    required this.background,
    required this.surface,
    required this.surfaceMuted,
    required this.text,
    required this.textMuted,
    required this.border,
    required this.success,
    required this.successBg,
    required this.warning,
    required this.warningBg,
    required this.error,
    required this.errorBg,
    required this.info,
    required this.infoBg,
    required this.modules,
  });

  final Color background, surface, surfaceMuted, text, textMuted, border;
  final Color success, successBg, warning, warningBg, error, errorBg, info, infoBg;

  /// Module accent pairs keyed by module id (NET, LOC, DEV, API, UI, KIT).
  final Map<String, ModuleAccent> modules;

  ModuleAccent module(String id) => modules[id] ?? modules['KIT']!;

  static const light = DfColors(
    background: Color(0xFFF5F7FB),
    surface: Color(0xFFFFFFFF),
    surfaceMuted: Color(0xFFEEF2F8),
    text: Color(0xFF17233A),
    textMuted: Color(0xFF5B6A80),
    border: Color(0xFFE2E8F1),
    success: Color(0xFF166534),
    successBg: Color(0xFFDCF5E6),
    warning: Color(0xFF92400E),
    warningBg: Color(0xFFFDF0D5),
    error: Color(0xFFB91C1C),
    errorBg: Color(0xFFFDE4E4),
    info: Color(0xFF1D4ED8),
    infoBg: Color(0xFFE6EEFF),
    modules: {
      'NET': ModuleAccent(Color(0xFF275BE3), Color(0xFFE9EFFF)),
      'LOC': ModuleAccent(Color(0xFF00785F), Color(0xFFE2F6EE)),
      'DEV': ModuleAccent(Color(0xFF6A4CC2), Color(0xFFF0EAFE)),
      'API': ModuleAccent(Color(0xFFA85A10), Color(0xFFFFF1DE)),
      'UI': ModuleAccent(Color(0xFF07758C), Color(0xFFE2F4F8)),
      'KIT': ModuleAccent(Color(0xFF4A5E7C), Color(0xFFEAF0F7)),
    },
  );

  static const dark = DfColors(
    background: Color(0xFF101620),
    surface: Color(0xFF192332),
    surfaceMuted: Color(0xFF223047),
    text: Color(0xFFEFF4FC),
    textMuted: Color(0xFFA8B7CF),
    border: Color(0xFF334157),
    success: Color(0xFF86EFAC),
    successBg: Color(0xFF173A2A),
    warning: Color(0xFFFCD34D),
    warningBg: Color(0xFF3D3114),
    error: Color(0xFFFCA5A5),
    errorBg: Color(0xFF44201F),
    info: Color(0xFF9DB8FF),
    infoBg: Color(0xFF1F2E52),
    modules: {
      'NET': ModuleAccent(Color(0xFF9DB8FF), Color(0xFF223258)),
      'LOC': ModuleAccent(Color(0xFF6EE0BE), Color(0xFF16392F)),
      'DEV': ModuleAccent(Color(0xFFC6B3FF), Color(0xFF2F2650)),
      'API': ModuleAccent(Color(0xFFFFC27A), Color(0xFF42301A)),
      'UI': ModuleAccent(Color(0xFF7FDCEE), Color(0xFF143843)),
      'KIT': ModuleAccent(Color(0xFFC3D0E3), Color(0xFF2A3547)),
    },
  );

  @override
  DfColors copyWith() => this;

  @override
  DfColors lerp(ThemeExtension<DfColors>? other, double t) => t < 0.5 ? this : (other as DfColors? ?? this);
}

@immutable
class ModuleAccent {
  const ModuleAccent(this.fg, this.bg);
  final Color fg;
  final Color bg;
}

extension DfThemeX on BuildContext {
  DfColors get df => Theme.of(this).extension<DfColors>()!;
  ColorScheme get cs => Theme.of(this).colorScheme;
  TextTheme get tt => Theme.of(this).textTheme;
}
