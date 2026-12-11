import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:kd_ui/kd_ui.dart';

import '../onboarding/brand_mark_pixels.dart';

/// What the 25 bricks of the brand mark can spell.
enum BrickGlyph {
  /// The K of the app icon, with its pointer.
  mark,
  server,
  lock,
  laptop,
  monitor,
}

/// Column, row and colour (of the six of the icon) of every brick of the K.
const List<(int, int, int)> _markBricks = [
  (0, 0, 0),
  (1, 0, 1),
  (4, 0, 4),
  (5, 0, 5),
  (0, 1, 0),
  (1, 1, 1),
  (3, 1, 3),
  (4, 1, 4),
  (0, 2, 0),
  (1, 2, 1),
  (2, 2, 2),
  (3, 2, 3),
  (0, 3, 0),
  (1, 3, 1),
  (2, 3, 2),
  (0, 4, 0),
  (1, 4, 1),
  (2, 4, 2),
  (3, 4, 3),
  (0, 5, 0),
  (1, 5, 1),
  (3, 5, 3),
  (4, 5, 4),
  (0, 6, 0),
  (1, 6, 1),
];

/// The other shapes, one row of text for a row of bricks. Each takes exactly
/// 25 bricks, like the K.
const Map<BrickGlyph, List<String>> _glyphRows = {
  BrickGlyph.server: [
    '#####',
    '#.#.#',
    '#...#',
    '#.#.#',
    '#...#',
    '#.#.#',
    '#####',
    '#...#',
  ],
  BrickGlyph.lock: [
    '.###.',
    '.#.#.',
    '.#.#.',
    '#####',
    '##.##',
    '##.##',
    '#####',
  ],
  BrickGlyph.laptop: [
    '#######',
    '#.....#',
    '#.....#',
    '#######',
    '.......',
    '#######',
  ],
  BrickGlyph.monitor: [
    '#######',
    '#.....#',
    '#.....#',
    '#.....#',
    '#######',
    '...#...',
    '...#...',
    '..###..',
  ],
};

/// The pointer of the icon: `O` is its outline, `W` its fill.
const List<String> _pointerRows = [
  'O.....',
  'OO....',
  'OWO...',
  'OWWO..',
  'OWWWO.',
  'OWWWWO',
  'OWWOOO',
  'OO....',
];

/// Where the 25 bricks sit for one shape: in bricks, from the centre of the
/// plate.
class BrickLayout {
  BrickLayout._(this.slots);

  /// The layout of [glyph].
  factory BrickLayout.of(BrickGlyph glyph) => _layouts.putIfAbsent(glyph, () => _build(glyph));

  static final Map<BrickGlyph, BrickLayout> _layouts = {};

  /// The centre of every brick, by brick, in units of one brick.
  final List<Offset> slots;

  static BrickLayout _build(BrickGlyph glyph) {
    if (glyph == BrickGlyph.mark) {
      // The K and its pointer fill the plate together; this is the K's half of it.
      const anchor = Offset(-0.75, -1);
      return BrickLayout._([
        for (final (col, row, _) in _markBricks) anchor + Offset(col - 2.5, row - 3),
      ]);
    }
    final rows = _glyphRows[glyph]!;
    final cols = rows.map((r) => r.length).reduce(math.max);
    final cells = [
      for (var y = 0; y < rows.length; y++)
        for (var x = 0; x < rows[y].length; x++)
          if (rows[y][x] == '#') (x, y),
    ];
    assert(cells.length == _markBricks.length, '$glyph needs ${_markBricks.length} bricks');
    // Bricks keep the order of their colours, and the cells are read from left to
    // right, so the colours of the icon sweep across the new shape.
    final bricks = List.generate(_markBricks.length, (i) => i)
      ..sort(
        (a, b) => _markBricks[a].$3 - _markBricks[b].$3 != 0
            ? _markBricks[a].$3 - _markBricks[b].$3
            : a - b,
      );
    final order = List.generate(cells.length, (i) => i)
      ..sort(
        (a, b) =>
            cells[a].$1 != cells[b].$1 ? cells[a].$1 - cells[b].$1 : cells[a].$2 - cells[b].$2,
      );
    final slots = List<Offset>.filled(_markBricks.length, Offset.zero);
    for (var n = 0; n < bricks.length; n++) {
      final cell = cells[order[n]];
      slots[bricks[n]] = Offset(cell.$1 - (cols - 1) / 2, cell.$2 - (rows.length - 1) / 2);
    }
    return BrickLayout._(slots);
  }
}

