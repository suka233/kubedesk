import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_registry.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart' show WindowKind;

import '../windowing/fake_window_host.dart';
import 'match_split_stage.dart' show StageHeading, StagePalette, stageText;
import 'remote_app_demo.dart';
import 'signature_stage.dart';

// The stage of the remote app scene: a Windows computer on the left, the Mac it controls on
// the right, and what the two do for each other. The desktop of the computer on the left is
// drawn here (a wallpaper and a task bar that look like no real system's), with the real
// window of the app standing on it, and the real windows of the remote app. The Mac on the
// right and the screens it keeps out of sight for the windows are painted from the same
// scene that the pretend host draws its pictures from.

/// Where the screen of the computer on the left is on the stage, and the desktop it shows.
const kPcArea = Rect.fromLTWH(30, 84, 480, 320);
const kPcDesktop = Size(1200, 800);
const kPcScale = 0.4;

/// The task bar at the foot of the desktop.
const kTaskbar = 48.0;

/// The window of the app on the desktop.
const kKubeRect = Rect.fromLTWH(24, 28, 800, 560);

/// Where the screen of the Mac is on the stage; a point of the Mac is [kMacScale] of a
/// stage pixel.
const kMacOrigin = Offset(600, 84);
const kMacScale = 1 / 3;

/// The screens the Mac keeps out of sight, one for each app, in points on the Mac's plane:
/// below its own screen.
const kNotesStage = Rect.fromLTWH(0, 1040, 640, 460);
const kBrowserStage = Rect.fromLTWH(680, 1040, 760, 500);

/// Where a window rests on its stage.
const kNotesRest = Rect.fromLTWH(85, 1105, 470, 330);
const kBrowserRest = Rect.fromLTWH(780, 1125, 560, 330);

/// Where the windows come up on the desktop, and where the second is put next to the first.
const kPcNotes = Rect.fromLTWH(657, 190, 470, 330);
const kPcBrowserOpen = Rect.fromLTWH(560, 400, 560, 330);
const kPcBrowserSide = Rect.fromLTWH(73, 190, 560, 330);

Rect macRect(Rect points) => Rect.fromLTWH(
  kMacOrigin.dx + points.left * kMacScale,
  kMacOrigin.dy + points.top * kMacScale,
  points.width * kMacScale,
  points.height * kMacScale,
);

/// A rectangle of the desktop of the computer on the left, on the stage.
Rect pcRectOnStage(Rect desktop) => Rect.fromLTWH(
  kPcArea.left + desktop.left * kPcScale,
  kPcArea.top + desktop.top * kPcScale,
  desktop.width * kPcScale,
  desktop.height * kPcScale,
);

/// Words on the stage.
class RemoteAppWords {
  const RemoteAppWords._(
    this.pcTitle,
    this.pcRole,
    this.macTitle,
    this.macRole,
    this.hidden,
    this.stageOf,
    this.perApp,
    this.sayStart,
    this.sayPick,
    this.sayMoved,
    this.sayType,
    this.sayBrowser,
    this.caption,
    this.clockDate,
  );

  static const zh = RemoteAppWords._(
    '你的 Windows 电脑',
    '控制端',
    '对方的 Mac',
    '被控端',
    '隐藏的舞台屏 · Mac 自己的屏幕上看不到',
    '舞台',
    '每个应用\n一路画面',
    '对方的 Mac 上开着笔记和浏览器',
    '在工具栏里选一个 Mac 应用',
    '笔记的窗口被挪到了隐藏的舞台屏上',
    '在窗口里打字，舞台屏上的窗口同步变化',
    '再打开浏览器，拖到笔记旁边并排',
    'Mac 应用，在 Windows 上像本地窗口一样用',
    '2026/11/24',
  );

  static const en = RemoteAppWords._(
    'Your Windows PC',
    'Controller',
    'The Mac you control',
    'Host',
    'Hidden stage screens · not on the Mac\'s own display',
    'Stage',
    'One stream\nper app',
    'The Mac is running Notes and Browser',
    'Pick a Mac app from the toolbar',
    'The Notes window moves to a hidden stage screen',
    'Type in the window and the stage follows',
    'Open Browser too and put it beside Notes',
    'Use Mac apps like local windows on Windows',
    '11/24/2026',
  );

