import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../../l10n/l10n.dart';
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

/// How wide a window button is, in points of the other computer.
const double kAppButtonPoints = 12;

/// How far outside a button its press still counts, in logical pixels.
const double kAppButtonSlop = 2;

/// Where the window buttons are in the view of a window, and the plate that is laid
/// over the badge under them. Logical pixels, from the top-left corner of the window.
@immutable
class AppWindowButtonsLayout {
  const AppWindowButtonsLayout._({
    required this.buttons,
    required this.diameter,
    required this.plate,
    required this.sampleY,
    required this.sampleX,
  });

  /// The layout for [window] on a screen that has [pixelRatio] pixels to the logical
  /// pixel; null where the window has no buttons to take the place of (it draws its own
  /// title bar, or the other computer does not say where they are).
  static AppWindowButtonsLayout? of(AppViewWindow window, double pixelRatio) {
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

    // The buttons of macOS are twelve points across; the box the other computer reports can
    // be a little taller than they are.
    final d = math.min(kAppButtonPoints * k, math.min(buttons.height, buttons.width / 3));
    return AppWindowButtonsLayout._(
      buttons: buttons,
      diameter: d,
      plate: plate,
      sampleY: sampleY,
      sampleX: sampleX,
    );
  }

  /// The box around the three buttons, as the other computer says it is.
  final Rect buttons;

  /// The width of one button.
  final double diameter;

  /// What is painted over the badge: the buttons are on it.
  final Rect plate;

  /// Where the picture is taken from to paint the plate with: the row at [sampleY], from
  /// [sampleX] to the right end of the plate, stretched over the plate.
  final double sampleY;
  final double sampleX;

  /// The place of the button [index] (0 closes, 1 minimizes, 2 zooms).
  Rect button(int index) {
    final y = buttons.center.dy;
    final x = switch (index) {
      0 => buttons.left + diameter / 2,
      1 => buttons.center.dx,
      _ => buttons.right - diameter / 2,
    };
    return Rect.fromCenter(center: Offset(x, y), width: diameter, height: diameter);
  }

  @override
  bool operator ==(Object other) =>
      other is AppWindowButtonsLayout &&
      other.buttons == buttons &&
      other.plate == plate &&
      other.sampleY == sampleY &&
      other.sampleX == sampleX;

  @override
  int get hashCode => Object.hash(buttons, plate, sampleY, sampleX);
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

  final AppWindowButtonsLayout layout;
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
    // The picture where it is in the plate's own space.
    final frame = Rect.fromLTWH(
      -region.left / ratio,
      -region.top / ratio,
      picturePx.width / ratio,
      picturePx.height / ratio,
    ).shift(-plate.topLeft);
    // The row is taken from the middle of a pixel of the picture, so that no other row
    // mixes into it.
    final rowY = ((layout.sampleY * ratio).floor() + 0.5) / ratio - plate.top;
    final from = layout.sampleX - plate.left;
    // Stretched about its right end, so that its left end comes to the plate's.
    final across = from <= 0 ? 1.0 : plate.width / (plate.width - from);
    final down = 3 * (plate.height - rowY) * ratio;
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

/// The three round buttons of a window of the other computer, drawn over its picture
/// where its own are: red closes, yellow minimizes, green maximizes and restores.
/// They look like the ones of macOS: the symbols show when the pointer is over any of
/// them, and they are grey while the window is not the one in use. A press on one of
/// them goes to what [onClose], [onMinimize] and [onZoom] do, and not to the other
/// computer.
///
/// Fills its parent, which is the size of the window's view; only the buttons take
/// pointer events.
class AppWindowButtonsLayer extends StatefulWidget {
  const AppWindowButtonsLayer({
    super.key,
    required this.layout,
    required this.active,
    required this.maximized,
    required this.onClose,
    required this.onMinimize,
    required this.onZoom,
    this.cover,
  });

  final AppWindowButtonsLayout layout;

  /// The window is the one in use: its buttons are coloured.
  final bool active;

  /// The green button restores the window rather than maximizing it.
  final bool maximized;
  final VoidCallback onClose;
  final VoidCallback onMinimize;
  final VoidCallback onZoom;

  /// The [AppWindowBadgeCover] under the buttons, where the window has a picture.
  final Widget? cover;

  @override
  State<AppWindowButtonsLayer> createState() => _AppWindowButtonsLayerState();
}

class _AppWindowButtonsLayerState extends State<AppWindowButtonsLayer> {
  bool _hover = false;
  _Light? _pressed;

  void _down(_Light which) => setState(() => _pressed = which);

  /// The pointer was let go ([inside]: on the button) or the press was called off.
  void _up(_Light which, {required bool inside, required VoidCallback action}) {
    final was = _pressed == which;
    setState(() => _pressed = null);
    if (was && inside) action();
  }