/// Where one brick is, how it is turned and squashed, and how much it glows.
class BrickFrame {
  const BrickFrame({
    required this.x,
    required this.y,
    required this.scale,
    required this.turn,
    required this.squashX,
    required this.squashY,
    required this.glow,
  });

  /// Centre of the brick from the centre of the plate, in pixels.
  final double x;
  final double y;
  final double scale;

  /// Degrees.
  final double turn;
  final double squashX;
  final double squashY;

  /// 0 to 1.
  final double glow;
}

class _Pose {
  const _Pose(this.x, this.y, this.scale, this.turn);

  final double x;
  final double y;
  final double scale;
  final double turn;
}

/// One move of all the bricks: they fall into the K, or fly to another shape.
class _Leg {
  _Leg({
    required this.start,
    required this.fall,
    required this.from,
    required this.to,
    required this.delay,
    required this.bow,
    required this.duration,
  });

  final double start;
  final bool fall;
  final List<_Pose> from;
  final BrickGlyph to;

  /// Seconds after [start] that each brick sets off.
  final List<double> delay;

  /// How far each brick bows off the straight line, in pixels.
  final List<double> bow;
  final double duration;

  double arrival(int i) => start + delay[i] + duration;

  double get end => start + delay.reduce(math.max) + duration;
}

/// The motion of the 25 bricks, as a pure function of time: the bricks of the
/// K fall in one after another, then fly to the shape that fits the moment
/// (server, lock, ...) in a quick roll from left to right, each landing with a
/// squash and a flash of light. Once they are home a soft glint passes over
/// them now and then.
class BrickChoreography {
  /// The bricks of the K drop onto the plate from above, starting at time zero.
  BrickChoreography({required this.cell}) {
    _fallIn();
  }

  /// Already in place as [glyph], with no motion left.
  BrickChoreography.settled(this.cell, BrickGlyph glyph) {
    final layout = BrickLayout.of(glyph);
    _leg = _Leg(
      start: -100,
      fall: false,
      from: [for (final s in layout.slots) _Pose(s.dx * cell, s.dy * cell, 1, 0)],
      to: glyph,
      delay: List.filled(_markBricks.length, 0),
      bow: List.filled(_markBricks.length, 0),
      duration: 0.01,
    );
    _pointerShowAt = glyph == BrickGlyph.mark ? -100 : double.infinity;
  }

  /// Side of one brick in pixels. The plate is 14 bricks wide.
  final double cell;

  late _Leg _leg;
  double _pointerShowAt = double.infinity;
  double? _pointerHideAt;
  double _glintFrom = double.infinity;

  static const double _fallTime = 0.3;
  static const double _landStep = 0.055;
  static const double _flyTime = 0.55;
  static const double _roll = 0.012;

  /// Which bricks land together, in the order they do (the first lands first).
  static const List<List<int>> _landing = [
    [23], [24], [19], [20], [21, 15], [22, 16], [17, 12], [18, 13, 8], [14, 9, 10], [11, 4, 5],
    [6, 7, 0], [1, 2, 3], //
  ];

  void _fallIn() {
    const t = 0.0;
    final rnd = math.Random(2026);
    final layout = BrickLayout.of(BrickGlyph.mark);
    final delay = List<double>.filled(_markBricks.length, 0);
    final from = <_Pose>[];
    for (var i = 0; i < _markBricks.length; i++) {
      final slot = layout.slots[i] * cell;
      from.add(
        _Pose(
          slot.dx + (rnd.nextDouble() - 0.5) * cell * 2.5,
          -cell * 7 - cell * (1.5 + rnd.nextDouble() * 1.5),
          1,
          (rnd.nextDouble() - 0.5) * 70,
        ),
      );
    }
    for (var n = 0; n < _landing.length; n++) {
      for (final i in _landing[n]) {
        delay[i] = 0.08 + n * _landStep - _fallTime;
      }
    }
    // The first brick falls from the moment this starts.
    final first = delay.reduce(math.min);
    for (var i = 0; i < delay.length; i++) {
      delay[i] -= first;
    }
    _leg = _Leg(
      start: t,
      fall: true,
      from: from,
      to: BrickGlyph.mark,
      delay: delay,
      bow: List.filled(_markBricks.length, 0),
      duration: _fallTime,
    );
    _pointerShowAt = _leg.end + 0.05;
    _pointerHideAt = null;
    _glintFrom = _leg.end + 0.9;
  }

