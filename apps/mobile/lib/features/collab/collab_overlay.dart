import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';
import '../../shell/mobile_prefs.dart' show TouchMode;
import '../session/session_live.dart';
import '../session/touch_engine.dart';
import '../session/view_controller.dart';
import 'collab_labels.dart';
import 'collab_paint.dart';
import 'collab_palette.dart';
import 'collab_scene.dart';
import 'session_collab.dart';

/// What is drawn over the picture for the other people: their pointers with a
/// name, the rings of an indication, a tag for whoever holds the real cursor, and
/// this phone's own pointer while it only points. It takes no touches.
class CollabOverlay extends StatefulWidget {
  const CollabOverlay({
    super.key,
    required this.collab,
    required this.live,
    required this.view,
    required this.engine,
    this.showCursor = true,
  });

  final SessionCollab collab;
  final SessionLive live;
  final RemoteViewController view;
  final TouchEngine engine;

  /// The real cursor is drawn at all (its tag is then drawn too).
  final bool showCursor;

  @override
  State<CollabOverlay> createState() => _CollabOverlayState();
}

class _CollabOverlayState extends State<CollabOverlay> with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  TagPainter _tags = TagPainter();
  TextStyle? _tagFont;

  CollabScene get _scene => widget.collab.scene;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((_) => _frame());
    _scene.addListener(_wake);
    _wake();
  }

  @override
  void didUpdateWidget(CollabOverlay old) {
    super.didUpdateWidget(old);
    if (old.collab != widget.collab) {
      old.collab.scene.removeListener(_wake);
      _scene.addListener(_wake);
      _wake();
    }
  }

  @override
  void dispose() {
    _scene.removeListener(_wake);
    _ticker.dispose();
    super.dispose();
  }

  /// A sample or an indication arrived: frames are needed until it has faded.
  void _wake() {
    if (_scene.animating && !_ticker.isActive && mounted) unawaited(_ticker.start());
  }

  void _frame() {
    // Advancing notifies the painter; the notification of an idle scene is the
    // last one, and with nothing left to move the ticker rests.
    _scene.advance();
    if (!_scene.animating && _ticker.isActive) _ticker.stop();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).brightness;
    final l = context.l10n;
    // Tags are drawn with the font of the app.
    final font = Theme.of(context).textTheme.labelMedium;
    if (font != _tagFont) {
      _tagFont = font;
      _tags = TagPainter(font ?? const TextStyle());
    }
    final reduced = MediaQuery.disableAnimationsOf(context);
    _scene.smooth = !reduced;
    return IgnorePointer(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: CollabPainter(
            collab: widget.collab,
            live: widget.live,
            view: widget.view,
            engine: widget.engine,
            tags: _tags,
            brightness: t,
            reducedMotion: reduced,
            showCursor: widget.showCursor,
            you: l.collabYou,
            displayName: (index) => l.collabDisplayNumber(index),
            elsewhere: (name, display) => l.collabElsewhere(name, display),
            nameOf: (p) => participantName(l, p),
          ),
          size: Size.infinite,
        ),
      ),
    );
  }
}

/// Paints the overlay of [CollabOverlay].
class CollabPainter extends CustomPainter {
  CollabPainter({
    required this.collab,
    required this.live,
    required this.view,
    required this.engine,
    required this.tags,
    required this.brightness,
    required this.reducedMotion,
    required this.showCursor,
    required this.you,
    required this.displayName,
    required this.elsewhere,
    required this.nameOf,
  }) : super(repaint: Listenable.merge([collab.scene, collab, view, engine, live.cursor]));

  final SessionCollab collab;
  final SessionLive live;
  final RemoteViewController view;
  final TouchEngine engine;
  final TagPainter tags;
  final Brightness brightness;
  final bool reducedMotion;
  final bool showCursor;
  final String you;
  final String Function(int number) displayName;
  final String Function(String name, String display) elsewhere;
  final String Function(CollaborationParticipant person) nameOf;

  /// Where on the picture a fraction pair of the display lies, in view space.
  Offset _toView(Offset fraction) =>
      view.toView(Offset(fraction.dx * view.remote.width, fraction.dy * view.remote.height));

  /// Whether a point reported for [displayId] is on the display on screen. A
  /// session that does not list its displays shows the only one there is.
  bool _onShown(int displayId) {
    final current = live.currentDisplay;
    return current == null || current.id == displayId;
  }

  /// The tag next to a pointer sits down and to the right of the tip.
  static const Offset _tagOffset = Offset(13, 17);

  @override
  void paint(Canvas canvas, Size size) {
    if (!collab.multi || !view.hasPicture) return;
    final scene = collab.scene;
    final now = scene.now;
    final bounds = (Offset.zero & size).inflate(28);

    final elsewhereHints = <(CollaborationParticipant, int)>[];
    final tracks = scene.tracks.toList()..sort((a, b) => a.lastMove.compareTo(b.lastMove));
    for (final track in tracks) {
      final person = collab.person(track.participantId);
      final alpha = track.alphaAt(now);
      if (person == null || alpha <= 0) continue;
      if (!_onShown(track.displayId)) {
        elsewhereHints.add((person, track.displayId));
        continue;
      }
      final at = _toView(track.shown);
      if (!bounds.contains(at)) continue;
      final look = ParticipantLook.of(person, brightness);
      paintPointerArrow(canvas, at, look.fill, opacity: alpha);
      tags.paint(
        canvas,
        nameOf(person),
        at + _tagOffset,
        fill: look.fill,
        on: look.on,
        alpha: alpha,
      );
    }

    for (final ripple in scene.ripples) {
      if (!_onShown(ripple.displayId)) continue;
      final person = collab.person(ripple.participantId);
      if (person == null) continue;
      _paintRipple(canvas, ripple, person, now);
    }

    _paintRealCursorTag(canvas);
    _paintMine(canvas);
    _paintElsewhere(canvas, size, elsewhereHints);
  }