  @override
  Widget build(BuildContext context) {
    final layout = widget.layout;
    final l = context.l10n;
    final box = layout.buttons.inflate(kAppButtonSlop);
    final lit = widget.active || _hover;
    Widget light(_Light which, String label, VoidCallback action) {
      final at = layout.button(which.index).shift(-box.topLeft);
      return Positioned.fromRect(
        rect: at.inflate(kAppButtonSlop),
        child: _LightButton(
          key: ValueKey('app-window-${which.name}'),
          light: which,
          label: label,
          lit: lit,
          showGlyph: _hover,
          pressed: _pressed == which,
          maximized: widget.maximized,
          onDown: () => _down(which),
          onUp: (inside) => _up(which, inside: inside, action: action),
        ),
      );
    }

    return Stack(
      key: const ValueKey('app-window-buttons'),
      children: [
        ?widget.cover,
        Positioned.fromRect(
          rect: box,
          child: MouseRegion(
            opaque: false,
            hitTestBehavior: HitTestBehavior.translucent,
            onEnter: (_) => setState(() => _hover = true),
            onExit: (_) => setState(() => _hover = false),
            child: Stack(
              children: [
                light(_Light.close, l.appWindowButtonClose, widget.onClose),
                light(_Light.minimize, l.appWindowButtonMinimize, widget.onMinimize),
                light(
                  _Light.zoom,
                  widget.maximized ? l.appWindowButtonRestore : l.appWindowButtonMaximize,
                  widget.onZoom,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

enum _Light { close, minimize, zoom }

/// One button: takes the press, and acts when the pointer is let go on it.
class _LightButton extends StatelessWidget {
  const _LightButton({
    super.key,
    required this.light,
    required this.label,
    required this.lit,
    required this.showGlyph,
    required this.pressed,
    required this.maximized,
    required this.onDown,
    required this.onUp,
  });

  final _Light light;
  final String label;
  final bool lit;
  final bool showGlyph;
  final bool pressed;
  final bool maximized;
  final VoidCallback onDown;

  /// The press ended; true where the pointer was let go on the button.
  final ValueChanged<bool> onUp;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    onTap: () {
      onDown();
      onUp(true);
    },
    excludeSemantics: true,
    child: MouseRegion(
      cursor: SystemMouseCursors.basic,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) {
          if (e.buttons & ~kPrimaryButton == 0) onDown();
        },
        onPointerUp: (e) {
          final box = context.findRenderObject();
          // Let go on the button, and it is pressed; away from it, and it is not.
          final inside =
              box is RenderBox &&
              box.hasSize &&
              (e.localPosition - box.size.center(Offset.zero)).distance <=
                  box.size.shortestSide / 2;
          onUp(inside);
        },
        onPointerCancel: (_) => onUp(false),
        child: CustomPaint(
          painter: _LightPainter(
            light: light,
            lit: lit,
            showGlyph: showGlyph,
            pressed: pressed,
            maximized: maximized,
          ),
        ),
      ),
    ),
  );
}

/// What the buttons of macOS are painted with.
const _fills = {
  _Light.close: Color(0xFFFF5F57),
  _Light.minimize: Color(0xFFFEBC2E),
  _Light.zoom: Color(0xFF28C840),
};
const _rings = {
  _Light.close: Color(0xFFE2463F),
  _Light.minimize: Color(0xFFDEA123),
  _Light.zoom: Color(0xFF1AAB29),
};
const _glyphs = {
  _Light.close: Color(0xFF4D0002),
  _Light.minimize: Color(0xFF995700),
  _Light.zoom: Color(0xFF006500),
};

/// A button of a window that is not in use: a translucent grey, which is a light grey on
/// a light title bar and a dark one on a dark title bar, so that it fits both without
/// knowing which it is on.
const _idleFill = Color(0x6B8E8E93);
const _idleRing = Color(0x1F000000);

class _LightPainter extends CustomPainter {
  const _LightPainter({
    required this.light,
    required this.lit,
    required this.showGlyph,
    required this.pressed,
    required this.maximized,
  });

  final _Light light;
  final bool lit;
  final bool showGlyph;
  final bool pressed;
  final bool maximized;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final u = math.min(size.width - 2 * kAppButtonSlop, size.height - 2 * kAppButtonSlop);
    final r = u / 2;
    final fill = lit ? _fills[light]! : _idleFill;
    canvas.drawCircle(
      c,
      r,
      Paint()..color = pressed && lit ? Color.lerp(fill, Colors.black, 0.2)! : fill,
    );
    canvas.drawCircle(
      c,
      r - 0.25,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.5
        ..color = lit ? _rings[light]! : _idleRing,
    );
    if (lit && showGlyph) _glyph(canvas, c, u);
  }

  void _glyph(Canvas canvas, Offset c, double u) {
    final ink = _glyphs[light]!;
    final stroke = Paint()
      ..color = ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = u * 0.1
      ..strokeCap = StrokeCap.round;
    switch (light) {
      case _Light.close:
        final a = u * 0.21;
        canvas.drawLine(c + Offset(-a, -a), c + Offset(a, a), stroke);
        canvas.drawLine(c + Offset(a, -a), c + Offset(-a, a), stroke);
      case _Light.minimize:
        final a = u * 0.27;
        canvas.drawLine(c + Offset(-a, 0), c + Offset(a, 0), stroke);
      case _Light.zoom:
        // Two small triangles: pointing out to the corners while the window can be made
        // larger, in to the middle while it can be put back.
        final leg = u * 0.3;
        final reach = maximized ? u * 0.04 : u * 0.26;
        final sign = maximized ? 1.0 : -1.0;
        final fill = Paint()..color = ink;
        // The right angle of the upper right triangle, and of the lower left one.
        final upper = c + Offset(reach, -reach);
        final lower = c + Offset(-reach, reach);
        canvas.drawPath(
          Path()
            ..moveTo(upper.dx, upper.dy)
            ..lineTo(upper.dx + sign * leg, upper.dy)
            ..lineTo(upper.dx, upper.dy - sign * leg)
            ..close(),
          fill,
        );
        canvas.drawPath(
          Path()
            ..moveTo(lower.dx, lower.dy)
            ..lineTo(lower.dx - sign * leg, lower.dy)
            ..lineTo(lower.dx, lower.dy + sign * leg)
            ..close(),
          fill,
        );
    }
  }

  @override
  bool shouldRepaint(_LightPainter old) =>
      old.light != light ||
      old.lit != lit ||
      old.showGlyph != showGlyph ||
      old.pressed != pressed ||
      old.maximized != maximized;
}
