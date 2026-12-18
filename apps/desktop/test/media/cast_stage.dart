import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/nearby/cast_hub.dart';
import 'package:kubedesk_desktop/features/nearby/cast_view_page.dart';
import 'package:kubedesk_desktop/features/nearby/nearby_page.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import 'cast_demo.dart';
import 'match_split_stage.dart' show StageHeading, StagePalette, stageText;
import 'remote_app_demo.dart' show DemoIconKind, DemoWords, kDemoFont, paintDemoIcon;
import 'signature_stage.dart';

// The stage of the cast scene: a Windows laptop on the left that shows a slide deck, a big
// Mac screen in a meeting room on the right that receives, and what goes between them. The
// laptop's desktop is drawn here (a wallpaper and a task bar that look like no real system's)
// with the real window of the app standing on it, beside the slide window. The screen on the
// right is the real Nearby page, which gives way to the real cast view once a cast comes in.

/// Where the screen of the laptop is on the stage, and the desktop it shows.
const kLaptop = Rect.fromLTWH(34, 184, 424, 265);
const kLaptopDesktop = Size(1440, 900);
const kLaptopScale = 424 / 1440;

/// Where the big screen is on the stage, and the window of the app that fills it (the
/// points of a 16:9 screen).
const kScreen = Rect.fromLTWH(552, 144, 536, 301.5);
const kScreenPoints = Size(1440, 810);
const kScreenScale = 536 / 1440;

/// The task bar at the foot of the laptop's desktop.
const kTaskbar = 48.0;

/// The window of the app, and the window of the slides, on the desktop.
const kKubeRect = Rect.fromLTWH(24, 24, 600, 804);
const kSlideRect = Rect.fromLTWH(648, 204, 768, 432);

/// What the big screen waits after the cast is accepted before its window is up, and how
/// long after that the first picture takes.
const kOpenDelay = Duration(milliseconds: 350);
const kFirstPictureDelay = Duration(milliseconds: 650);

/// A rectangle of the laptop's desktop, on the stage.
Rect laptopOnStage(Rect desktop) => Rect.fromLTWH(
  kLaptop.left + desktop.left * kLaptopScale,
  kLaptop.top + desktop.top * kLaptopScale,
  desktop.width * kLaptopScale,
  desktop.height * kLaptopScale,
);

/// A rectangle of the big screen (in its points), on the stage.
Rect screenOnStage(Rect points) => Rect.fromLTWH(
  kScreen.left + points.left * kScreenScale,
  kScreen.top + points.top * kScreenScale,
  points.width * kScreenScale,
  points.height * kScreenScale,
);

/// The point between the two screens, where the mark of the link stands.
Offset get kLinkCenter => Offset((kLaptop.right + kScreen.left) / 2, kScreen.center.dy);

/// What the stage shows that is not the apps themselves: the page of the deck on both
/// sides, when the big screen goes full screen, the lines at the bottom. The script sets
/// the moments as it reaches them, and [tick] derives the rest from the clock.
class CastStageModel extends ChangeNotifier {
  CastStageModel({required this.receiver, required this.receiverHub});

  /// The receiving device, to see when a cast has come to it.
  final DemoCast receiver;
  final CastHub receiverHub;

  Duration now = Duration.zero;

  /// When the page is turned on the laptop.
  Duration? flipAt;

  /// When the big screen's window for the cast opens (full screen), and the first picture.
  Duration? enteredAt;
  Duration? pictureAt;

  /// When the cast went live, for the link.
  Duration? liveAt;

  /// The lines at the bottom of the stage, each from the time it was said.
  final lines = <({Duration at, String text, bool strong})>[];

  void say(String text, {bool strong = false}) => lines.add((at: now, text: text, strong: strong));

  double _ease(Duration? at, double seconds, [Curve curve = Curves.easeInOutCubic]) {
    if (at == null) return 0;
    final t = ((now - at).inMicroseconds / (seconds * Duration.microsecondsPerSecond)).clamp(
      0.0,
      1.0,
    );
    return curve.transform(t);
  }

  /// The page of the deck on the laptop: 0 is the first, 1 the second.
  double get slidePosition => _ease(flipAt, 0.42);