  /// From now on the bricks fly to [glyph], from wherever they are.
  void flyTo(double t, BrickGlyph glyph) {
    final rnd = math.Random(glyph.index * 31 + 7);
    final layout = BrickLayout.of(glyph);
    final from = [for (var i = 0; i < _markBricks.length; i++) _poseAt(_leg, i, t)];
    final byColumn = List.generate(_markBricks.length, (i) => i)
      ..sort((a, b) => layout.slots[a].dx.compareTo(layout.slots[b].dx));
    final delay = List<double>.filled(_markBricks.length, 0);
    for (var n = 0; n < byColumn.length; n++) {
      delay[byColumn[n]] = n * _roll;
    }
    _leg = _Leg(
      start: t,
      fall: false,
      from: from,
      to: glyph,
      delay: delay,
      bow: [for (var i = 0; i < _markBricks.length; i++) (rnd.nextDouble() - 0.5) * cell * 5],
      duration: _flyTime,
    );
    if (glyph == BrickGlyph.mark) {
      _pointerShowAt = _leg.end;
      _pointerHideAt = null;
    } else {
      // It leaves once, with the first move away from the K.
      _pointerHideAt ??= t;
    }
    _glintFrom = _leg.end + 0.7;
  }

  _Pose _poseAt(_Leg leg, int i, double t) {
    final slot = BrickLayout.of(leg.to).slots[i] * cell;
    final from = leg.from[i];
    final u = ((t - leg.start - leg.delay[i]) / leg.duration).clamp(0.0, 1.0);
    if (u <= 0) return from;
    if (leg.fall) {
      final ex = Curves.easeOutQuad.transform(u);
      final ey = Curves.easeInQuad.transform(u);
      return _Pose(
        from.x + (slot.dx - from.x) * ex,
        from.y + (slot.dy - from.y) * ey,
        1,
        from.turn * (1 - ex),
      );
    }
    final e = _fly.transform(u);
    final dx = slot.dx - from.x;
    final dy = slot.dy - from.y;
    final length = math.sqrt(dx * dx + dy * dy);
    final bow = length < 0.001 ? 0.0 : math.sin(math.pi * u) * leg.bow[i] / length;
    final turnEnd = ((from.turn + 360) / 360).round() * 360.0;
    // The bow pushes sideways, at right angles to the way the brick goes.
    final x = from.x + dx * e - dy * bow;
    final y = from.y + dy * e + dx * bow;
    return _Pose(x, y, from.scale + (1 - from.scale) * e, from.turn + (turnEnd - from.turn) * e);
  }

  static const Curve _fly = Cubic(0.22, 1, 0.36, 1);

  /// Where brick [i] is at [t] and what it looks like there.
  BrickFrame frameOf(int i, double t) {
    final pose = _poseAt(_leg, i, t);
    var squashX = 1.0;
    var squashY = 1.0;
    var lift = 0.0;
    var glow = 0.0;
    final since = t - _leg.arrival(i);
    if (since >= 0 && since < 0.7) {
      final strength = _leg.fall ? 0.3 : 0.2;
      if (since < 0.5) {
        final u = since / 0.5;
        final wobble = math.exp(-6.5 * u) * math.cos(2 * math.pi * 1.35 * u);
        squashY = 1 - strength * wobble;
        squashX = 1 + strength * 0.55 * wobble;
        // The brick keeps its feet on the plate while it squashes.
        lift = (1 - squashY) * cell / 2;
        if (_leg.fall) {
          lift -= math.exp(-3.6 * u) * (math.sin(2 * math.pi * u)).abs() * 0.2 * cell;
        }
      }
      final g = 1 - since / 0.7;
      glow = g * g * (_leg.fall ? 1 : 0.7);
    }
    if (t > _glintFrom) {
      // A glint that passes from left to right every few seconds.
      final slot = BrickLayout.of(_leg.to).slots[i];
      final along = (slot.dx + 5) / 10;
      final phase = ((t - _glintFrom) / 3.2 - along * 0.35) % 1.0;
      final pulse = phase < 0.22 ? math.sin(phase / 0.22 * math.pi) : 0.0;
      final fadeIn = ((t - _glintFrom) / 0.6).clamp(0.0, 1.0);
      glow = math.max(glow, pulse * pulse * 0.6 * fadeIn);
    }
    return BrickFrame(
      x: pose.x,
      y: pose.y + lift,
      scale: pose.scale,
      turn: pose.turn,
      squashX: squashX,
      squashY: squashY,
      glow: glow.clamp(0.0, 1.0),
    );
  }

