import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../display_picture.dart';

/// Where the sharing badge that macOS draws over the top-left corner of a captured window
/// is, in points of the other computer from the window's corner: a pill a little wider
/// than the window buttons and a little taller, which begins a few points in from the
/// left edge. Measured on a capture of a window that was being shared.
const Rect kAppBadgeExtent = Rect.fromLTRB(7, 8, 73, 28);

/// How far past the badge the plate reaches, in points.
const double kAppBadgeMargin = 2.5;

/// Where the buttons are is where the badge is as well (the system puts it over them), so
/// that a title bar whose buttons are somewhere else than in the measured one is covered
/// too: how far past the buttons the plate reaches in each direction, in points.
const double kAppBadgeReachLeft = 9;
const double kAppBadgeReachRight = 11;
const double kAppBadgeReachTop = 6;
const double kAppBadgeReachBottom = 8;

/// The largest radius macOS gives the corners of a window, in points. The row of the
/// picture that the plate is painted from is taken far enough in from the left not to
/// be in the part of it that is black, whatever the corners really are.
const double kAppLargestCornerPoints = 26;

/// Where the plate is in the view of a window: the patch laid over the badge that the
/// other computer's system draws over the buttons of a window, in the title bar. Logical
/// pixels, from the top-left corner of the window.
@immutable
class AppWindowPlateLayout {
  const AppWindowPlateLayout._({
    required this.plate,
    required this.sampleY,
    required this.sampleX,
    required this.stretch,
  });

  /// The layout for [window] on a screen that has [pixelRatio] pixels to the logical
  /// pixel; null where the window has no buttons for the badge to be over (it draws its
  /// own title bar, or the other computer does not say where they are).
  ///
  /// [stretch] is how much the picture is stretched to fill the view (see
  /// [windowStretchOf]); the plate is stretched with it, as the badge is.
  static AppWindowPlateLayout? of(
    AppViewWindow window,
    double pixelRatio, {
    Offset stretch = const Offset(1, 1),
  }) {
    final points = window.windowButtons;
    if (points == null || pixelRatio <= 0) return null;
    // Points of the other computer to logical pixels here.
    final k = window.pixelsPerPoint / pixelRatio;
    final buttons = Rect.fromLTRB(
      points.left * k,
      points.top * k,
      points.right * k,
      points.bottom * k,
    );
    final width = window.widthPx / pixelRatio;
    final height = window.heightPx / pixelRatio;

    final badge = Rect.fromLTRB(
      kAppBadgeExtent.left * k,
      kAppBadgeExtent.top * k,
      kAppBadgeExtent.right * k,
      kAppBadgeExtent.bottom * k,
    );
    final span = Rect.fromLTRB(
      buttons.left - kAppBadgeReachLeft * k,
      buttons.top - kAppBadgeReachTop * k,
      buttons.right + kAppBadgeReachRight * k,
      buttons.bottom + kAppBadgeReachBottom * k,
    ).expandToInclude(badge.inflate(kAppBadgeMargin * k));
    final top = math.max(span.top, 4.0);
    // The row that is stretched over the plate lies just above it.
    final sampleY = top - 1.5;
    // It ends with the title bar where that is known (what is below belongs to the app, and
    // so does the line the bar ends in), but never inside the badge.
    var bottom = span.bottom;
    final bar = window.titleBar;
    if (bar != null) {
      bottom = math.min(bottom, math.max(bar.bottom * k - 1, badge.bottom + k));
    }
    final plate = Rect.fromLTRB(
      math.max(span.left, 3),
      top,
      math.min(span.right, width - 3),
      math.min(bottom, height - 1),
    );
    if (plate.width <= 0 || plate.height <= 0) return null;

    // The row is black where it is outside the round corner of the window: begin it
    // inside.
    final r = kAppLargestCornerPoints * k;
    final dy = r - sampleY;
    final inset = dy >= r ? 0.0 : r - math.sqrt(r * r - dy * dy);
    var sampleX = inset + 2;
    if (plate.right - sampleX < 24 * k || sampleX < plate.left) sampleX = plate.left;

    final (sx, sy) = (stretch.dx, stretch.dy);
    return AppWindowPlateLayout._(
      plate: Rect.fromLTRB(plate.left * sx, plate.top * sy, plate.right * sx, plate.bottom * sy),
      sampleY: sampleY * sy,
      sampleX: sampleX * sx,
      stretch: stretch,
    );
  }

  /// What is painted over the badge.
  final Rect plate;

  /// Where the picture is taken from to paint the plate with: the row at [sampleY], from
  /// [sampleX] to the right end of the plate, stretched over the plate.
  final double sampleY;
  final double sampleX;

  /// How much the picture is stretched in the view the layout is of (one: not at all).
  final Offset stretch;

  @override
  bool operator ==(Object other) =>
      other is AppWindowPlateLayout &&
      other.plate == plate &&
      other.sampleY == sampleY &&
      other.sampleX == sampleX &&
      other.stretch == stretch;

  @override
  int get hashCode => Object.hash(plate, sampleY, sampleX, stretch);
}

/// The plate over the sharing badge of the other computer's system: the picture of the
/// window again, so that it is of the same colour as the title bar it is in, whatever
/// that is and however it changes. One row of the picture, from the top of the title bar
/// just above the badge, is stretched down over it. Nothing is read back from the picture:
/// it is the same texture drawn a second time, as a thin part of the corners is.
///
/// It is a [Positioned] in a stack that has the size of the window's view, and does not
/// take pointer events.
class AppWindowBadgeCover extends StatelessWidget {
  const AppWindowBadgeCover({
    super.key,
    required this.layout,
    required this.session,
    required this.streamId,
    required this.picturePx,
    required this.region,
    required this.pixelRatio,
  });

  final AppWindowPlateLayout layout;
  final RemoteSession session;
  final int streamId;

  /// As for [AppWindowPicture]: the size of the stream's picture, and the part of it that
  /// is the window, in pixels of the picture.
  final Size picturePx;
  final Rect region;
  final double pixelRatio;

  @override
  Widget build(BuildContext context) {
    final ratio = pixelRatio <= 0 ? 1.0 : pixelRatio;
    final plate = layout.plate;
    final (sx, sy) = (layout.stretch.dx, layout.stretch.dy);
    // The picture where it is in the plate's own space (stretched as the view is).
    final frame = Rect.fromLTWH(
      -region.left / ratio * sx,
      -region.top / ratio * sy,
      picturePx.width / ratio * sx,
      picturePx.height / ratio * sy,
    ).shift(-plate.topLeft);
    // The row is taken from the middle of a pixel of the picture, so that no other row
    // mixes into it.
    final rowY = ((layout.sampleY / sy * ratio).floor() + 0.5) / ratio * sy - plate.top;
    final from = layout.sampleX - plate.left;
    // Stretched about its right end, so that its left end comes to the plate's.
    final across = from <= 0 ? 1.0 : plate.width / (plate.width - from);
    final down = 3 * (plate.height - rowY) * ratio / sy;
    return Positioned.fromRect(
      rect: plate,
      child: IgnorePointer(
        child: ClipRRect(
          key: const ValueKey('app-window-badge-cover'),
          borderRadius: BorderRadius.circular(6),
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fromRect(
                rect: frame,
                child: Transform(
                  transform: Matrix4.diagonal3Values(across, down, 1),
                  origin: Offset(plate.width - frame.left, rowY - frame.top),
                  child: DisplayPicture(session: session, displayId: streamId, showFailure: false),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
