import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

/// What the stage shows.
enum PermissionGuideStageMode {
  /// A copy of the app icon is dragged into the list in System Settings.
  drag,

  /// The row of the app is found and its switch is turned on.
  toggle,
}

/// A small looping picture of what to do in System Settings, drawn in the
/// colours of the app so that it follows the light and the dark theme.
///
/// In [PermissionGuideStageMode.drag] the real app icon is drawn natively over
/// [iconSlot], and a plain tile that stands for it is lifted off, carried into
/// a list and dropped. In [PermissionGuideStageMode.toggle] a copy of the row
/// is shown and its switch is turned on.
///
/// The loop runs only while the stage is on screen, and stays on the finished
/// picture when the system asks for reduced motion.
class PermissionGuideStage extends StatefulWidget {
  const PermissionGuideStage({
    super.key,
    required this.mode,
    this.label = '',
    this.iconSlot,
    this.progress,
  });

  final PermissionGuideStageMode mode;

  /// The name on the row to switch on ([PermissionGuideStageMode.toggle]).
  final String label;

  /// Placed where the app icon is drawn ([PermissionGuideStageMode.drag]).
  final Widget? iconSlot;

  /// Drives the picture instead of the stage's own clock, from 0 to 1 over one
  /// loop. Lets a test or a screenshot hold a single moment.
  final Animation<double>? progress;

  /// Side of the square the app icon is drawn in, in drag mode.
  static const double iconSize = 52;

  /// Offset of that square from the top left corner of the stage.
  static const Offset iconOrigin = Offset(8, 8);

  static double heightOf(PermissionGuideStageMode mode) => switch (mode) {
    PermissionGuideStageMode.drag => 68,
    PermissionGuideStageMode.toggle => 48,
  };

  @override
  State<PermissionGuideStage> createState() => _PermissionGuideStageState();
}

class _PermissionGuideStageState extends State<PermissionGuideStage>
    with SingleTickerProviderStateMixin {
  AnimationController? _clock;

  bool get _drag => widget.mode == PermissionGuideStageMode.drag;

  /// The moment of the loop that shows the finished picture.
  double get _rest => _drag ? _DragPainter.rest : _TogglePainter.rest;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncClock();
  }

  @override
  void didUpdateWidget(PermissionGuideStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncClock();
  }

  void _syncClock() {
    if (widget.progress != null) {
      _clock?.dispose();
      _clock = null;
      return;
    }
    final clock = _clock ??= AnimationController(vsync: this);
    clock.duration = Duration(milliseconds: _drag ? 3600 : 3000);
    if (MediaQuery.disableAnimationsOf(context)) {
      clock
        ..stop()
        ..value = _rest;
    } else if (!clock.isAnimating) {
      clock.repeat();
    }
  }

  @override
  void dispose() {
    _clock?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.kd;
    final progress = widget.progress ?? _clock!;
    final CustomPainter painter;
    if (_drag) {
      painter = _DragPainter(progress: progress, tokens: tokens);
    } else {
      painter = _TogglePainter(
        progress: progress,
        tokens: tokens,
        label: widget.label,
        style: Theme.of(context).textTheme.labelLarge!.copyWith(color: tokens.textPrimary),
        direction: Directionality.of(context),
      );
    }
    return SizedBox(
      height: PermissionGuideStage.heightOf(widget.mode),
      child: Stack(
        children: [
          Positioned.fill(
            child: ExcludeSemantics(
              child: RepaintBoundary(child: CustomPaint(painter: painter)),
            ),
          ),
          if (_drag && widget.iconSlot != null)
            Positioned(
              left: PermissionGuideStage.iconOrigin.dx,
              top: PermissionGuideStage.iconOrigin.dy,
              width: PermissionGuideStage.iconSize,
              height: PermissionGuideStage.iconSize,
              child: widget.iconSlot!,
            ),
        ],
      ),
    );
  }
}

/// Eased share of [p] between [from] and [to].
double _span(double p, double from, double to, [Curve curve = Curves.linear]) =>
    curve.transform(((p - from) / (to - from)).clamp(0.0, 1.0));

Offset _quad(Offset a, Offset control, Offset b, double u) {
  final v = 1 - u;
  return a * (v * v) + control * (2 * v * u) + b * (u * u);
}