  final String pcTitle;
  final String pcRole;
  final String macTitle;
  final String macRole;
  final String hidden;
  final String stageOf;
  final String perApp;
  final String sayStart;
  final String sayPick;
  final String sayMoved;
  final String sayType;
  final String sayBrowser;
  final String caption;
  final String clockDate;
}

/// Rectangles that move between two places.
Rect lerpRect(Rect a, Rect b, double t) => Rect.lerp(a, b, t)!;

/// What the stage shows that is not the app itself: where the windows are, which of
/// the Mac's stages are up, the lines at the bottom. The script sets the moments
/// ([notesStageAt] ...) as it reaches them, and [tick] derives the rest from the clock
/// of the recording once per frame.
class RemoteAppStageModel extends ChangeNotifier {
  RemoteAppStageModel(this.scene);

  final DemoMacScene scene;

  Duration now = Duration.zero;

  /// The button of the task bar that stands for the window the keyboard is in: 0 is the
  /// app itself, then the windows of the remote app in the order they came.
  int focus = 0;

  // The Mac.
  Duration? notesStageAt;
  Duration? notesSlideAt;
  Duration? browserStageAt;
  Duration? browserSlideAt;

  // The desktop.
  Duration? kubeMinimizeAt;
  Duration? browserDragAt;

  /// When each window of the remote app was first seen on the desktop.
  final seen = <int, Duration>{};

  /// The lines at the bottom of the stage, each from the time it was said.
  final lines = <({Duration at, String text, bool strong})>[];

  void say(String text, {bool strong = false}) => lines.add((at: now, text: text, strong: strong));

  static final _initial = {
    DemoPage.notes: const Rect.fromLTWH(84, 96, 470, 330),
    DemoPage.roadmap: const Rect.fromLTWH(640, 150, 560, 330),
  };

  double _p(Duration? at, double seconds, [Curve curve = Curves.easeInOutCubic]) {
    if (at == null) return 0;
    final t = ((now - at).inMicroseconds / (seconds * Duration.microsecondsPerSecond)).clamp(
      0.0,
      1.0,
    );
    return curve.transform(t);
  }

  double get notesSlide => _p(notesSlideAt, 0.8);
  double get browserSlide => _p(browserSlideAt, 0.8);

  /// 0 before the stage of an app comes up, 1 once it is; it overshoots a little.
  double notesStage() => _p(notesStageAt, 0.55, Curves.easeOutBack);
  double browserStage() => _p(browserStageAt, 0.55, Curves.easeOutBack);

  /// How far the ring that goes out from a new stage is, 0 to 1.
  double notesPing() => _p(notesStageAt, 0.9, Curves.easeOut);
  double browserPing() => _p(browserStageAt, 0.9, Curves.easeOut);

  /// The number of streams that are up: an app has its own as soon as its stage is.
  int get streams => (notesStageAt == null ? 0 : 1) + (browserStageAt == null ? 0 : 1);

  /// When the latest stream came up.
  Duration? get lastStreamAt {
    final a = notesStageAt;
    final b = browserStageAt;
    if (a == null) return b;
    if (b == null) return a;
    return a > b ? a : b;
  }

  double get kubeMinimize => _p(kubeMinimizeAt, 0.4, Curves.easeInCubic);
  double get browserDrag => _p(browserDragAt, 0.85);

  /// The window [index] of the remote app, on the desktop.
  Rect pcRect(int index) =>
      index == 0 ? kPcNotes : lerpRect(kPcBrowserOpen, kPcBrowserSide, browserDrag);

  /// How far a window has come up since it was first seen: 0 to 1, with a little bounce.
  double pop(int viewId) {
    final at = seen[viewId];
    if (at == null) return 0;
    return Curves.easeOutBack.transform(
      ((now - at).inMicroseconds / 300000).clamp(0.0, 1.0),
    );
  }

  void tick(Duration time) {
    now = time;
    scene.seconds = time.inMicroseconds / Duration.microsecondsPerSecond;
    scene.rects[DemoPage.notes] = lerpRect(_initial[DemoPage.notes]!, kNotesRest, notesSlide);
    scene.rects[DemoPage.roadmap] = lerpRect(
      _initial[DemoPage.roadmap]!,
      kBrowserRest,
      browserSlide,
    );
    notifyListeners();
  }
}

/// The brand backdrop, the computer on the left with the windows of the remote app on its
/// desktop, the Mac on the right with its hidden screens, and the lines below.
class RemoteAppStage extends StatelessWidget {
  const RemoteAppStage({
    super.key,
    required this.model,
    required this.navigator,
    required this.host,
    required this.registry,
    required this.words,
    required this.demo,
  });

