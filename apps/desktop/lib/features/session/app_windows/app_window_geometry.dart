import 'dart:math' as math;
import 'dart:ui';

import 'package:kd_bridge/kd_bridge.dart';

/// The radius the corners of a window get where the other computer reports none: a
/// window of a Mac as it is drawn, in points of the other computer's screen.
const double kAppWindowCornerPoints = 16;

/// The same for a menu or a drop-down list.
const double kAppPopupCornerPoints = 8;

/// How far in from the edge, in radii of the corner, the part of a corner is that is
/// painted over where the picture has black in it: a window whose real corners are
/// rounder than the ones it is cut to. The row of the picture that far in is what is
/// painted with; it has to be below the buttons of a window, and above the end of its
/// title bar.
const double kAppCornerFillFactor = 2;

/// How far (in physical pixels) the pointer has to go with the button down on the
/// title bar before the window is dragged: what the system takes for a drag.
const double kAppDragThresholdPx = 4;

/// The top part of a window (in points of the other computer) in which a press can be
/// on the system's title bar: only there the other computer is asked about it.
const double kAppTitleBandPoints = 64;

/// The title bar that is double-clicked, in time and distance.
const Duration kAppDoubleClickTime = Duration(milliseconds: 450);
const double kAppDoubleClickSlopPx = 6;

/// The radius the window is cut to, in physical pixels.
double appWindowCornerPx(AppViewWindow window) =>
    (window.cornerRadiusPoints > 0 ? window.cornerRadiusPoints : kAppWindowCornerPoints) *
    window.pixelsPerPoint;

double appPopupCornerPx(AppViewWindow parent) => kAppPopupCornerPoints * parent.pixelsPerPoint;

/// The size of the content of [window], in physical pixels.
Size appWindowSizePx(AppViewWindow window) =>
    Size(math.max(1, window.widthPx).toDouble(), math.max(1, window.heightPx).toDouble());

/// Whether a menu or sheet reaches out of its window, so that it needs a window of
/// its own. A menu that is inside is part of the window's picture already.
bool popupReachesOut(AppViewWindow parent, AppViewWindow popup) {
  final rect = parent.contentRectOf(popup);
  const slack = 0.5;
  return rect.left < -slack ||
      rect.top < -slack ||
      rect.right > parent.widthPx + slack ||
      rect.bottom > parent.heightPx + slack;
}

/// The menus and sheets of [parent] that need a window of their own.
List<AppViewWindow> popupsReachingOut(AppViewWindow parent, List<AppViewWindow> children) => [
  for (final child in children)
    if (popupReachesOut(parent, child)) child,
];

/// Where the window's content is in the picture of its stream, in pixels from the
/// top-left corner of the picture.
Rect windowRegionInPicture(AppViewWindow window) =>
    window.contentRect.shift(-window.captureRect.topLeft);

/// Where [popup] is in the picture of its window's stream.
Rect popupRegionInPicture(AppViewWindow parent, AppViewWindow popup) =>
    parent.contentRectOf(popup).shift(-parent.captureRect.topLeft);

/// Where a popup's content starts on the screen, given where its window's content
/// starts (physical pixels on both).
Offset popupScreenPosition(Offset parentScreenPx, AppViewWindow parent, AppViewWindow popup) =>
    parentScreenPx + parent.contentRectOf(popup).topLeft;

/// The position of the other computer's pointer for a position [local] in a view:
/// physical pixels from the top-left corner of the window's content. [origin] is where
/// the view's own corner is in that space (zero for the window, the place of the menu
/// for a menu's window), [shift] how far the window was moved by a drag the other
/// computer carries out, which the pointer has to be told in the window's place from
/// before the drag.
(int, int) hostPoint(
  Offset local,
  double pixelRatio, {
  Offset origin = Offset.zero,
  Offset shift = Offset.zero,
}) => (
  (local.dx * pixelRatio + origin.dx + shift.dx).round(),
  (local.dy * pixelRatio + origin.dy + shift.dy).round(),
);

/// Whether a press at [y] (physical pixels from the top of the window) may be on the
/// system's title bar.
bool mayBeTitleBar(AppViewWindow window, int y) =>
    y >= 0 && y < kAppTitleBandPoints * window.pixelsPerPoint;

/// How far a drag the other computer reported has moved the window, in physical
/// pixels, rounded to whole pixels as the window is.
Offset dragShiftPx(AppViewDrag drag, double pixelsPerPoint) => Offset(
  (drag.dxPoints * pixelsPerPoint).roundToDouble(),
  (drag.dyPoints * pixelsPerPoint).roundToDouble(),
);

/// Whether two sizes are the same size as far as windows go (to a pixel and a half).
bool sameWindowSize(Size a, Size b) =>
    (a.width - b.width).abs() <= 1.5 && (a.height - b.height).abs() <= 1.5;
