import 'dart:ui';

import '_seamless_harness.dart';

/// Where macOS draws its sharing badge on a captured window, in points from the window's
/// top-left corner: a pill about as wide as the window buttons and a little taller, a few
/// points in from the left edge. (Measured on a capture of a window that was being shared.)
const Rect kSharingBadge = Rect.fromLTWH(7, 8, 66, 20);

/// A Mac that draws the sharing badge over every picture it sends: a grey pill with a
/// screen and a person in it, which covers the window buttons of the picture.
class BadgeMac extends SeamlessMac {
  BadgeMac({
    super.appView,
    super.titleBar,
    super.peerName,
    super.peerId,
    this.dark = false,
    this.pixelsPerPoint = 2,
  });

  /// The window is drawn with a dark title bar, and the badge with it.
  final bool dark;

  /// Pixels of the picture to the point.
  final double pixelsPerPoint;

  final Expando<Image> _stamped = Expando<Image>();

  @override
  Image? latestFrameForDisplay(int displayId) {
    final frame = super.latestFrameForDisplay(displayId);
    if (frame == null) return null;
    return _stamped[frame] ??= _stamp(frame);
  }

  Image _stamp(Image frame) {
    final recorder = PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImage(frame, Offset.zero, Paint());
    paintSharingBadge(canvas, kSharingBadge, pixelsPerPoint, dark: dark);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(frame.width, frame.height);
    picture.dispose();
    return image;
  }
}

/// Draws the badge at [at] (points) on [canvas], at [scale] pixels to the point.
void paintSharingBadge(Canvas canvas, Rect at, double scale, {required bool dark}) {
  final rect = Rect.fromLTWH(at.left * scale, at.top * scale, at.width * scale, at.height * scale);
  final pill = RRect.fromRectAndRadius(rect, Radius.circular(rect.height / 2));
  canvas.drawRRect(pill, Paint()..color = dark ? const Color(0xFF5B5B60) : const Color(0xFFD3D3D6));
  final ink = Paint()
    ..color = dark ? const Color(0xFFD8D8DC) : const Color(0xFF6C6C70)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.4 * scale / 2;
  final s = scale;
  // A screen...
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromLTWH(rect.left + 21 * s, rect.top + 5 * s, 14 * s, 10 * s),
      Radius.circular(1.5 * s),
    ),
    ink,
  );
  // ...and a person in front of it.
  final fill = Paint()..color = ink.color;
  canvas.drawCircle(Offset(rect.left + 34 * s, rect.top + 8.5 * s), 1.6 * s, fill);
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromLTWH(rect.left + 31.5 * s, rect.top + 11 * s, 5 * s, 4 * s),
      Radius.circular(2 * s),
    ),
    fill,
  );
}