  final RemoteAppStageModel model;

  /// The navigator of the app, which is the window of the app on the desktop.
  final Widget navigator;
  final FakeWindowHost host;
  final RemoteAppViewRegistry registry;
  final RemoteAppWords words;
  final DemoWords demo;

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
            origin: Offset(kPcArea.left, 0),
            title: words.pcTitle,
            role: words.pcRole,
            palette: palette,
            top: 30,
          ),
          StageHeading(
            origin: Offset(kMacOrigin.dx, 0),
            title: words.macTitle,
            role: words.macRole,
            palette: palette,
            top: 30,
          ),
          Positioned.fill(
            child: IgnorePointer(
              child: ListenableBuilder(
                listenable: model,
                builder: (context, _) => CustomPaint(
                  painter: _MonitorPainter(model.scene, palette),
                ),
              ),
            ),
          ),
          Positioned.fromRect(
            rect: kPcArea,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: FittedBox(
                fit: BoxFit.fill,
                child: SizedBox.fromSize(
                  size: kPcDesktop,
                  child: ListenableBuilder(
                    listenable: model,
                    builder: (context, _) => _PcDesktop(
                      model: model,
                      navigator: navigator,
                      host: host,
                      registry: registry,
                      words: words,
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
                builder: (context, _) => CustomPaint(
                  painter: _MacPainter(model, palette),
                ),
              ),
            ),
          ),
          ListenableBuilder(
            listenable: model,
            builder: (context, _) =>
                _Labels(model: model, words: words, demo: demo, palette: palette),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------------
// The computer on the left

class _PcDesktop extends StatelessWidget {
  const _PcDesktop({
    required this.model,
    required this.navigator,
    required this.host,
    required this.registry,
    required this.words,
  });

  final RemoteAppStageModel model;
  final Widget navigator;
  final FakeWindowHost host;
  final RemoteAppViewRegistry registry;
  final RemoteAppWords words;

  @override
  Widget build(BuildContext context) {
    final views = host.remoteViewsOf(WindowKind.remoteApp).toList();
    for (final view in views) {
      model.seen.putIfAbsent(view, () => model.now);
    }
    final layout = _TaskbarLayout.of(model, views);
    final minimize = model.kubeMinimize;
    final base = MediaQuery.of(context);
    return Stack(
      clipBehavior: Clip.hardEdge,
      children: [
        const Positioned.fill(child: CustomPaint(painter: _WallpaperPainter())),
        Positioned.fromRect(
          rect: kKubeRect,
          child: IgnorePointer(
            ignoring: minimize > 0.4,
            child: Opacity(
              opacity: 1 - minimize,
              child: Transform(
                alignment: Alignment.center,
                transform: Matrix4.identity()
                  ..translateByDouble(
                    (layout.kube - kKubeRect.center.dx) * minimize,
                    (kPcDesktop.height - kTaskbar / 2 - kKubeRect.center.dy) * minimize,
                    0,
                    1,
                  )
                  ..scaleByDouble(1 - 0.92 * minimize, 1 - 0.92 * minimize, 1, 1),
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
            ),
          ),
        ),
        for (final (index, view) in views.indexed)
          _RemoteWindow(
            key: ValueKey(view),
            rect: model.pcRect(index),
            pop: model.pop(view),
            builder: registry.builderFor(view),
          ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: kTaskbar,
          child: CustomPaint(painter: _TaskbarPainter(layout, words.clockDate)),
        ),
      ],
    );
  }
}

/// One window of the remote app on the desktop: the real view, at the size of its picture.
class _RemoteWindow extends StatelessWidget {
  const _RemoteWindow({super.key, required this.rect, required this.pop, required this.builder});

  final Rect rect;
  final double pop;
  final WidgetBuilder? builder;

  @override
  Widget build(BuildContext context) {
    final base = MediaQuery.of(context);
    final shown = pop.clamp(0.0, 1.0);
    return Positioned.fromRect(
      rect: rect,
      child: Opacity(
        opacity: shown,
        child: Transform.scale(
          scale: 0.9 + 0.1 * pop,
          alignment: Alignment.center,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(kDemoCorner),
              boxShadow: const [
                BoxShadow(color: Color(0x73101C3C), blurRadius: 44, offset: Offset(0, 18)),
                BoxShadow(color: Color(0x40101C3C), blurRadius: 5),
              ],
            ),
            child: MediaQuery(
              // The pictures are two pixels to the point, as the Mac's screen has them.
              data: base.copyWith(
                size: rect.size,
                devicePixelRatio: kDemoPixelsPerPoint.toDouble(),
              ),
              child: _OverlayBox(builder: builder),
            ),
          ),
        ),
      ),
    );
  }
}

/// Gives what it holds an overlay of its own, as a window of its own has, for the menu of
/// its island and for tooltips.
class _OverlayBox extends StatefulWidget {
  const _OverlayBox({required this.builder});

  final WidgetBuilder? builder;

  @override
  State<_OverlayBox> createState() => _OverlayBoxState();
}

class _OverlayBoxState extends State<_OverlayBox> {
  late final OverlayEntry _entry = OverlayEntry(
    builder: (context) => widget.builder?.call(context) ?? const SizedBox.shrink(),
  );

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
          const [
            Color(0xFF12304F),
            Color(0xFF1C5F8C),
            Color(0xFF2B8C9E),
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
    light(0.08, 0.1, 0.46, const Color(0x6648BFF4));
    light(0.78, 0.0, 0.34, const Color(0x558E7BFF));
    light(0.92, 0.9, 0.5, const Color(0x6635E8C4));
    // Slow waves.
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

/// Where the buttons of the task bar are, in the pixels of the desktop.
class _TaskbarLayout {
  _TaskbarLayout._(this.kube, this.tasks, this.start);

  factory _TaskbarLayout.of(RemoteAppStageModel model, List<int> views) {
    const slot = 54.0;
    final appears = [1.0, for (final view in views) model.pop(view).clamp(0.0, 1.0)];
    final total = slot + appears.fold<double>(0, (sum, a) => sum + slot * a);
    var x = (kPcDesktop.width - total) / 2;
    final start = x + slot / 2;
    x += slot;
    final tasks = <_Task>[];
    for (final (i, appear) in appears.indexed) {
      final width = slot * appear;
      tasks.add(
        _Task(
          center: x + width / 2,
          appear: appear,
          kind: i == 0
              ? null
              : i == 1
              ? DemoIconKind.notes
              : DemoIconKind.browser,
          focused: i == model.focus,
        ),
      );
      x += width;
    }
    return _TaskbarLayout._(tasks.first.center, tasks, start);
  }

  final double kube;
  final List<_Task> tasks;
  final double start;
}

class _Task {
  const _Task({
    required this.center,
    required this.appear,
    required this.kind,
    required this.focused,
  });

  final double center;
  final double appear;

  /// The picture on the button: null for the app itself.
  final DemoIconKind? kind;
  final bool focused;
}

class _TaskbarPainter extends CustomPainter {
  _TaskbarPainter(this.layout, this.date);

  final _TaskbarLayout layout;
  final String date;

  @override
  void paint(Canvas canvas, Size size) {
    final bar = Offset.zero & size;
    canvas
      ..drawRect(bar, Paint()..color = const Color(0xE6101A2E))
      ..drawRect(
        Rect.fromLTWH(0, 0, size.width, 1.2),
        Paint()..color = const Color(0x2AFFFFFF),
      );
    final y = size.height / 2;
    // The start button: an orb.
    final orb = Offset(layout.start, y);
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
    for (final task in layout.tasks) {
      if (task.appear <= 0.01) continue;
      canvas
        ..save()
        ..translate(task.center, y)
        ..scale(task.appear);
      if (task.focused) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(center: Offset.zero, width: 44, height: 38),
            const Radius.circular(8),
          ),
          Paint()..color = const Color(0x2EFFFFFF),
        );
      }
      final icon = Rect.fromCenter(center: const Offset(0, -2), width: 28, height: 28);
      final kind = task.kind;
      if (kind == null) {
        _paintAppIcon(canvas, icon);
      } else {
        paintDemoIcon(canvas, icon, kind);
      }
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: const Offset(0, 16), width: task.focused ? 18 : 7, height: 3),
          const Radius.circular(1.5),
        ),
        Paint()..color = task.focused ? const Color(0xFF8FA0FF) : const Color(0x99FFFFFF),
      );
      canvas.restore();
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
  bool shouldRepaint(_TaskbarPainter old) => true;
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
        const [
          Color(0xFF35E8C4),
          Color(0xFF6A7DFF),
          Color(0xFF9A7DFF),
        ],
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
// The monitors, the Mac

class _MonitorPainter extends CustomPainter {
  _MonitorPainter(this.scene, this.palette);

  final DemoMacScene scene;
  final StagePalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    // The computer on the left: a screen on a foot.
    const pc = kPcArea;
    _monitor(canvas, pc, foot: true);
    // The Mac: a bezel about the screen, which the painter of the Mac fills in.
    final mac = Rect.fromLTWH(kMacOrigin.dx, kMacOrigin.dy, 1440 * kMacScale, 900 * kMacScale);
    _monitor(canvas, mac, foot: false);
  }

  void _monitor(Canvas canvas, Rect screen, {required bool foot}) {
    final body = RRect.fromRectAndRadius(screen.inflate(6), const Radius.circular(10));
    if (foot) {
      canvas.drawOval(
        Rect.fromCenter(
          center: Offset(screen.center.dx, screen.bottom + 42),
          width: screen.width * 0.5,
          height: 10,
        ),
        Paint()
          ..color = const Color(0x40101C3C).withValues(alpha: 0.25)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6),
      );
      final neck = Path()
        ..moveTo(screen.center.dx - 22, screen.bottom + 6)
        ..lineTo(screen.center.dx + 22, screen.bottom + 6)
        ..lineTo(screen.center.dx + 30, screen.bottom + 36)
        ..lineTo(screen.center.dx - 30, screen.bottom + 36)
        ..close();
      canvas
        ..drawPath(
          neck,
          Paint()
            ..shader = ui.Gradient.linear(
              Offset(screen.center.dx - 30, 0),
              Offset(screen.center.dx + 30, 0),
              const [Color(0xFFB9BFCC), Color(0xFFE9ECF2), Color(0xFFAEB5C3)],
              const [0, 0.5, 1],
            ),
        )
        ..drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: Offset(screen.center.dx, screen.bottom + 37),
              width: 124,
              height: 7,
            ),
            const Radius.circular(3.5),
          ),
          Paint()..color = const Color(0xFFC4CAD6),
        );
    }
    canvas
      ..drawRRect(
        body.shift(const Offset(0, 8)),
        Paint()
          ..color = const Color(0x55101C3C)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 16),
      )
      ..drawRRect(body, Paint()..color = palette.bezel)
      ..drawRRect(
        body,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = const Color(0x33FFFFFF),
      );
  }

  @override
  bool shouldRepaint(_MonitorPainter old) => false;
}

