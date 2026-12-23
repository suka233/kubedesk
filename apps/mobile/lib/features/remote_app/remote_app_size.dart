import 'dart:math' as math;
import 'dart:ui';

import 'package:kd_bridge/kd_bridge.dart' show MatchWindowSize;

/// The smallest screen in points, upright, that the other computer draws at two pixels per
/// point. It is also about as narrow as most desktop applications can be.
const double _shortSide = 540;
const double _longSide = 960;

/// The largest side in pixels a screen may get. The other computer fixes it when it builds the
/// screen and changes the size in place below it, which is reliable. Going beyond it takes
/// another screen, and that is not: the old one may stay, and then no more can be built. So
/// there is room from the start for the phone turned, the toolbar put away and an application
/// that needs about 1000 points of width. Screens up to this side are known to work.
const int _largestSide = 4664;

/// The screen of an application for a picture of [area] logical pixels on the phone: the same
/// shape, so that no bars are left, with at least [_shortSide] by [_longSide] points and two
/// pixels per point.
MatchWindowSize remoteAppSize(Size area) {
  final scale = [
    1.0,
    _shortSide / area.shortestSide,
    _longSide / area.longestSide,
  ].reduce(math.max);
  int pixels(double side) => math.min((side * scale).ceil() * 2, _largestSide);
  return MatchWindowSize(
    width: pixels(area.width),
    height: pixels(area.height),
    hiDpi: true,
    maxWidth: _largestSide,
    maxHeight: _largestSide,
  );
}