void _dashedRRect(Canvas canvas, RRect rrect, Paint paint) {
  const dash = 4.0;
  const gap = 3.0;
  final path = Path()..addRRect(rrect);
  for (final metric in path.computeMetrics()) {
    for (var at = 0.0; at < metric.length; at += dash + gap) {
      canvas.drawPath(metric.extractPath(at, math.min(at + dash, metric.length)), paint);
    }
  }
}

/// The plain tile that stands for the app icon in the pictures.
void _paintTile(Canvas canvas, Offset center, double side, KdTokens t, {double opacity = 1}) {
  if (opacity <= 0 || side <= 0) return;
  final rect = Rect.fromCenter(center: center, width: side, height: side);
  final rrect = RRect.fromRectAndRadius(rect, Radius.circular(side * 0.24));
  canvas.drawRRect(rrect, Paint()..color = t.accentSoft.withValues(alpha: opacity));
  canvas.drawRRect(
    rrect.deflate(side >= 20 ? 0.75 : 0.5),
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = side >= 20 ? 1.5 : 1
      ..color = t.accent.withValues(alpha: opacity),
  );
  // A little window, so that the tile reads as an app.
  final glyph = RRect.fromRectAndRadius(
    Rect.fromCenter(center: center, width: side * 0.46, height: side * 0.36),
    Radius.circular(side * 0.07),
  );
  canvas.drawRRect(glyph, Paint()..color = t.accent.withValues(alpha: opacity * 0.9));
}

/// The pointer of the system, black with a white edge (swapped in the dark theme).
void _paintCursor(Canvas canvas, Offset tip, KdTokens t, {double opacity = 1, double scale = 1}) {
  if (opacity <= 0) return;
  final path = Path()
    ..moveTo(0, 0)
    ..lineTo(0, 15)
    ..lineTo(3.6, 11.8)
    ..lineTo(6.2, 17.5)
    ..lineTo(8.6, 16.4)
    ..lineTo(6.0, 10.9)
    ..lineTo(10.6, 10.9)
    ..close();
  canvas
    ..save()
    ..translate(tip.dx, tip.dy)
    ..scale(scale)
    ..drawShadow(path, Colors.black.withValues(alpha: opacity * 0.5), 2, false)
    ..drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..strokeJoin = StrokeJoin.round
        ..color = t.surface.withValues(alpha: opacity),
    )
    ..drawPath(path, Paint()..color = t.textPrimary.withValues(alpha: opacity))
    ..restore();
}

void _paintSwitch(Canvas canvas, Rect track, double on, KdTokens t, {double stretch = 0}) {
  final trackPaint = Paint()..color = Color.lerp(t.outlineStrong, t.accent, on)!;
  canvas.drawRRect(RRect.fromRectAndRadius(track, Radius.circular(track.height / 2)), trackPaint);
  final knob = track.height - 4;
  final width = knob + stretch;
  final left = lerpDouble(track.left + 2, track.right - 2 - width, on)!;
  final rect = Rect.fromLTWH(left, track.top + 2, width, knob);
  canvas.drawRRect(
    RRect.fromRectAndRadius(rect.shift(const Offset(0, 0.5)), Radius.circular(knob / 2)),
    Paint()..color = Colors.black.withValues(alpha: 0.18),
  );
  canvas.drawRRect(
    RRect.fromRectAndRadius(rect, Radius.circular(knob / 2)),
    Paint()..color = Colors.white,
  );
}

class _DragPainter extends CustomPainter {
  _DragPainter({required this.progress, required this.tokens}) : super(repaint: progress);

  final Animation<double> progress;
  final KdTokens tokens;

  /// The moment that shows the dropped icon with its switch on.
  static const double rest = 0.88;

  static const double _cardWidth = 160;

  static Rect _row(Rect card, int index) =>
      Rect.fromLTWH(card.left + 6, 6 + index * 20, card.width - 12, 16);

  static Offset _tileCenter(Rect row) => Offset(row.left + 10, row.center.dy);

