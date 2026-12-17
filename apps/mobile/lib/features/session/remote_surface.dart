import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../collab/collab_overlay.dart';
import '../collab/follow_ui.dart';
import '../collab/ink_layer.dart';
import '../collab/session_collab.dart';
import '../collab/session_follow.dart';
import '../collab/session_ink.dart';
import 'magnifier.dart';
import 'remote_picture.dart';
import 'second_screen_input.dart';
import 'session_live.dart';
import 'touch_echo.dart';
import 'touch_engine.dart';
import 'view_controller.dart';

/// The remote picture with the cursor, driven by finger input.
///
/// The widget lays the picture out through [view], forwards every touch to
/// [engine] and paints. Frames come from the native texture when the session
/// has one, otherwise from its frame stream.
class RemoteSurface extends StatelessWidget {
  const RemoteSurface({
    super.key,
    required this.session,
    required this.live,
    required this.view,
    required this.engine,
    this.showRemoteCursor = true,
    this.windowSize,
    this.collab,
    this.follow,
    this.ink,
    this.secondScreenInput,
  });

  final RemoteSession session;
  final SessionLive live;
  final RemoteViewController view;
  final TouchEngine engine;
  final SecondScreenInput? secondScreenInput;

  /// Draw the cursor. Off, nothing marks where the next click lands.
  final bool showRemoteCursor;

  /// Size in remote pixels of the window the picture shows (the window
  /// workspace). Null shows the display, which has the size [live] reports.
  final Size? windowSize;

  /// The other people on the computer; null where the session has no
  /// collaboration. Nothing of it is drawn while this phone is the only controller.
  final SessionCollab? collab;

  /// Whether the picture follows whoever operates; the picture fades in when it goes to
  /// another display. Null where the session has no collaboration.
  final SessionFollow? follow;

  /// What the others drew on the picture; null where the session has no shared whiteboard. It
  /// is not drawn in a window: the strokes are those of a display.
  final SessionInk? ink;

  Size? _remoteSize() {
    if (windowSize case final size?) return size;
    final display = live.currentDisplay;
    final size = display == null ? null : Size(display.width.toDouble(), display.height.toDouble());
    if (session case final SessionFrameGeometry presentation when secondScreenInput != null) {
      if (presentation.presentedFrameSize case final picture?
          when size == null || !secondScreenPictureMatches(picture, size)) {
        return picture;
      }
    }
    if (size != null) return size;
    final f = session.latestFrame;
    if (f != null) return Size(f.width.toDouble(), f.height.toDouble());
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return LayoutBuilder(
      builder: (context, constraints) {
        final input = secondScreenInput;
        final size = _remoteSize() ?? Size.zero;
        if (input == null) {
          view.configure(viewport: constraints.biggest, remote: size);
        } else {
          input.configure(constraints.biggest, size);
        }
        final listener = Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown:
              input?.pointerDown ??
              (e) => engine.pointerDown(e.pointer, e.localPosition, e.timeStamp),
          onPointerMove:
              input?.pointerMove ??
              (e) => engine.pointerMove(e.pointer, e.localPosition, e.timeStamp),
          onPointerUp: input?.pointerUp ?? (e) => engine.pointerUp(e.pointer, e.timeStamp),
          onPointerCancel: input?.pointerCancel ?? (e) => engine.pointerCancel(e.pointer),
          onPointerHover: input?.pointerHover,
          onPointerSignal: input?.pointerSignal,
          onPointerPanZoomUpdate: input?.trackpadScroll,
          child: ColoredBox(
            color: t.videoBackdrop,
            child: ClipRect(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  RemotePicture(
                    session: session,
                    live: live,
                    rect: () => view.picture,
                    repaint: view,
                  ),
                  if (ink case final ink? when windowSize == null)
                    InkLayer(ink: ink, live: live, view: view, collab: collab),
                  if (showRemoteCursor)
                    IgnorePointer(
                      child: RepaintBoundary(
                        child: CustomPaint(
                          painter: CursorPainter(
                            view: view,
                            engine: engine,
                            cursor: live.cursor,
                          ),
                        ),
                      ),
                    ),
                  TouchEchoLayer(engine: engine),
                  if (collab case final collab? when windowSize == null)
                    CollabOverlay(
                      collab: collab,
                      live: live,
                      view: view,
                      engine: engine,
                      showCursor: showRemoteCursor,
                    ),
                  if (follow case final follow?) FollowVeil(follow: follow),
                  MagnifierLoupe(
                    session: session,
                    live: live,
                    view: view,
                    engine: engine,
                    ink: windowSize == null ? ink : null,
                  ),
                ],
              ),
            ),
          ),
        );
        return input == null ? listener : MouseRegion(onExit: input.pointerExit, child: listener);
      },
    );
  }
}

/// Draws the cursor where the engine put it, so that it follows the finger
/// without waiting for the round trip. Its shape, and whether it is shown at
/// all, are what the other computer reports, except that a cursor a finger has
/// just moved is shown even when the other computer's pointer is hidden.
class CursorPainter extends CustomPainter {
  /// [cursor] is what the other computer reports: the shape and whether to draw it.
  CursorPainter({required this.view, required this.engine, required this.cursor})
    : super(repaint: Listenable.merge([view, engine, cursor]));

  final RemoteViewController view;
  final TouchEngine engine;
  final StreamValue<RemoteCursor> cursor;

  @override
  void paint(Canvas canvas, Size size) {
    final c = cursor.value;
    final shown = c.visible || (engine.shownDespiteHidden && !engine.independentPointer);
    if (!shown || !view.hasPicture) return;
    // While somebody else holds the mouse the cursor drawn here is theirs, where
    // the other computer says it is; the phone's own pointer is drawn apart.
    if (engine.independentPointer && c.position == Offset.zero) return;
    final at = view.toView(engine.independentPointer ? c.position : engine.cursor);
    if (!(Offset.zero & size).inflate(24).contains(at)) return;
    paintRemoteCursor(canvas, c, at, cursorDrawScale(view));
  }

  @override
  bool shouldRepaint(CursorPainter old) => old.view != view || old.engine != engine;
}