  /// The same on the big screen, a moment later: the picture takes that long to come.
  double get receivedPosition =>
      flipAt == null ? 0 : _ease(flipAt! + const Duration(milliseconds: 120), 0.42);

  /// 0 before the big screen's window opens, 1 once it is full screen.
  double get enter => _ease(enteredAt, 0.5, Curves.easeOutCubic);

  void tick(Duration time) {
    now = time;
    if (enteredAt == null && receiverHub.receiver.current != null) {
      liveAt = time;
      enteredAt = time + kOpenDelay;
      pictureAt = enteredAt! + kFirstPictureDelay;
    }
    final shown = receiver.incomingSession;
    if (shown != null) {
      if (pictureAt != null && now >= pictureAt!) shown.showPicture();
      shown.position = receivedPosition;
    }
    notifyListeners();
  }
}

/// The brand backdrop, the laptop on the left, the big screen on the right, and the lines.
class CastStage extends StatelessWidget {
  const CastStage({
    super.key,
    required this.model,
    required this.navigator,
    required this.receiverScreen,
    required this.words,
  });

  final CastStageModel model;

  /// The navigator of the app, which is the window of the app on the laptop's desktop.
  final Widget navigator;

  /// The window of the app that fills the big screen.
  final Widget receiverScreen;
  final CastWords words;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final palette = StagePalette(dark);
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [
          const StageBackdrop(),
          StageHeading(
            origin: Offset(kLaptop.left, 0),
            title: words.laptopTitle,
            role: words.laptopRole,
            palette: palette,
            top: kScreen.top - 66,
          ),
          StageHeading(
            origin: Offset(kScreen.left, 0),
            title: words.screenTitle,
            role: words.screenRole,
            palette: palette,
            top: kScreen.top - 66,
          ),
          const Positioned.fill(
            child: IgnorePointer(child: CustomPaint(painter: _DevicesPainter())),
          ),
          Positioned.fromRect(
            rect: kLaptop,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: FittedBox(
                fit: BoxFit.fill,
                child: SizedBox.fromSize(
                  size: kLaptopDesktop,
                  child: ListenableBuilder(
                    listenable: model,
                    builder: (context, _) =>
                        _LaptopDesktop(model: model, navigator: navigator, words: words),
                  ),
                ),
              ),
            ),
          ),
          Positioned.fromRect(
            rect: kScreen,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: FittedBox(
                fit: BoxFit.fill,
                child: SizedBox.fromSize(size: kScreenPoints, child: receiverScreen),
              ),
            ),
          ),
          ListenableBuilder(
            listenable: model,
            builder: (context, _) => _Link(model: model, words: words, palette: palette),
          ),
          ListenableBuilder(
            listenable: model,
            builder: (context, _) => _Lines(model: model, palette: palette),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------------
// The big screen

/// Where the window of the app is on the big screen (in its points), and the height of the title
/// bar that the window has there.
const kMacWindow = Rect.fromLTWH(80, 58, 1280, 634);
const kMacBar = 34.0;

/// What the big screen shows: a Mac's desktop with the window of the app on it, which is on the
/// Nearby page, and above it, once a cast comes in, the cast in full screen.
class CastReceiverScreen extends StatelessWidget {
  const CastReceiverScreen({
    super.key,
    required this.model,
    required this.hub,
    required this.controls,
    required this.words,
  });

  final CastStageModel model;
  final CastHub hub;
  final WindowControls controls;
  final CastWords words;

  @override
  Widget build(BuildContext context) {
    final base = MediaQuery.of(context);
    final demo = words.zh ? DemoWords.chinese : DemoWords.english;
    return MediaQuery(
      data: base.copyWith(size: kScreenPoints),
      child: WindowScope(
        controls: controls,
        child: HeroControllerScope.none(
          child: Navigator(
            onGenerateRoute: (_) => PageRouteBuilder<void>(
              transitionDuration: Duration.zero,
              reverseTransitionDuration: Duration.zero,
              pageBuilder: (context, _, _) => Material(
                color: Colors.black,
                child: ListenableBuilder(
                  listenable: Listenable.merge([model, hub]),
                  builder: (context, _) {
                    final incoming = hub.receiver.current;
                    final enter = incoming == null ? 0.0 : model.enter;
                    return Stack(
                      fit: StackFit.expand,
                      children: [
                        Positioned.fill(child: CustomPaint(painter: _MacDesktopPainter(demo))),
                        Positioned.fromRect(
                          rect: kMacWindow,
                          child: _MacWindow(hub: hub, title: 'KubeDesk'),
                        ),
                        if (incoming != null && enter > 0)
                          Opacity(
                            opacity: Curves.easeOut.transform(enter),
                            child: Transform.scale(
                              scale: 0.94 + 0.06 * enter,
                              child: CastViewPage(
                                key: ValueKey(incoming.sessionId),
                                cast: incoming,
                                hideAfter: const Duration(milliseconds: 2800),
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A window of the Mac's desktop: a slim title bar of its own, and the Nearby page.
class _MacWindow extends StatelessWidget {
  const _MacWindow({required this.hub, required this.title});

  final CastHub hub;
  final String title;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final base = MediaQuery.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        boxShadow: const [
          BoxShadow(color: Color(0x73101830), blurRadius: 44, offset: Offset(0, 18)),
          BoxShadow(color: Color(0x40101830), blurRadius: 5),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              height: kMacBar,
              color: t.surface,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Positioned(
                    left: 16,
                    child: Row(
                      children: [
                        for (final color in const [
                          Color(0xFFFF5F57),
                          Color(0xFFFEBC2E),
                          Color(0xFF28C840),
                        ])
                          Container(
                            width: 12,
                            height: 12,
                            margin: const EdgeInsets.only(right: 8),
                            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                          ),
                      ],
                    ),
                  ),
                  Text(
                    title,
                    style: Theme.of(context).textTheme.labelLarge!.copyWith(
                      color: t.textSecondary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: t.outline),
            Expanded(
              child: MediaQuery(
                data: base.copyWith(size: Size(kMacWindow.width, kMacWindow.height - kMacBar - 1)),
                child: NearbyPage(hub: hub, onBack: () {}),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The desktop of the Mac: a dusk wallpaper, the menu bar and a dock of plain tiles.
class _MacDesktopPainter extends CustomPainter {
  const _MacDesktopPainter(this.demo);

  final DemoWords demo;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = ui.Gradient.linear(
          rect.topLeft,
          rect.bottomRight,
          const [
            Color(0xFF2A2C6E),
            Color(0xFF6A4BB8),
            Color(0xFFE88BA0),
          ],
          const [0, 0.55, 1],
        ),
    );
    void light(double x, double y, double r, Color color) => canvas.drawCircle(
      Offset(size.width * x, size.height * y),
      size.height * r,
      Paint()
        ..color = color
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, size.height * r * 0.5),
    );
    light(0.12, 0.1, 0.5, const Color(0x5535E8C4));
    light(0.9, 0.95, 0.5, const Color(0x66FFB38A));
    // The menu bar.
    const bar = 28.0;
    canvas
      ..drawRect(const Rect.fromLTWH(0, 0, 1440, bar), Paint()..color = const Color(0x55101830))
      ..drawCircle(const Offset(22, bar / 2), 6, Paint()..color = const Color(0xE6FFFFFF));
    const ink = Color(0xF2FFFFFF);
    writeText(
      canvas,
      'KubeDesk',
      const Offset(42, bar / 2),
      size: 13.5,
      color: ink,
      weight: FontWeight.w700,
    );
    var x = 42 + textWidth('KubeDesk', 13.5, FontWeight.w700) + 22;
    for (final item in [demo.menuFile, demo.menuEdit, demo.menuView, demo.menuWindow]) {
      writeText(canvas, item, Offset(x, bar / 2), size: 13.5, color: ink);
      x += textWidth(item, 13.5, FontWeight.w400) + 22;
    }
    writeText(canvas, demo.clock, const Offset(1418, bar / 2), size: 13.5, color: ink, right: true);
    // The dock.
    const icon = 52.0;
    const gap = 12.0;
    const tints = [
      Color(0xFF6EC6A5),
      Color(0xFFF08A6B),
      Color(0xFF8E7CE8),
      Color(0xFF5BA9E8),
      Color(0xFFC7CCD8),
    ];
    final width = (tints.length + 1) * icon + tints.length * gap + 28;
    final dock = RRect.fromRectAndRadius(
      Rect.fromLTWH((size.width - width) / 2, size.height - icon - 26, width, icon + 16),
      const Radius.circular(20),
    );
    canvas
      ..drawRRect(dock, Paint()..color = const Color(0x44FFFFFF))
      ..drawRRect(
        dock,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..color = const Color(0x77FFFFFF),
      );
    _paintAppIcon(canvas, Rect.fromLTWH(dock.left + 14, dock.top + 8, icon, icon));
    canvas.drawCircle(
      Offset(dock.left + 14 + icon / 2, dock.bottom - 4),
      2.4,
      Paint()..color = const Color(0xCCFFFFFF),
    );
    for (var i = 0; i < tints.length; i++) {
      paintDemoIcon(
        canvas,
        Rect.fromLTWH(dock.left + 14 + (i + 1) * (icon + gap), dock.top + 8, icon, icon),
        DemoIconKind.other,
        tint: tints[i],
      );
    }
  }

  @override
  bool shouldRepaint(_MacDesktopPainter old) => false;
}

// ---------------------------------------------------------------------------------
// The laptop

class _LaptopDesktop extends StatelessWidget {
  const _LaptopDesktop({required this.model, required this.navigator, required this.words});

  final CastStageModel model;
  final Widget navigator;
  final CastWords words;

  @override
  Widget build(BuildContext context) {
    final base = MediaQuery.of(context);
    return Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        const Positioned.fill(child: CustomPaint(painter: _WallpaperPainter())),
        Positioned.fromRect(
          rect: kSlideRect,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              boxShadow: const [
                BoxShadow(color: Color(0x66101C3C), blurRadius: 40, offset: Offset(0, 16)),
                BoxShadow(color: Color(0x30101C3C), blurRadius: 6),
              ],
            ),
            child: CustomPaint(painter: _SlidePainter(model, words)),
          ),
        ),
        Positioned.fromRect(
          rect: kKubeRect,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              boxShadow: const [
                BoxShadow(color: Color(0x66101C3C), blurRadius: 40, offset: Offset(0, 16)),
                BoxShadow(color: Color(0x30101C3C), blurRadius: 6),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: MediaQuery(
                data: base.copyWith(size: kKubeRect.size),
                child: navigator,
              ),
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: kTaskbar,
          child: CustomPaint(painter: _TaskbarPainter(words.clockDate)),
        ),
      ],
    );
  }
}

/// The slide window, which draws the page that the laptop is on.
class _SlidePainter extends CustomPainter {
  _SlidePainter(this.model, this.words) : super(repaint: model);

  final CastStageModel model;
  final CastWords words;

  @override
  void paint(Canvas canvas, Size size) => paintSlideWindow(canvas, words, model.slidePosition);

  @override
  bool shouldRepaint(_SlidePainter old) => true;
}

/// The wallpaper: deep blue water with a few soft lights. It is nobody's picture.
class _WallpaperPainter extends CustomPainter {
  const _WallpaperPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = ui.Gradient.linear(
          rect.topLeft,
          rect.bottomRight,
          const [Color(0xFF16345A), Color(0xFF1F6A92), Color(0xFF2F95A3)],
          const [0, 0.55, 1],
        ),
    );
    void light(double x, double y, double r, Color color) => canvas.drawCircle(
      Offset(size.width * x, size.height * y),
      size.height * r,
      Paint()
        ..color = color
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, size.height * r * 0.5),
    );
    light(0.08, 0.1, 0.46, const Color(0x6648BFF4));
    light(0.78, 0.0, 0.34, const Color(0x558E7BFF));
    light(0.92, 0.9, 0.5, const Color(0x6635E8C4));
    for (var i = 0; i < 5; i++) {
      final y = size.height * (0.55 + i * 0.1);
      final path = Path()..moveTo(0, y);
      for (var x = 0.0; x <= size.width; x += 20) {
        path.lineTo(x, y + math.sin(x / 140 + i) * 10);
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = Color.fromARGB(18 + i * 3, 255, 255, 255),
      );
    }
  }

  @override
  bool shouldRepaint(_WallpaperPainter oldDelegate) => false;
}

class _TaskbarPainter extends CustomPainter {
  const _TaskbarPainter(this.date);

  final String date;

  @override
  void paint(Canvas canvas, Size size) {
    final bar = Offset.zero & size;
    canvas
      ..drawRect(bar, Paint()..color = const Color(0xE6101A2E))
      ..drawRect(Rect.fromLTWH(0, 0, size.width, 1.2), Paint()..color = const Color(0x2AFFFFFF));
    final y = size.height / 2;
    const slot = 54.0;
    // The orb, then the two apps that are open: this one and the slides.
    final start = size.width / 2 - slot;
    final orb = Offset(start, y);
    canvas
      ..drawCircle(
        orb,
        13,
        Paint()
          ..shader = ui.Gradient.linear(orb.translate(-13, -13), orb.translate(13, 13), const [
            Color(0xFF5BE3C8),
            Color(0xFF7C8CFF),
          ]),
      )
      ..drawCircle(orb, 5, Paint()..color = const Color(0xCCFFFFFF));
    for (var i = 0; i < 2; i++) {
      final center = Offset(start + slot * (i + 1), y);
      if (i == 0) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(center: center, width: 44, height: 38),
            const Radius.circular(8),
          ),
          Paint()..color = const Color(0x2EFFFFFF),
        );
      }
      final icon = Rect.fromCenter(center: center.translate(0, -2), width: 28, height: 28);
      if (i == 0) {
        _paintAppIcon(canvas, icon);
      } else {
        paintDemoIcon(canvas, icon, DemoIconKind.other, tint: const Color(0xFFF08A6B));
      }
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: center.translate(0, 16), width: i == 0 ? 18 : 7, height: 3),
          const Radius.circular(1.5),
        ),
        Paint()..color = i == 0 ? const Color(0xFF8FA0FF) : const Color(0x99FFFFFF),
      );
    }
    // The tray: connection, sound, the clock.
    final glyph = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.8
      ..strokeCap = StrokeCap.round
      ..color = const Color(0xCCFFFFFF);
    final wifi = Offset(size.width - 168, y + 5);
    for (var i = 1; i <= 3; i++) {
      canvas.drawArc(Rect.fromCircle(center: wifi, radius: i * 4.4), -2.3, 1.46, false, glyph);
    }
    canvas
      ..drawCircle(wifi, 1.6, Paint()..color = const Color(0xCCFFFFFF))
      ..drawPath(
        Path()
          ..moveTo(size.width - 134, y - 3)
          ..lineTo(size.width - 129, y - 3)
          ..lineTo(size.width - 123, y - 8)
          ..lineTo(size.width - 123, y + 8)
          ..lineTo(size.width - 129, y + 3)
          ..lineTo(size.width - 134, y + 3)
          ..close(),
        Paint()..color = const Color(0xCCFFFFFF),
      );
    void text(String value, double dy, double fontSize) {
      final painter = TextPainter(
        text: TextSpan(
          text: value,
          style: TextStyle(
            fontFamily: kDemoFont,
            fontSize: fontSize,
            color: const Color(0xE6FFFFFF),
            decoration: TextDecoration.none,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(canvas, Offset(size.width - 20 - painter.width, dy - painter.height / 2));
    }

    text('10:08', y - 8, 14);
    text(date, y + 9, 12);
  }

  @override
  bool shouldRepaint(_TaskbarPainter old) => old.date != date;
}

/// The icon of the app itself, on a button of the task bar: a tile of the logo's colours
/// with a screen on it.
void _paintAppIcon(Canvas canvas, Rect rect) {
  final s = rect.width;
  canvas.drawRRect(
    RRect.fromRectAndRadius(rect, Radius.circular(s * 0.26)),
    Paint()
      ..shader = ui.Gradient.linear(
        rect.topLeft,
        rect.bottomRight,
        const [Color(0xFF35E8C4), Color(0xFF6A7DFF), Color(0xFF9A7DFF)],
        const [0, 0.55, 1],
      ),
  );
  final screen = Rect.fromCenter(
    center: rect.center.translate(0, -s * 0.03),
    width: s * 0.56,
    height: s * 0.4,
  );
  canvas
    ..drawRRect(
      RRect.fromRectAndRadius(screen, Radius.circular(s * 0.07)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = s * 0.075
        ..color = Colors.white,
    )
    ..drawLine(
      Offset(rect.center.dx - s * 0.12, screen.bottom + s * 0.1),
      Offset(rect.center.dx + s * 0.12, screen.bottom + s * 0.1),
      Paint()
        ..strokeWidth = s * 0.075
        ..strokeCap = StrokeCap.round
        ..color = Colors.white,
    );
}

// ---------------------------------------------------------------------------------
// The two devices, and what is between them

class _DevicesPainter extends CustomPainter {
  const _DevicesPainter();

  static const _bezel = Color(0xFF12151B);

  @override
  void paint(Canvas canvas, Size size) {
    // The laptop: a screen in its lid and a base under it.
    const screen = kLaptop;
    final base = Path()
      ..moveTo(screen.left - 16, screen.bottom + 9)
      ..lineTo(screen.right + 16, screen.bottom + 9)
      ..lineTo(screen.right + 10, screen.bottom + 20)
      ..quadraticBezierTo(
        screen.center.dx,
        screen.bottom + 24,
        screen.left - 20,
        screen.bottom + 20,
      )
      ..close();
    canvas
      ..drawPath(
        base.shift(const Offset(0, 8)),
        Paint()
          ..color = const Color(0x55101C3C)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
      )
      ..drawPath(
        base,
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(0, screen.bottom + 9),
            Offset(0, screen.bottom + 24),
            const [Color(0xFFE9ECF2), Color(0xFFB4BBC9)],
          ),
      )
      ..drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(screen.center.dx, screen.bottom + 11.5),
            width: 70,
            height: 4,
          ),
          const Radius.circular(2),
        ),
        Paint()..color = const Color(0xFFB4BBC9),
      );
    _lid(canvas, screen, 7);
    // The big screen on its foot.
    const display = kScreen;
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(display.center.dx, display.bottom + 64),
        width: display.width * 0.46,
        height: 11,
      ),
      Paint()
        ..color = const Color(0x40101C3C)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
    );
    final neck = Path()
      ..moveTo(display.center.dx - 26, display.bottom + 8)
      ..lineTo(display.center.dx + 26, display.bottom + 8)
      ..lineTo(display.center.dx + 34, display.bottom + 56)
      ..lineTo(display.center.dx - 34, display.bottom + 56)
      ..close();
    canvas
      ..drawPath(
        neck,
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(display.center.dx - 34, 0),
            Offset(display.center.dx + 34, 0),
            const [Color(0xFFB9BFCC), Color(0xFFE9ECF2), Color(0xFFAEB5C3)],
            const [0, 0.5, 1],
          ),
      )
      ..drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(display.center.dx, display.bottom + 58),
            width: 140,
            height: 8,
          ),
          const Radius.circular(4),
        ),
        Paint()..color = const Color(0xFFC4CAD6),
      );
    _lid(canvas, display, 8, chin: 14);
  }

  void _lid(Canvas canvas, Rect screen, double bezel, {double chin = 0}) {
    final body = RRect.fromLTRBR(
      screen.left - bezel,
      screen.top - bezel,
      screen.right + bezel,
      screen.bottom + bezel + chin,
      const Radius.circular(10),
    );
    canvas
      ..drawRRect(
        body.shift(const Offset(0, 8)),
        Paint()
          ..color = const Color(0x55101C3C)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 16),
      )
      ..drawRRect(body, Paint()..color = _bezel)
      ..drawRRect(
        body,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = const Color(0x33FFFFFF),
      );
  }

  @override
  bool shouldRepaint(_DevicesPainter old) => false;
}

