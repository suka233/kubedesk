import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart' show KvmRole;
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_hub.dart';
import 'package:kubedesk_desktop/features/nearby/kvm/kvm_indicator.dart';

import 'match_split_stage.dart' show StagePalette, stageText;
import 'remote_app_demo.dart';
import 'signature_stage.dart';

// The stage of the keyboard and mouse sharing scene: two computers side by side on one desk,
// a Windows one on the left and a Mac on the right, and one keyboard and one mouse in front
// of the left one. The window of the app on the left is the real one; the two little windows
// that tell where the keyboard and mouse are (the hand-over notice on the left, the notice
// that somebody uses this computer on the right) are the real widgets of the app; the desk,
// the monitors, the keyboard, the mouse and the desktops around the app are drawn here and
// look like no real product.

/// The screens on the stage.
const kKvmPcScreen = Rect.fromLTWH(30, 96, 520, 325);
const kKvmMacScreen = Rect.fromLTWH(570, 96, 520, 325);

/// The desktop of the computer on the left, in logical pixels, and the Mac's screen in
/// points (kMacScreen).
const kKvmPcDesktop = Size(1280, 800);
const kKvmPcScale = 520 / 1280;
const kKvmMacScale = 520 / 1440;
const kKvmTaskbar = 48.0;

/// The window of the app on the desktop on the left.
const kKvmWindow = Rect.fromLTWH(24, 14, 1232, 728);

/// How the screens lie in the group, in the pixels of the arrangement the app draws: the
/// Windows screen is 1920 x 1200, the Mac's 1440 x 900, centred next to it.
const kKvmPcPixels = Size(1920, 1200);
const kKvmMacPixels = Size(1440, 900);
const kKvmMacTop = 150.0;

/// The notes window on the Mac is drawn this much larger than its size in the other
/// scenes, so that the typing can be read from the shot that shows the keyboard too.
const kKvmNoteScale = 1.55;
const kKvmNoteAt = Offset(80, 100);

/// Where the little windows of the app stand on the two screens (the same 96 pixels above
/// the foot of the screen that the app uses).
const kKvmPcNotice = Rect.fromLTWH(410, 600, 460, 104);
const kKvmMacNotice = Rect.fromLTWH(490, 684, 460, 120);

/// The desk: the mat the keyboard and the mouse lie on, the keyboard and the mouse.
const kKvmDeskTop = 448.0;
const kKvmMat = Rect.fromLTWH(54, 470, 496, 152);
const kKvmKeyboard = Rect.fromLTWH(82, 492, 330, 108);
const kKvmMouseHome = Offset(452, 538);
const kKvmCursorAnchor = Offset(290, 258);
const kKvmMouseTravel = 0.12;

/// Where a point of the desktop on the left is on the stage.
Offset kvmPcPoint(Offset desktop) => kKvmPcScreen.topLeft + desktop * kKvmPcScale;

/// Where a point of the Mac's screen (in points) is on the stage.
Offset kvmMacPoint(Offset point) => kKvmMacScreen.topLeft + point * kKvmMacScale;

Rect kvmPcRect(Rect desktop) =>
    Rect.fromPoints(kvmPcPoint(desktop.topLeft), kvmPcPoint(desktop.bottomRight));

Rect kvmMacRect(Rect points) =>
    Rect.fromPoints(kvmMacPoint(points.topLeft), kvmMacPoint(points.bottomRight));

/// The notes window on the Mac, in points.
Rect get kKvmNoteRect => Rect.fromLTWH(
  kKvmNoteAt.dx,
  kKvmNoteAt.dy,
  DemoPage.notes.size.width * kKvmNoteScale,
  DemoPage.notes.size.height * kKvmNoteScale,
);

/// Where the pointer comes out on the Mac when it leaves the screen on the left at [y] (stage),
/// and the other way: the place of the same height in the arrangement of the group.
double kvmMacYFor(double pcY) {
  final group = (pcY - kKvmPcScreen.top) / kKvmPcScreen.height * kKvmPcPixels.height;
  return kKvmMacScreen.top + (group - kKvmMacTop) / kKvmMacPixels.height * kKvmMacScreen.height;
}

