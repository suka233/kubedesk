import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import 'touch_engine.dart';

/// Shows the clicks of the direct mode where the finger made them: a ring that
/// opens and fades at a tap, two of them at a double tap, a wider one in the
/// accent colour at a long press or a right click. It is light and brief, takes
/// no touches, and with animations switched off is a dot that only fades.
class TouchEchoLayer extends StatefulWidget {
  const TouchEchoLayer({super.key, required this.engine});

  final TouchEngine engine;

  @override
  State<TouchEchoLayer> createState() => _TouchEchoLayerState();
}

class _TouchEchoLayerState extends State<TouchEchoLayer> {
  /// Few can be alive at once: every tap lives a third of a second.
  static const int _most = 4;

  final List<TouchEcho> _live = [];

  @override
  void initState() {
    super.initState();
    widget.engine.echo.addListener(_onEcho);
  }

  @override
  void didUpdateWidget(TouchEchoLayer old) {
    super.didUpdateWidget(old);
    if (old.engine == widget.engine) return;
    old.engine.echo.removeListener(_onEcho);
    widget.engine.echo.addListener(_onEcho);
  }

  @override
  void dispose() {
    widget.engine.echo.removeListener(_onEcho);
    super.dispose();
  }

  void _onEcho() {
    final echo = widget.engine.echo.value;
    if (echo == null) return;
    setState(() {
      _live.add(echo);
      if (_live.length > _most) _live.removeAt(0);
    });
  }

  void _done(TouchEcho echo) {
    if (mounted) setState(() => _live.remove(echo));
  }

  @override
  Widget build(BuildContext context) {
    if (_live.isEmpty) return const SizedBox.shrink();
    final t = context.kd;
    final calm = MediaQuery.disableAnimationsOf(context);
    return IgnorePointer(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (final echo in _live)
            Positioned(
              key: ValueKey('touch-echo-${echo.id}'),
              left: echo.at.dx - _extent / 2,
              top: echo.at.dy - _extent / 2,
              width: _extent,
              height: _extent,
              child: TweenAnimationBuilder<double>(
                key: ValueKey('touch-echo-${echo.kind.name}'),
                tween: Tween(begin: 0, end: 1),
                duration: _length(echo.kind, calm),
                onEnd: () => _done(echo),
                builder: (context, progress, _) => CustomPaint(
                  painter: _EchoPainter(
                    kind: echo.kind,
                    progress: progress,
                    accent: t.accent,
                    calm: calm,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Width of the box one echo is drawn in; the biggest ring fits.
const double _extent = 104;

Duration _length(TouchEchoKind kind, bool calm) {
  if (calm) return const Duration(milliseconds: 220);
  return switch (kind) {
    TouchEchoKind.tap => const Duration(milliseconds: 320),
    TouchEchoKind.doubleTap => const Duration(milliseconds: 440),
    TouchEchoKind.longPress || TouchEchoKind.rightClick => const Duration(milliseconds: 520),
  };
}

/// A pale ring with a dark edge shows on a white page and on a dark one alike
/// (the picture is the other computer's, in any colours).
const Color _kPale = Color(0xF2FFFFFF);
const Color _kEdge = Color(0x66000000);

class _EchoPainter extends CustomPainter {
  const _EchoPainter({
    required this.kind,
    required this.progress,
    required this.accent,
    required this.calm,
  });

  final TouchEchoKind kind;
  final double progress;
  final Color accent;
  final bool calm;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero);
    final strong = kind == TouchEchoKind.longPress || kind == TouchEchoKind.rightClick;
    final colour = strong ? accent : _kPale;
    // Opens quickly and slows down; the light goes out towards the end.
    final open = calm ? 1.0 : Curves.easeOutCubic.transform(progress);
    final fade = 1 - Curves.easeIn.transform(progress);
    final (from, to) = switch (kind) {
      TouchEchoKind.tap => (10.0, 26.0),
      TouchEchoKind.doubleTap => (10.0, 28.0),
      _ => (16.0, 46.0),
    };
    final radius = calm ? from + (to - from) / 2 : from + (to - from) * open;

    void ring(double r, double alpha, {double width = 2}) {
      if (alpha <= 0) return;
      final edge = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width + 1.6
        ..color = _kEdge.withValues(alpha: _kEdge.a * alpha);
      final line = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..color = colour.withValues(alpha: colour.a * alpha);
      canvas
        ..drawCircle(centre, r, edge)
        ..drawCircle(centre, r, line);
    }

    canvas.drawCircle(
      centre,
      radius,
      Paint()..color = colour.withValues(alpha: (strong ? 0.26 : 0.2) * fade),
    );
    ring(radius, fade);
    if (kind == TouchEchoKind.doubleTap && !calm) {
      // The second ring follows the first, a little behind and a little wider.
      final later = ((progress - 0.18) / 0.82).clamp(0.0, 1.0);
      final r = 10 + 24 * Curves.easeOutCubic.transform(later);
      ring(r, (1 - Curves.easeIn.transform(later)) * (later > 0 ? 1 : 0), width: 1.6);
    }
  }

  @override
  bool shouldRepaint(_EchoPainter old) =>
      old.progress != progress || old.kind != kind || old.accent != accent || old.calm != calm;
}
