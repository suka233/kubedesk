import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'scroll_bar_controller.dart';

/// Width of the scroll bar, which lies along the right edge of the screen.
const double kScrollBarWidth = 24;

/// Height of the area of each arrow that takes a touch.
const double kScrollArrowHeight = 44;

/// The scroll bar at the right edge of the screen: drag it up and down to
/// scroll the other computer (sideways to scroll sideways), tap an arrow at
/// either end for a few lines, hold it to keep scrolling. It stays where it is
/// when the picture is moved or zoomed, and scrolls the window the cursor is
/// over.
///
/// At rest it is a thin line; a touch widens and lights it. It fills the height
/// it is given and hides itself when that is too little to use.
class RemoteScrollBar extends StatelessWidget {
  const RemoteScrollBar({super.key, required this.controller});

  final ScrollBarController controller;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxHeight < 2 * kScrollArrowHeight + kScrollBarWidth * 2) {
          return const SizedBox.shrink();
        }
        return SizedBox(
          width: kScrollBarWidth,
          height: constraints.maxHeight,
          child: Column(
            children: [
              _Arrow(
                key: const ValueKey('scroll-arrow-up'),
                controller: controller,
                arrow: ScrollArrow.up,
                label: l.sessionScrollUp,
              ),
              Expanded(
                child: _Track(controller: controller, label: l.sessionScrollBar),
              ),
              _Arrow(
                key: const ValueKey('scroll-arrow-down'),
                controller: controller,
                arrow: ScrollArrow.down,
                label: l.sessionScrollDown,
              ),
            ],
          ),
        );
      },
    );
  }
}

/// The two-tone look of the bar: a pale stroke with a dark edge shows on a
/// white page and on a dark one alike.
const Color _kStroke = Color(0xE6FFFFFF);
const Color _kEdge = Color(0x66000000);

class _Arrow extends StatefulWidget {
  const _Arrow({super.key, required this.controller, required this.arrow, required this.label});

  final ScrollBarController controller;
  final ScrollArrow arrow;
  final String label;

  @override
  State<_Arrow> createState() => _ArrowState();
}

class _ArrowState extends State<_Arrow> {
  int? _pointer;