/// The mark between the devices: a dashed line, a disc with the cast symbol on it that goes
/// green with rings going out once the cast is live, and two words under it.
class _Link extends StatelessWidget {
  const _Link({required this.model, required this.words, required this.palette});

  final CastStageModel model;
  final CastWords words;
  final StagePalette palette;

  @override
  Widget build(BuildContext context) {
    const size = 48.0;
    final live = model.liveAt != null;
    final c = kLinkCenter;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: _LinkPainter(model: model, palette: palette),
            ),
          ),
        ),
        Positioned(
          left: c.dx - size / 2,
          top: c.dy - size / 2,
          width: size,
          height: size,
          child: Icon(
            live ? Icons.cast_connected_rounded : Icons.cast_rounded,
            size: 24,
            color: live ? palette.greenInk : palette.inkSoft,
          ),
        ),
        Positioned(
          left: c.dx - 50,
          width: 100,
          top: c.dy + size / 2 + 6,
          child: Column(
            children: [
              Text(
                words.linkLine1,
                textAlign: TextAlign.center,
                style: stageText(
                  context,
                  words.zh ? 10.5 : 9.6,
                  palette.inkSoft,
                  weight: FontWeight.w600,
                ),
              ),
              Text(
                words.linkLine2,
                textAlign: TextAlign.center,
                style: stageText(
                  context,
                  words.zh ? 10.5 : 9.6,
                  palette.inkSoft,
                  weight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _LinkPainter extends CustomPainter {
  _LinkPainter({required this.model, required this.palette}) : super(repaint: model);

  final CastStageModel model;
  final StagePalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final c = kLinkCenter;
    final live = model.liveAt != null;
    final since = live ? (model.now - model.liveAt!).inMicroseconds / 1e6 : 0.0;
    // The dashed line from the lid of the laptop to the lid of the screen, with the beads that
    // travel along it once the cast is live.
    final y = c.dy;
    final from = kLaptop.right + 12;
    final to = kScreen.left - 12;
    final line = Paint()
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..color = live
          ? palette.green.withValues(alpha: 0.85)
          : palette.inkSoft.withValues(alpha: 0.45);
    const disc = 24.0;
    for (var x = from; x < c.dx - disc - 3; x += 7) {
      canvas.drawLine(Offset(x, y), Offset(math.min(x + 3.5, c.dx - disc - 3), y), line);
    }
    for (var x = c.dx + disc + 3; x < to; x += 7) {
      canvas.drawLine(Offset(x, y), Offset(math.min(x + 3.5, to), y), line);
    }
    if (live) {
      for (var i = 0; i < 2; i++) {
        final phase = ((since * 0.9) + i * 0.5) % 1.0;
        final bead = Offset.lerp(Offset(c.dx + disc + 3, y), Offset(to, y), phase)!;
        canvas.drawCircle(
          bead,
          3.2,
          Paint()..color = palette.green.withValues(alpha: math.sin(phase * math.pi)),
        );
      }
      for (var i = 0; i < 2; i++) {
        final ring = ((since * 0.7) + i * 0.5) % 1.0;
        canvas.drawCircle(
          c,
          disc + 18 * ring,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2 * (1 - ring) + 0.4
            ..color = palette.green.withValues(alpha: 0.5 * (1 - ring)),
        );
      }
    }
    canvas
      ..drawCircle(
        c + const Offset(0, 2),
        disc,
        Paint()
          ..color = const Color(0x2A101C3C)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
      )
      ..drawCircle(c, disc, Paint()..color = palette.dark ? const Color(0xE61A2440) : Colors.white)
      ..drawCircle(
        c,
        disc,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..color = live ? palette.green : palette.inkSoft.withValues(alpha: 0.35),
      );
  }

  @override
  bool shouldRepaint(_LinkPainter old) => true;
}

/// The line at the bottom, fading into the one before it.
class _Lines extends StatelessWidget {
  const _Lines({required this.model, required this.palette});

  final CastStageModel model;
  final StagePalette palette;

  @override
  Widget build(BuildContext context) {
    final lines = model.lines;
    final now = model.now;
    final at = lines.lastIndexWhere((line) => line.at <= now);
    if (at < 0) return const SizedBox.shrink();
    final line = lines[at];
    final t = at == 0 && line.at == Duration.zero
        ? 1.0
        : ((now - line.at).inMicroseconds / 400000).clamp(0.0, 1.0);
    final out = (1 - t * 2).clamp(0.0, 1.0);
    final fade = (t * 2 - 1).clamp(0.0, 1.0);
    Widget pill(({Duration at, String text, bool strong}) line, double opacity) => Positioned(
      left: 0,
      right: 0,
      top: 604,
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
      clipBehavior: Clip.none,
      children: [
        if (at > 0 && out > 0) pill(lines[at - 1], out),
        if (fade > 0) pill(line, fade),
      ],
    );
  }
}
