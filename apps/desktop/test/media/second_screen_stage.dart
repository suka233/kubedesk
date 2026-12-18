import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/nearby/cast_hub.dart';
import 'package:kubedesk_desktop/features/nearby/cast_receive_panel.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import 'match_split_stage.dart' show StageHeading, StagePalette, stageText;
import 'second_screen_demo.dart';
import 'signature_stage.dart';

// The stage of the second screen scene: a Mac on the left and a tablet on its stand on the
// right, on one desk. The Mac's screen holds the real window of the app (in the navigator of
// the scene's MaterialApp, so that its dialogs stay inside it); the tablet's screen holds the
// page of receiving casts, and then, once it is a second screen, the other half of the Mac's
// desktop. The two devices are drawn at one scale, [kPtToStage] stage pixels to the point, so
// that a window that crosses the edge keeps its size.

/// Stage pixels to the point of either screen.
const double kPtToStage = 0.34;

const double _lidLeft = 44.6;
const double _lidWidth = 509.6;
const double _lidTop = 166;
const double _gap = 60;
const double _deskTop = 506;

/// Where the Mac's main screen and the tablet's screen are on the stage.
const Rect kMacScreenRect = Rect.fromLTWH(_lidLeft + 10, 176, 489.6, 306);
const Rect kTabletScreenRect = Rect.fromLTWH(_lidLeft + _lidWidth + _gap + 18, 206, 435.2, 272);

/// Where a point of the plane the two screens share is on the stage.
Offset planeToStage(Offset point) => point.dx < kTabletAt.dx
    ? kMacScreenRect.topLeft + point * kPtToStage
    : kTabletScreenRect.topLeft + (point - kTabletAt) * kPtToStage;

/// Where a rectangle of one screen is on the stage; a rectangle that crosses the edge is placed
/// by its middle.
Rect planeRectToStage(Rect rect) {
  final center = planeToStage(rect.center);
  return Rect.fromCenter(
    center: center,
    width: rect.width * kPtToStage,
    height: rect.height * kPtToStage,
  );
}

/// A finger on the tablet's screen, at a point of the screen in points.
class Touch {
  const Touch(this.at, {this.press = 0, this.opacity = 1});

  final Offset at;

  /// How hard it presses: 0 touching lightly, 1 pressed in.
  final double press;
  final double opacity;
}

/// What the stage shows that the script moves: the clock, the windows of the desktop, the
/// fingers on the tablet and the lines at the bottom.
class SecondScreenModel extends ChangeNotifier {
  Duration now = Duration.zero;

  /// The lines at the bottom of the stage, each from the time it was said.
  final lines = <({Duration at, String text, bool strong})>[];

  void say(String text, {bool strong = false}) => lines.add((at: now, text: text, strong: strong));

  /// When the Mac began to set the tablet up, and when the tablet became its second screen.
  Duration? connectingAt;
  Duration? liveAt;

  /// The reference window, at its top left on the plane the two screens share.
  Offset reference = kReferenceAt;
  bool held = false;

  /// The reference window has been taken hold of: it is the front window, and its app the front
  /// app, until then it is the app of the Mac.
  bool referenceFront = false;

  /// How far the content of the reference window is moved, and the strength of its scroll bar.
  double scroll = 0;
  double bar = 0;

  /// The save button: whether it was pressed, and when.
  bool saved = false;
  Duration? pressedAt;

  /// Fingers on the tablet, and the ring where one tapped.
  List<Touch> touches = const [];
  Offset? tapAt;
  Duration? tappedAt;

  /// 0 before the tablet is a second screen, 1 once it has lit up.
  double get lit {
    final at = liveAt;
    if (at == null) return 0;
    return Curves.easeOutCubic.transform(
      ((now - at).inMicroseconds / 650000).clamp(0.0, 1.0),
    );
  }

  /// 0 to 1 over the half second after the save button was pressed.
  double get pop {
    final at = pressedAt;
    if (at == null) return 0;
    return ((now - at).inMicroseconds / 380000).clamp(0.0, 1.0);
  }

  /// 0 to 1 over the second after the tablet became a second screen.
  double get ping {
    final at = liveAt;
    if (at == null) return 0;
    return ((now - at).inMicroseconds / 1100000).clamp(0.0, 1.0);
  }