double kvmPcYFor(double macY) {
  final group =
      (macY - kKvmMacScreen.top) / kKvmMacScreen.height * kKvmMacPixels.height + kKvmMacTop;
  return kKvmPcScreen.top + group / kKvmPcPixels.height * kKvmPcScreen.height;
}

/// Who has the keyboard and mouse.
enum KvmSide { pc, mac }

/// Words on the stage.
class KvmWords {
  const KvmWords._(
    this.pcName,
    this.macName,
    this.pcSystem,
    this.macSystem,
    this.holding,
    this.sayStart,
    this.sayLayout,
    this.sayCross,
    this.sayType,
    this.sayBack,
    this.caption,
    this.clockDate,
  );

  static const zh = KvmWords._(
    '工作电脑',
    '书房的 Mac',
    'Windows',
    'macOS',
    '键鼠在这台',
    '两台电脑并排，只有一套键盘和鼠标',
    '像排显示器一样，排好两台电脑的位置',
    '鼠标移出屏幕的边，就到了另一台电脑上',
    '键盘也跟了过去，只传键盘和鼠标，不传画面',
    '鼠标移回来，键盘鼠标就回到这台',
    '一套键盘鼠标，用两台电脑',
    '2026/11/24',
  );

  static const en = KvmWords._(
    'Work PC',
    'Study Mac',
    'Windows',
    'macOS',
    'Has the keyboard and mouse',
    'Two computers side by side, one keyboard and mouse',
    'Arrange them like monitors',
    'Move off the edge of the screen and you are on the other computer',
    'The keyboard follows. Only input travels, never the picture',
    'Move back and they are here again',
    'One keyboard and mouse, two computers',
    '11/24/2026',
  );

  final String pcName;
  final String macName;
  final String pcSystem;
  final String macSystem;
  final String holding;
  final String sayStart;
  final String sayLayout;
  final String sayCross;
  final String sayType;
  final String sayBack;
  final String caption;
  final String clockDate;
}

/// What the stage shows that is not the app itself: who has the keyboard and mouse, where the
/// pointer is, which key is down, the lines at the bottom. The script sets what it does as it
/// does it, and [tick] derives the rest from the clock of the recording once per frame.
class KvmStageModel extends ChangeNotifier {
  KvmStageModel({required this.scene, required this.pcHub, required this.macHub});

  final DemoMacScene scene;

  /// The state of sharing as the two computers see it: the one the app on the left
  /// shows, and the one the Mac would show.
  final KvmHub pcHub;
  final KvmHub macHub;

  Duration now = Duration.zero;

  /// Where the pointer is on the stage, and where the hand had it when it left the
  /// screen it was on (the height of the crossing).
  Offset cursor = kKvmCursorAnchor;
  double crossY = 258;

  /// The side that has the keyboard and mouse, and since when.
  KvmSide holder = KvmSide.pc;
  Duration? handoverAt;
  KvmSide? previous;

  /// When the left button went down last.
  Duration? clickedAt;

  /// When each key went down last.
  final keyAt = <String, Duration>{};

  /// The lines at the bottom of the stage, each from the time it was said.
  final lines = <({Duration at, String text, bool strong})>[];

  void say(String text, {bool strong = false}) => lines.add((at: now, text: text, strong: strong));

  void handOver(KvmSide to, Duration at, double y) {
    if (holder == to) return;
    previous = holder;
    holder = to;
    handoverAt = at;
    crossY = y;
  }

  void press(String key, Duration at) => keyAt[key] = at;

  double _p(Duration? at, double seconds, [Curve curve = Curves.easeInOutCubic]) {
    if (at == null) return 0;
    final t = ((now - at).inMicroseconds / (seconds * Duration.microsecondsPerSecond)).clamp(
      0.0,
      1.0,
    );
    return curve.transform(t);
  }

  /// How much a side has the keyboard and mouse, 0 to 1.
  double holds(KvmSide side) {
    final arrived = _p(handoverAt, 0.35);
    if (handoverAt == null) return side == KvmSide.pc ? 1 : 0;
    return holder == side ? arrived : 1 - arrived;
  }

