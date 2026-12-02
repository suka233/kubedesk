import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Dims everything outside [hole], draws corner brackets around it and, while
/// [scan] is given, a line sweeping through it.
class ViewfinderPainter extends CustomPainter {
  ViewfinderPainter({required this.hole, this.scan}) : super(repaint: scan);

  final Rect hole;

  /// 0..1 position of the sweeping line; null draws none.
  final Animation<double>? scan;

  static const double radius = 24;
  static const double _bracket = 30;
  static const double _stroke = 4;

  @override
  void paint(Canvas canvas, Size size) {
    final frame = RRect.fromRectAndRadius(hole, const Radius.circular(radius));
    final dim = Path.combine(
      PathOperation.difference,
      Path()..addRect(Offset.zero & size),
      Path()..addRRect(frame),
    );
    canvas.drawPath(dim, Paint()..color = const Color(0x8C000000));

    final brackets = Paint()
      ..color = const Color(0xF2FFFFFF)
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..strokeCap = StrokeCap.round;
    const r = Radius.circular(radius);
    final l = hole.left;
    final t = hole.top;
    final rt = hole.right;
    final b = hole.bottom;
    final path = Path()
      ..moveTo(l, t + _bracket + radius)
      ..lineTo(l, t + radius)
      ..arcToPoint(Offset(l + radius, t), radius: r)
      ..lineTo(l + _bracket + radius, t)
      ..moveTo(rt - _bracket - radius, t)
      ..lineTo(rt - radius, t)
      ..arcToPoint(Offset(rt, t + radius), radius: r)
      ..lineTo(rt, t + _bracket + radius)
      ..moveTo(rt, b - _bracket - radius)
      ..lineTo(rt, b - radius)
      ..arcToPoint(Offset(rt - radius, b), radius: r)
      ..lineTo(rt - _bracket - radius, b)
      ..moveTo(l + _bracket + radius, b)
      ..lineTo(l + radius, b)
      ..arcToPoint(Offset(l, b - radius), radius: r)
      ..lineTo(l, b - _bracket - radius);
    canvas.drawPath(path, brackets);

    final anim = scan;
    if (anim != null) {
      final travel = hole.height - 2 * radius;
      final y = hole.top + radius + travel * Curves.easeInOut.transform(anim.value);
      final from = Offset(hole.left + 18, y);
      final to = Offset(hole.right - 18, y);
      final line = Paint()
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round
        ..shader = const LinearGradient(
          colors: [Color(0x00FFFFFF), Color(0xE6FFFFFF), Color(0x00FFFFFF)],
        ).createShader(Rect.fromPoints(from, to));
      canvas.drawLine(from, to, line);
    }
  }

  @override
  bool shouldRepaint(ViewfinderPainter old) => old.hole != hole || old.scan != scan;
}

/// Largest square viewfinder that fits between the top controls and the hint
/// and button below it.
Rect viewfinderRect(Size size, EdgeInsets padding) {
  const topBar = 64.0;
  const bottomControls = 16 + 48 + 16.0;
  const hintSlot = 56.0;
  final top = padding.top + topBar;
  final bottom = size.height - padding.bottom - bottomControls;
  final availableHeight = math.max(0.0, bottom - top - hintSlot);
  final availableWidth = math.max(0.0, size.width - 64);
  final side = math.max(120.0, math.min(math.min(availableWidth, availableHeight), 300.0));
  return Rect.fromCenter(
    center: Offset(size.width / 2, top + availableHeight / 2),
    width: side,
    height: side,
  );
}
