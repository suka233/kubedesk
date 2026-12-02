import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';

import 'collab_paint.dart';
import 'collab_palette.dart';
import 'session_ink.dart';

/// The thinnest a stroke is drawn, in screen pixels: on a phone the whole desktop is a fifth
/// of its size, and a pen of three pixels there would be a hair.
const double kInkMinWidth = 2;

/// A highlighter keeps this much of the colour it was given.
const double _highlighterAlpha = 96 / 255;

/// A colour given as 0xRRGGBBAA.
Color inkColor(int rgba) =>
    Color.fromARGB(rgba & 0xff, (rgba >> 24) & 0xff, (rgba >> 16) & 0xff, (rgba >> 8) & 0xff);

/// The colour a stroke is drawn in (not counting its fade).
Color strokeColor(AnnotationStyle style) {
  final base = inkColor(style.rgba);
  return style.tool == AnnotationTool.highlighter
      ? base.withValues(alpha: base.a * _highlighterAlpha)
      : base;
}

class _Built {
  _Built(this.count, this.span, this.path);

  final int count;
  final Size span;
  final Path path;
}

final Expando<_Built> _built = Expando<_Built>('ink paths');

/// The outline of a pen or highlighter stroke in display pixels: straight through two points,
/// otherwise curves through the midpoints of the samples, so that corners come out round.
Path smoothPath(List<Offset> points) {
  final path = Path()..moveTo(points.first.dx, points.first.dy);
  if (points.length == 2) {
    path.lineTo(points[1].dx, points[1].dy);
  } else {
    for (var i = 1; i < points.length - 1; i++) {
      final mid = (points[i] + points[i + 1]) / 2;
      path.quadraticBezierTo(points[i].dx, points[i].dy, mid.dx, mid.dy);
    }
    path.lineTo(points.last.dx, points.last.dy);
  }
  return path;
}

/// An arrow from [from] to [to]: the shaft and two wings of the same length at the tip, 30
/// degrees off the shaft. The wings shrink on a short arrow.
Path arrowPath(Offset from, Offset to, double widthPx) {
  final back = (from - to);
  final wing = math.min(math.max(widthPx * 4, 12.0), back.distance * 0.55);
  final direction = back.direction;
  const spread = math.pi / 6;
  return Path()
    ..moveTo(from.dx, from.dy)
    ..lineTo(to.dx, to.dy)
    ..moveTo(to.dx, to.dy)
    ..lineTo(
      to.dx + wing * math.cos(direction + spread),
      to.dy + wing * math.sin(direction + spread),
    )
    ..moveTo(to.dx, to.dy)
    ..lineTo(
      to.dx + wing * math.cos(direction - spread),
      to.dy + wing * math.sin(direction - spread),
    );
}

/// The path of [stroke] in the pixels of a display of [span] (the size minus one: a fraction of
/// 1 is the last pixel), or null where it is a dot. It is built again only when the stroke has
/// grown or the display changed.
Path? strokePath(InkStroke stroke, Size span) {
  final count = stroke.points.length;
  if (count < 2) return null;
  final cached = _built[stroke];
  if (cached != null && cached.count == count && cached.span == span) return cached.path;
  final points = [for (final p in stroke.points) Offset(p.x * span.width, p.y * span.height)];
  final Path path;
  switch (stroke.style.tool) {
    case AnnotationTool.arrow:
      path = arrowPath(points.first, points.last, stroke.style.widthPx);
    case AnnotationTool.rectangle:
      path = Path()..addRect(Rect.fromPoints(points.first, points.last));
    case _:
      path = smoothPath(points);
  }
  _built[stroke] = _Built(count, span, path);
  return path;
}

/// Draws the ink of [ink] that belongs to the display on screen, with the picture at [rect]
/// (view space) and the display of [remote] pixels, and, when [labels] is set, the names of
/// those who are drawing at the tips of their pens. The strokes move and scale with the
/// picture; the names keep their size.
class InkPainter extends CustomPainter {
  InkPainter({
    required this.ink,
    required this.rect,
    required this.remote,
    required this.display,
    required Listenable repaint,
    this.labels,
  }) : super(repaint: Listenable.merge([ink, repaint]));

  final SessionInk ink;

  /// Where the picture lies in the space the painter draws in.
  final Rect Function() rect;

  /// Size of the display the picture shows, in its pixels; empty while that is not settled.
  final Size Function() remote;