  /// How far the rings at the crossing have gone, 0 to 1; 1 before and after.
  double get ping =>
      handoverAt == null ? 1 : ((now - handoverAt!).inMicroseconds / 800000).clamp(0.0, 1.0);

  /// How far a key is down: 1 pressed, 0 up.
  double keyDown(String key) {
    final at = keyAt[key];
    if (at == null) return 0;
    final seconds = (now - at).inMicroseconds / Duration.microsecondsPerSecond;
    if (seconds < 0) return 0;
    if (seconds < 0.11) return 1;
    return (1 - (seconds - 0.11) / 0.1).clamp(0.0, 1.0);
  }

  /// How far the left button of the mouse is down.
  double get buttonDown {
    final at = clickedAt;
    if (at == null) return 0;
    final seconds = (now - at).inMicroseconds / Duration.microsecondsPerSecond;
    if (seconds < 0 || seconds > 0.22) return 0;
    return seconds < 0.1 ? 1 : 1 - (seconds - 0.1) / 0.12;
  }

  /// Where the mouse is on the desk: it follows the pointer, a little.
  Offset get mouse => kKvmMouseHome + (cursor - kKvmCursorAnchor) * kKvmMouseTravel;

  void tick(Duration time) {
    now = time;
    scene.seconds = time.inMicroseconds / Duration.microsecondsPerSecond;
    notifyListeners();
  }
}

/// The backdrop, the two computers on the desk, the keyboard and the mouse, and the lines
/// below.
class KvmStage extends StatelessWidget {
  const KvmStage({
    super.key,
    required this.model,
    required this.navigator,
    required this.words,
  });

  final KvmStageModel model;

