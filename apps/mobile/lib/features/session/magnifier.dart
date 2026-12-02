import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart' show RemoteCursor, RemoteSession;
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../collab/ink_layer.dart';
import '../collab/session_ink.dart';
import 'remote_picture.dart';
import 'session_live.dart';
import 'touch_engine.dart';
import 'view_controller.dart';

/// Radius of the magnifier and the gap between it and the pointer it shows.
const double kLoupeRadius = 52;
const double kLoupeGap = 14;

/// How much bigger than the picture on the screen the magnifier shows it.
const double kLoupeZoom = 2;

/// Room the magnifier keeps to the edge of the view, and to the pad of a finger.
const double _kEdge = 6;
const double _kFingerRadius = 30;

/// The ring while the button is held, on a light theme: a clear amber, as the
/// ring is on the picture, not on the page.
const Color _kHoldLight = Color(0xFFE38B00);

/// Where the centre of the magnifier goes, in view space, for a finger at
/// [finger] steering a pointer at [pointer].
///
/// It sits above the pointer, so that the hand covers neither. Where there is
/// no room above (the finger is near the top of the view) it moves to the side
/// the pointer is on, the one away from the finger, as far out as it takes to
/// clear the finger's pad, and failing that to the other side. It always stays
/// inside [viewport].
Offset loupeCentre({required Offset finger, required Offset pointer, required Size viewport}) {
  const r = kLoupeRadius;
  const step = r + kLoupeGap;
  const inset = r + _kEdge;
  Offset keep(Offset c) => Offset(
    c.dx.clamp(inset, math.max(inset, viewport.width - inset)).toDouble(),
    c.dy.clamp(inset, math.max(inset, viewport.height - inset)).toDouble(),
  );
  // Clear of the pointer it shows, and of the pad of the finger.
  bool fits(Offset c) =>
      (c - pointer).distance >= r + 4 && (c - finger).distance >= r + _kFingerRadius;

  final above = keep(pointer.translate(0, -step));
  if (fits(above)) return above;
  final away = pointer.dx != finger.dx
      ? (pointer.dx > finger.dx ? 1.0 : -1.0)
      : (finger.dx < viewport.width / 2 ? 1.0 : -1.0);
  for (final side in [away, -away]) {
    for (var out = step; out <= step + 120; out += 8) {
      final c = keep(pointer.translate(side * out, 0));
      if (fits(c)) return c;
    }
  }
  return above;
}

/// The magnifier of a long press: it shows the remote picture round the cursor,
/// [kLoupeZoom] times bigger, in a ring above the cursor (or beside it where
/// there is no room, and out of the finger's way). The cursor is drawn in its
/// middle. The ring changes colour (and says so) once the finger slides and the
/// left button is held; before that it says that lifting right clicks.
///
/// It reads the same texture as the picture; nothing is captured or decoded
/// for it.
class MagnifierLoupe extends StatelessWidget {
  const MagnifierLoupe({
    super.key,
    required this.session,
    required this.live,
    required this.view,
    required this.engine,
    this.ink,
  });

  final RemoteSession session;
  final SessionLive live;
  final RemoteViewController view;
  final TouchEngine engine;

