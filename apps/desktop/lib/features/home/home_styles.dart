import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

/// Monospace style with tabular figures for IDs and passwords.
TextStyle monoStyle(
  BuildContext context, {
  double size = 14,
  FontWeight weight = FontWeight.w500,
  Color? color,
  double letterSpacing = 0.3,
}) => TextStyle(
  fontFamily: 'Menlo',
  fontFamilyFallback: const ['SF Mono', 'Consolas', 'Cascadia Mono', 'Courier New', 'monospace'],
  fontFeatures: KdTheme.tabularFigures,
  fontSize: size,
  fontWeight: weight,
  letterSpacing: letterSpacing,
  color: color ?? context.kd.textPrimary,
);

/// Opens [child] to its height while fading it in when [show] turns true, and
/// closes it again when it turns false; nothing is built while it is closed.
///
/// Unlike an [AnimatedSize], the height it reports while moving is the height
/// it really has, which the home page needs: its columns are measured with
/// [IntrinsicHeight].
class Reveal extends StatelessWidget {
  const Reveal({super.key, required this.show, required this.child});

  final bool show;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween<double>(end: show ? 1 : 0),
    duration: KdTokens.fast,
    curve: KdTokens.curve,
    child: child,
    builder: (context, openness, child) => openness == 0
        ? const SizedBox(width: double.infinity)
        : ClipRect(
            child: Align(
              alignment: Alignment.topCenter,
              heightFactor: openness,
              child: Opacity(opacity: openness, child: child),
            ),
          ),
  );
}