  /// The navigator of the app, which is the window of the app on the desktop on the left.
  final Widget navigator;
  final KvmWords words;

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
          Positioned.fill(
            child: IgnorePointer(
              child: ListenableBuilder(
                listenable: model,
                builder: (context, _) => CustomPaint(painter: _RoomPainter(model, palette)),
              ),
            ),
          ),
          Positioned.fromRect(
            rect: kKvmPcScreen,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: FittedBox(
                fit: BoxFit.fill,
                child: SizedBox.fromSize(
                  size: kKvmPcDesktop,
                  child: ListenableBuilder(
                    listenable: model,
                    builder: (context, _) =>
                        _PcDesktop(model: model, navigator: navigator, words: words),
                  ),
                ),
              ),
            ),
          ),
          Positioned.fromRect(
            rect: kKvmMacScreen,
            child: IgnorePointer(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: FittedBox(
                  fit: BoxFit.fill,
                  child: SizedBox.fromSize(
                    size: kMacScreen,
                    child: ListenableBuilder(
                      listenable: model,
                      builder: (context, _) => _MacScreen(model: model),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: ListenableBuilder(
                listenable: model,
                builder: (context, _) => CustomPaint(painter: _GlowPainter(model, palette)),
              ),
            ),
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: ListenableBuilder(
                listenable: model,
                builder: (context, _) => CustomPaint(painter: _DeskPainter(model, palette)),
              ),
            ),
          ),
          ListenableBuilder(
            listenable: model,
            builder: (context, _) => _Labels(model: model, words: words, palette: palette),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------------
// The computer on the left

class _PcDesktop extends StatelessWidget {
  const _PcDesktop({required this.model, required this.navigator, required this.words});

  final KvmStageModel model;
  final Widget navigator;
  final KvmWords words;

  @override
  Widget build(BuildContext context) {
    final base = MediaQuery.of(context);
    final sending = model.pcHub.state.role == KvmRole.sending;
    return Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        const Positioned.fill(child: CustomPaint(painter: _WallpaperPainter())),
        Positioned.fromRect(
          rect: kKvmWindow,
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
                data: base.copyWith(size: kKvmWindow.size),
                // The hand that drags a screen of the arrangement is a touch pointer here (the
                // recorder has one mouse, which stands for the pointer on show), which must
                // not scroll the page instead.
                child: ScrollConfiguration(
                  behavior: ScrollConfiguration.of(
                    context,
                  ).copyWith(dragDevices: const <PointerDeviceKind>{}),
                  child: navigator,
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: kKvmTaskbar,
          child: CustomPaint(painter: _TaskbarPainter(words.clockDate)),
        ),
        if (sending)
          Positioned.fromRect(
            rect: kKvmPcNotice,
            child: _NoticeWindow(
              appearAt: model.handoverAt,
              now: model.now,
              child: KvmHandoverNotice(hub: model.pcHub),
            ),
          ),
      ],
    );
  }
}

/// A little window of the app that stands above the others: its content is the real notice.
class _NoticeWindow extends StatelessWidget {
  const _NoticeWindow({required this.appearAt, required this.now, required this.child});

  final Duration? appearAt;
  final Duration now;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = appearAt == null ? 1.0 : ((now - appearAt!).inMicroseconds / 260000).clamp(0.0, 1.0);
    final pop = Curves.easeOutBack.transform(t);
    return Opacity(
      opacity: Curves.easeOut.transform(t),
      child: Transform.scale(
        scale: 0.94 + 0.06 * pop,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            boxShadow: const [
              BoxShadow(color: Color(0x73101C3C), blurRadius: 30, offset: Offset(0, 12)),
              BoxShadow(color: Color(0x40101C3C), blurRadius: 4),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0x33101C3C)),
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// The wallpaper of the computer on the left: dusk over water. It is nobody's picture.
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
          const [Color(0xFF1D2A66), Color(0xFF2F63A8), Color(0xFF3AA6B9)],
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
    light(0.1, 0.08, 0.5, const Color(0x6648BFF4));
    light(0.85, 0.05, 0.36, const Color(0x558E7BFF));
    light(0.95, 0.95, 0.5, const Color(0x6635E8C4));
    for (var i = 0; i < 5; i++) {
      final y = size.height * (0.58 + i * 0.09);
      final path = Path()..moveTo(0, y);
      for (var x = 0.0; x <= size.width; x += 20) {
        path.lineTo(x, y + math.sin(x / 150 + i * 1.3) * 9);
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = Color.fromARGB(16 + i * 3, 255, 255, 255),
      );
    }
  }

  @override
  bool shouldRepaint(_WallpaperPainter oldDelegate) => false;
}

class _TaskbarPainter extends CustomPainter {
  _TaskbarPainter(this.date);

  final String date;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..drawRect(Offset.zero & size, Paint()..color = const Color(0xE6101A2E))
      ..drawRect(Rect.fromLTWH(0, 0, size.width, 1.2), Paint()..color = const Color(0x2AFFFFFF));
    final y = size.height / 2;
    const slot = 54.0;
    const tiles = 5;
    var x = (size.width - slot * tiles) / 2 + slot / 2;
    final orb = Offset(x, y);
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
    x += slot;
    // The app of this scene, open and in front.
    final tile = Rect.fromCenter(center: Offset(x, y - 2), width: 28, height: 28);
    _paintAppIcon(canvas, tile);
    canvas
      ..drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(x, y + 16), width: 18, height: 3),
          const Radius.circular(1.5),
        ),
        Paint()..color = const Color(0xFF8FA0FF),
      )
      ..drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(x, y - 1), width: 44, height: 38),
          const Radius.circular(8),
        ),
        Paint()..color = const Color(0x2EFFFFFF),
      );
    x += slot;
    for (final color in const [Color(0xFF6EC6A5), Color(0xFFF08A6B), Color(0xFFC7CCD8)]) {
      paintDemoIcon(
        canvas,
        Rect.fromCenter(center: Offset(x, y - 2), width: 28, height: 28),
        DemoIconKind.other,
        tint: color,
      );
      x += slot;
    }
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

/// The icon of the app on a button of the task bar: a tile of the logo's colours with a
/// screen on it.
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
// The Mac

class _MacScreen extends StatelessWidget {
  const _MacScreen({required this.model});

  final KvmStageModel model;

