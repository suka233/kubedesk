import 'package:flutter/material.dart';

import 'tokens.dart';

/// Builds the Material themes from [KdTokens].
abstract final class KdTheme {
  static ThemeData light() => _build(KdTokens.light);
  static ThemeData dark() => _build(KdTokens.dark);

  /// Text style for identifiers and codes: tabular figures keep digits from
  /// jumping when they change.
  static const List<FontFeature> tabularFigures = [FontFeature.tabularFigures()];

  static ThemeData _build(KdTokens t) {
    final scheme = ColorScheme(
      brightness: t.brightness,
      primary: t.accent,
      onPrimary: t.onAccent,
      primaryContainer: t.accentSoft,
      onPrimaryContainer: t.accent,
      secondary: t.textSecondary,
      onSecondary: t.surface,
      secondaryContainer: t.surfaceSunken,
      onSecondaryContainer: t.textPrimary,
      tertiary: t.success,
      onTertiary: t.surface,
      error: t.danger,
      onError: t.isDark ? const Color(0xFF2A0A12) : const Color(0xFFFFFFFF),
      errorContainer: t.dangerSoft,
      onErrorContainer: t.danger,
      surface: t.surface,
      onSurface: t.textPrimary,
      onSurfaceVariant: t.textSecondary,
      surfaceContainerLowest: t.canvas,
      surfaceContainerLow: t.surfaceSunken,
      surfaceContainer: t.surface,
      surfaceContainerHigh: t.surfaceRaised,
      surfaceContainerHighest: t.surfaceRaised,
      outline: t.outlineStrong,
      outlineVariant: t.outline,
      shadow: const Color(0xFF000000),
      scrim: t.scrim,
      inverseSurface: t.textPrimary,
      onInverseSurface: t.surface,
      inversePrimary: t.accentHover,
    );

    const textTheme = TextTheme(
      displayLarge: TextStyle(fontSize: 44, fontWeight: FontWeight.w600, height: 1.1),
      headlineMedium: TextStyle(fontSize: 24, fontWeight: FontWeight.w600, height: 1.25),
      headlineSmall: TextStyle(fontSize: 20, fontWeight: FontWeight.w600, height: 1.3),
      titleLarge: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, height: 1.3),
      titleMedium: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, height: 1.35),
      titleSmall: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, height: 1.35),
      bodyLarge: TextStyle(fontSize: 15, height: 1.45),
      bodyMedium: TextStyle(fontSize: 13.5, height: 1.45),
      bodySmall: TextStyle(fontSize: 12, height: 1.4),
      labelLarge: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, height: 1.2),
      labelMedium: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, height: 1.2),
      labelSmall: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        height: 1.2,
        letterSpacing: 0.3,
      ),
    );

    final base = ThemeData(
      useMaterial3: true,
      brightness: t.brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: t.canvas,
      canvasColor: t.canvas,
      visualDensity: VisualDensity.standard,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      splashFactory: NoSplash.splashFactory,
      textTheme: textTheme.apply(bodyColor: t.textPrimary, displayColor: t.textPrimary),
      extensions: [t],
    );

    final controlShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(KdTokens.rControl),
    );
    const buttonPadding = EdgeInsets.symmetric(horizontal: 16);
    const buttonMinSize = Size(64, KdTokens.controlHeight);

    OutlineInputBorder border(Color c, [double w = 1]) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(KdTokens.rControl),
      borderSide: BorderSide(color: c, width: w),
    );

    return base.copyWith(
      dividerTheme: DividerThemeData(color: t.outline, thickness: 1, space: 1),
      cardTheme: CardThemeData(
        color: t.surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(KdTokens.rCard),
          side: BorderSide(color: t.outline),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style:
            FilledButton.styleFrom(
              minimumSize: buttonMinSize,
              padding: buttonPadding,
              shape: controlShape,
              textStyle: textTheme.labelLarge,
              backgroundColor: t.accent,
              foregroundColor: t.onAccent,
              disabledBackgroundColor: t.surfaceSunken,
              disabledForegroundColor: t.textTertiary,
            ).copyWith(
              overlayColor: WidgetStateProperty.resolveWith((s) {
                if (s.contains(WidgetState.pressed)) return t.onAccent.withValues(alpha: 0.18);
                if (s.contains(WidgetState.hovered)) return t.onAccent.withValues(alpha: 0.10);
                return null;
              }),
            ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style:
            OutlinedButton.styleFrom(
              minimumSize: buttonMinSize,
              padding: buttonPadding,
              shape: controlShape,
              textStyle: textTheme.labelLarge,
              foregroundColor: t.textPrimary,
              side: BorderSide(color: t.outlineStrong),
              disabledForegroundColor: t.textTertiary,
            ).copyWith(
              overlayColor: WidgetStateProperty.resolveWith((s) {
                if (s.contains(WidgetState.pressed)) return t.textPrimary.withValues(alpha: 0.10);
                if (s.contains(WidgetState.hovered)) return t.textPrimary.withValues(alpha: 0.05);
                return null;
              }),
            ),
      ),
      textButtonTheme: TextButtonThemeData(
        style:
            TextButton.styleFrom(
              minimumSize: const Size(48, KdTokens.compactControlHeight),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              shape: controlShape,
              textStyle: textTheme.labelLarge,
              foregroundColor: t.accent,
              disabledForegroundColor: t.textTertiary,
            ).copyWith(
              overlayColor: WidgetStateProperty.resolveWith((s) {
                if (s.contains(WidgetState.pressed)) return t.accent.withValues(alpha: 0.16);
                if (s.contains(WidgetState.hovered)) return t.accent.withValues(alpha: 0.08);
                return null;
              }),
            ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style:
            IconButton.styleFrom(
              foregroundColor: t.textSecondary,
              minimumSize: const Size.square(KdTokens.compactControlHeight),
              padding: EdgeInsets.zero,
              iconSize: 18,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
              ),
            ).copyWith(
              overlayColor: WidgetStateProperty.resolveWith((s) {
                if (s.contains(WidgetState.pressed)) return t.textPrimary.withValues(alpha: 0.12);
                if (s.contains(WidgetState.hovered)) return t.textPrimary.withValues(alpha: 0.07);
                return null;
              }),
            ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: t.surface,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        hintStyle: TextStyle(color: t.textTertiary),
        labelStyle: TextStyle(color: t.textSecondary),
        helperStyle: TextStyle(color: t.textTertiary, fontSize: 12),
        errorStyle: TextStyle(color: t.danger, fontSize: 12),
        border: border(t.outlineStrong),
        enabledBorder: border(t.outlineStrong),
        focusedBorder: border(t.accent, 2),
        errorBorder: border(t.danger),
        focusedErrorBorder: border(t.danger, 2),
        disabledBorder: border(t.outline),
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: t.accent,
        selectionColor: t.accent.withValues(alpha: 0.28),
        selectionHandleColor: t.accent,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: t.surfaceRaised,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(KdTokens.rDialog),
          side: BorderSide(color: t.outline),
        ),
        titleTextStyle: textTheme.titleLarge!.copyWith(color: t.textPrimary),
        contentTextStyle: textTheme.bodyMedium!.copyWith(color: t.textSecondary),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: t.surfaceRaised,
        surfaceTintColor: Colors.transparent,
        elevation: 6,
        shadowColor: Colors.black54,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
          side: BorderSide(color: t.outline),
        ),
        textStyle: textTheme.bodyMedium!.copyWith(color: t.textPrimary),
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(t.surfaceRaised),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
              side: BorderSide(color: t.outline),
            ),
          ),
        ),
      ),
      tooltipTheme: TooltipThemeData(
        waitDuration: const Duration(milliseconds: 500),
        decoration: BoxDecoration(
          color: t.isDark ? const Color(0xFF2B303A) : const Color(0xFF1E2229),
          borderRadius: BorderRadius.circular(KdTokens.rSmall),
        ),
        textStyle: const TextStyle(color: Color(0xFFF2F4F8), fontSize: 12),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) {
          if (s.contains(WidgetState.selected)) return t.onAccent;
          return t.isDark ? t.textSecondary : Colors.white;
        }),
        trackColor: WidgetStateProperty.resolveWith((s) {
          if (s.contains(WidgetState.selected)) return t.accent;
          return t.outlineStrong;
        }),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
      checkboxTheme: CheckboxThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
        side: BorderSide(color: t.outlineStrong, width: 1.5),
        fillColor: WidgetStateProperty.resolveWith((s) {
          if (s.contains(WidgetState.selected)) return t.accent;
          return Colors.transparent;
        }),
        checkColor: WidgetStatePropertyAll(t.onAccent),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: t.accent,
        linearTrackColor: t.surfaceSunken,
        circularTrackColor: Colors.transparent,
      ),
      scrollbarTheme: ScrollbarThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) {
          final a = s.contains(WidgetState.hovered) ? 0.45 : 0.28;
          return t.textTertiary.withValues(alpha: a);
        }),
        radius: const Radius.circular(8),
        thickness: const WidgetStatePropertyAll(8),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: t.isDark ? const Color(0xFF2B303A) : const Color(0xFF1E2229),
        contentTextStyle: const TextStyle(color: Color(0xFFF2F4F8), fontSize: 13),
        actionTextColor: t.isDark ? t.accent : const Color(0xFFB9C2FF),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(KdTokens.rControl)),
        width: 420,
      ),
      listTileTheme: ListTileThemeData(
        shape: controlShape,
        iconColor: t.textSecondary,
        textColor: t.textPrimary,
      ),
      focusColor: t.accent.withValues(alpha: 0.16),
      hoverColor: t.textPrimary.withValues(alpha: 0.05),
    );
  }
}
