import 'package:flutter/material.dart';

/// Design tokens shared by every KubeDesk interface.
///
/// All colours, spacing steps, radii and motion values used by widgets come
/// from here; read them with `context.kd`.
@immutable
class KdTokens extends ThemeExtension<KdTokens> {
  const KdTokens({
    required this.brightness,
    required this.canvas,
    required this.surface,
    required this.surfaceRaised,
    required this.surfaceSunken,
    required this.outline,
    required this.outlineStrong,
    required this.textPrimary,
    required this.textSecondary,
    required this.textTertiary,
    required this.accent,
    required this.accentHover,
    required this.accentSoft,
    required this.onAccent,
    required this.success,
    required this.successSoft,
    required this.warning,
    required this.warningSoft,
    required this.danger,
    required this.dangerSoft,
    required this.videoBackdrop,
    required this.scrim,
  });

  final Brightness brightness;

  /// Window background behind cards.
  final Color canvas;
  final Color surface;

  /// Popups and floating bars.
  final Color surfaceRaised;

  /// Wells, input fills, sidebars.
  final Color surfaceSunken;
  final Color outline;
  final Color outlineStrong;
  final Color textPrimary;
  final Color textSecondary;
  final Color textTertiary;
  final Color accent;
  final Color accentHover;
  final Color accentSoft;
  final Color onAccent;
  final Color success;
  final Color successSoft;
  final Color warning;
  final Color warningSoft;
  final Color danger;
  final Color dangerSoft;

  /// Letterbox colour behind the remote picture.
  final Color videoBackdrop;
  final Color scrim;

  // Spacing (4-point scale) ------------------------------------------------
  static const double s2 = 2;
  static const double s4 = 4;
  static const double s8 = 8;
  static const double s12 = 12;
  static const double s16 = 16;
  static const double s20 = 20;
  static const double s24 = 24;
  static const double s32 = 32;
  static const double s48 = 48;

  // Radii ------------------------------------------------------------------
  static const double rSmall = 6;
  static const double rControl = 10;
  static const double rCard = 14;
  static const double rDialog = 20;

  // Motion -----------------------------------------------------------------
  static const Duration fast = Duration(milliseconds: 120);
  static const Duration medium = Duration(milliseconds: 200);
  static const Duration slow = Duration(milliseconds: 320);
  static const Curve curve = Curves.easeOutCubic;

  // Sizes ------------------------------------------------------------------
  /// Height of buttons, inputs and tab strips.
  static const double controlHeight = 40;
  static const double compactControlHeight = 32;

  bool get isDark => brightness == Brightness.dark;

  static const KdTokens light = KdTokens(
    brightness: Brightness.light,
    canvas: Color(0xFFF3F4F7),
    surface: Color(0xFFFFFFFF),
    surfaceRaised: Color(0xFFFFFFFF),
    surfaceSunken: Color(0xFFEDEFF3),
    outline: Color(0xFFE1E4EA),
    outlineStrong: Color(0xFFC9CED8),
    textPrimary: Color(0xFF14171C),
    textSecondary: Color(0xFF545D6B),
    textTertiary: Color(0xFF7D8695),
    accent: Color(0xFF3B4FE0),
    accentHover: Color(0xFF2F40C4),
    accentSoft: Color(0xFFE8EBFD),
    onAccent: Color(0xFFFFFFFF),
    success: Color(0xFF0F7752),
    successSoft: Color(0xFFDFF4EA),
    warning: Color(0xFF855600),
    warningSoft: Color(0xFFFCF0D0),
    danger: Color(0xFFB5283F),
    dangerSoft: Color(0xFFFBE5E9),
    videoBackdrop: Color(0xFF0B0D11),
    scrim: Color(0x66101319),
  );

  static const KdTokens dark = KdTokens(
    brightness: Brightness.dark,
    canvas: Color(0xFF0E1014),
    surface: Color(0xFF171A20),
    surfaceRaised: Color(0xFF1E222A),
    surfaceSunken: Color(0xFF12151A),
    outline: Color(0xFF282D37),
    outlineStrong: Color(0xFF3A404C),
    textPrimary: Color(0xFFECEFF4),
    textSecondary: Color(0xFFA3ACBA),
    textTertiary: Color(0xFF727C8C),
    accent: Color(0xFF8E9CFF),
    accentHover: Color(0xFFA6B1FF),
    accentSoft: Color(0xFF232A55),
    onAccent: Color(0xFF0E1330),
    success: Color(0xFF3DD598),
    successSoft: Color(0xFF14352A),
    warning: Color(0xFFF2B84B),
    warningSoft: Color(0xFF3A2D12),
    danger: Color(0xFFFF7A8E),
    dangerSoft: Color(0xFF3F1B24),
    videoBackdrop: Color(0xFF05060A),
    scrim: Color(0x99000000),
  );

  @override
  KdTokens copyWith({
    Color? canvas,
    Color? surface,
    Color? accent,
  }) => KdTokens(
    brightness: brightness,
    canvas: canvas ?? this.canvas,
    surface: surface ?? this.surface,
    surfaceRaised: surfaceRaised,
    surfaceSunken: surfaceSunken,
    outline: outline,
    outlineStrong: outlineStrong,
    textPrimary: textPrimary,
    textSecondary: textSecondary,
    textTertiary: textTertiary,
    accent: accent ?? this.accent,
    accentHover: accentHover,
    accentSoft: accentSoft,
    onAccent: onAccent,
    success: success,
    successSoft: successSoft,
    warning: warning,
    warningSoft: warningSoft,
    danger: danger,
    dangerSoft: dangerSoft,
    videoBackdrop: videoBackdrop,
    scrim: scrim,
  );

  @override
  KdTokens lerp(ThemeExtension<KdTokens>? other, double t) {
    if (other is! KdTokens) return this;
    Color l(Color a, Color b) => Color.lerp(a, b, t)!;
    return KdTokens(
      brightness: t < 0.5 ? brightness : other.brightness,
      canvas: l(canvas, other.canvas),
      surface: l(surface, other.surface),
      surfaceRaised: l(surfaceRaised, other.surfaceRaised),
      surfaceSunken: l(surfaceSunken, other.surfaceSunken),
      outline: l(outline, other.outline),
      outlineStrong: l(outlineStrong, other.outlineStrong),
      textPrimary: l(textPrimary, other.textPrimary),
      textSecondary: l(textSecondary, other.textSecondary),
      textTertiary: l(textTertiary, other.textTertiary),
      accent: l(accent, other.accent),
      accentHover: l(accentHover, other.accentHover),
      accentSoft: l(accentSoft, other.accentSoft),
      onAccent: l(onAccent, other.onAccent),
      success: l(success, other.success),
      successSoft: l(successSoft, other.successSoft),
      warning: l(warning, other.warning),
      warningSoft: l(warningSoft, other.warningSoft),
      danger: l(danger, other.danger),
      dangerSoft: l(dangerSoft, other.dangerSoft),
      videoBackdrop: l(videoBackdrop, other.videoBackdrop),
      scrim: l(scrim, other.scrim),
    );
  }
}

extension KdThemeContext on BuildContext {
  /// Design tokens of the nearest [Theme].
  KdTokens get kd => Theme.of(this).extension<KdTokens>()!;
}