  @override
  Widget build(BuildContext context) {
    final receiving = model.macHub.state.role == KvmRole.receiving;
    return Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        Positioned.fill(child: CustomPaint(painter: _MacPainter(model.scene))),
        if (receiving)
          Positioned.fromRect(
            rect: kKvmMacNotice,
            child: _NoticeWindow(
              appearAt: model.handoverAt,
              now: model.now,
              child: KvmReceivingNotice(hub: model.macHub),
            ),
          ),
      ],
    );
  }
}

/// The Mac's screen: the wallpaper, the menu bar and the dock, and the notes window.
class _MacPainter extends CustomPainter {
  _MacPainter(this.scene);

  final DemoMacScene scene;

  @override
  void paint(Canvas canvas, Size size) {
    paintMacBackdrop(canvas, scene);
    final rect = kKvmNoteRect;
    final shape = RRect.fromRectAndRadius(rect, const Radius.circular(kDemoCorner * kKvmNoteScale));
    canvas
      ..drawRRect(
        shape.shift(const Offset(0, 22)),
        Paint()
          ..color = const Color(0x59101830)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 34),
      )
      ..save()
      ..translate(rect.left, rect.top)
      ..scale(kKvmNoteScale);
    paintDemoWindow(canvas, DemoPage.notes, scene.words, active: true, notes: scene.notes);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MacPainter old) => true;
}

// ---------------------------------------------------------------------------------
// The desk, the monitors, the keyboard and the mouse

class _RoomPainter extends CustomPainter {
  _RoomPainter(this.model, this.palette);

  final KvmStageModel model;
  final StagePalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    // The desk: a frosted top that runs the width of the stage.
    final desk = Rect.fromLTWH(0, kKvmDeskTop, size.width, size.height - kKvmDeskTop);
    canvas
      ..drawRect(
        desk,
        Paint()
          ..shader = ui.Gradient.linear(
            desk.topCenter,
            desk.bottomCenter,
            palette.dark
                ? const [Color(0x26FFFFFF), Color(0x0DFFFFFF)]
                : const [Color(0x70FFFFFF), Color(0x2EFFFFFF)],
          ),
      )
      ..drawRect(
        Rect.fromLTWH(0, kKvmDeskTop, size.width, 1.6),
        Paint()..color = Colors.white.withValues(alpha: palette.dark ? 0.28 : 0.85),
      );
    _monitor(canvas, kKvmPcScreen, mac: false);
    _monitor(canvas, kKvmMacScreen, mac: true);
  }

  void _monitor(Canvas canvas, Rect screen, {required bool mac}) {
    final cx = screen.center.dx;
    final body = RRect.fromRectAndRadius(
      screen.inflate(mac ? 6 : 7),
      Radius.circular(mac ? 9 : 11),
    );
    // The shadow on the desk.
    canvas.drawOval(
      Rect.fromCenter(center: Offset(cx, kKvmDeskTop + 9), width: 190, height: 14),
      Paint()
        ..color = const Color(0x66101C3C)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
    );
    final neckTop = body.bottom - 2;
    final neck = Path()
      ..moveTo(cx - (mac ? 20 : 24), neckTop)
      ..lineTo(cx + (mac ? 20 : 24), neckTop)
      ..lineTo(cx + (mac ? 28 : 34), kKvmDeskTop + 4)
      ..lineTo(cx - (mac ? 28 : 34), kKvmDeskTop + 4)
      ..close();
    final dark = mac
        ? const [Color(0xFFB4BAC8), Color(0xFFEDEFF4), Color(0xFFA9B0BF)]
        : const [Color(0xFF2A2F3B), Color(0xFF4A5163), Color(0xFF232833)];
    canvas.drawPath(
      neck,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(cx - 34, 0),
          Offset(cx + 34, 0),
          dark,
          const [0, 0.5, 1],
        ),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset(cx, kKvmDeskTop + 5), width: mac ? 128 : 140, height: 8),
        const Radius.circular(4),
      ),
      Paint()..color = mac ? const Color(0xFFC9CED9) : const Color(0xFF2E3442),
    );
    canvas
      ..drawRRect(
        body.shift(const Offset(0, 6)),
        Paint()
          ..color = const Color(0x44101C3C)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 12),
      )
      ..drawRRect(
        body,
        Paint()
          ..shader = ui.Gradient.linear(
            body.outerRect.topLeft,
            body.outerRect.bottomRight,
            mac
                ? const [Color(0xFFF2F4F8), Color(0xFFC9CEDA)]
                : const [Color(0xFF2B303C), Color(0xFF12151B)],
          ),
      )
      ..drawRRect(
        body,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = Colors.white.withValues(alpha: mac ? 0.7 : 0.18),
      );
    if (mac) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(screen.inflate(2.2), const Radius.circular(5)),
        Paint()..color = const Color(0xFF0B0D12),
      );
    }
  }

  @override
  bool shouldRepaint(_RoomPainter old) => old.palette.dark != palette.dark;
}

