import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

/// The shape of the thin bar. Each state has its own, so that the colour is never the only
/// thing that tells them apart.
enum AppIslandBarShape {
  /// The full rate.
  full,

  /// A lower rate.
  short,

  /// Hardly any pictures.
  brief,

  /// Two halves, as on a pause button: no pictures for now.
  paused,

  /// Three parts of which only the first is lit, as a meter with a poor signal.
  weak,

  /// An outline with nothing in it: there is no picture.
  hollow,

  /// Two ends with a gap between them: there is no connection.
  broken,

  /// Its ends fade out, and it breathes: something is under way.
  busy,
}

/// How wide the bar is at the most, and how high, while no pointer is near it.
const double kAppIslandBarWidth = 48;
const double kAppIslandBarHeight = 4;

/// How long the bar takes to fade and to come back while something is under way.
const Duration kAppIslandBreath = Duration(milliseconds: 2600);

/// The line of light in the collapsed bar style of the island. What is behind it (the
/// translucent pill that keeps it visible on any picture) is the island's.
class AppIslandBar extends StatefulWidget {
  const AppIslandBar({super.key, required this.shape, required this.color, this.near = false});

  final AppIslandBarShape shape;
  final Color color;

  /// The pointer is on it or close to it: a little larger, and solid.
  final bool near;

  @override
  State<AppIslandBar> createState() => _AppIslandBarState();
}

class _AppIslandBarState extends State<AppIslandBar> with SingleTickerProviderStateMixin {
  late final AnimationController _breath = AnimationController(
    vsync: this,
    duration: kAppIslandBreath ~/ 2,
  );
  late final Animation<double> _light = Tween<double>(
    begin: 1,
    end: 0.3,
  ).animate(CurvedAnimation(parent: _breath, curve: Curves.easeInOut));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(AppIslandBar old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final breathes =
        widget.shape == AppIslandBarShape.busy && !MediaQuery.disableAnimationsOf(context);
    if (breathes == _breath.isAnimating) return;
    if (breathes) {
      _breath.repeat(reverse: true);
    } else {
      _breath
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _breath.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final width = switch (widget.shape) {
      AppIslandBarShape.short || AppIslandBarShape.paused => kAppIslandBarWidth * 0.6,
      AppIslandBarShape.brief => kAppIslandBarWidth * 0.36,
      _ => kAppIslandBarWidth,
    };
    return RepaintBoundary(
      child: FadeTransition(
        opacity: _light,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: widget.near ? 1 : 0),
          duration: still ? Duration.zero : KdTokens.fast,
          curve: KdTokens.curve,
          builder: (context, near, _) => AnimatedSwitcher(
            duration: still ? Duration.zero : KdTokens.medium,
            child: CustomPaint(
              key: ValueKey(widget.shape),
              size: Size(width * (1 + 0.2 * near), kAppIslandBarHeight + near),
              painter: _BarPainter(widget.shape, widget.color, 0.86 + 0.14 * near),
            ),
          ),
        ),
      ),
    );
  }
}

class _BarPainter extends CustomPainter {
  const _BarPainter(this.shape, this.color, this.opacity);

  final AppIslandBarShape shape;
  final Color color;
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color.withValues(alpha: opacity);
    void part(double from, double to, [double light = 1]) => canvas.drawRRect(
      RRect.fromLTRBR(from, 0, to, size.height, Radius.circular(size.height / 2)),
      light == 1 ? paint : (Paint()..color = color.withValues(alpha: opacity * light)),
    );
    final width = size.width;
    switch (shape) {
      case AppIslandBarShape.full || AppIslandBarShape.short || AppIslandBarShape.brief:
        part(0, width);
      case AppIslandBarShape.paused:
        final half = (width - 5) / 2;
        part(0, half);
        part(width - half, width);
      case AppIslandBarShape.weak:
        final third = (width - 2 * 3) / 3;
        part(0, third);
        part(third + 3, 2 * third + 3, 0.42);
        part(2 * third + 6, width, 0.42);
      case AppIslandBarShape.hollow:
        const line = 1.25;
        canvas.drawRRect(
          RRect.fromLTRBR(
            0,
            0,
            width,
            size.height,
            Radius.circular(size.height / 2),
          ).deflate(line / 2),
          paint
            ..style = PaintingStyle.stroke
            ..strokeWidth = line,
        );
      case AppIslandBarShape.broken:
        final end = width * 0.3;
        part(0, end);
        part(width - end, width);
      case AppIslandBarShape.busy:
        paint.shader = ui.Gradient.linear(
          Offset.zero,
          Offset(width, 0),
          [
            for (final light in const [0.0, 0.5, 1.0, 0.5, 0.0])
              color.withValues(alpha: opacity * light),
          ],
          const [0, 0.22, 0.5, 0.78, 1],
        );
        part(0, width);
    }
  }

  @override
  bool shouldRepaint(_BarPainter old) =>
      old.shape != shape || old.color != color || old.opacity != opacity;
}