/// The Mac's screen, with its windows, and the screens it keeps out of sight.
class _MacPainter extends CustomPainter {
  _MacPainter(this.model, this.palette) : super(repaint: model);

  final RemoteAppStageModel model;
  final StagePalette palette;

  static const _notesColor = Color(0xFFF0791E);
  static const _browserColor = Color(0xFF4A5BE0);

  @override
  void paint(Canvas canvas, Size size) {
    final scene = model.scene;
    // The screen of the Mac.
    final screen = macRect(const Rect.fromLTWH(0, 0, 1440, 900));
    canvas
      ..save()
      ..clipRRect(RRect.fromRectAndRadius(screen, const Radius.circular(4)))
      ..translate(screen.left, screen.top)
      ..scale(kMacScale);
    paintMacBackdrop(canvas, scene);
    canvas.restore();
    // The screens out of sight come first, so that the windows are above them.
    _stage(canvas, kNotesStage, model.notesStage(), model.notesPing(), _notesColor);
    _stage(canvas, kBrowserStage, model.browserStage(), model.browserPing(), _browserColor);
    // Windows, back to front. One that is on the Mac's screen is cut by it.
    for (final placed in scene.windows) {
      final onScreen = (Offset.zero & kMacScreen).inflate(4);
      final inScreen =
          onScreen.contains(placed.rect.topLeft) && onScreen.contains(placed.rect.bottomRight);
      canvas
        ..save()
        ..translate(kMacOrigin.dx, kMacOrigin.dy)
        ..scale(kMacScale);
      if (inScreen) canvas.clipRect(const Rect.fromLTWH(0, 0, 1440, 900));
      paintMacWindow(canvas, placed, scene);
      canvas.restore();
    }
  }