  void _skeletonRow(Canvas canvas, Rect row, double bar, double on) {
    final t = tokens;
    final tile = Rect.fromCenter(center: _tileCenter(row), width: 12, height: 12);
    canvas.drawRRect(
      RRect.fromRectAndRadius(tile, const Radius.circular(3)),
      Paint()..color = t.outlineStrong.withValues(alpha: 0.7),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(row.left + 22, row.center.dy - 2.5, bar, 5),
        const Radius.circular(2.5),
      ),
      Paint()..color = t.outlineStrong.withValues(alpha: 0.7),
    );
    _paintSwitch(
      canvas,
      Rect.fromLTWH(row.right - 4 - 22, row.center.dy - 6, 22, 12),
      on,
      t.copyWith(accent: t.accent.withValues(alpha: 0.4)),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final t = tokens;
    final p = progress.value;
    final card = Rect.fromLTWH(size.width - _cardWidth, 0, _cardWidth, size.height);
    final cardShape = RRect.fromRectAndRadius(card, const Radius.circular(10));
    canvas
      ..drawRRect(cardShape, Paint()..color = t.surfaceSunken)
      ..drawRRect(
        cardShape.deflate(0.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..color = t.outline,
      );
    _skeletonRow(canvas, _row(card, 0), 44, 1);
    _skeletonRow(canvas, _row(card, 1), 30, 0);

    // The row that the icon is dropped on: an empty slot first, then the app.
    final slot = _row(card, 2);
    final land = _span(p, 0.56, 0.62, Curves.easeOut);
    final reset = _span(p, 0.92, 1);
    final reveal = land * (1 - reset);
    final switchOn = _span(p, 0.64, 0.78, Curves.easeOutCubic) * (1 - reset);
    final slotShape = RRect.fromRectAndRadius(slot, const Radius.circular(5));
    final breathe = 0.75 + 0.25 * math.sin(p * 2 * math.pi * 4);
    _dashedRRect(
      canvas,
      slotShape.deflate(0.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = t.accent.withValues(alpha: 0.55 * breathe * (1 - reveal)),
    );
    if (reveal > 0) {
      _paintTile(canvas, _tileCenter(slot), 12, t, opacity: reveal);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(slot.left + 22, slot.center.dy - 2.5, 46 * reveal, 5),
          const Radius.circular(2.5),
        ),
        Paint()..color = t.textTertiary.withValues(alpha: 0.8 * reveal),
      );
      final track = Rect.fromLTWH(slot.right - 4 - 22, slot.center.dy - 6, 22, 12);
      _paintSwitch(canvas, track, switchOn, t);
      final halo = _span(p, 0.70, 0.86, Curves.easeOut);
      if (halo > 0 && halo < 1) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            track.inflate(1 + 7 * halo),
            Radius.circular(track.height / 2 + 1 + 7 * halo),
          ),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5
            ..color = t.accent.withValues(alpha: 0.45 * (1 - halo)),
        );
      }
    }

    // A ring around the real icon says that it can be picked up.
    const iconBox = PermissionGuideStage.iconSize;
    final iconRect = PermissionGuideStage.iconOrigin & const Size.square(iconBox);
    final ring = _span(p, 0.06, 0.24, Curves.easeOut);
    if (ring > 0 && ring < 1) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(iconRect.inflate(1 + 8 * ring), Radius.circular(14 + 8 * ring)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = t.accent.withValues(alpha: 0.5 * (1 - ring)),
      );
    }

    // The tile that stands for the icon, lifted off it and carried to the slot. A faint dotted
    // line shows the way, so that the finished picture still says where the icon goes.
    final start = iconRect.center;
    final end = _tileCenter(slot);
    final control = Offset((start.dx + end.dx) / 2, 6);
    final route = Path()
      ..moveTo(start.dx, start.dy)
      ..quadraticBezierTo(control.dx, control.dy, end.dx, end.dy);
    for (final metric in route.computeMetrics()) {
      for (var at = 34.0; at < metric.length - 8; at += 6) {
        final dot = metric.getTangentForOffset(at)!.position;
        canvas.drawCircle(dot, 1.1, Paint()..color = t.textTertiary.withValues(alpha: 0.5));
      }
    }
    final lift = _span(p, 0.06, 0.16, Curves.easeOut);
    final move = _span(p, 0.16, 0.56, Curves.easeInOutCubic);
    final carried = _quad(start, control, end, move);
    final ghostFade = lift * (1 - _span(p, 0.56, 0.62));
    final side = lerpDouble(44, 12, Curves.easeInCubic.transform(move))!;
    if (ghostFade > 0) {
      final shadow = (1 - land) * lift;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: carried + Offset(0, 3 * shadow), width: side, height: side),
          Radius.circular(side * 0.24),
        ),
        Paint()
          ..color = Colors.black.withValues(alpha: 0.2 * shadow * ghostFade)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
      );
      _paintTile(canvas, carried, side, t, opacity: ghostFade * 0.96);
    }

    // The pointer comes in at the edge of the icon, takes the tile there and lets go of it in
    // the slot. The real icon is drawn over the tile at the start, so only the pointer shows.
    final cursorIn = _span(p, 0, 0.08, Curves.easeOut);
    final drift = _span(p, 0.62, 0.76, Curves.easeOut);
    final cursorOpacity = cursorIn * (1 - _span(p, 0.66, 0.76));
    final press = _span(p, 0.08, 0.12) * (1 - _span(p, 0.56, 0.60));
    _paintCursor(
      canvas,
      carried +
          Offset(side * 0.5, side * 0.14) +
          const Offset(18, 14) * (1 - cursorIn) +
          const Offset(26, 0) * drift,
      t,
      opacity: cursorOpacity,
      scale: 1 - 0.12 * press,
    );
  }

  @override
  bool shouldRepaint(_DragPainter old) => old.tokens != tokens || old.progress != progress;
}