  /// How big the pointer is (it pops in after the K is built and leaves when the
  /// bricks do) and how much of it shows.
  ({double scale, double opacity}) pointerAt(double t) {
    final hide = _pointerHideAt;
    if (hide != null && hide <= _pointerShowAt) return (scale: 0, opacity: 0);
    if (hide != null && t >= hide) {
      final u = ((t - hide) / 0.28).clamp(0.0, 1.0);
      return (scale: 1 - 0.4 * Curves.easeInCubic.transform(u), opacity: 1 - u);
    }
    final u = ((t - _pointerShowAt) / 0.38).clamp(0.0, 1.0);
    if (u <= 0) return (scale: 0, opacity: 0);
    return (scale: Curves.easeOutBack.transform(u), opacity: math.min(1, u * 4));
  }
}

/// The app icon built from 25 bricks that fall into place, and fly into the
/// shape that fits what is going on ([glyph]) while the screen waits.
///
/// With animations switched off in the system it just shows [glyph].
class BrickLoader extends StatefulWidget {
  const BrickLoader({
    super.key,
    required this.glyph,
    this.cell = 12,
    this.holdMark = const Duration(milliseconds: 1400),
  });

  final BrickGlyph glyph;

  /// Side of one brick in logical pixels; keep it a multiple of four so that the
  /// bricks sit on whole pixels. The plate is 14 bricks wide.
  final double cell;

  /// How long the K stays before it turns into [glyph].
  final Duration holdMark;

  @override
  State<BrickLoader> createState() => _BrickLoaderState();
}