  bool get _pressed => _pointer != null;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final up = widget.arrow == ScrollArrow.up;
    final calm = MediaQuery.disableAnimationsOf(context);
    return Semantics(
      container: true,
      button: true,
      label: widget.label,
      excludeSemantics: true,
      onTap: () => widget.controller.tap(widget.arrow),
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) {
          if (_pointer != null) return;
          setState(() => _pointer = e.pointer);
          widget.controller.arrowDown(widget.arrow);
        },
        onPointerUp: (e) {
          if (e.pointer != _pointer) return;
          setState(() => _pointer = null);
          widget.controller.arrowUp();
        },
        onPointerCancel: (e) {
          if (e.pointer != _pointer) return;
          setState(() => _pointer = null);
          widget.controller.arrowCancel();
        },
        child: SizedBox(
          height: kScrollArrowHeight,
          width: kScrollBarWidth,
          child: Center(
            child: AnimatedContainer(
              duration: calm ? Duration.zero : const Duration(milliseconds: 100),
              width: kScrollBarWidth,
              height: kScrollBarWidth,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: _pressed ? t.accent.withValues(alpha: 0.32) : Colors.transparent,
                border: Border.all(
                  color: _pressed ? t.accent.withValues(alpha: 0.8) : Colors.transparent,
                  width: 1.5,
                ),
              ),
              child: Icon(
                up ? Icons.keyboard_arrow_up_rounded : Icons.keyboard_arrow_down_rounded,
                size: 22,
                color: _pressed ? t.accent : _kStroke,
                shadows: const [Shadow(color: _kEdge, blurRadius: 3)],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Track extends StatefulWidget {
  const _Track({required this.controller, required this.label});

  final ScrollBarController controller;
  final String label;

  @override
  State<_Track> createState() => _TrackState();
}

class _TrackState extends State<_Track> {
  int? _pointer;

  /// Where the finger is along the bar, for the handle that follows it.
  double _at = 0;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final calm = MediaQuery.disableAnimationsOf(context);
    final touched = _pointer != null;
    return Semantics(
      container: true,
      label: widget.label,
      excludeSemantics: true,
      onScrollUp: () => widget.controller.tap(ScrollArrow.up),
      onScrollDown: () => widget.controller.tap(ScrollArrow.down),
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) {
          if (_pointer != null) return;
          setState(() {
            _pointer = e.pointer;
            _at = e.localPosition.dy;
          });
          widget.controller.dragStart(e.localPosition, e.timeStamp);
        },
        onPointerMove: (e) {
          if (e.pointer != _pointer) return;
          setState(() => _at = e.localPosition.dy);
          widget.controller.dragMove(e.localPosition, e.timeStamp);
        },
        onPointerUp: (e) {
          if (e.pointer != _pointer) return;
          setState(() => _pointer = null);
          widget.controller.dragEnd(e.timeStamp);
        },
        onPointerCancel: (e) {
          if (e.pointer != _pointer) return;
          setState(() => _pointer = null);
          widget.controller.dragCancel();
        },
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(begin: 0, end: touched ? 1 : 0),
          duration: calm ? Duration.zero : const Duration(milliseconds: 140),
          curve: Curves.easeOut,
          builder: (context, lit, _) => CustomPaint(
            key: const ValueKey('scroll-track'),
            painter: _TrackPainter(lit: lit, at: _at, accent: t.accent, onAccent: t.onAccent),
            size: Size.infinite,
          ),
        ),
      ),
    );
  }
}

class _TrackPainter extends CustomPainter {
  const _TrackPainter({
    required this.lit,
    required this.at,
    required this.accent,
    required this.onAccent,
  });

  /// 0 at rest, 1 while touched.
  final double lit;
  final double at;
  final Color accent;
  final Color onAccent;

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width / 2;
    // The resting line is thin; touched, the whole width lights up.
    final bodyWidth = 3 + (size.width - 3) * lit;
    final body = RRect.fromRectAndRadius(
      Rect.fromCenter(
        center: Offset(cx, size.height / 2),
        width: bodyWidth,
        height: size.height,
      ),
      Radius.circular(bodyWidth / 2),
    );
    if (lit < 1) {
      // The dark edge, then the pale stroke.
      canvas
        ..drawRRect(
          body.inflate(1),
          Paint()..color = _kEdge.withValues(alpha: _kEdge.a * (1 - lit)),
        )
        ..drawRRect(body, Paint()..color = Color.lerp(_kStroke, accent, lit)!);
    }
    if (lit > 0) {
      canvas
        ..drawRRect(body, Paint()..color = accent.withValues(alpha: 0.26 * lit))
        ..drawRRect(
          body.deflate(0.75),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = accent.withValues(alpha: 0.85 * lit),
        );
      // The handle follows the finger.
      const handle = 44.0;
      final y = at.clamp(handle / 2, size.height - handle / 2).toDouble();
      final pill = RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(cx, y), width: size.width - 6, height: handle),
        Radius.circular((size.width - 6) / 2),
      );
      canvas.drawRRect(pill, Paint()..color = accent.withValues(alpha: 0.95 * lit));
      final grip = Paint()
        ..color = onAccent.withValues(alpha: 0.9 * lit)
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round;
      for (final dy in const [-5.0, 0.0, 5.0]) {
        canvas.drawLine(Offset(cx - 5, y + dy), Offset(cx + 5, y + dy), grip);
      }
    }
  }

  @override
  bool shouldRepaint(_TrackPainter old) =>
      old.lit != lit || old.at != at || old.accent != accent || old.onAccent != onAccent;
}
