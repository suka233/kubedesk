import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// Most strokes one whiteboard keeps; the oldest goes first.
const int kMaxInkStrokes = 512;

/// Most points one stroke keeps.
const int kMaxInkPoints = 4096;

/// How long a stroke takes to disappear once its delay has run out.
const Duration kInkFade = Duration(milliseconds: 400);

/// What the other computer paints a highlighter with, of the colour's own alpha.
const double kHighlighterAlpha = 96 / 255;

/// One stroke of the local whiteboard.
///
/// Points are fractions of the remote display, measured from its top-left
/// corner (0 to 1 over the display's width and height minus one pixel), the same
/// numbers that are sent. Everything about the stroke's shape is worked out in
/// remote pixels, the way the other computer paints it, so that the preview and
/// the mark on the other screen are the same drawing at any size of the window.
class InkStroke {
  InkStroke._(this.id, this.display, this.style, Offset first, {this.participantId})
    : points = [first],
      _min = _pixels(display, first),
      _max = _pixels(display, first);

  /// A stroke somebody else drew, as the other computer reports it.
  InkStroke.shared({
    required int id,
    required int participantId,
    required RemoteDisplay display,
    required AnnotationStyle style,
    required Offset first,
  }) : this._(id, display, style, first, participantId: participantId);

  final int id;

  /// Who drew it, for a stroke that came from another participant.
  final int? participantId;

  /// The display it was drawn on, as it was when the stroke began.
  final RemoteDisplay display;
  final AnnotationStyle style;
  final List<Offset> points;

  /// When the stroke ended, on the board's clock; null while it is being drawn.
  Duration? endedAt;

  Offset _min;
  Offset _max;

  bool get isShape => style.tool == AnnotationTool.arrow || style.tool == AnnotationTool.rectangle;

  static Offset _pixels(RemoteDisplay display, Offset fraction) =>
      Offset(fraction.dx * (display.width - 1), fraction.dy * (display.height - 1));

  Offset pixels(Offset fraction) => _pixels(display, fraction);

  /// Takes one more sample. A shape only keeps where it started and where it is.
  void addSample(Offset fraction) => _add(fraction);

  void _add(Offset fraction) {
    final p = pixels(fraction);
    if (isShape) {
      if (points.length > 1) points.removeLast();
      points.add(fraction);
      final first = pixels(points.first);
      _min = Offset(math.min(first.dx, p.dx), math.min(first.dy, p.dy));
      _max = Offset(math.max(first.dx, p.dx), math.max(first.dy, p.dy));
      return;
    }
    points.add(fraction);
    _min = Offset(math.min(_min.dx, p.dx), math.min(_min.dy, p.dy));
    _max = Offset(math.max(_max.dx, p.dx), math.max(_max.dy, p.dy));
  }

  /// The polylines that make the mark, in remote pixels: the samples of a pen,
  /// the four sides of a rectangle, the shaft and the two wings of an arrow.
  List<List<Offset>> lines() {
    final first = pixels(points.first);
    final last = pixels(points.last);
    switch (style.tool) {
      case AnnotationTool.pen || AnnotationTool.highlighter:
        return [
          [for (final f in points) pixels(f)],
        ];
      case AnnotationTool.rectangle:
        return [
          [first, Offset(last.dx, first.dy), last, Offset(first.dx, last.dy), first],
        ];
      case AnnotationTool.arrow:
        final delta = last - first;
        final distance = delta.distance;
        if (distance <= 1e-6) {
          return [
            [first],
          ];
        }
        final angle = math.atan2(delta.dy, delta.dx);
        final size = math.min(math.max(style.widthPx * 4, 12.0), distance * 0.55);
        Offset wing(double a) => last - Offset(math.cos(a), math.sin(a)) * size;
        return [
          [first, last],
          [wing(angle - math.pi / 6), last, wing(angle + math.pi / 6)],
        ];
      case AnnotationTool.eraser:
        return const [];
    }
  }
}

/// How visible [stroke] is at [now], on the clock its end was written by: 1 until
/// it ends and its delay has passed, then less over [kInkFade], then gone.
double inkOpacity(InkStroke stroke, Duration now) {
  final ended = stroke.endedAt;
  if (ended == null || stroke.style.fadeAfter == Duration.zero) return 1;
  final fading = now - ended - stroke.style.fadeAfter;
  final remaining = kInkFade - (fading.isNegative ? Duration.zero : fading);
  return (remaining.inMicroseconds / kInkFade.inMicroseconds).clamp(0.0, 1.0);
}

