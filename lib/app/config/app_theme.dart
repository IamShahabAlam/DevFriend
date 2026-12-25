import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'tokens.dart';

/// Builds the Material 3 light/dark themes from [DfColors].
class AppTheme {
  AppTheme._();

  static ThemeData light() => _build(Brightness.light, DfColors.light, primary: const Color(0xFF285CE5), onPrimary: Colors.white);

  static ThemeData dark() => _build(Brightness.dark, DfColors.dark, primary: const Color(0xFF8AAAFF), onPrimary: const Color(0xFF0B1530));

  static ThemeData _build(Brightness b, DfColors c, {required Color primary, required Color onPrimary}) {
    final isDark = b == Brightness.dark;
    final scheme = ColorScheme(
      brightness: b,
      primary: primary,
      onPrimary: onPrimary,
      primaryContainer: c.infoBg,
      onPrimaryContainer: c.info,
      secondary: c.textMuted,
      onSecondary: c.surface,
      secondaryContainer: c.surfaceMuted,
      onSecondaryContainer: c.text,
      tertiary: c.module('LOC').fg,
      onTertiary: c.surface,
      error: c.error,
      onError: isDark ? const Color(0xFF3B0D0D) : Colors.white,
      errorContainer: c.errorBg,
      onErrorContainer: c.error,
      surface: c.surface,
      onSurface: c.text,
      onSurfaceVariant: c.textMuted,
      surfaceContainerLowest: c.background,
      surfaceContainerLow: c.background,
      surfaceContainer: c.surfaceMuted,
      surfaceContainerHigh: c.surfaceMuted,
      surfaceContainerHighest: c.surfaceMuted,
      outline: c.border,
      outlineVariant: c.border,
      shadow: Colors.black,
      inverseSurface: c.text,
      onInverseSurface: c.surface,
      inversePrimary: primary,
    );

    final base = ThemeData(useMaterial3: true, colorScheme: scheme, fontFamily: DfTokens.fontFamily, brightness: b);
    final text = base.textTheme.apply(bodyColor: c.text, displayColor: c.text);
    // A theme text style replaces the default one, so it must name the font (otherwise labels use the system font).
    const buttonText = TextStyle(fontFamily: DfTokens.fontFamily, fontWeight: FontWeight.w600, fontSize: 14);
    const buttonPadding = EdgeInsets.symmetric(horizontal: 14);
    final rounded = RoundedRectangleBorder(borderRadius: BorderRadius.circular(DfTokens.rMedium));

    return base.copyWith(
      scaffoldBackgroundColor: c.background,
      extensions: [c],
      textTheme: text.copyWith(
        headlineSmall: text.headlineSmall?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.3),
        titleLarge: text.titleLarge?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.2),
        titleMedium: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        titleSmall: text.titleSmall?.copyWith(fontWeight: FontWeight.w600),
        labelLarge: text.labelLarge?.copyWith(fontWeight: FontWeight.w600),
        bodySmall: text.bodySmall?.copyWith(color: c.textMuted),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: c.background,
        foregroundColor: c.text,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        systemOverlayStyle: isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark,
        titleTextStyle: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
      ),
      cardTheme: CardThemeData(
        color: c.surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(DfTokens.rLarge), side: BorderSide(color: c.border)),
      ),
      dividerTheme: DividerThemeData(color: c.border, thickness: 1, space: 1),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(minimumSize: const Size(56, DfTokens.control), padding: buttonPadding, shape: rounded, textStyle: buttonText),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(56, DfTokens.control),
          padding: buttonPadding,
          shape: rounded,
          foregroundColor: c.text,
          side: BorderSide(color: c.border),
          textStyle: buttonText,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(minimumSize: const Size(48, 36), padding: const EdgeInsets.symmetric(horizontal: 10), shape: rounded, textStyle: buttonText),
      ),
      iconButtonTheme: IconButtonThemeData(style: IconButton.styleFrom(minimumSize: const Size(DfTokens.minTouch, DfTokens.minTouch))),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: c.surface,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        hintStyle: TextStyle(color: c.textMuted),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(DfTokens.rMedium), borderSide: BorderSide(color: c.border)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(DfTokens.rMedium), borderSide: BorderSide(color: c.border)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(DfTokens.rMedium), borderSide: BorderSide(color: primary, width: 1.6)),
        errorBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(DfTokens.rMedium), borderSide: BorderSide(color: c.error)),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: c.surface,
        selectedColor: c.infoBg,
        side: BorderSide(color: c.border),
        shape: rounded,
        labelStyle: TextStyle(fontFamily: DfTokens.fontFamily, fontSize: 13, color: c.text, fontWeight: FontWeight.w500),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        showCheckmark: false,
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          backgroundColor: c.surfaceMuted,
          selectedBackgroundColor: c.surface,
          selectedForegroundColor: primary,
          foregroundColor: c.textMuted,
          side: BorderSide(color: c.border),
          shape: rounded,
          textStyle: buttonText,
          visualDensity: VisualDensity.compact,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: c.surface,
        indicatorColor: c.infoBg,
        surfaceTintColor: Colors.transparent,
        height: 60,
        labelTextStyle: WidgetStateProperty.resolveWith(
          (s) => TextStyle(fontFamily: DfTokens.fontFamily, fontSize: 12, fontWeight: s.contains(WidgetState.selected) ? FontWeight.w600 : FontWeight.w500, color: s.contains(WidgetState.selected) ? primary : c.textMuted),
        ),
        iconTheme: WidgetStateProperty.resolveWith((s) => IconThemeData(color: s.contains(WidgetState.selected) ? primary : c.textMuted)),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(DfTokens.rXLarge))),
      ),
      dialogTheme: DialogThemeData(backgroundColor: c.surface, surfaceTintColor: Colors.transparent, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(DfTokens.rLarge))),
      snackBarTheme: SnackBarThemeData(behavior: SnackBarBehavior.floating, shape: rounded),
      listTileTheme: ListTileThemeData(iconColor: c.textMuted, minVerticalPadding: 6, minTileHeight: DfTokens.minTouch, titleTextStyle: text.bodyMedium?.copyWith(fontWeight: FontWeight.w500, color: c.text), subtitleTextStyle: text.bodySmall?.copyWith(color: c.textMuted), shape: rounded),
      switchTheme: SwitchThemeData(trackOutlineColor: WidgetStateProperty.all(Colors.transparent)),
      sliderTheme: const SliderThemeData(showValueIndicator: ShowValueIndicator.onDrag),
      tabBarTheme: TabBarThemeData(labelColor: primary, unselectedLabelColor: c.textMuted, indicatorColor: primary, dividerColor: c.border, tabAlignment: TabAlignment.start),
    );
  }

  /// Monospace text style for code/data output.
  static TextStyle mono(BuildContext context, {double size = 13, Color? color}) =>
      TextStyle(fontFamily: DfTokens.monoFamily, fontSize: size, height: 1.45, color: color ?? context.df.text);
}