/// What marks who has the keyboard and mouse: a glow round the screen that has them, and the
/// rings at the edges where they went over.
class _GlowPainter extends CustomPainter {
  _GlowPainter(this.model, this.palette);

  final KvmStageModel model;
  final StagePalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    for (final (side, screen) in [
      (KvmSide.pc, kKvmPcScreen),
      (KvmSide.mac, kKvmMacScreen),
    ]) {
      final amount = model.holds(side);
      if (amount <= 0.01) continue;
      final shape = RRect.fromRectAndRadius(screen.inflate(10), const Radius.circular(14));
      canvas
        ..drawRRect(
          shape,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 10
            ..color = palette.accent.withValues(alpha: 0.34 * amount)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8),
        )
        ..drawRRect(
          shape,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.4
            ..color = palette.accent.withValues(alpha: 0.95 * amount),
        );
    }
    final ping = model.ping;
    if (ping < 1) {
      final grow = Curves.easeOut.transform(ping);
      final pc = Offset(kKvmPcScreen.right, model.crossY);
      final mac = Offset(kKvmMacScreen.left, kvmMacYFor(model.crossY));
      // The two edges that meet light up for a moment.
      final lit = (1 - Curves.easeIn.transform(ping)) * 0.9;
      for (final (at, towards) in [(pc, -1.0), (mac, 1.0)]) {
        final bar = Rect.fromCenter(center: at, width: 1, height: 120);
        final glow = Rect.fromLTRB(
          math.min(at.dx, at.dx + 26 * towards),
          bar.top,
          math.max(at.dx, at.dx + 26 * towards),
          bar.bottom,
        );
        canvas.drawRect(
          glow,
          Paint()
            ..shader = ui.Gradient.linear(
              Offset(at.dx, 0),
              Offset(at.dx + 26 * towards, 0),
              [palette.accent.withValues(alpha: 0.55 * lit), palette.accent.withValues(alpha: 0)],
            )
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7),
        );
      }
      for (final at in [pc, mac]) {
        canvas
          ..drawCircle(
            at,
            6 + 30 * grow,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 3 * (1 - grow) + 0.6
              ..color = palette.accent.withValues(alpha: 0.85 * (1 - grow)),
          )
          ..drawCircle(
            at,
            4 * (1 - grow) + 1,
            Paint()..color = palette.accent.withValues(alpha: 0.9 * (1 - grow)),
          );
      }
    }
  }

  @override
  bool shouldRepaint(_GlowPainter old) => true;
}

/// Rows of the keyboard: the name of a key the scene presses (empty for the ones it never
/// does), and its width in key units.
const _kRows = <List<(String, double)>>[
  [
    ('`', 1), ('1', 1), ('2', 1), ('3', 1), ('4', 1), ('5', 1), ('6', 1), ('7', 1),
    ('8', 1), ('9', 1), ('0', 1), ('-', 1), ('=', 1), ('', 2), //
  ],
  [
    ('', 1.5), ('q', 1), ('w', 1), ('e', 1), ('r', 1), ('t', 1), ('y', 1), ('u', 1),
    ('i', 1), ('o', 1), ('p', 1), ('[', 1), (']', 1), ('\\', 1.5), //
  ],
  [
    ('', 1.75), ('a', 1), ('s', 1), ('d', 1), ('f', 1), ('g', 1), ('h', 1), ('j', 1),
    ('k', 1), ('l', 1), (';', 1), ("'", 1), ('', 2.25), //
  ],
  [
    ('shift', 2.25), ('z', 1), ('x', 1), ('c', 1), ('v', 1), ('b', 1), ('n', 1), ('m', 1),
    (',', 1), ('.', 1), ('/', 1), ('', 2.75), //
  ],
  [
    ('', 1.25), ('', 1.25), ('', 1.25), ('space', 6.25), ('', 1.25), ('', 1.25), ('', 1.25),
    ('', 1.25), //
  ],
];