  void _paintRipple(Canvas canvas, Ripple ripple, CollaborationParticipant person, Duration now) {
    final look = ParticipantLook.of(person, brightness);
    final centre = _toView(ripple.at);
    final age = now - ripple.start;
    final life = kRippleLife.inMicroseconds;
    final progress = (age.inMicroseconds / life).clamp(0.0, 1.0);

    void ring(double radius, double alpha, double width) {
      if (alpha <= 0) return;
      canvas
        ..drawCircle(
          centre,
          radius,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = width + 2
            ..color = const Color(0xFFFFFFFF).withValues(alpha: 0.4 * alpha),
        )
        ..drawCircle(
          centre,
          radius,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = width
            ..color = look.fill.withValues(alpha: alpha),
        );
    }

    if (reducedMotion) {
      // One still ring that dims and goes, in place of the two that spread.
      ring(26, 0.95 * (1 - progress), 3);
    } else {
      for (var i = 0; i < 2; i++) {
        final delay = 0.18 * i;
        final p = ((progress - delay) / (1 - delay)).clamp(0.0, 1.0);
        if (progress < delay) continue;
        final eased = Curves.easeOutCubic.transform(p);
        ring(7 + 42 * eased, math.pow(1 - p, 1.3).toDouble() * 0.95, 3.2 - 1.6 * p);
      }
    }
    // A dot at the centre that is there at the start and gone before the end.
    final dot = (1 - progress * 1.6).clamp(0.0, 1.0);
    if (dot > 0) {
      canvas.drawCircle(centre, 4.5, Paint()..color = look.fill.withValues(alpha: dot));
    }
    final nameAlpha = ((kRippleName - age).inMicroseconds / 250000).clamp(0.0, 1.0);
    if (nameAlpha > 0) {
      final label = person.id == collab.selfId ? you : nameOf(person);
      final w = tags.widthOf(label);
      tags.paint(
        canvas,
        label,
        centre + Offset(-w / 2, 52 * (reducedMotion ? 0.55 : 1) + 2),
        fill: look.fill,
        on: look.on,
        alpha: nameAlpha,
      );
    }
  }

  /// The tag of whoever holds the real cursor, at its lower right. Not drawn
  /// while this phone holds it itself.
  void _paintRealCursorTag(Canvas canvas) {
    if (!showCursor || collab.iAmHolder) return;
    final holder = collab.holder;
    final c = live.cursor.value;
    if (holder == null || !c.visible) return;
    final Offset remote;
    if (engine.independentPointer) {
      if (c.position == Offset.zero) return;
      remote = c.position;
    } else {
      remote = engine.cursor;
    }
    final at = view.toView(remote);
    if (!(Offset.zero & view.viewport).inflate(20).contains(at)) return;
    // Clear of the cursor's own bitmap, whatever size it is drawn at.
    final shape = c.shape;
    final scale = math.max(view.fitScale, 1.2);
    final reachX = shape == null
        ? 14.0
        : ((shape.width - c.hotspot.dx) * scale * 0.5).clamp(12.0, 30.0);
    final reachY = shape == null
        ? 20.0
        : ((shape.height - c.hotspot.dy) * scale * 0.7).clamp(16.0, 34.0);
    final look = ParticipantLook.of(holder, brightness);
    tags.paint(
      canvas,
      nameOf(holder),
      at + Offset(reachX, reachY),
      fill: look.fill,
      on: look.on,
      alpha: 0.96,
    );
  }

  /// This phone's own pointer, while a click from here only points.
  void _paintMine(Canvas canvas) {
    // With the direct mode the finger is the pointer; there is no cursor of its own to show.
    if (!engine.independentPointer || engine.mode == TouchMode.direct) return;
    final me = collab.self;
    if (me == null) return;
    final at = view.toView(engine.cursor);
    if (!(Offset.zero & view.viewport).inflate(20).contains(at)) return;
    final look = ParticipantLook.of(me, brightness);
    paintPointerArrow(canvas, at, look.fill);
    // The name comes with the finger: at rest the colour says whose pointer it is,
    // and the tag of whoever holds the real cursor is not covered by it.
    if (engine.isTouching) {
      tags.paint(canvas, you, at + _tagOffset, fill: look.fill, on: look.on);
    }
  }

  /// A small mark at the left edge for each person whose pointer is on a display
  /// that is not the one on screen.
  void _paintElsewhere(Canvas canvas, Size size, List<(CollaborationParticipant, int)> hints) {
    if (hints.isEmpty) return;
    final displays = live.displays.value;
    var y = size.height * 0.34;
    for (final (person, displayId) in hints.take(3)) {
      final index = displays.indexWhere((d) => d.id == displayId);
      final label = elsewhere(nameOf(person), displayName(index < 0 ? 1 : index + 1));
      final look = ParticipantLook.of(person, brightness);
      tags.paint(canvas, label, Offset(8, y), fill: look.fill, on: look.on, alpha: 0.92);
      y += TagPainter.height + 6;
    }
  }

  @override
  bool shouldRepaint(CollabPainter old) =>
      old.collab != collab ||
      old.view != view ||
      old.engine != engine ||
      old.brightness != brightness ||
      old.reducedMotion != reducedMotion ||
      old.showCursor != showCursor ||
      old.you != you;
}
