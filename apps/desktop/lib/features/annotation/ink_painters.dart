import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../session/video_geometry.dart';
import 'ink.dart';

/// The marks of a [InkBoard] over the picture of the display [displayId].
///
/// Marks that are done and the one being drawn are separate layers, so that a
/// stroke that grows with every sample does not repaint the hundreds before it.
/// A mark that fades keeps the finished layer ticking until it is gone.
class InkLayer extends StatefulWidget {
  const InkLayer({super.key, required this.board, required this.layout, required this.displayId});

  final InkSource board;
  final VideoLayout layout;
  final int? displayId;

  @override
  State<InkLayer> createState() => _InkLayerState();
}

class _InkLayerState extends State<InkLayer> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker((_) => widget.board.advance());

  @override
  void initState() {
    super.initState();
    widget.board.settledChanges.addListener(_sync);
    _sync();
  }

  @override
  void didUpdateWidget(InkLayer old) {
    super.didUpdateWidget(old);
    if (old.board != widget.board) {
      old.board.settledChanges.removeListener(_sync);
      widget.board.settledChanges.addListener(_sync);
    }
    _sync();
  }

  @override
  void dispose() {
    widget.board.settledChanges.removeListener(_sync);
    _ticker.dispose();
    super.dispose();
  }

  /// Runs the clock only while a mark is waiting to fade or fading.
  void _sync() {
    final fading = widget.board.fading;
    if (fading && !_ticker.isActive) {
      _ticker.start();
    } else if (!fading && _ticker.isActive) {
      _ticker.stop();
    }
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: CustomPaint(
            painter: InkPainter(
              board: widget.board,
              layout: widget.layout,
              displayId: widget.displayId,
              live: false,
            ),
          ),
        ),
        RepaintBoundary(
          child: CustomPaint(
            painter: InkPainter(
              board: widget.board,
              layout: widget.layout,
              displayId: widget.displayId,
              live: true,
            ),
          ),
        ),
      ],
    ),
  );
}

/// Paints marks in remote pixels, scaled onto the picture, the way the other
/// computer paints them: round ends, curves through the samples of a pen, a
/// highlighter that lets what is under it show through.
class InkPainter extends CustomPainter {
  InkPainter({
    required this.board,
    required this.layout,
    required this.displayId,
    required this.live,
  }) : super(repaint: live ? board.liveChanges : board.settledChanges);

  final InkSource board;
  final VideoLayout layout;
  final int? displayId;

  /// Paints the stroke being drawn instead of the finished ones.
  final bool live;

  @override
  void paint(Canvas canvas, Size size) {
    if (layout.picture.isEmpty) return;
    final strokes = live ? board.lives : board.settled;
    if (strokes.isEmpty) return;
    canvas
      ..save()
      ..clipRect(layout.picture)
      ..translate(layout.picture.left, layout.picture.top)
      ..scale(layout.scaleX, layout.scaleY);
    for (final stroke in strokes) {
      if (stroke.display.id != displayId) continue;
      final opacity = board.opacityOf(stroke);
      if (opacity > 0) paintStroke(canvas, stroke, opacity);
    }
    canvas.restore();
  }

  /// Paints [stroke] with its start at the origin of the canvas' remote pixels.
  @visibleForTesting
  static void paintStroke(Canvas canvas, InkStroke stroke, double opacity) {
    final style = stroke.style;
    final alpha =
        (style.rgba & 0xFF) /
        255 *
        (style.tool == AnnotationTool.highlighter ? kHighlighterAlpha : 1) *
        opacity;
    final color = Color(0xFF000000 | (style.rgba >> 8)).withValues(alpha: alpha);
    final fill = Paint()..color = color;
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = style.widthPx
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final path = Path();
    for (final points in stroke.lines()) {
      final first = points.first;
      if (points.every((p) => p == first)) {
        canvas.drawCircle(first, style.widthPx / 2, fill);
        continue;
      }
      path.moveTo(first.dx, first.dy);
      if (stroke.style.tool == AnnotationTool.pen ||
          stroke.style.tool == AnnotationTool.highlighter) {
        for (var i = 1; i < points.length - 1; i++) {
          final mid = (points[i] + points[i + 1]) / 2;
          path.quadraticBezierTo(points[i].dx, points[i].dy, mid.dx, mid.dy);
        }
        path.lineTo(points.last.dx, points.last.dy);
      } else {
        for (final p in points.skip(1)) {
          path.lineTo(p.dx, p.dy);
        }
      }
    }
    canvas.drawPath(path, line);
  }

