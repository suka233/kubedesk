import 'dart:math' as math;
import 'dart:ui';

import 'package:kd_bridge/kd_bridge.dart' show MatchWindowSize;

/// The smallest screen in points, upright, that the other computer draws at two pixels per
/// point. It is also about as narrow as most desktop applications can be.
const double _shortSide = 540;
const double _longSide = 960;

/// A screen this many times smaller than its largest size still comes up at two pixels per
/// point; far below that the other computer may fall back to one, with tiny text.
const double _roomFactor = 2.37;

/// The screen of an application for a picture of [area] logical pixels on the phone: the same
/// shape, so that no bars are left, with at least [_shortSide] by [_longSide] points and two
/// pixels per point.
///
/// The largest size leaves room for the phone on its other side and for the picture with the
/// toolbar put away, [controls] taller, so that the screen need not be built anew for those
/// (on a very long phone it still is when it turns).
MatchWindowSize remoteAppSize(Size area, {double controls = 0}) {
  final wanted = _pixels(area);
  final others = [
    _pixels(Size(area.width, area.height + controls)),
    _pixels(Size(area.height + controls, math.max(1, area.width - controls))),
  ];
  int room(int own, Iterable<int> other) =>
      math.max(own, math.min(other.reduce(math.max), _even(own * _roomFactor)));
  return MatchWindowSize(
    width: wanted.$1,
    height: wanted.$2,
    hiDpi: true,
    maxWidth: room(wanted.$1, others.map((size) => size.$1)),
    maxHeight: room(wanted.$2, others.map((size) => size.$2)),
  );
}

(int, int) _pixels(Size area) {
  final scale = [
    1.0,
    _shortSide / area.shortestSide,
    _longSide / area.longestSide,
  ].reduce(math.max);
  return (_even(area.width * scale * 2), _even(area.height * scale * 2));
}

int _even(double value) => (value / 2).ceil() * 2;