class _BrickLoaderState extends State<BrickLoader> with SingleTickerProviderStateMixin {
  final ValueNotifier<double> _time = ValueNotifier(0);
  late final Ticker _ticker = createTicker(_onTick);
  late BrickChoreography _dance;
  BrickGlyph? _pending;
  double _morphAt = 0;
  bool _reduced = false;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduced = MediaQuery.disableAnimationsOf(context);
    if (_started && reduced == _reduced) return;
    _started = true;
    _reduced = reduced;
    _restart();
  }

  /// Starts from the K again, or just shows the shape where animations are off.
  void _restart() {
    _ticker.stop();
    _time.value = 0;
    if (_reduced) {
      _dance = BrickChoreography.settled(widget.cell, widget.glyph);
      _pending = null;
      return;
    }
    _dance = BrickChoreography(cell: widget.cell);
    _pending = widget.glyph == BrickGlyph.mark ? null : widget.glyph;
    _morphAt = widget.holdMark.inMicroseconds / 1e6;
    _ticker.start();
  }

  @override
  void didUpdateWidget(BrickLoader old) {
    super.didUpdateWidget(old);
    if (widget.cell != old.cell) {
      _restart();
    } else if (widget.glyph != old.glyph) {
      if (_reduced) {
        _dance = BrickChoreography.settled(widget.cell, widget.glyph);
        _time.value += 1e-6;
      } else {
        // A new step goes at once, once the K has had its moment.
        _pending = widget.glyph;
        _morphAt = math.max(_time.value, widget.holdMark.inMicroseconds / 1e6);
      }
    }
  }

  void _onTick(Duration elapsed) {
    final t = elapsed.inMicroseconds / 1e6;
    final pending = _pending;
    if (pending != null && t >= _morphAt) {
      _dance.flyTo(t, pending);
      _pending = null;
    }
    _time.value = t;
  }

  @override
  void dispose() {
    _ticker.dispose();
    _time.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final side = widget.cell * 14;
    final canvas = side + 2 * widget.cell * _BrickPainter.marginBricks;
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: side,
        // The glow around the plate is painted outside of it.
        child: OverflowBox(
          minWidth: canvas,
          maxWidth: canvas,
          minHeight: canvas,
          maxHeight: canvas,
          child: RepaintBoundary(
            child: CustomPaint(
              size: Size.square(canvas),
              painter: _BrickPainter(
                dance: _dance,
                time: _time,
                dark: context.kd.isDark,
                cell: widget.cell,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BrickPainter extends CustomPainter {
  _BrickPainter({
    required this.dance,
    required this.time,
    required this.dark,
    required this.cell,
  }) : super(repaint: time);

  final BrickChoreography dance;
  final ValueNotifier<double> time;
  final bool dark;
  final double cell;

  /// Room around the plate for its glow, in bricks.
  static const double marginBricks = 7;

  static final List<Color> _colors = [
    for (final key in 'ABCDEF'.split('')) Color(kBrandPixelColors[key]!),
  ];

  /// The light that lies over every brick: bright at the top, dark at the foot.
  static final ui.Shader _sheen = ui.Gradient.linear(
    const Offset(-0.17, -0.47),
    const Offset(0.17, 0.47),
    const [Color(0x42FFFFFF), Color(0x00FFFFFF), Color(0x29020828)],
    const [0, 0.48, 1],
  );

  /// Moves the origin onto a whole device pixel, so that bricks next to each
  /// other leave no seam between them.
  static void _snap(Canvas canvas) {
    final m = canvas.getTransform();
    final sx = m[0];
    final sy = m[5];
    if (sx <= 0 || sy <= 0 || m[1] != 0 || m[4] != 0) return;
    canvas.translate((m[12].roundToDouble() - m[12]) / sx, (m[13].roundToDouble() - m[13]) / sy);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final t = time.value;
    final plateSide = cell * 14;
    canvas.save();
    _snap(canvas);
    final plate = Offset(cell * marginBricks, cell * marginBricks) & Size.square(plateSide);
    final centre = plate.center;
    final round = RRect.fromRectAndRadius(plate, Radius.circular(plateSide * 0.225));

    // The glow of the icon's colours behind the plate, breathing slowly.
    final breath = 0.88 + 0.12 * math.sin(t * 1.7);
    final strength = (dark ? 0.2 : 0.15) * breath;
    for (final (offset, color) in [
      (const Offset(-0.22, -0.12), _colors[0]),
      (const Offset(0.26, 0.16), _colors[5]),
    ]) {
      final at = centre + offset * plateSide;
      canvas.drawCircle(
        at,
        plateSide * 0.78,
        Paint()
          ..shader = ui.Gradient.radial(at, plateSide * 0.78, [
            color.withValues(alpha: strength),
            color.withValues(alpha: 0),
          ]),
      );
    }
    if (!dark) {
      canvas.drawRRect(
        round.shift(Offset(0, plateSide * 0.06)),
        Paint()
          ..color = const Color(0x4D0A1F3D)
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, plateSide * 0.07),
      );
    }
    canvas.drawRRect(
      round,
      Paint()
        ..shader = ui.Gradient.linear(
          plate.topCenter,
          plate.bottomCenter,
          const [Color(kBrandPixelPlateTop), Color(kBrandPixelPlateBottom)],
        ),
    );

    canvas.save();
    canvas.clipRRect(round);
    for (var i = 0; i < 25; i++) {
      final frame = dance.frameOf(i, t);
      final color = _colors[_markColour(i)];
      canvas.save();
      canvas.translate(centre.dx + frame.x, centre.dy + frame.y);
      canvas.rotate(frame.turn * math.pi / 180);
      canvas.scale(cell * frame.scale * frame.squashX, cell * frame.scale * frame.squashY);
      const unit = Rect.fromLTWH(-0.5, -0.5, 1, 1);
      if (frame.glow > 0.02) {
        canvas.drawRect(
          unit.inflate(0.12),
          Paint()
            ..color = color.withValues(alpha: 0.85 * frame.glow)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 0.45),
        );
      }
      canvas.drawRect(unit, Paint()..color = Color.lerp(color, Colors.white, frame.glow * 0.35)!);
      canvas.drawRect(unit, Paint()..shader = _sheen);
      canvas.restore();
    }
    _paintPointer(canvas, centre, t);
    canvas.restore();

    canvas.drawRRect(
      round.deflate(0.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = Colors.white.withValues(alpha: dark ? 0.1 : 0.06),
    );
    canvas.restore();
  }

  void _paintPointer(Canvas canvas, Offset centre, double t) {
    final pointer = dance.pointerAt(t);
    if (pointer.opacity <= 0.01 || pointer.scale <= 0.01) return;
    // Its tip sits down and to the right of the K, as in the icon.
    final tip = centre + const Offset(0.75, 0.5) * cell;
    final pixel = cell / 2;
    canvas.save();
    canvas.translate(tip.dx, tip.dy);
    canvas.scale(pointer.scale);
    final paint = Paint()..isAntiAlias = false;
    for (var y = 0; y < _pointerRows.length; y++) {
      for (var x = 0; x < _pointerRows[y].length; x++) {
        final ch = _pointerRows[y][x];
        if (ch == '.') continue;
        paint.color = (ch == 'O' ? const Color(0xFF0A1F3D) : Colors.white).withValues(
          alpha: pointer.opacity,
        );
        canvas.drawRect(Rect.fromLTWH(x * pixel, y * pixel, pixel + 0.01, pixel + 0.01), paint);
      }
    }
    canvas.restore();
  }

  static int _markColour(int brick) => _markBricks[brick].$3;

  /// It is a picture: the pointer goes through to what is under it.
  @override
  bool? hitTest(Offset position) => false;

  @override
  bool shouldRepaint(_BrickPainter old) =>
      old.dance != dance || old.dark != dark || old.cell != cell;
}