  /// The screen of an app that is out of sight: a dashed frame that comes up around the
  /// place where the windows of the app stand.
  void _stage(Canvas canvas, Rect points, double appear, double ping, Color color) {
    if (appear <= 0) return;
    final rect = macRect(points);
    final grow = Curves.easeOut.transform(ping);
    if (ping < 1) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect.inflate(6 + 22 * grow), Radius.circular(12 + 14 * grow)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2 * (1 - grow) + 0.6
          ..color = color.withValues(alpha: 0.5 * (1 - grow)),
      );
    }
    final pop = 0.92 + 0.08 * appear;
    canvas
      ..save()
      ..translate(rect.center.dx, rect.center.dy)
      ..scale(pop)
      ..translate(-rect.center.dx, -rect.center.dy);
    final alpha = (appear * 1.5).clamp(0.0, 1.0);
    final body = RRect.fromRectAndRadius(rect, const Radius.circular(8));
    canvas
      ..saveLayer(rect.inflate(30), Paint()..color = Colors.white.withValues(alpha: alpha))
      ..drawRRect(
        body.inflate(2),
        Paint()
          ..color = color.withValues(alpha: 0.4)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
      )
      ..drawRRect(body, Paint()..color = const Color(0xFF181C2A))
      ..drawRRect(
        body,
        Paint()
          ..shader = ui.Gradient.linear(rect.topLeft, rect.bottomRight, [
            color.withValues(alpha: 0.5),
            const Color(0xFF181C2A).withValues(alpha: 0.0),
          ]),
      );
    _dashed(
      canvas,
      Path()..addRRect(RRect.fromRectAndRadius(rect.inflate(4), const Radius.circular(11))),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = color.withValues(alpha: 0.95),
    );
    canvas
      ..restore()
      ..restore();
  }

  static void _dashed(Canvas canvas, Path path, Paint paint) {
    for (final metric in path.computeMetrics()) {
      for (var at = 0.0; at < metric.length; at += 11) {
        canvas.drawPath(metric.extractPath(at, math.min(at + 6, metric.length)), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_MacPainter old) => true;
}

// ---------------------------------------------------------------------------------
// Words on the stage

class _Labels extends StatelessWidget {
  const _Labels({
    required this.model,
    required this.words,
    required this.demo,
    required this.palette,
  });

  final RemoteAppStageModel model;
  final RemoteAppWords words;
  final DemoWords demo;
  final StagePalette palette;

  @override
  Widget build(BuildContext context) {
    final any = model.streams > 0;
    final hiddenAppear = Curves.easeOut.transform(
      (math.max(model.notesStage(), model.browserStage())).clamp(0.0, 1.0),
    );
    final stageChip = _StageChip(
      palette: palette,
      icon: DemoIconKind.notes,
      label: '${words.stageOf} · ${demo.notesApp}',
      appear: model.notesStage().clamp(0.0, 1.0),
    );
    final browserChip = _StageChip(
      palette: palette,
      icon: DemoIconKind.browser,
      label: '${words.stageOf} · ${demo.browserApp}',
      appear: model.browserStage().clamp(0.0, 1.0),
    );
    final notes = macRect(kNotesStage);
    final browser = macRect(kBrowserStage);
    // Half way between the two monitors.
    final linkX = (kPcArea.right + kMacOrigin.dx) / 2;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        // What the screens out of sight are.
        Positioned(
          left: kMacOrigin.dx,
          top: kMacOrigin.dy + 300 + 12,
          child: Opacity(
            opacity: hiddenAppear,
            child: _HiddenTag(text: words.hidden, palette: palette),
          ),
        ),
        Positioned(left: notes.left + 8, top: notes.top + 6, child: stageChip),
        Positioned(left: browser.left + 8, top: browser.top + 6, child: browserChip),
        // The mark between the two sides: how many streams carry the windows.
        Positioned(
          left: linkX - 22,
          top: 244 - 22,
          width: 44,
          height: 44,
          child: CustomPaint(
            painter: _LinkPainter(
              streams: model.streams,
              ping: model.lastStreamAt == null
                  ? 1
                  : ((model.now - model.lastStreamAt!).inMicroseconds / 900000).clamp(0.0, 1.0),
              palette: palette,
            ),
          ),
        ),
        if (any)
          Positioned(
            left: linkX - 40,
            width: 80,
            top: 244 + 26,
            child: Text(
              words.perApp,
              textAlign: TextAlign.center,
              style: stageText(context, 12, palette.inkSoft, weight: FontWeight.w600),
            ),
          ),
        ..._lines(context),
      ],
    );
  }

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
      top: 630,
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

/// "Hidden stage screens: not on the Mac's own display".
class _HiddenTag extends StatelessWidget {
  const _HiddenTag({required this.text, required this.palette});

  final String text;
  final StagePalette palette;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: palette.chip,
      borderRadius: BorderRadius.circular(99),
      border: Border.all(color: palette.chipEdge),
      boxShadow: const [
        BoxShadow(color: Color(0x1A101C3C), blurRadius: 8, offset: Offset(0, 2)),
      ],
    ),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(10, 4, 13, 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.visibility_off_outlined, size: 15, color: palette.accent),
          const SizedBox(width: 6),
          Text(
            text,
            style: stageText(
              context,
              12.5,
              palette.dark ? palette.inkSoft : const Color(0xFF3A4660),
              weight: FontWeight.w600,
            ),
          ),
        ],
      ),
    ),
  );
}