/// The key a letter or a space is on the keyboard.
String kvmKeyOf(String character) => character == ' ' ? 'space' : character.toLowerCase();

final _labelPainters = <String, TextPainter>{};

TextPainter _label(String text, double size, Color color) => _labelPainters.putIfAbsent(
  '$text|$size|${color.toARGB32()}',
  () => TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontFamily: kDemoFont,
        fontSize: size,
        fontWeight: FontWeight.w600,
        color: color,
        decoration: TextDecoration.none,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout(),
);

/// The mat, the keyboard and the mouse.
class _DeskPainter extends CustomPainter {
  _DeskPainter(this.model, this.palette);

  final KvmStageModel model;
  final StagePalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final dark = palette.dark;
    final mat = RRect.fromRectAndRadius(kKvmMat, const Radius.circular(14));
    canvas
      ..drawRRect(
        mat.shift(const Offset(0, 5)),
        Paint()
          ..color = const Color(0x40101C3C)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9),
      )
      ..drawRRect(
        mat,
        Paint()
          ..shader = ui.Gradient.linear(
            kKvmMat.topLeft,
            kKvmMat.bottomRight,
            const [Color(0xFF2C3556), Color(0xFF1C2340)],
          ),
      )
      ..drawRRect(
        mat.deflate(5),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = const Color(0x22FFFFFF),
      );
    _keyboard(canvas, dark);
    _mouse(canvas);
  }

  void _keyboard(Canvas canvas, bool dark) {
    final board = RRect.fromRectAndRadius(kKvmKeyboard.inflate(6), const Radius.circular(9));
    canvas
      ..drawRRect(
        board.shift(const Offset(0, 3)),
        Paint()
          ..color = const Color(0x55000000)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      )
      ..drawRRect(board, Paint()..color = const Color(0xFFD9DDE6))
      ..drawRRect(
        board,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = const Color(0xFFFFFFFF),
      );
    const gap = 2.4;
    final pitch = kKvmKeyboard.width / 15;
    final rowHeight = kKvmKeyboard.height / _kRows.length;
    for (final (r, row) in _kRows.indexed) {
      var x = kKvmKeyboard.left;
      for (final (name, units) in row) {
        final width = pitch * units;
        final rect = Rect.fromLTWH(
          x + gap / 2,
          kKvmKeyboard.top + r * rowHeight + gap / 2,
          width - gap,
          rowHeight - gap,
        );
        x += width;
        final down = name.isEmpty ? 0.0 : model.keyDown(name);
        final shape = RRect.fromRectAndRadius(
          rect.translate(0, down * 1.4),
          const Radius.circular(3),
        );
        // The key's edge, then its top.
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect.translate(0, 1.4), const Radius.circular(3)),
          Paint()..color = const Color(0xFFAEB5C4),
        );
        final top = Color.lerp(const Color(0xFFFFFFFF), palette.accent, down)!;
        canvas.drawRRect(shape, Paint()..color = top);
        if (down > 0.05) {
          canvas.drawRRect(
            shape.inflate(2.5),
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2
              ..color = palette.accent.withValues(alpha: 0.35 * down)
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.5),
          );
        }
        if (name.length == 1) {
          final painter = _label(
            name.toUpperCase(),
            9,
            Color.lerp(const Color(0xFF4A5166), Colors.white, down)!,
          );
          painter.paint(canvas, shape.center - Offset(painter.width / 2, painter.height / 2));
        }
      }
    }
  }

  void _mouse(Canvas canvas) {
    final at = model.mouse;
    const w = 30.0;
    const h = 46.0;
    final body = RRect.fromRectAndCorners(
      Rect.fromCenter(center: at, width: w, height: h),
      topLeft: const Radius.circular(15),
      topRight: const Radius.circular(15),
      bottomLeft: const Radius.circular(13),
      bottomRight: const Radius.circular(13),
    );
    canvas
      ..drawRRect(
        body.shift(const Offset(0, 4)),
        Paint()
          ..color = const Color(0x66000000)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      )
      ..drawRRect(
        body,
        Paint()
          ..shader = ui.Gradient.linear(body.outerRect.topLeft, body.outerRect.bottomRight, const [
            Color(0xFFFFFFFF),
            Color(0xFFD3D8E3),
          ]),
      )
      ..drawRRect(
        body,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = const Color(0xFFAEB5C4),
      );
    final down = model.buttonDown;
    if (down > 0) {
      canvas.save();
      canvas.clipRRect(body);
      canvas.drawRect(
        Rect.fromLTRB(body.left, body.top, at.dx - 0.5, at.dy - 6),
        Paint()..color = palette.accent.withValues(alpha: 0.85 * down),
      );
      canvas.restore();
    }
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = const Color(0xFF9AA2B4);
    canvas
      ..drawLine(Offset(at.dx, body.top + 1), Offset(at.dx, at.dy - 6), line)
      ..drawLine(Offset(body.left + 1, at.dy - 6), Offset(body.right - 1, at.dy - 6), line)
      ..drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(at.dx, at.dy - 14), width: 4.5, height: 11),
          const Radius.circular(2.2),
        ),
        Paint()..color = const Color(0xFF6B7388),
      );
  }

  @override
  bool shouldRepaint(_DeskPainter old) => true;
}

