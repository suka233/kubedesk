import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../display_picture.dart';
import 'app_window_first_picture.dart' show appWindowFailureText;
import 'app_window_geometry.dart';

/// A part of the picture of a stream, drawn at its own size: one picture pixel is
/// one pixel of the screen, so that the text of the other computer is as sharp as it
/// was drawn. It fills its parent, and what lies outside the part is not shown.
///
/// [picturePx] is the size of the stream's picture and [region] the part of it this
/// shows (a window's content, or a menu), both in pixels of the picture; [pixelRatio]
/// is how many pixels of this screen make a logical pixel.
///
/// [stretch] is how much larger (or smaller) the part is drawn than it is: the picture is
/// stretched to fill the view while the window has just been resized, and the other computer
/// has not laid it out at the new size yet (see [windowStretchOf]).
///
/// The corners of the part are cut to [cornerPx]. A window of a Mac is captured as a
/// rectangle with black outside its rounded corners, and its corners can be rounder
/// than the ones it is cut to here; what is black there is painted over, so that no
/// black is left in the corners of the window: with the row of the picture that lies
/// just inside the corner, stretched up to the edge. (A row, not a column: the buttons
/// of a window are in the corner, a little in from the left, and a column would draw
/// them out into it.)
class AppWindowPicture extends StatelessWidget {
  const AppWindowPicture({
    super.key,
    required this.session,
    required this.streamId,
    required this.picturePx,
    required this.region,
    required this.pixelRatio,
    this.cornerPx = 0,
    this.stretch = const Offset(1, 1),
    this.textureId,
    this.showFailure = true,
  });

  final RemoteSession session;
  final int streamId;
  final Size picturePx;
  final Rect region;
  final double pixelRatio;
  final double cornerPx;
  final Offset stretch;
  final int? textureId;

  /// Whether this picture displays the failure itself.
  final bool showFailure;

  @override
  Widget build(BuildContext context) {
    final ratio = pixelRatio <= 0 ? 1.0 : pixelRatio;
    final (sx, sy) = (stretch.dx, stretch.dy);
    final shown = Size(region.width / ratio * sx, region.height / ratio * sy);
    final frame = Rect.fromLTWH(
      -region.left / ratio * sx,
      -region.top / ratio * sy,
      picturePx.width / ratio * sx,
      picturePx.height / ratio * sy,
    );
    final radius = cornerPx / ratio;
    final fill = math.min(radius * kAppCornerFillFactor, math.min(shown.width, shown.height) / 2);
    Widget picture({bool showFailure = true}) => DisplayPicture(
      session: session,
      displayId: streamId,
      showFailure: showFailure,
      failureText: appWindowFailureText,
      presentedTextureId: textureId,
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fromRect(
          rect: frame,
          child: picture(showFailure: showFailure),
        ),
        if (radius > 0 && fill > 1)
          for (final corner in _Corner.values) _patch(corner, fill, shown, frame, picture),
      ],
    );
  }

  /// The corner [corner] painted over outside a circle of radius [size] in the corner:
  /// with the row of the picture next to the patch, stretched across it.
  Widget _patch(
    _Corner corner,
    double size,
    Size shown,
    Rect frame,
    Widget Function({bool showFailure}) picture,
  ) {
    final left = corner.right ? shown.width - size : 0.0;
    final top = corner.bottom ? shown.height - size : 0.0;
    // The row that is stretched is the one on the inner edge of the patch.
    final inner = corner.bottom ? top : top + size;
    return Positioned(
      left: left,
      top: top,
      width: size,
      height: size,
      child: ClipPath(
        clipper: _CornerClipper(corner, size),
        child: Stack(
          children: [
            Positioned(
              left: frame.left - left,
              top: frame.top - top,
              width: frame.width,
              height: frame.height,
              child: Transform(
                transform: Matrix4.diagonal3Values(1, math.max(4, size * 4), 1),
                origin: Offset(0, inner - frame.top),
                child: picture(showFailure: false),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Paints the crop that belongs to the texture's presented layout.
class AppStageWindowPicture extends StatelessWidget {
  const AppStageWindowPicture({
    super.key,
    required this.session,
    required this.window,
    required this.pixelRatio,
    required this.cornerPx,
  });

  final RemoteSession session;
  final AppViewWindow window;
  final double pixelRatio;
  final double cornerPx;

  @override
  Widget build(BuildContext context) {
    final stream = window.streamId;
    if (stream == null || session is! AppViewStagePresentation) return const SizedBox.expand();
    final presentation = session as AppViewStagePresentation;
    final picture = StreamBuilder<void>(
      stream: presentation.appStageFrameChanges,
      builder: (context, _) {
        // The session pairs video with the original inventory before submission.
        // The local window size can already be from a different inventory.
        final frame = presentation.appStageFrame(stream);
        final crop = frame?.crops[window.windowId];
        if (frame == null || crop == null) return const SizedBox.expand();
        return LayoutBuilder(
          builder: (context, box) => AppWindowPicture(
            session: session,
            streamId: stream,
            textureId: frame.textureId,
            picturePx: frame.size,
            region: crop,
            pixelRatio: pixelRatio,
            cornerPx: cornerPx,
            stretch: Offset(
              box.maxWidth * pixelRatio / crop.width,
              box.maxHeight * pixelRatio / crop.height,
            ),
            showFailure: false,
          ),
        );
      },
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        picture,
        // Use the window's bounds so the crop cannot clip the message.
        DisplayFailureLayer(
          session: session,
          displayId: stream,
          failureText: appWindowFailureText,
        ),
      ],
    );
  }
}

enum _Corner {
  topLeft(false, false),
  topRight(true, false),
  bottomLeft(false, true),
  bottomRight(true, true);

  const _Corner(this.right, this.bottom);

  final bool right;
  final bool bottom;
}

/// The part of a square at a corner that lies outside the circle of the square's size
/// that touches both of its sides at that corner: what a window with round corners
/// does not have.
class _CornerClipper extends CustomClipper<Path> {
  const _CornerClipper(this.corner, this.size);

  final _Corner corner;
  final double size;

  @override
  Path getClip(Size _) {
    final center = Offset(corner.right ? 0 : size, corner.bottom ? 0 : size);
    return Path.combine(
      PathOperation.difference,
      Path()..addRect(Rect.fromLTWH(0, 0, size, size)),
      Path()..addOval(Rect.fromCircle(center: center, radius: size)),
    );
  }

  @override
  bool shouldReclip(_CornerClipper old) => old.corner != corner || old.size != size;
}