/// The small name inside the frame of a stage.
class _StageChip extends StatelessWidget {
  const _StageChip({
    required this.palette,
    required this.icon,
    required this.label,
    required this.appear,
  });

  final StagePalette palette;
  final DemoIconKind icon;
  final String label;
  final double appear;

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: Curves.easeOut.transform(appear),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox.square(
          dimension: 14,
          child: CustomPaint(painter: _IconPainter(icon)),
        ),
        const SizedBox(width: 5),
        Text(
          label,
          style: stageText(context, 11.5, Colors.white, weight: FontWeight.w600),
        ),
      ],
    ),
  );
}

class _IconPainter extends CustomPainter {
  const _IconPainter(this.kind);

  final DemoIconKind kind;

  @override
  void paint(Canvas canvas, Size size) => paintDemoIcon(canvas, Offset.zero & size, kind);

  @override
  bool shouldRepaint(_IconPainter old) => old.kind != kind;
}

/// The mark between the sides: the streams that carry the windows of the apps.
class _LinkPainter extends CustomPainter {
  _LinkPainter({required this.streams, required this.ping, required this.palette});

  final int streams;
  final double ping;
  final StagePalette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final live = streams > 0;
    final color = live ? palette.green : palette.inkSoft;
    if (live && ping < 1) {
      final grow = Curves.easeOut.transform(ping);
      canvas.drawCircle(
        c,
        size.width / 2 - 3 + 14 * grow,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2 * (1 - grow) + 0.5
          ..color = palette.green.withValues(alpha: 0.55 * (1 - grow)),
      );
    }
    canvas
      ..drawCircle(
        c + const Offset(0, 2),
        size.width / 2 - 3,
        Paint()
          ..color = const Color(0x2A101C3C)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
      )
      ..drawCircle(
        c,
        size.width / 2 - 3,
        Paint()..color = palette.dark ? const Color(0xE61A2440) : Colors.white,
      );
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = live ? palette.greenInk : palette.inkSoft.withValues(alpha: 0.5);
    // Two arrows, one each way.
    const half = 8.0;
    canvas
      ..drawLine(c + const Offset(-half, -4), c + const Offset(half, -4), line)
      ..drawPath(
        Path()
          ..moveTo(c.dx + half - 4, c.dy - 8)
          ..lineTo(c.dx + half, c.dy - 4)
          ..lineTo(c.dx + half - 4, c.dy),
        line,
      )
      ..drawLine(c + const Offset(-half, 5), c + const Offset(half, 5), line)
      ..drawPath(
        Path()
          ..moveTo(c.dx - half + 4, c.dy + 1)
          ..lineTo(c.dx - half, c.dy + 5)
          ..lineTo(c.dx - half + 4, c.dy + 9),
        line,
      );
    if (streams > 0) {
      final badge = c + const Offset(14, -14);
      canvas
        ..drawCircle(badge, 9, Paint()..color = color)
        ..drawCircle(
          badge,
          9,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6
            ..color = Colors.white,
        );
      final painter = TextPainter(
        text: TextSpan(
          text: '$streams',
          style: const TextStyle(
            fontFamily: kDemoFont,
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: Colors.white,
            decoration: TextDecoration.none,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      painter.paint(canvas, badge - Offset(painter.width / 2, painter.height / 2));
    }
  }

  @override
  bool shouldRepaint(_LinkPainter old) =>
      old.streams != streams || old.ping != ping || old.palette.dark != palette.dark;
}