// ---------------------------------------------------------------------------------
// Words on the stage

class _Labels extends StatelessWidget {
  const _Labels({required this.model, required this.words, required this.palette});

  final KvmStageModel model;
  final KvmWords words;
  final StagePalette palette;

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      _heading(
        context,
        kKvmPcScreen.left,
        words.pcName,
        words.pcSystem,
        model.holds(KvmSide.pc),
      ),
      _heading(
        context,
        kKvmMacScreen.left,
        words.macName,
        words.macSystem,
        model.holds(KvmSide.mac),
      ),
      ..._lines(context),
    ],
  );

  Widget _heading(BuildContext context, double left, String title, String system, double holds) =>
      Positioned(
        left: left,
        top: 30,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Text(title, style: stageText(context, 22, palette.ink, weight: FontWeight.w700)),
            const SizedBox(width: 10),
            DecoratedBox(
              decoration: BoxDecoration(
                color: palette.pill,
                borderRadius: BorderRadius.circular(99),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                child: Text(
                  system,
                  style: stageText(
                    context,
                    13,
                    palette.dark ? palette.ink : Colors.white,
                    weight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            if (holds > 0.01) ...[
              const SizedBox(width: 8),
              Opacity(
                opacity: holds,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: palette.accent,
                    borderRadius: BorderRadius.circular(99),
                    boxShadow: [
                      BoxShadow(
                        color: palette.accent.withValues(alpha: 0.4),
                        blurRadius: 12,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(8, 3, 11, 3),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.mouse_rounded, size: 14, color: Colors.white),
                        const SizedBox(width: 5),
                        Text(
                          words.holding,
                          style: stageText(context, 13, Colors.white, weight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      );

  /// The line at the bottom, fading into the one before it.
  List<Widget> _lines(BuildContext context) {
    final lines = model.lines;
    final now = model.now;
    final at = lines.lastIndexWhere((line) => line.at <= now);
    if (at < 0) return const [];
    final line = lines[at];
    final t = at == 0 && line.at == Duration.zero
        ? 1.0
        : ((now - line.at).inMicroseconds / 400000).clamp(0.0, 1.0);
    final out = (1 - t * 2).clamp(0.0, 1.0);
    final fade = (t * 2 - 1).clamp(0.0, 1.0);
    Widget pill(({Duration at, String text, bool strong}) line, double opacity) => Positioned(
      left: 0,
      right: 0,
      top: 632,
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
    return [
      if (at > 0 && out > 0) pill(lines[at - 1], out),
      if (fade > 0) pill(line, fade),
    ];
  }
}