  /// The display on screen; null while that is not known (nothing is drawn then: where the
  /// ink goes depends on it).
  final int? Function() display;

  /// How names are drawn; null for a painter that only draws strokes (the magnifier).
  final InkLabels? labels;

  @override
  void paint(Canvas canvas, Size size) {
    final shown = display();
    final picture = rect();
    final pixels = remote();
    if (shown == null || picture.isEmpty || pixels.isEmpty) return;
    final scale = picture.width / pixels.width;
    final span = Size(math.max(pixels.width - 1, 0), math.max(pixels.height - 1, 0));
    final now = ink.now;
    final reduced = ink.reducedMotion;
    final alphas = <InkStroke, double>{};
    for (final stroke in ink.strokes) {
      if (stroke.displayId != shown) continue;
      final alpha = stroke.alphaAt(now, reduced: reduced);
      if (alpha > 0) alphas[stroke] = alpha;
    }

    if (alphas.isNotEmpty) {
      canvas
        ..save()
        ..translate(picture.left, picture.top)
        ..scale(scale);
      alphas.forEach(
        (stroke, alpha) =>
            _paintStroke(canvas, stroke, span, alpha, minWidth: kInkMinWidth / scale),
      );
      canvas.restore();
    }

    final labels = this.labels;
    if (labels == null) return;
    for (final author in ink.authors) {
      final stroke = ink.strokeOf(author);
      if (stroke == null || stroke.displayId != shown || stroke.points.isEmpty) continue;
      final alpha = author.alphaAt(now, reduced: reduced);
      if (alpha <= 0) continue;
      final tip = stroke.points.last;
      final at = Offset(
        picture.left + tip.x * span.width * scale,
        picture.top + tip.y * span.height * scale,
      );
      labels.paint(canvas, size, author.participantId, at, alpha);
    }
  }

  void _paintStroke(
    Canvas canvas,
    InkStroke stroke,
    Size span,
    double alpha, {
    required double minWidth,
  }) {
    final style = stroke.style;
    final color = strokeColor(style);
    final width = math.max(style.widthPx, minWidth);
    final paint = Paint()
      ..color = color.withValues(alpha: color.a * alpha)
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    final path = strokePath(stroke, span);
    if (path != null) {
      canvas.drawPath(path, paint);
      return;
    }
    // One sample: a dot as wide as the pen.
    final p = stroke.points.first;
    canvas.drawCircle(
      Offset(p.x * span.width, p.y * span.height),
      width / 2,
      paint..style = PaintingStyle.fill,
    );
  }

  @override
  bool shouldRepaint(InkPainter old) => old.ink != ink || old.labels != labels;
}

/// Draws the name of whoever is drawing next to the tip of their pen.
class InkLabels {
  const InkLabels({
    required this.tags,
    required this.brightness,
    required this.personOf,
    required this.nameOf,
  });

  final TagPainter tags;
  final Brightness brightness;

  /// The person behind a participant ID, or null for somebody who is gone.
  final CollaborationParticipant? Function(int id) personOf;
  final String Function(CollaborationParticipant person) nameOf;

  /// How far the tag sits from the tip, right and below by default.
  static const Offset gap = Offset(12, 14);

  /// The room kept to the edge of the view.
  static const double edge = 6;

  /// Where the tag of [width] goes for a pen tip at [tip] on a view of [size]: right and below
  /// the tip; near the right or bottom edge on the other side of it; and in any case inside the
  /// view.
  static Rect place(Offset tip, Size size, double width) {
    final height = TagPainter.height;
    var x = tip.dx + gap.dx;
    var y = tip.dy + gap.dy;
    if (x + width > size.width - edge) x = tip.dx - gap.dx - width;
    if (y + height > size.height - edge) y = tip.dy - gap.dy - height;
    x = x.clamp(edge, math.max(edge, size.width - width - edge));
    y = y.clamp(edge, math.max(edge, size.height - height - edge));
    return Rect.fromLTWH(x, y, width, height);
  }

  void paint(Canvas canvas, Size size, int participantId, Offset tip, double alpha) {
    final person = personOf(participantId);
    if (person == null) return;
    // A tip that is off the screen has nothing to name.
    if (!(Offset.zero & size).inflate(24).contains(tip)) return;
    final text = nameOf(person);
    final at = place(tip, size, tags.widthOf(text)).topLeft;
    final look = ParticipantLook.of(person, brightness);
    tags.paint(canvas, text, at, fill: look.fill, on: look.on, alpha: alpha);
  }
}
