import 'dart:math' as math;

import 'package:flutter/material.dart';

/// The arrow of a pointer, tip at the origin, in a box of about 12 x 19.5.
Path pointerArrowPath() => Path()
  ..moveTo(0, 0)
  ..lineTo(0, 17)
  ..lineTo(4.2, 13.2)
  ..lineTo(7, 19.5)
  ..lineTo(9.6, 18.4)
  ..lineTo(6.8, 12.2)
  ..lineTo(12, 12.2)
  ..close();

/// Draws a pointer in [fill], its tip at [at]. The edge is white with a thin
/// dark line outside it, so that the arrow can be told from whatever is under it.
void paintPointerArrow(
  Canvas canvas,
  Offset at,
  Color fill, {
  double scale = 1.25,
  double opacity = 1,
}) {
  final path = pointerArrowPath();
  canvas
    ..save()
    ..translate(at.dx, at.dy)
    ..scale(scale);
  final edge = Paint()
    ..style = PaintingStyle.stroke
    ..strokeJoin = StrokeJoin.round
    ..isAntiAlias = true;
  canvas
    ..drawPath(
      path.shift(const Offset(0.6, 1.0)),
      Paint()
        ..color = Colors.black.withValues(alpha: 0.28 * opacity)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.6),
    )
    ..drawPath(
      path,
      edge
        ..strokeWidth = 3.2
        ..color = const Color(0xFFFFFFFF).withValues(alpha: opacity),
    )
    ..drawPath(path, Paint()..color = fill.withValues(alpha: opacity))
    ..restore();
}

/// A small pill with text, the name tag of a pointer. Returns its rectangle.
class TagPainter {
  TagPainter([this.base = const TextStyle()]);

  /// The text style the letters start from (the font of the app).
  final TextStyle base;

  final Map<String, TextPainter> _cache = {};

  static const double _height = 20;
  static const double _padX = 7;

  TextPainter _text(String text, Color color, double size) {
    final key = '$text|${color.toARGB32()}|$size';
    return _cache[key] ??= TextPainter(
      text: TextSpan(
        text: text,
        style: base.copyWith(
          color: color,
          fontSize: size,
          fontWeight: FontWeight.w600,
          height: 1.1,
          // The tag sits over a picture: a touch of tracking keeps small letters apart.
          letterSpacing: 0.1,
        ),
      ),
      maxLines: 1,
      ellipsis: '…',
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: 132);
  }

  /// Draws the tag with its top-left corner at [at]; [alpha] fades all of it.
  Rect paint(
    Canvas canvas,
    String text,
    Offset at, {
    required Color fill,
    required Color on,
    double alpha = 1,
    double fontSize = 11.5,
  }) {
    final tp = _text(text, on, fontSize);
    final rect = Rect.fromLTWH(at.dx, at.dy, tp.width + _padX * 2, _height);
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(_height / 2));
    canvas
      ..drawRRect(
        rrect.shift(const Offset(0, 1)),
        Paint()
          ..color = Colors.black.withValues(alpha: 0.30 * alpha)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
      )
      ..drawRRect(rrect, Paint()..color = fill.withValues(alpha: alpha))
      ..drawRRect(
        rrect,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = const Color(0xFFFFFFFF).withValues(alpha: 0.55 * alpha),
      );
    if (alpha < 1) {
      // Text cannot be given an opacity directly: draw it into a layer.
      canvas.saveLayer(rect, Paint()..color = Color.fromRGBO(0, 0, 0, alpha));
      tp.paint(canvas, Offset(rect.left + _padX, rect.top + (_height - tp.height) / 2));
      canvas.restore();
    } else {
      tp.paint(canvas, Offset(rect.left + _padX, rect.top + (_height - tp.height) / 2));
    }
    return rect;
  }

  /// The width a tag with [text] takes.
  double widthOf(String text, {double fontSize = 11.5}) =>
      _text(text, const Color(0xFF000000), fontSize).width + _padX * 2;

  static double get height => _height;
}

/// A pointer drawn as a widget (for the badge on an avatar).
class PointerGlyph extends StatelessWidget {
  const PointerGlyph({super.key, required this.color, this.size = 14});

  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CustomPaint(painter: _GlyphPainter(color)),
  );
}

class _GlyphPainter extends CustomPainter {
  const _GlyphPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // The arrow is about 12 x 19.5; fit it into the box, tip near the top left.
    final s = math.min(size.width / 13, size.height / 20.5);
    final at = Offset((size.width - 12 * s) / 2 + 0.5 * s, (size.height - 19.5 * s) / 2 + 0.5 * s);
    paintPointerArrow(canvas, at, color, scale: s);
  }

  @override
  bool shouldRepaint(_GlyphPainter old) => old.color != color;
}