/// What a layer needs of a set of marks to draw them: the finished ones, the ones
/// that are being drawn, how visible each is, and when to look again.
abstract interface class InkSource {
  /// The clock the marks fade by.
  Duration get now;

  /// Strokes that are done, oldest first.
  List<InkStroke> get settled;

  /// Strokes that are being drawn.
  List<InkStroke> get lives;

  /// A finished stroke is waiting to fade or is fading.
  bool get fading;

  Listenable get settledChanges;
  Listenable get liveChanges;

  double opacityOf(InkStroke stroke);

  /// Removes what has faded out; true when something went.
  bool advance();
}

/// Where the user's marks are on the remote display, kept here so that they are
/// drawn at once, without waiting for the other computer to send anything back.
///
/// It follows the rules of the other computer's whiteboard (a rectangle and an
/// arrow only keep their two ends, the eraser removes whole strokes it touches,
/// a stroke fades after its delay), so that what is seen here is what is shown
/// there. The picture is not part of it: [InkPainter] maps the strokes onto
/// wherever the picture is.
class InkBoard implements InkSource {
  InkBoard({Duration Function()? clock}) : _clock = clock ?? _defaultClock;

  static final Stopwatch _watch = Stopwatch()..start();
  static Duration _defaultClock() => _watch.elapsed;

  final Duration Function() _clock;
  final List<InkStroke> _settled = [];
  InkStroke? _live;
  _Erasing? _erasing;
  int _nextId = 0;

  /// Changes whenever a stroke that is no longer being drawn changes: it was
  /// finished, erased, faded, or the board was cleared.
  @override
  final InkSignal settledChanges = InkSignal();

  /// Changes whenever the stroke that is being drawn grows.
  @override
  final InkSignal liveChanges = InkSignal();

  @override
  Duration get now => _clock();

  /// Strokes that are done, oldest first.
  @override
  List<InkStroke> get settled => List.unmodifiable(_settled);

  /// The stroke being drawn, if there is one.
  InkStroke? get live => _live;

  @override
  List<InkStroke> get lives => [?_live];

  /// A gesture (a stroke, or the eraser) is under way.
  bool get drawing => _live != null || _erasing != null;

  /// There is something on the board.
  bool get hasInk => _settled.isNotEmpty || _live != null;

  /// A finished stroke is waiting to fade or is fading, so the board needs to be
  /// looked at again as time passes.
  @override
  bool get fading => _settled.any((s) => s.endedAt != null && s.style.fadeAfter > Duration.zero);

  /// How visible [stroke] is now: 1 until it ends and its delay has passed, then
  /// less over [kInkFade], then gone.
  @override
  double opacityOf(InkStroke stroke) => inkOpacity(stroke, now);

  /// Starts a gesture: a stroke, or with the eraser the first pass over the board.
  void begin(RemoteDisplay display, AnnotationStyle style, Offset fraction) {
    end();
    if (style.tool == AnnotationTool.eraser) {
      _erasing = _Erasing(display, fraction, style.widthPx);
      _erase(display, fraction, fraction, style.widthPx);
      return;
    }
    if (_settled.length + 1 > kMaxInkStrokes) _settled.removeAt(0);
    _live = InkStroke._(++_nextId, display, style, fraction);
    liveChanges.ping();
  }

  /// Adds a sample to the gesture. False when there is no gesture, or when the
  /// stroke is full and the sample was dropped.
  bool extend(Offset fraction) {
    final erasing = _erasing;
    if (erasing != null) {
      _erase(erasing.display, erasing.last, fraction, erasing.width);
      erasing.last = fraction;
      return true;
    }
    final live = _live;
    if (live == null || (!live.isShape && live.points.length >= kMaxInkPoints)) return false;
    live._add(fraction);
    liveChanges.ping();
    return true;
  }

  /// Finishes the gesture; its stroke is on the board for good (or until it fades).
  void end() {
    _erasing = null;
    final live = _live;
    if (live == null) return;
    _live = null;
    live.endedAt = now;
    _settled.add(live);
    liveChanges.ping();
    settledChanges.ping();
  }

  /// Removes everything and ends any gesture.
  void clear() {
    final had = hasInk;
    _erasing = null;
    _live = null;
    _settled.clear();
    if (had) {
      liveChanges.ping();
      settledChanges.ping();
    }
  }

