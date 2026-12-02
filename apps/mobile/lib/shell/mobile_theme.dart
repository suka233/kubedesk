import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

/// Adapts a shared KubeDesk theme to touch: full-size tap targets, visible
/// touch feedback, roomier fields and buttons, and toasts that fit a phone.
ThemeData mobileTheme(ThemeData base) {
  final t = base.extension<KdTokens>()!;
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(KdTokens.rControl));
  return base.copyWith(
    materialTapTargetSize: MaterialTapTargetSize.padded,
    splashFactory: InkRipple.splashFactory,
    splashColor: t.accent.withValues(alpha: 0.14),
    highlightColor: t.textPrimary.withValues(alpha: 0.06),
    filledButtonTheme: FilledButtonThemeData(
      style: base.filledButtonTheme.style?.copyWith(
        minimumSize: const WidgetStatePropertyAll(Size(64, 48)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: base.outlinedButtonTheme.style?.copyWith(
        minimumSize: const WidgetStatePropertyAll(Size(64, 48)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: base.textButtonTheme.style?.copyWith(
        minimumSize: const WidgetStatePropertyAll(Size(48, kdMinTouchTarget)),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: base.iconButtonTheme.style?.copyWith(
        minimumSize: const WidgetStatePropertyAll(Size.square(kdMinTouchTarget)),
        iconSize: const WidgetStatePropertyAll(22),
      ),
    ),
    inputDecorationTheme: base.inputDecorationTheme.copyWith(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: base.snackBarTheme.backgroundColor,
      contentTextStyle: base.snackBarTheme.contentTextStyle,
      actionTextColor: base.snackBarTheme.actionTextColor,
      insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      shape: shape,
    ),
    listTileTheme: base.listTileTheme.copyWith(minVerticalPadding: 8),
  );
}