  ReferenceState get referenceState => ReferenceState(
    scroll: scroll,
    saved: saved,
    pop: pressedAt == null ? 0 : pop,
    lifted: held,
    active: referenceFront,
    bar: bar,
  );

  /// Moves the clock to [time] and repaints.
  void tick(Duration time) {
    now = time;
    notifyListeners();
  }

  /// Repaints after the script changed something.
  void changed() => notifyListeners();
}

/// The brand backdrop, the Mac and the tablet on one desk, and the lines below.
class SecondScreenStage extends StatelessWidget {
  const SecondScreenStage({
    super.key,
    required this.model,
    required this.navigator,
    required this.receiver,
    required this.words,
  });

  final SecondScreenModel model;

  /// The navigator of the app, which is the app's window on the Mac's screen.
  final Widget navigator;

  /// What the tablet knows about receiving casts: it is receiving, and has a code.
  final CastHub receiver;
  final SecondWords words;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final palette = StagePalette(dark);
    final base = MediaQuery.of(context);
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [
          const StageBackdrop(),
          Positioned.fill(
            child: IgnorePointer(child: CustomPaint(painter: _DeskPainter(dark))),
          ),
          StageHeading(
            origin: const Offset(_lidLeft, 0),
            title: words.macTitle,
            role: words.macRole,
            palette: palette,
            top: 96,
          ),
          StageHeading(
            origin: const Offset(_lidLeft + _lidWidth + _gap, 0),
            title: words.tabletTitle,
            role: words.tabletRole,
            palette: palette,
            top: 96,
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(painter: _GlowPainter(model, dark)),
            ),
          ),
          Positioned.fill(
            child: IgnorePointer(child: CustomPaint(painter: _DevicesPainter(dark))),
          ),
          // The Mac's screen: the desktop, the window of the app on it, the menu bar.
          Positioned.fromRect(
            rect: kMacScreenRect,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2.5),
              child: FittedBox(
                fit: BoxFit.fill,
                child: SizedBox.fromSize(
                  size: kMainScreen,
                  child: Stack(
                    clipBehavior: Clip.hardEdge,
                    children: [
                      Positioned.fill(
                        child: CustomPaint(painter: _DesktopPainter(model, words, tablet: false)),
                      ),
                      Positioned.fromRect(
                        rect: kAppRect,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(9),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x66101830),
                                blurRadius: 36,
                                offset: Offset(0, 16),
                              ),
                              BoxShadow(color: Color(0x30101830), blurRadius: 5),
                            ],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(9),
                            child: MediaQuery(
                              data: base.copyWith(size: kAppRect.size),
                              child: navigator,
                            ),
                          ),
                        ),
                      ),
                      Positioned.fill(
                        child: IgnorePointer(
                          child: CustomPaint(painter: _MenuBarPainter(model, words, tablet: false)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          // The tablet's screen.
          Positioned.fromRect(
            rect: kTabletScreenRect,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: FittedBox(
                fit: BoxFit.fill,
                child: SizedBox.fromSize(
                  size: kTabletScreen,
                  child: _TabletScreen(model: model, receiver: receiver, words: words),
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(painter: _LinkPainter(model, palette)),
            ),
          ),
          IgnorePointer(
            child: ListenableBuilder(
              listenable: model,
              builder: (context, _) => _Lines(model: model, palette: palette),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------------
// The desktop the two screens share

/// The wallpaper and the windows of one screen; the window that stands over the edge is cut by
/// the screen it is on.
class _DesktopPainter extends CustomPainter {
  _DesktopPainter(this.model, this.words, {required this.tablet}) : super(repaint: model);

  final SecondScreenModel model;
  final SecondWords words;
  final bool tablet;

  @override
  void paint(Canvas canvas, Size size) {
    final origin = tablet ? kTabletAt : Offset.zero;
    final screen = tablet ? kTabletScreen : kMainScreen;
    canvas
      ..save()
      ..clipRect(Offset.zero & screen)
      ..translate(-origin.dx, -origin.dy);
    paintWallpaper(canvas);
    canvas
      ..save()
      ..translate(kChatAt.dx, kChatAt.dy);
    paintChat(canvas, words, active: false);
    canvas
      ..restore()
      ..save()
      ..translate(model.reference.dx, model.reference.dy);
    paintReference(canvas, words, model.referenceState);
    canvas
      ..restore()
      ..restore();
  }

  @override
  bool shouldRepaint(_DesktopPainter oldDelegate) => oldDelegate.tablet != tablet;
}

class _MenuBarPainter extends CustomPainter {
  _MenuBarPainter(this.model, this.words, {required this.tablet}) : super(repaint: model);

  final SecondScreenModel model;
  final SecondWords words;
  final bool tablet;

  @override
  void paint(Canvas canvas, Size size) => paintMenuBar(
    canvas,
    (tablet ? kTabletScreen : kMainScreen).width,
    words,
    app: model.referenceFront ? words.referenceTitle : words.kubeName,
    status: !tablet,
  );

  @override
  bool shouldRepaint(_MenuBarPainter oldDelegate) => oldDelegate.tablet != tablet;
}

// ---------------------------------------------------------------------------------
// The tablet

class _TabletScreen extends StatelessWidget {
  const _TabletScreen({required this.model, required this.receiver, required this.words});

  final SecondScreenModel model;
  final CastHub receiver;
  final SecondWords words;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.hardEdge,
      children: [
        CustomPaint(painter: _DesktopPainter(model, words, tablet: true)),
        CustomPaint(painter: _MenuBarPainter(model, words, tablet: true)),
        // The way out of a second screen: a small, faint mark in the corner.
        ListenableBuilder(
          listenable: model,
          builder: (context, _) => Positioned(
            top: 8,
            right: 8,
            child: Opacity(opacity: 0.3 * model.lit, child: const _ExitMark()),
          ),
        ),
        CustomPaint(painter: _TouchPainter(model)),
        // What the tablet shows until the Mac sets it up: the page of receiving casts.
        ListenableBuilder(
          listenable: model,
          builder: (context, _) {
            final lit = model.lit;
            if (lit >= 1) return const SizedBox.shrink();
            return Stack(
              fit: StackFit.expand,
              children: [
                Opacity(
                  opacity: (1 - lit * 1.6).clamp(0.0, 1.0),
                  child: _OverlayBox(child: _ReceivePage(receiver: receiver)),
                ),
                // A brief wash of light as the picture takes over.
                IgnorePointer(
                  child: ColoredBox(
                    color: Colors.white.withValues(
                      alpha: 0.5 * math.sin(lit.clamp(0.0, 1.0) * math.pi) * (lit > 0 ? 1 : 0),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _ExitMark extends StatelessWidget {
  const _ExitMark();

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      height: 32,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: t.surfaceRaised.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: t.outline),
      ),
      child: Icon(Icons.close_fullscreen_rounded, size: 16, color: t.textSecondary),
    );
  }
}

/// Gives what it holds an overlay of its own, for the tooltips of its buttons.
class _OverlayBox extends StatefulWidget {
  const _OverlayBox({required this.child});

  final Widget child;

  @override
  State<_OverlayBox> createState() => _OverlayBoxState();
}

class _OverlayBoxState extends State<_OverlayBox> {
  late final OverlayEntry _entry = OverlayEntry(builder: (_) => widget.child);

  @override
  void dispose() {
    _entry
      ..remove()
      ..dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Overlay(initialEntries: [_entry]);
}

/// The page of the tablet's app where it receives casts: the switch and the code to read out,
/// which is what the other device asks for when it makes this one a second screen.
class _ReceivePage extends StatelessWidget {
  const _ReceivePage({required this.receiver});

  final CastHub receiver;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return ColoredBox(
      color: t.canvas,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(44, 40, 44, 16),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: t.surfaceSunken,
                    borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
                  ),
                  child: Icon(Icons.arrow_back_rounded, size: 22, color: t.textSecondary),
                ),
                const SizedBox(width: KdTokens.s16),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l.nearbyTitle, style: text.headlineSmall),
                    Text(
                      l.nearbySubtitle,
                      style: text.bodyMedium!.copyWith(color: t.textTertiary),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 44),
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 820),
                  child: KdFeatureCard(
                    icon: Icons.cast_connected_rounded,
                    title: l.castTitle,
                    description: l.castBody,
                    bodyPadding: const EdgeInsets.only(top: KdTokens.s20),
                    child: CastReceivePanel(hub: receiver, codeBesideQr: true),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Fingers on the tablet, and the ring where a finger tapped.
class _TouchPainter extends CustomPainter {
  _TouchPainter(this.model) : super(repaint: model);

  final SecondScreenModel model;

  @override
  void paint(Canvas canvas, Size size) {
    final ring = model.tapAt;
    final since = model.tappedAt;
    if (ring != null && since != null) {
      final t = ((model.now - since).inMicroseconds / 520000).clamp(0.0, 1.0);
      if (t < 1) {
        canvas.drawCircle(
          ring,
          16 + 46 * Curves.easeOutCubic.transform(t),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3.5 * (1 - t) + 0.5
            ..color = const Color(0xFF547BFF).withValues(alpha: 0.85 * (1 - t)),
        );
      }
    }
    for (final touch in model.touches) {
      final pressed = touch.press.clamp(0.0, 1.0);
      final radius = 26 - 3 * pressed;
      canvas
        ..drawCircle(
          touch.at,
          radius + 8,
          Paint()
            ..color = const Color(0xFF101828).withValues(alpha: 0.18 * touch.opacity)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
        )
        ..drawCircle(
          touch.at,
          radius,
          Paint()
            ..shader = ui.Gradient.radial(
              touch.at,
              radius,
              [
                Colors.white.withValues(alpha: (0.62 + 0.2 * pressed) * touch.opacity),
                Colors.white.withValues(alpha: (0.38 + 0.2 * pressed) * touch.opacity),
              ],
            ),
        )
        ..drawCircle(
          touch.at,
          radius,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.2
            ..color = const Color(
              0xFF547BFF,
            ).withValues(alpha: (0.55 + 0.4 * pressed) * touch.opacity),
        );
    }
  }

  @override
  bool shouldRepaint(_TouchPainter oldDelegate) => false;
}

// ---------------------------------------------------------------------------------
// The devices and the desk

class _DeskPainter extends CustomPainter {
  const _DeskPainter(this.dark);

  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    const top = _deskTop;
    final desk = Rect.fromLTRB(0, top, size.width, size.height);
    canvas
      ..drawRect(
        desk,
        Paint()
          ..shader = ui.Gradient.linear(desk.topCenter, desk.bottomCenter, [
            Color(dark ? 0x30FFFFFF : 0x80FFFFFF),
            Color(dark ? 0x0AFFFFFF : 0x24FFFFFF),
          ]),
      )
      ..drawRect(
        Rect.fromLTWH(0, top, size.width, 1.6),
        Paint()..color = Color(dark ? 0x40FFFFFF : 0xB3FFFFFF),
      );
  }

  @override
  bool shouldRepaint(_DeskPainter oldDelegate) => oldDelegate.dark != dark;
}

/// The light of a screen that has just come on, on the desk and the wall around the tablet.
class _GlowPainter extends CustomPainter {
  _GlowPainter(this.model, this.dark) : super(repaint: model);

  final SecondScreenModel model;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final lit = model.lit;
    if (lit <= 0) return;
    final center = kTabletScreenRect.center;
    final radius = kTabletScreenRect.width * 0.82;
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = ui.Gradient.radial(center, radius, [
          Color(dark ? 0x668E9CFF : 0x66FFFFFF).withValues(alpha: (dark ? 0.4 : 0.55) * lit),
          const Color(0x008E9CFF),
        ]),
    );
  }

  @override
  bool shouldRepaint(_GlowPainter oldDelegate) => oldDelegate.dark != dark;
}

class _DevicesPainter extends CustomPainter {
  const _DevicesPainter(this.dark);

  final bool dark;

  static const _bezel = Color(0xFF14161C);
  static const _edge = Color(0xFF3A3F4C);

  @override
  void paint(Canvas canvas, Size size) {
    _laptop(canvas);
    _tablet(canvas);
  }

  void _shadow(Canvas canvas, Offset center, double width) {
    canvas.drawOval(
      Rect.fromCenter(center: center, width: width, height: 16),
      Paint()
        ..color = Color(dark ? 0x80050A16 : 0x4D101C3C)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9),
    );
  }

  Paint _metal(Rect rect) =>
      Paint()
        ..shader = ui.Gradient.linear(rect.topCenter, rect.bottomCenter, const [
          Color(0xFFE9ECF2),
          Color(0xFFB6BBC8),
        ]);

  void _laptop(Canvas canvas) {
    const lid = Rect.fromLTWH(_lidLeft, _lidTop, _lidWidth, 328);
    const baseHeight = 12.0;
    final base = Rect.fromLTWH(lid.left - 24, lid.bottom, lid.width + 48, baseHeight);
    _shadow(canvas, Offset(lid.center.dx, base.bottom + 4), base.width + 20);
    final baseShape = RRect.fromRectAndCorners(
      base,
      bottomLeft: const Radius.circular(10),
      bottomRight: const Radius.circular(10),
      topLeft: const Radius.circular(2),
      topRight: const Radius.circular(2),
    );
    canvas
      ..drawRRect(baseShape, _metal(base))
      ..drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(lid.center.dx, base.top + 2.5), width: 92, height: 5),
          const Radius.circular(3),
        ),
        Paint()..color = const Color(0xFF9096A5),
      );
    final shape = RRect.fromRectAndCorners(
      lid,
      topLeft: const Radius.circular(13),
      topRight: const Radius.circular(13),
      bottomLeft: const Radius.circular(4),
      bottomRight: const Radius.circular(4),
    );
    canvas
      ..drawRRect(shape, Paint()..color = _bezel)
      ..drawRRect(
        shape.deflate(0.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = _edge,
      )
      ..drawCircle(
        Offset(lid.center.dx, lid.top + 5),
        1.7,
        Paint()..color = const Color(0xFF2C313D),
      );
  }

  void _tablet(Canvas canvas) {
    const left = _lidLeft + _lidWidth + _gap;
    const outer = Rect.fromLTWH(left, 188, 471.2, 308);
    final dock = Rect.fromCenter(
      center: Offset(outer.center.dx, _deskTop - 8),
      width: 250,
      height: 16,
    );
    _shadow(canvas, Offset(outer.center.dx, _deskTop + 3), 300);
    final shape = RRect.fromRectAndRadius(outer, const Radius.circular(28));
    canvas
      ..drawRRect(shape, Paint()..color = _bezel)
      ..drawRRect(
        shape.deflate(0.5),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = _edge,
      )
      ..drawCircle(
        Offset(outer.left + 9, outer.center.dy),
        2,
        Paint()..color = const Color(0xFF2C313D),
      );
    // The stand holds it by its lower edge.
    final lip = RRect.fromRectAndCorners(
      dock,
      topLeft: const Radius.circular(8),
      topRight: const Radius.circular(8),
      bottomLeft: const Radius.circular(5),
      bottomRight: const Radius.circular(5),
    );
    canvas
      ..drawRRect(lip, _metal(dock))
      ..drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(dock.left + 14, dock.top + 3, dock.width - 28, 3),
          const Radius.circular(1.5),
        ),
        Paint()..color = const Color(0xFF8E94A3),
      );
  }

  @override
  bool shouldRepaint(_DevicesPainter oldDelegate) => oldDelegate.dark != dark;
}

/// What links the two devices: a dot on the desk between them that is quiet before, wakes while
/// the Mac sets the tablet up, and is green once it is a second screen, with a ring that goes
/// out from it.
class _LinkPainter extends CustomPainter {
  _LinkPainter(this.model, this.palette) : super(repaint: model);

  final SecondScreenModel model;
  final StagePalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    const center = Offset(_lidLeft + _lidWidth + _gap / 2, 336);
    final live = model.liveAt != null;
    final connecting = model.connectingAt != null && !live;
    final lit = model.lit;
    // The line between the screens.
    if (live) {
      final from = Offset(_lidLeft + _lidWidth + 4, center.dy);
      final to = Offset(_lidLeft + _lidWidth + _gap - 4, center.dy);
      final span = to.dx - from.dx;
      for (var i = 0; i < 6; i++) {
        final x = from.dx + (span * ((i / 6 + model.now.inMicroseconds / 1.6e6) % 1.0));
        canvas.drawCircle(
          Offset(x, center.dy),
          1.4,
          Paint()..color = palette.green.withValues(alpha: 0.9 * lit),
        );
      }
    }
    final pulse = connecting ? 0.5 + 0.5 * math.sin(model.now.inMicroseconds / 1e6 * 9) : 0.0;
    final ping = model.ping;
    if (live && ping < 1) {
      canvas.drawCircle(
        center,
        14 + 26 * Curves.easeOutCubic.transform(ping),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4 * (1 - ping) + 0.4
          ..color = palette.green.withValues(alpha: 0.7 * (1 - ping)),
      );
    }
    if (connecting) {
      canvas.drawCircle(
        center,
        15 + 6 * pulse,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = palette.accent.withValues(alpha: 0.5 * (1 - pulse * 0.6)),
      );
    }
    final fill = live
        ? Color.lerp(palette.chip, palette.green, lit)!
        : connecting
        ? palette.chip
        : palette.chip.withValues(alpha: 0.7);
    canvas
      ..drawCircle(
        center.translate(0, 1.5),
        15,
        Paint()
          ..color = const Color(0x33101C3C)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
      )
      ..drawCircle(center, 15, Paint()..color = fill);
    // Two arrows, one each way.
    final ink = live
        ? Color.lerp(palette.ink, Colors.white, lit)!
        : palette.ink.withValues(alpha: connecting ? 0.9 : 0.5);
    final arrow = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 1.8
      ..color = ink;
    canvas
      ..drawLine(center.translate(-7, -3.2), center.translate(7, -3.2), arrow)
      ..drawLine(center.translate(3.6, -6.4), center.translate(7, -3.2), arrow)
      ..drawLine(center.translate(3.6, 0), center.translate(7, -3.2), arrow)
      ..drawLine(center.translate(7, 3.2), center.translate(-7, 3.2), arrow)
      ..drawLine(center.translate(-3.6, 0), center.translate(-7, 3.2), arrow)
      ..drawLine(center.translate(-3.6, 6.4), center.translate(-7, 3.2), arrow);
  }

  @override
  bool shouldRepaint(_LinkPainter oldDelegate) => oldDelegate.palette.dark != palette.dark;
}

// ---------------------------------------------------------------------------------
// The lines at the bottom

class _Lines extends StatelessWidget {
  const _Lines({required this.model, required this.palette});

  final SecondScreenModel model;
  final StagePalette palette;

  @override
  Widget build(BuildContext context) {
    final lines = model.lines;
    final now = model.now;
    final at = lines.lastIndexWhere((line) => line.at <= now);
    if (at < 0) return const SizedBox.shrink();
    final line = lines[at];
    // The old line goes out, then the new one comes in.
    final t = at == 0 && line.at == Duration.zero
        ? 1.0
        : ((now - line.at).inMicroseconds / 400000).clamp(0.0, 1.0);
    final out = (1 - t * 2).clamp(0.0, 1.0);
    final fade = (t * 2 - 1).clamp(0.0, 1.0);
    Widget pill(({Duration at, String text, bool strong}) line, double opacity) => Positioned(
      left: 0,
      right: 0,
      top: 600,
      child: Opacity(
        opacity: opacity,
        child: Center(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: line.strong
                  ? (palette.dark ? const Color(0xE60A1226) : const Color(0xF212214A))
                  : (palette.dark ? const Color(0x990A1226) : const Color(0xB312214A)),
              borderRadius: BorderRadius.circular(99),
              boxShadow: const [
                BoxShadow(color: Color(0x33101C3C), blurRadius: 18, offset: Offset(0, 6)),
              ],
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: line.strong ? 26 : 22, vertical: 10),
              child: Text(
                line.text,
                style: stageText(
                  context,
                  line.strong ? 24 : 19,
                  Colors.white,
                  weight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        if (at > 0 && out > 0) pill(lines[at - 1], out),
        if (fade > 0) pill(line, fade),
      ],
    );
  }
}