  /// Forgets the strokes of displays that are gone, or that changed size: the
  /// other computer drops those marks too.
  void retainDisplays(List<RemoteDisplay> displays) {
    bool same(RemoteDisplay old) => displays.any(
      (d) =>
          d.id == old.id && d.width == old.width && d.height == old.height && d.scale == old.scale,
    );
    final before = _settled.length;
    _settled.removeWhere((s) => !same(s.display));
    if (_live != null && !same(_live!.display)) {
      _live = null;
      liveChanges.ping();
    }
    if (_erasing != null && !same(_erasing!.display)) _erasing = null;
    if (_settled.length != before) settledChanges.ping();
  }

  /// Removes what has faded out; true when something went.
  @override
  bool advance() {
    final before = _settled.length;
    _settled.removeWhere((s) => opacityOf(s) <= 0);
    final changed = _settled.length != before;
    // Strokes that are fading change every frame, so they are looked at again.
    if (changed || fading) settledChanges.ping();
    return changed;
  }

  void dispose() {
    settledChanges.dispose();
    liveChanges.dispose();
  }

  // Erasing ---------------------------------------------------------------------

  void _erase(RemoteDisplay display, Offset from, Offset to, double width) {
    final a = InkStroke._pixels(display, from);
    final b = InkStroke._pixels(display, to);
    final path = Rect.fromPoints(a, b);
    final before = _settled.length;
    _settled.removeWhere((stroke) {
      if (stroke.display.id != display.id) return false;
      final radius = (width + stroke.style.widthPx) / 2;
      final extra = stroke.style.tool == AnnotationTool.arrow
          ? math.max(stroke.style.widthPx * 4, 12.0)
          : 0.0;
      final margin = radius + extra;
      final box = Rect.fromPoints(stroke._min, stroke._max);
      if (box.left > path.right + margin ||
          box.right < path.left - margin ||
          box.top > path.bottom + margin ||
          box.bottom < path.top - margin) {
        return false;
      }
      return _touches(stroke, a, b, radius * radius);
    });
    if (_settled.length != before) settledChanges.ping();
  }

  static bool _touches(InkStroke stroke, Offset a, Offset b, double radiusSquared) {
    bool hit(Offset c, Offset d) => _crosses(a, b, c, d, radiusSquared);
    if (stroke.style.tool == AnnotationTool.pen ||
        stroke.style.tool == AnnotationTool.highlighter) {
      final points = [for (final f in stroke.points) stroke.pixels(f)];
      if (_distanceSquared(points.first, a, b) <= radiusSquared) return true;
      for (var i = 1; i < points.length; i++) {
        if (hit(points[i - 1], points[i])) return true;
      }
      return false;
    }
    for (final line in stroke.lines()) {
      if (line.length == 1) {
        if (_distanceSquared(line.first, a, b) <= radiusSquared) return true;
      } else {
        for (var i = 1; i < line.length; i++) {
          if (hit(line[i - 1], line[i])) return true;
        }
      }
    }
    return false;
  }

  /// Squared distance of [point] to the segment [a] to [b].
  static double _distanceSquared(Offset point, Offset a, Offset b) {
    final d = b - a;
    final lengthSquared = d.dx * d.dx + d.dy * d.dy;
    final t = lengthSquared > 0
        ? (((point.dx - a.dx) * d.dx + (point.dy - a.dy) * d.dy) / lengthSquared).clamp(0.0, 1.0)
        : 0.0;
    final x = point.dx - a.dx - t * d.dx;
    final y = point.dy - a.dy - t * d.dy;
    return x * x + y * y;
  }

  /// Whether the segment [a] to [b] crosses, or comes within the radius of, the
  /// segment [c] to [d].
  static bool _crosses(Offset a, Offset b, Offset c, Offset d, double radiusSquared) {
    double side(Offset p, Offset q, Offset r) =>
        (q.dx - p.dx) * (r.dy - p.dy) - (q.dy - p.dy) * (r.dx - p.dx);
    return (side(a, b, c) * side(a, b, d) < 0 && side(c, d, a) * side(c, d, b) < 0) ||
        _distanceSquared(a, c, d) <= radiusSquared ||
        _distanceSquared(b, c, d) <= radiusSquared ||
        _distanceSquared(c, a, b) <= radiusSquared ||
        _distanceSquared(d, a, b) <= radiusSquared;
  }
}

/// A [ChangeNotifier] that anybody may ping.
class InkSignal extends ChangeNotifier {
  void ping() => notifyListeners();
}

class _Erasing {
  _Erasing(this.display, this.last, this.width);

  final RemoteDisplay display;
  Offset last;
  final double width;
}
