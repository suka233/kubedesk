import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';

import 'session_live.dart';
import 'view_controller.dart';

/// Smallest drawn size of the cursor, relative to its bitmap. The bitmap is in
/// remote pixels, which are tiny on a phone screen.
const double kMinCursorScale = 1.2;

/// How many view pixels one pixel of the cursor's bitmap takes. The cursor keeps
/// its size when the picture is zoomed (it is the picture that gets bigger, not
/// the pointer on top of it), and is never drawn smaller than
/// [kMinCursorScale].
double cursorDrawScale(RemoteViewController view) => math.max(view.fitScale, kMinCursorScale);

/// Most the cursor is taken to reach beyond its hotspot on one side, so that a
/// huge bitmap does not take the whole screen.
const double kMaxCursorReach = 64;

/// How far the cursor drawn at [scale] reaches beyond its hotspot on each side,
/// in view pixels: the room the hotspot needs for the whole cursor to be seen.
EdgeInsets cursorReach(RemoteCursor cursor, double scale) {
  double side(double v) => (v * scale).clamp(0, kMaxCursorReach).toDouble();
  final shape = cursor.shape;
  if (shape == null) return EdgeInsets.fromLTRB(0, 0, side(_kArrowWidth), side(_kArrowHeight));
  final h = cursor.hotspot;
  return EdgeInsets.fromLTRB(
    side(h.dx),
    side(h.dy),
    side(shape.width - h.dx),
    side(shape.height - h.dy),
  );
}

/// Size of the plain arrow that is drawn without a bitmap.
const double _kArrowWidth = 12;
const double _kArrowHeight = 19.5;

/// The remote picture drawn into [rect], a place in the view space of the
/// parent. Frames come from the native texture when the session has one,
/// otherwise from its frame stream. Every copy of it reads the same texture,
/// nothing is copied or decoded again.
///
/// [rect] is asked whenever [repaint] notifies.
class RemotePicture extends StatelessWidget {
  const RemotePicture({
    super.key,
    required this.session,
    required this.live,
    required this.rect,
    required this.repaint,
  });

  final RemoteSession session;
  final SessionLive live;
  final Rect Function() rect;
  final Listenable repaint;

  @override
  Widget build(BuildContext context) {
    final texture = session.textureId;
    if (texture != null) {
      return ListenableBuilder(
        listenable: repaint,
        builder: (context, _) {
          final r = rect();
          return Stack(
            fit: StackFit.expand,
            children: [
              if (!r.isEmpty)
                Positioned.fromRect(
                  rect: r,
                  child: Texture(textureId: texture),
                ),
            ],
          );
        },
      );
    }
    return RepaintBoundary(
      child: CustomPaint(
        painter: _FramePainter(
          session: session,
          rect: rect,
          repaint: Listenable.merge([repaint, live.frames]),
        ),
        size: Size.infinite,
      ),
    );
  }
}

class _FramePainter extends CustomPainter {
  _FramePainter({required this.session, required this.rect, required Listenable repaint})
    : super(repaint: repaint);

  final RemoteSession session;
  final Rect Function() rect;

  @override
  void paint(Canvas canvas, Size size) {
    final image = session.latestFrame;
    final dst = rect();
    if (image == null || dst.isEmpty) return;
    final src = Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());
    final paint = Paint()
      ..isAntiAlias = false
      ..filterQuality = (dst.width - src.width).abs() > 0.5
          ? FilterQuality.medium
          : FilterQuality.none;
    canvas.drawImageRect(image, src, dst, paint);
  }

  @override
  bool shouldRepaint(_FramePainter old) => old.session != session || old.rect() != rect();
}

/// Draws the cursor with its hotspot at [at]; one pixel of its bitmap
/// takes [scale] view pixels. Without a bitmap it is the plain arrow.
void paintRemoteCursor(Canvas canvas, RemoteCursor cursor, Offset at, double scale) {
  final shape = cursor.shape;
  if (shape != null) {
    final dst = Rect.fromLTWH(
      at.dx - cursor.hotspot.dx * scale,
      at.dy - cursor.hotspot.dy * scale,
      shape.width * scale,
      shape.height * scale,
    );
    canvas.drawImageRect(
      shape,
      Rect.fromLTWH(0, 0, shape.width.toDouble(), shape.height.toDouble()),
      dst,
      Paint()..filterQuality = FilterQuality.medium,
    );
    return;
  }
  final path = Path()
    ..moveTo(0, 0)
    ..lineTo(0, 17)
    ..lineTo(4.2, 13.2)
    ..lineTo(7, 19.5)
    ..lineTo(9.6, 18.4)
    ..lineTo(6.8, 12.2)
    ..lineTo(12, 12.2)
    ..close();
  canvas
    ..save()
    ..translate(at.dx, at.dy)
    ..scale(scale)
    ..drawPath(path, Paint()..color = const Color(0xFFFFFFFF))
    ..drawPath(
      path,
      Paint()
        ..color = const Color(0xFF111111)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..strokeJoin = StrokeJoin.round,
    )
    ..restore();
}