class _TogglePainter extends CustomPainter {
  _TogglePainter({
    required this.progress,
    required this.tokens,
    required this.label,
    required this.style,
    required this.direction,
  }) : super(repaint: progress);

  final Animation<double> progress;
  final KdTokens tokens;
  final String label;
  final TextStyle style;
  final TextDirection direction;

  /// The moment that shows the switch on.
  static const double rest = 0.86;

  @override
  void paint(Canvas canvas, Size size) {
    final t = tokens;
    final p = progress.value;
    final w = size.width;
    final row = Rect.fromLTWH(0, 2, w, 44);
    final shape = RRect.fromRectAndRadius(row, const Radius.circular(12));
    final reset = _span(p, 0.92, 1);
    final on = _span(p, 0.56, 0.72, Curves.easeOutCubic) * (1 - reset);
    canvas
      ..drawRRect(shape, Paint()..color = t.surfaceSunken)
      ..drawRRect(shape, Paint()..color = t.accent.withValues(alpha: 0.08 * on))
      ..drawRRect(
        shape.deflate(0.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..color = Color.lerp(t.outline, t.accent.withValues(alpha: 0.5), on)!,
      );

    // The row pulses once, as if to say: this one.
    final ring = _span(p, 0, 0.2, Curves.easeOut);
    if (ring > 0 && ring < 1) {
      canvas.drawRRect(
        shape.inflate(1 + 5 * ring),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = t.accent.withValues(alpha: 0.45 * (1 - ring)),
      );
    }

    final middle = row.center.dy;
    _paintTile(canvas, Offset(24, middle), 24, t);
    final track = Rect.fromLTWH(w - 12 - 40, middle - 12, 40, 24);
    final text = TextPainter(
      text: TextSpan(text: label, style: style),
      textDirection: direction,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: math.max(0, track.left - 48 - 10));
    text.paint(canvas, Offset(48, middle - text.height / 2));

    final press = _span(p, 0.50, 0.58) * (1 - _span(p, 0.60, 0.68));
    _paintSwitch(canvas, track, on, t, stretch: 3 * press);
    final halo = _span(p, 0.62, 0.84, Curves.easeOut);
    if (halo > 0 && halo < 1) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          track.inflate(1 + 7 * halo),
          Radius.circular(track.height / 2 + 1 + 7 * halo),
        ),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = t.accent.withValues(alpha: 0.45 * (1 - halo)),
      );
    }

    // The pointer comes up from below left and presses the switch.
    final target = track.center + const Offset(0, 2);
    final from = Offset(track.left - 40, row.bottom - 2);
    final travel = _span(p, 0.12, 0.50, Curves.easeInOutCubic);
    final tip = Offset.lerp(from, target, travel)!;
    final opacity = _span(p, 0.06, 0.14) * (1 - _span(p, 0.80, 0.88));
    _paintCursor(canvas, tip, t, opacity: opacity, scale: 1 - 0.12 * press);
  }

  @override
  bool shouldRepaint(_TogglePainter old) =>
      old.tokens != tokens ||
      old.progress != progress ||
      old.label != label ||
      old.style != style ||
      old.direction != direction;
}
