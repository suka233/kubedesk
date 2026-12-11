import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'scroll_stick_controller.dart';

/// Size of the button in the toolbar.
const double kScrollStickButton = 48;

/// Extra room the pad has round the reach of the knob (the arrows are in it).
const double _kPadRim = 14;

/// Size of the knob that shows where the finger is.
const double _kKnob = 30;

/// The scroll stick in the toolbar: press and hold it, then slide the finger up,
/// down, left or right to scroll the other computer that way. The further the
/// finger is from where it touched, the faster it goes; lifting it stops it.
///
/// The finger is the stick: it goes where it likes from where it touched. While it
/// is on the button an indicator opens above the toolbar, where the hand does not
/// hide it (see [ScrollStickPad]): a knob that goes the way the finger goes, the
/// arrow of the direction it scrolls in and an arc for the speed. A tap only says
/// how it works ([onTap]).
class ScrollStickButton extends StatefulWidget {
  const ScrollStickButton({
    super.key,
    required this.controller,
    required this.onTap,
    this.enabled = true,
  });

  final ScrollStickController controller;

  /// A touch that did not slide: the owner says what the button is for.
  final VoidCallback onTap;

  /// False where nothing can be scrolled: the button is dimmed and takes no finger.
  final bool enabled;

  @override
  State<ScrollStickButton> createState() => _ScrollStickButtonState();
}

class _ScrollStickButtonState extends State<ScrollStickButton> {
  int? _pointer;
  Duration _down = Duration.zero;
  double _furthest = 0;
  OverlayEntry? _pad;