  /// What the others drew, shown in the ring as well.
  final SessionInk? ink;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([engine, view]),
    builder: (context, _) {
      final m = engine.magnifier;
      if (m == null || !view.hasPicture) return const SizedBox.shrink();
      final centre = loupeCentre(finger: m.finger, pointer: m.pointer, viewport: view.viewport);
      final calm = MediaQuery.disableAnimationsOf(context);
      return IgnorePointer(
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(
              left: centre.dx - kLoupeRadius,
              top: centre.dy - kLoupeRadius,
              width: 2 * kLoupeRadius,
              height: 2 * kLoupeRadius,
              child: TweenAnimationBuilder<double>(
                key: const ValueKey('loupe'),
                tween: Tween(begin: 0.6, end: 1),
                duration: calm ? Duration.zero : const Duration(milliseconds: 160),
                curve: Curves.easeOutBack,
                builder: (context, v, child) => Opacity(
                  opacity: v.clamp(0, 1),
                  child: Transform.scale(scale: v, child: child),
                ),
                child: _Loupe(
                  session: session,
                  live: live,
                  view: view,
                  engine: engine,
                  stage: m.stage,
                  ink: ink,
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _Loupe extends StatelessWidget {
  const _Loupe({
    required this.session,
    required this.live,
    required this.view,
    required this.engine,
    required this.stage,
    this.ink,
  });

  final RemoteSession session;
  final SessionLive live;
  final RemoteViewController view;
  final TouchEngine engine;
  final MagnifierStage stage;
  final SessionInk? ink;

  /// Where the picture lies inside the ring: the remote point under the cursor
  /// in the middle.
  Rect _picture() {
    final s = view.scale * kLoupeZoom;
    final at = engine.cursor;
    return Rect.fromLTWH(
      kLoupeRadius - at.dx * s,
      kLoupeRadius - at.dy * s,
      view.remote.width * s,
      view.remote.height * s,
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final holding = stage == MagnifierStage.dragging;
    final colour = holding ? (t.isDark ? t.warning : _kHoldLight) : t.accent;
    return DecoratedBox(
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        boxShadow: [BoxShadow(color: Color(0x66000000), blurRadius: 12, offset: Offset(0, 3))],
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          ClipOval(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(color: t.videoBackdrop),
                RemotePicture(
                  session: session,
                  live: live,
                  rect: _picture,
                  repaint: Listenable.merge([view, engine]),
                ),
                if (ink case final ink?)
                  InkInLoupe(
                    ink: ink,
                    live: live,
                    view: view,
                    picture: _picture,
                    repaint: Listenable.merge([view, engine]),
                  ),
                CustomPaint(
                  painter: _LoupeCursorPainter(
                    cursor: live.cursor,
                    // The pointer keeps its size: it is the content that is magnified.
                    scale: cursorDrawScale(view),
                  ),
                ),
              ],
            ),
          ),
          // A white rim outside the coloured ring, so that the ring shows on dark
          // and on light windows alike.
          DecoratedBox(
            key: ValueKey('loupe-${stage.name}'),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: const Color(0xE6FFFFFF), width: 2),
            ),
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: colour, width: holding ? 5 : 3),
                ),
              ),
            ),
          ),
          Align(
            // In the upper half, where an arrow pointer (which hangs down from its
            // tip in the middle) does not reach.
            alignment: const Alignment(0, -0.55),
            child: _StageTag(
              colour: colour,
              text: holding
                  ? context.l10n.sessionLoupeHolding
                  : context.l10n.sessionLoupeRightClick,
              textColour: holding ? const Color(0xFF2A1A00) : t.onAccent,
            ),
          ),
        ],
      ),
    );
  }
}

/// The word that says what the ring stands for (a right click on lift, or the
/// button held), so that the state is not told by colour alone.
class _StageTag extends StatelessWidget {
  const _StageTag({required this.colour, required this.text, required this.textColour});

  final Color colour;
  final String text;
  final Color textColour;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      label: text,
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(color: colour, borderRadius: BorderRadius.circular(99)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          child: Text(
            text,
            maxLines: 1,
            style: Theme.of(
              context,
            ).textTheme.labelSmall!.copyWith(color: textColour, fontWeight: FontWeight.w700),
          ),
        ),
      ),
    );
  }
}

/// The remote pointer with its tip in the middle of the ring.
class _LoupeCursorPainter extends CustomPainter {
  _LoupeCursorPainter({required this.cursor, required this.scale}) : super(repaint: cursor);

  final StreamValue<RemoteCursor> cursor;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) =>
      paintRemoteCursor(canvas, cursor.value, size.center(Offset.zero), scale);

  @override
  bool shouldRepaint(_LoupeCursorPainter old) => old.scale != scale;
}