  @override
  bool shouldRepaint(InkPainter old) =>
      old.layout.picture != layout.picture ||
      old.layout.remote != layout.remote ||
      old.displayId != displayId ||
      old.board != board;
}

/// The pointer while annotating, drawn where the pointer is: a ring the size of
/// the mark it makes, in its colour, with the tool beside it. It stands in for
/// the system pointer, which is hidden over the picture.
class PenCursor extends StatelessWidget {
  const PenCursor({
    super.key,
    required this.position,
    required this.tool,
    required this.color,
    required this.diameter,
  });

  /// Where the pointer is over this widget, or null when it is not.
  final ValueListenable<Offset?> position;
  final AnnotationTool tool;
  final Color color;

  /// Width of the mark on screen, in logical pixels.
  final double diameter;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: CustomPaint(
        size: Size.infinite,
        painter: PenCursorPainter(position: position, tool: tool, color: color, diameter: diameter),
      ),
    ),
  );
}

class PenCursorPainter extends CustomPainter {
  PenCursorPainter({
    required this.position,
    required this.tool,
    required this.color,
    required this.diameter,
  }) : super(repaint: position);

  final ValueListenable<Offset?> position;
  final AnnotationTool tool;
  final Color color;
  final double diameter;

  /// A light and a dark line one over the other, so that it shows on any picture.
  static void _outline(Canvas canvas, void Function(Paint paint) draw, {double light = 3}) {
    Paint line(Color color, double width) => Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    draw(line(const Color(0xE6FFFFFF), light));
    draw(line(const Color(0xCC14171C), 1.25));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final at = position.value;
    if (at == null) return;
    canvas
      ..save()
      ..translate(at.dx, at.dy);
    final radius = math.max(diameter / 2, 3.0);
    switch (tool) {
      case AnnotationTool.eraser:
        final box = RRect.fromRectAndRadius(
          Rect.fromCircle(center: Offset.zero, radius: radius),
          const Radius.circular(3),
        );
        _outline(canvas, (paint) => canvas.drawRRect(box, paint));
      case AnnotationTool.arrow || AnnotationTool.rectangle:
        const arm = 9.0;
        _outline(canvas, (paint) {
          canvas
            ..drawLine(const Offset(-arm, 0), const Offset(arm, 0), paint)
            ..drawLine(const Offset(0, -arm), const Offset(0, arm), paint);
        });
      case AnnotationTool.pen || AnnotationTool.highlighter:
        _outline(canvas, (paint) => canvas.drawCircle(Offset.zero, radius, paint));
    }
    // The tool itself, pointing at the spot from the upper right.
    canvas
      ..translate(radius * 0.7, -radius * 0.7)
      ..rotate(-math.pi / 4);
    if (tool == AnnotationTool.eraser) {
      _eraserBody(canvas);
    } else {
      _markerBody(canvas, chisel: tool == AnnotationTool.highlighter);
    }
    canvas.restore();
  }

  /// A marker along the x axis, its tip at the origin.
  void _markerBody(Canvas canvas, {required bool chisel}) {
    final half = chisel ? 5.0 : 3.5;
    final nib = Path()
      ..moveTo(chisel ? 2 : 0, chisel ? -half : 0)
      ..lineTo(9, -half)
      ..lineTo(9, half)
      ..lineTo(chisel ? 2 : 0, chisel ? half : 0)
      ..close();
    final body = RRect.fromRectAndRadius(
      Rect.fromLTRB(9, -half, 27, half),
      const Radius.circular(2),
    );
    canvas.drawRRect(body, Paint()..color = const Color(0xFF2B2F36));
    _outline(canvas, (paint) => canvas.drawRRect(body, paint), light: 1.5);
    canvas.drawPath(nib, Paint()..color = color);
    _outline(canvas, (paint) => canvas.drawPath(nib, paint), light: 1.5);
  }

  void _eraserBody(Canvas canvas) {
    final body = RRect.fromRectAndRadius(
      const Rect.fromLTRB(2, -6, 20, 6),
      const Radius.circular(3),
    );
    canvas.drawRRect(body, Paint()..color = const Color(0xFFF2B8C0));
    _outline(canvas, (paint) => canvas.drawRRect(body, paint), light: 1.5);
  }

  @override
  bool shouldRepaint(PenCursorPainter old) =>
      old.tool != tool || old.color != color || old.diameter != diameter;
}
