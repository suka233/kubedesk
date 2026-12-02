import 'dart:math' as math;
import 'dart:ui';

/// How the remote picture is fitted into the available area.
enum VideoScaleMode {
  /// Keep the aspect ratio and fit inside the area (letterbox).
  fit,

  /// One remote pixel per logical pixel; scrolls when larger than the area.
  original,

  /// Fill the whole area, ignoring the aspect ratio.
  stretch,
}

/// Geometry of the remote picture inside its canvas.
///
/// The canvas is the viewport for [VideoScaleMode.fit] and
/// [VideoScaleMode.stretch]. For [VideoScaleMode.original] it is at least as
/// large as the picture: the viewport is a window onto it and the scroll offset
/// is added by the caller before mapping a pointer position.
class VideoLayout {
  const VideoLayout._(this.remote, this.canvas, this.picture);

  /// Computes the layout for a remote display of [remote] pixels shown in a
  /// [viewport].
  factory VideoLayout.compute({
    required Size remote,
    required Size viewport,
    required VideoScaleMode mode,
  }) {
    switch (mode) {
      case VideoScaleMode.stretch:
        return VideoLayout._(remote, viewport, Offset.zero & viewport);
      case VideoScaleMode.fit:
        if (remote.isEmpty || viewport.isEmpty) {
          return VideoLayout._(remote, viewport, Rect.zero);
        }
        final scale = math.min(
          viewport.width / remote.width,
          viewport.height / remote.height,
        );
        final size = Size(remote.width * scale, remote.height * scale);
        final origin = Offset(
          (viewport.width - size.width) / 2,
          (viewport.height - size.height) / 2,
        );
        return VideoLayout._(remote, viewport, origin & size);
      case VideoScaleMode.original:
        final canvas = Size(
          math.max(remote.width, viewport.width),
          math.max(remote.height, viewport.height),
        );
        final origin = Offset(
          (canvas.width - remote.width) / 2,
          (canvas.height - remote.height) / 2,
        );
        return VideoLayout._(remote, canvas, origin & remote);
    }
  }

  /// Remote display size in remote pixels.
  final Size remote;

  /// Size of the surface the picture is drawn on.
  final Size canvas;

  /// Where the picture lies on the canvas.
  final Rect picture;

  /// Canvas pixels per remote pixel, horizontally.
  double get scaleX => remote.width == 0 ? 1 : picture.width / remote.width;

  /// Canvas pixels per remote pixel, vertically.
  double get scaleY => remote.height == 0 ? 1 : picture.height / remote.height;

  /// Whether a canvas point lies on the picture (not in the letterbox).
  bool hits(Offset canvasPoint) => picture.contains(canvasPoint);

  /// Converts a canvas point to remote display pixels, clamped to the display.
  Offset toRemote(Offset canvasPoint) {
    if (picture.isEmpty) return Offset.zero;
    final x = (canvasPoint.dx - picture.left) / scaleX;
    final y = (canvasPoint.dy - picture.top) / scaleY;
    return Offset(
      x.clamp(0.0, math.max(0, remote.width - 1)).toDouble(),
      y.clamp(0.0, math.max(0, remote.height - 1)).toDouble(),
    );
  }

  /// Converts remote display pixels to a canvas point.
  Offset toCanvas(Offset remotePoint) => Offset(
    picture.left + remotePoint.dx * scaleX,
    picture.top + remotePoint.dy * scaleY,
  );

  /// Scale applied to the cursor bitmap and wheel deltas; the mean of both axes.
  double get meanScale => (scaleX + scaleY) / 2;
}