  bool get _pressed => _pointer != null;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onController);
  }

  @override
  void didUpdateWidget(ScrollStickButton old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_onController);
      widget.controller.addListener(_onController);
    }
    if (!widget.enabled && _pressed) _lift(cancel: true, rebuild: false);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onController);
    _pad?.remove();
    _pad?.dispose();
    super.dispose();
  }

  /// The controller let go by itself (view only, the app went away): the pad goes.
  void _onController() {
    if (_pressed && !widget.controller.pressed) _lift(cancel: true);
  }

  void _showPad() {
    final overlay = Overlay.of(context, rootOverlay: true);
    final controller = widget.controller;
    final button = context.findRenderObject()! as RenderBox;
    final anchor = button.localToGlobal(button.size.center(Offset.zero));
    _pad = OverlayEntry(
      builder: (context) =>
          ScrollStickPad(controller: controller, overlay: overlay.context, anchor: anchor),
    );
    overlay.insert(_pad!);
  }

  void _hidePad() {
    _pad?.remove();
    _pad?.dispose();
    _pad = null;
  }

  void _press(PointerDownEvent e) {
    if (_pressed || !widget.enabled) return;
    final room = MediaQuery.sizeOf(context).height - e.position.dy;
    if (!widget.controller.press(e.position, roomBelow: room)) return;
    setState(() => _pointer = e.pointer);
    _down = e.timeStamp;
    _furthest = 0;
    _showPad();
  }

  void _move(PointerMoveEvent e) {
    if (e.pointer != _pointer) return;
    widget.controller.move(e.position);
    _furthest = math.max(_furthest, (e.position - widget.controller.origin).distance);
  }

  void _up(PointerUpEvent e) {
    if (e.pointer != _pointer) return;
    final tapped = _furthest <= 6 && e.timeStamp - _down < const Duration(milliseconds: 500);
    _lift();
    if (tapped) widget.onTap();
  }

  void _cancel(PointerCancelEvent e) {
    if (e.pointer != _pointer) return;
    _lift(cancel: true);
  }

  /// [rebuild] is false where the widget is about to be built anyway.
  void _lift({bool cancel = false, bool rebuild = true}) {
    if (cancel) {
      widget.controller.cancel();
    } else {
      widget.controller.release();
    }
    _hidePad();
    if (!rebuild) {
      _pointer = null;
    } else if (mounted) {
      setState(() => _pointer = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final c = widget.controller;
    return Semantics(
      button: true,
      enabled: widget.enabled,
      label: l.sessionToolbarStick,
      hint: l.sessionStickHint,
      excludeSemantics: true,
      onTap: widget.enabled ? widget.onTap : null,
      onScrollUp: widget.enabled ? () => c.nudge(const Offset(0, -1)) : null,
      onScrollDown: widget.enabled ? () => c.nudge(const Offset(0, 1)) : null,
      onScrollLeft: widget.enabled ? () => c.nudge(const Offset(-1, 0)) : null,
      onScrollRight: widget.enabled ? () => c.nudge(const Offset(1, 0)) : null,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _press,
        onPointerMove: _move,
        onPointerUp: _up,
        onPointerCancel: _cancel,
        child: SizedBox(
          width: kScrollStickButton,
          height: kScrollStickButton,
          child: AnimatedContainer(
            key: const ValueKey('scroll-stick-button'),
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 120),
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _pressed ? t.accent : Colors.transparent,
              // A base for the stick: it tells the button from the plain ones.
              border: Border.all(color: _pressed ? t.accent : t.outline, width: 1.5),
            ),
            child: Center(
              child: CustomPaint(
                size: const Size.square(22),
                painter: _GlyphPainter(
                  color: !widget.enabled ? t.textTertiary : (_pressed ? t.onAccent : t.textPrimary),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A dot with a small arrow on each of its four sides.
class _GlyphPainter extends CustomPainter {
  const _GlyphPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final paint = Paint()..color = color;
    canvas.drawCircle(c, 3, paint);
    final reach = size.width / 2;
    for (var i = 0; i < 4; i++) {
      canvas
        ..save()
        ..translate(c.dx, c.dy)
        ..rotate(i * math.pi / 2)
        ..drawPath(
          Path()
            ..moveTo(0, -reach)
            ..lineTo(4.2, -reach + 5.6)
            ..lineTo(-4.2, -reach + 5.6)
            ..close(),
          paint,
        )
        ..restore();
    }
  }

  @override
  bool shouldRepaint(_GlyphPainter old) => old.color != color;
}

/// How far the knob of the indicator goes from the middle, for a push to the rim.
const double _kIndicatorRadius = 40;

/// Where the middle of the indicator is above the button, so that it is clear of the
/// toolbar and of the thumb that is on the button (a thumb that has slid up its
/// whole way still lies below the indicator's middle).
const double _kIndicatorLift = 88;

/// Room the indicator leaves to the edges of the screen.
const double _kIndicatorMargin = 8;

/// The indicator of the push, that is open above the stick's button while a finger
/// is on it: where the finger is, as seen from where it touched, and how hard it
/// pushes. The knob goes the way the finger goes, in proportion (a push to the
/// rim of the stick is a push to the rim here), the arrow of the direction that
/// scrolls lights up and an arc on the rim grows with the speed. It is clear of
/// the thumb, and always entirely on the screen.
class ScrollStickPad extends StatelessWidget {
  const ScrollStickPad({
    super.key,
    required this.controller,
    required this.overlay,
    required this.anchor,
  });

  final ScrollStickController controller;

  /// The context of the overlay the indicator is in, to turn the place of the button
  /// (which is in the coordinates of the screen) into the overlay's own.
  final BuildContext overlay;

  /// The middle of the stick's button, in the coordinates of the screen.
  final Offset anchor;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final box = overlay.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return const SizedBox.shrink();
    final calm = MediaQuery.disableAnimationsOf(context);
    final insets = MediaQuery.paddingOf(context);
    const half = _kIndicatorRadius + _kPadRim;
    const size = 2 * half;
    // Above the button, and held inside the screen (and what is safe of it).
    final from = box.globalToLocal(anchor);
    const margin = half + _kIndicatorMargin;
    final centre = Offset(
      from.dx.clamp(
        insets.left + margin,
        math.max(insets.left + margin, box.size.width - insets.right - margin),
      ),
      (from.dy - _kIndicatorLift).clamp(
        insets.top + margin,
        math.max(insets.top + margin, box.size.height - insets.bottom - margin),
      ),
    );
    final scale = _kIndicatorRadius / controller.config.stickRadius;
    return IgnorePointer(
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final knob = centre + controller.level * scale;
          return Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                key: const ValueKey('scroll-stick-pad'),
                left: centre.dx - half,
                top: centre.dy - half,
                width: size,
                height: size,
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: calm ? 1 : 0.82, end: 1),
                  duration: calm ? Duration.zero : const Duration(milliseconds: 130),
                  curve: Curves.easeOutBack,
                  builder: (context, grow, child) => Opacity(
                    opacity: grow.clamp(0.0, 1.0),
                    child: Transform.scale(scale: grow, child: child),
                  ),
                  child: CustomPaint(
                    painter: _PadPainter(
                      level: controller.level * scale,
                      velocity: controller.velocity,
                      push: controller.push,
                      radius: _kIndicatorRadius,
                      deadZone: controller.config.stickDeadZone * scale,
                      surface: t.surfaceRaised,
                      outline: t.outline,
                      accent: t.accent,
                      quiet: t.textTertiary,
                    ),
                  ),
                ),
              ),
              // The knob is its own widget (it is where the finger is, at once, with
              // no animation) so that it can be found.
              Positioned(
                key: const ValueKey('scroll-stick-knob'),
                left: knob.dx - _kKnob / 2,
                top: knob.dy - _kKnob / 2,
                width: _kKnob,
                height: _kKnob,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: t.accent,
                    border: Border.all(color: t.onAccent.withValues(alpha: 0.85), width: 2),
                    boxShadow: const [
                      BoxShadow(color: Color(0x55000000), blurRadius: 6, offset: Offset(0, 2)),
                    ],
                  ),
                  child: Center(
                    child: Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: t.onAccent.withValues(alpha: 0.9),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _PadPainter extends CustomPainter {
  const _PadPainter({
    required this.level,
    required this.velocity,
    required this.push,
    required this.radius,
    required this.deadZone,
    required this.surface,
    required this.outline,
    required this.accent,
    required this.quiet,
  });

  /// Where the knob is, from the middle.
  final Offset level;
  final Offset velocity;
  final double push;
  final double radius;
  final double deadZone;
  final Color surface;
  final Color outline;
  final Color accent;
  final Color quiet;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final rim = size.width / 2;
    final disc = Path()..addOval(Rect.fromCircle(center: c, radius: rim));
    canvas
      ..drawShadow(disc, const Color(0xFF000000), 8, false)
      ..drawCircle(c, rim, Paint()..color = surface)
      ..drawCircle(
        c,
        rim - 0.5,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = outline,
      )
      // The reach of the knob; inside the small ring the finger does nothing yet.
      ..drawCircle(
        c,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = outline.withValues(alpha: 0.6),
      )
      ..drawCircle(
        c,
        deadZone,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = outline,
      );

    // The four arrows, outside the reach of the knob; the one of the direction it
    // scrolls in lights up with the push.
    final lit = [
      math.max(0.0, -velocity.dy), // up
      math.max(0.0, velocity.dx), // right
      math.max(0.0, velocity.dy), // down
      math.max(0.0, -velocity.dx), // left
    ];
    for (var i = 0; i < 4; i++) {
      final on = lit[i] > 0;
      canvas
        ..save()
        ..translate(c.dx, c.dy)
        ..rotate(i * math.pi / 2)
        ..drawPath(
          Path()
            ..moveTo(0, -rim + 3.5 - (on ? 1.5 : 0))
            ..lineTo(5.5, -rim + 10.5)
            ..lineTo(-5.5, -rim + 10.5)
            ..close(),
          Paint()..color = on ? accent.withValues(alpha: 0.55 + 0.45 * push) : quiet,
        )
        ..restore();
    }

    if (level != Offset.zero) {
      // The stick from the middle to the knob.
      canvas.drawLine(
        c,
        c + level,
        Paint()
          ..strokeCap = StrokeCap.round
          ..strokeWidth = 4
          ..color = accent.withValues(alpha: 0.25 + 0.55 * push),
      );
      // The speed, as an arc of the ring the knob can reach: it is centred on the
      // direction, and the harder the push the wider it is.
      if (push > 0) {
        final sweep = (24 + 96 * push) * math.pi / 180;
        canvas.drawArc(
          Rect.fromCircle(center: c, radius: radius),
          level.direction - sweep / 2,
          sweep,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeWidth = 3
            ..color = accent.withValues(alpha: 0.45 + 0.5 * push),
        );
      }
    }
  }

  @override
  bool shouldRepaint(_PadPainter old) =>
      old.level != level ||
      old.velocity != velocity ||
      old.push != push ||
      old.surface != surface ||
      old.accent != accent ||
      old.quiet != quiet ||
      old.outline != outline;
}
