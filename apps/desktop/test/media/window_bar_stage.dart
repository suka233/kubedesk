import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/onboarding/brand_mark.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_registry.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart' show WindowKind;

import '../windowing/fake_window_host.dart';
import 'desk_stage.dart';
import 'match_split_stage.dart' show StageHeading, StagePalette, stageText;
import 'remote_app_demo.dart';
import 'signature_stage.dart';

// The stage of the thin bar: a Windows computer with the window of an app of the Mac on its
// desktop, KubeDesk's own window behind it, and the Mac the app runs on beside it.

/// The screen of the computer on the left, and of the Mac.
const kBarPc = Rect.fromLTWH(40, 88, 793.6, 496);
const _macArea = Rect.fromLTWH(880, 88, 200, 125);

/// KubeDesk's window and the window of the notes, on the desktop.
const kBarKube = Rect.fromLTWH(32, 34, 900, 610);
const kBarNotes = Rect.fromLTWH(464, 178, 760, 524);

const _caption = 32.0;
const _strip = 40.0;

/// The top of KubeDesk's window, on the stage: one bar, or the two there used to be.
Rect barTitle({required bool two}) => deskRect(
  kBarPc,
  Rect.fromLTWH(
    kBarKube.left,
    kBarKube.top,
    kBarKube.width,
    two ? _caption + _strip : _strip,
  ),
);

/// The window of the notes on the stage, or a part of it.
Rect barNotes([Rect? part]) => deskRect(
  kBarPc,
  part == null ? kBarNotes : part.shift(kBarNotes.topLeft),
);

class BarWords {
  const BarWords._({
    required this.pc,
    required this.pcRole,
    required this.mac,
    required this.macRole,
    required this.start,
    required this.covered,
    required this.pick,
    required this.bare,
    required this.weak,
    required this.point,
    required this.two,
    required this.one,
    required this.caption,
    required this.titleBar,
    required this.tabBar,
    required this.date,
  });

  static const zh = BarWords._(
    pc: '你的 Windows 电脑',
    pcRole: '窗口开在这里',
    mac: '对方的 Mac',
    macRole: '运行笔记',
    start: 'Mac 的笔记，开在 Windows 桌面上',
    covered: '胶囊挡住了窗口标题',
    pick: '在菜单里换成细条',
    bare: '换成细条，标题露出来',
    weak: '网络变差，细条跟着变',
    point: '要用时，移上去就展开',
    two: '主窗口以前有两条',
    one: '现在合成一条',
    caption: '远程窗口，也能这么干净',
    titleBar: '标题栏',
    tabBar: '标签栏',
    date: '2026/11/24',
  );

  static const en = BarWords._(
    pc: 'Your Windows PC',
    pcRole: 'shows the window',
    mac: 'Their Mac',
    macRole: 'runs Notes',
    start: 'Notes from a Mac, on a Windows desktop',
    covered: 'The capsule covers the title',
    pick: 'Pick the thin bar in the menu',
    bare: 'As a thin bar, it leaves the title clear',
    weak: 'A weak network changes the bar',
    point: 'Point at it when you need the buttons',
    two: 'The main window used to have two bars',
    one: 'Now it is one',
    caption: 'Remote windows, nice and clean',
    titleBar: 'Title bar',
    tabBar: 'Tabs',
    date: '11/24/2026',
  );

  final String pc, pcRole, mac, macRole;
  final String start, covered, pick, bare, weak, point, two, one, caption;
  final String titleBar, tabBar, date;
}

/// The Mac of the scene: its notes stand in a window of their own on the other computer, and
/// so are not on its own screen.
class BarMacScene extends DemoMacScene {
  BarMacScene(super.words) {
    active = DemoPage.notes;
    rects[DemoPage.roadmap] = const Rect.fromLTWH(250, 120, 560, 330);
    rects[DemoPage.calendar] = const Rect.fromLTWH(610, 340, 520, 340);
  }

  ui.Image? _screen;

  @override
  List<DemoPlaced> get windows => [
    for (final page in [DemoPage.roadmap, DemoPage.calendar])
      DemoPlaced(page, rects[page]!, active: false),
  ];

  @override
  ui.Image windowPicture(DemoPage page, {double pixelsPerPoint = 4}) {
    final size = kBarNotes.size * pixelsPerPoint;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..drawRect(Offset.zero & size, Paint()..color = Colors.black)
      ..scale(pixelsPerPoint);
    _paintNotes(canvas, kBarNotes.size, words);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(size.width.round(), size.height.round());
    picture.dispose();
    return image;
  }

  /// Nothing on the screen moves, so it is drawn once.
  @override
  ui.Image screenPicture({double pixelsPerPoint = 2}) =>
      (_screen ??= super.screenPicture(pixelsPerPoint: pixelsPerPoint)).clone();

  @override
  void dispose() {
    _screen?.dispose();
    super.dispose();
  }
}

/// The window of the notes as the Mac tells of it.
AppViewWindow barHostWindow(DemoWords words) => AppViewWindow(
  windowId: DemoPage.notes.windowId,
  kind: AppViewWindowKind.normal,
  title: words.notesTitle,
  widthPx: (kBarNotes.width * 4).round(),
  heightPx: (kBarNotes.height * 4).round(),
  widthPoints: kBarNotes.width,
  heightPoints: kBarNotes.height,
  xPoints: 0,
  yPoints: 0,
  active: true,
  cornerRadiusPoints: kDemoCorner,
  streamId: 0,
);

/// The notes, with their title in the middle of the title bar.
void _paintNotes(Canvas canvas, Size size, DemoWords w) {
  const bar = 44.0;
  const side = 188.0;
  const ink = Color(0xFF2B2A26);
  const soft = Color(0xFF8D897E);
  const line = Color(0xFFE6E1D4);
  const amber = Color(0xFFF2A91E);
  final fill = Paint();
  final shape = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(kDemoCorner));
  canvas
    ..save()
    ..clipRRect(shape)
    ..drawRect(Offset.zero & size, fill..color = Colors.white)
    ..drawRect(
      Rect.fromLTWH(0, bar, side, size.height - bar),
      fill..color = const Color(0xFFF8F6F0),
    )
    ..drawRect(Rect.fromLTWH(side - 1, bar, 1, size.height - bar), fill..color = line)
    ..drawRect(Rect.fromLTWH(0, 0, size.width, bar), fill..color = const Color(0xFFF4F1EA))
    ..drawRect(Rect.fromLTWH(0, bar - 1, size.width, 1), fill..color = line);
  const lights = [Color(0xFFFF5F57), Color(0xFFFEBC2E), Color(0xFF28C840)];
  for (var i = 0; i < 3; i++) {
    canvas.drawCircle(Offset(27 + i * 20.0, bar / 2), 6.2, fill..color = lights[i]);
  }
  deskText(
    canvas,
    w.notesTitle,
    Offset(size.width / 2, 25),
    size: 14.5,
    color: ink,
    weight: FontWeight.w700,
    center: true,
  );
  deskText(
    canvas,
    w.notesAll,
    const Offset(18, bar + 24),
    size: 12,
    color: soft,
    weight: FontWeight.w600,
  );
  for (var i = 0; i < w.noteNames.length; i++) {
    final top = bar + 44 + i * 56.0;
    if (i == 0) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(10, top, side - 20, 50),
          const Radius.circular(9),
        ),
        fill..color = const Color(0x33F2A91E),
      );
    }
    deskText(
      canvas,
      w.noteNames[i],
      Offset(20, top + 17),
      size: 14,
      color: ink,
      weight: FontWeight.w600,
      maxWidth: side - 36,
    );
    deskText(canvas, w.noteDates[i], Offset(20, top + 36), size: 12, color: soft);
  }
  const left = side + 36.0;
  deskText(canvas, w.notesDate, const Offset(left, bar + 36), size: 13, color: soft);
  deskText(
    canvas,
    w.noteNames.first,
    const Offset(left, bar + 70),
    size: 28,
    color: ink,
    weight: FontWeight.w700,
  );
  for (final (i, text) in [...w.notesLines, w.typedLine].indexed) {
    final y = bar + 128 + i * 42.0;
    final box = RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset(left + 9, y), width: 18, height: 18),
      const Radius.circular(5),
    );
    if (i == 0) {
      canvas
        ..drawRRect(box, fill..color = amber)
        ..drawPath(
          Path()
            ..moveTo(left + 4.6, y + 0.4)
            ..lineTo(left + 7.8, y + 3.6)
            ..lineTo(left + 13.6, y - 3.4),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round
            ..color = Colors.white,
        );
    } else {
      canvas.drawRRect(
        box,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..color = const Color(0xFFCFC9B8),
      );
    }
    deskText(
      canvas,
      text,
      Offset(left + 32, y),
      size: 18,
      color: i == 0 ? soft : ink,
      weight: FontWeight.w400,
    );
  }
  canvas
    ..restore()
    ..drawRRect(
      shape.deflate(0.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..color = const Color(0x24000000),
    );
}

/// What the script changes on the stage.
class BarStageModel extends ChangeNotifier {
  Duration now = Duration.zero;

  /// KubeDesk's window gets the two bars it used to have, until they are made one.
  Duration? splitAt;
  Duration? mergeAt;

  /// The marks on the bars come in, and go.
  Duration? marksAt;
  Duration? marksOffAt;

  /// 1 with two bars, 0 with the one there is now.
  double get split =>
      progressOf(now, splitAt, 0.6, Curves.easeInOutCubic) *
      (1 - progressOf(now, mergeAt, 0.7, Curves.easeInOutCubic));
  double get marks => progressOf(now, marksAt, 0.35) * (1 - progressOf(now, marksOffAt, 0.3));

  void tick(Duration time) {
    now = time;
    notifyListeners();
  }
}

class BarStage extends StatelessWidget {
  const BarStage({
    super.key,
    required this.model,
    required this.scene,
    required this.words,
    required this.shell,
    required this.host,
    required this.registry,
  });

  final BarStageModel model;
  final BarMacScene scene;
  final BarWords words;

  /// The navigator of the app, with its real main window in it.
  final Widget shell;
  final FakeWindowHost host;
  final RemoteAppViewRegistry registry;

  @override
  Widget build(BuildContext context) {
    final palette = StagePalette(Theme.of(context).brightness == Brightness.dark);
    return Stack(
      fit: StackFit.expand,
      children: [
        const RepaintBoundary(child: StageBackdrop()),
        StageHeading(
          origin: Offset(kBarPc.left, 0),
          top: 41,
          title: words.pc,
          role: words.pcRole,
          palette: palette,
        ),
        StageHeading(
          origin: Offset(_macArea.left, 0),
          top: 41,
          title: words.mac,
          role: words.macRole,
          palette: palette,
        ),
        RepaintBoundary(
          child: CustomPaint(
            painter: _ComputersPainter(palette, scene),
            size: kStageSize,
          ),
        ),
        ListenableBuilder(
          listenable: model,
          builder: (context, _) => DeskScreen(
            area: kBarPc,
            clock: '10:08',
            date: words.date,
            tasks: const [
              (kind: null, icon: null, tint: null, focused: false, appear: 1),
              (kind: DemoIconKind.notes, icon: null, tint: null, focused: true, appear: 1),
            ],
            children: [
              DeskWindow(
                rect: kBarKube,
                child: _KubeWindow(split: model.split, child: shell),
              ),
              for (final view in host.remoteViewsOf(WindowKind.remoteApp))
                DeskWindow(
                  key: ValueKey(view),
                  rect: kBarNotes,
                  radius: kDemoCorner,
                  child: MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      size: kBarNotes.size,
                      devicePixelRatio: 4,
                    ),
                    child: _OwnOverlay(builder: registry.builderFor(view)),
                  ),
                ),
            ],
          ),
        ),
        IgnorePointer(
          child: ListenableBuilder(
            listenable: model,
            builder: (context, _) => CustomPaint(
              painter: _MarksPainter(
                shown: model.marks,
                split: model.split,
                titleBar: words.titleBar,
                tabBar: words.tabBar,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// KubeDesk's window. With [split] at 1 it has the two bars it used to have on Windows: the
/// system's title bar, with the window buttons, and the tabs under it. At 0 it is as it is.
class _KubeWindow extends StatelessWidget {
  const _KubeWindow({required this.split, required this.child});

  final double split;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final top = _caption * split;
    final size = Size(kBarKube.width, kBarKube.height - top);
    return ColoredBox(
      color: t.surface,
      child: Stack(
        children: [
          Positioned(
            top: top,
            left: 0,
            width: size.width,
            height: size.height,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(size: size, devicePixelRatio: 2),
              child: child,
            ),
          ),
          if (split > 0) ...[
            Positioned(
              top: top,
              right: 0,
              width: 46 * 3,
              height: _strip - 1,
              child: ColoredBox(color: t.surfaceSunken),
            ),
            Positioned(
              top: top - _caption,
              left: 0,
              right: 0,
              height: _caption,
              child: ColoredBox(
                color: t.surface,
                child: Row(
                  children: [
                    const SizedBox(width: 10),
                    const BrandMark(size: 16),
                    const SizedBox(width: 8),
                    Text(
                      'KubeDesk',
                      style: stageText(context, 12, t.textPrimary, weight: FontWeight.w400),
                    ),
                  ],
                ),
              ),
            ),
            Positioned(
              top: 0,
              right: 0,
              width: 46 * 3,
              height: ui.lerpDouble(_strip - 1, _caption, split),
              child: CustomPaint(painter: _ButtonsPainter(t.textPrimary)),
            ),
          ],
        ],
      ),
    );
  }
}

/// The window buttons of a system title bar, in the lines the app draws its own with.
class _ButtonsPainter extends CustomPainter {
  const _ButtonsPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..color = color;
    Rect box(int i) => Rect.fromCenter(
      center: Offset(46 * (i + 0.5), size.height / 2),
      width: 10,
      height: 10,
    );
    final close = box(2);
    canvas
      ..drawLine(box(0).centerLeft, box(0).centerRight, paint)
      ..drawRRect(
        RRect.fromRectAndRadius(box(1).deflate(0.5), const Radius.circular(1)),
        paint,
      )
      ..drawLine(close.topLeft, close.bottomRight, paint)
      ..drawLine(close.topRight, close.bottomLeft, paint);
  }

  @override
  bool shouldRepaint(_ButtonsPainter old) => old.color != color;
}

/// The frames about the bars of KubeDesk's window, with a number each.
class _MarksPainter extends CustomPainter {
  const _MarksPainter({
    required this.shown,
    required this.split,
    required this.titleBar,
    required this.tabBar,
  });

  final double shown;
  final double split;
  final String titleBar;
  final String tabBar;

  static const _amber = Color(0xFFF08A00);
  static const _green = Color(0xFF12A36D);

  @override
  void paint(Canvas canvas, Size size) {
    if (shown <= 0) return;
    canvas.saveLayer(null, Paint()..color = Color.fromRGBO(0, 0, 0, shown));
    final top = _caption * split;
    final color = Color.lerp(_green, _amber, split)!;
    void mark(double y, double height, String name, double opacity) {
      if (opacity <= 0) return;
      final rect = deskRect(
        kBarPc,
        Rect.fromLTWH(kBarKube.left, kBarKube.top + y, kBarKube.width, height),
      );
      final ink = color.withValues(alpha: opacity);
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect.inflate(1.4), const Radius.circular(4)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..color = ink,
      );
      // Where the middle of the bar has nothing in it.
      final at = Offset(rect.left + rect.width * 0.62, rect.center.dy);
      final painter = TextPainter(
        text: TextSpan(
          text: name,
          style: TextStyle(
            fontFamily: kDemoFont,
            fontSize: 8.6,
            fontWeight: FontWeight.w700,
            color: Colors.white.withValues(alpha: opacity),
            height: 1.2,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: at, width: painter.width + 14, height: 14),
          const Radius.circular(7),
        ),
        Paint()..color = ink,
      );
      painter
        ..paint(canvas, at - Offset(painter.width / 2, painter.height / 2))
        ..dispose();
    }

    if (split > 0) mark(top - _caption, _caption, titleBar, math.min(1, split * 1.6));
    mark(
      top,
      _strip,
      split > 0.5 ? tabBar : '$titleBar + $tabBar',
      1,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MarksPainter old) => old.shown != shown || old.split != split;
}

/// The two computers, what is on the screen of the Mac, and the line from it to the window.
class _ComputersPainter extends CustomPainter {
  const _ComputersPainter(this.palette, this.scene);

  final StagePalette palette;
  final BarMacScene scene;

  @override
  void paint(Canvas canvas, Size size) {
    paintDeskMonitor(canvas, kBarPc, palette, foot: 34);
    paintDeskMonitor(canvas, _macArea, palette, foot: 20);
    canvas
      ..save()
      ..clipRRect(RRect.fromRectAndRadius(_macArea, const Radius.circular(3)))
      ..translate(_macArea.left, _macArea.top)
      ..scale(_macArea.width / kMacScreen.width);
    paintMacScreen(canvas, scene);
    canvas.restore();

    // From the Mac round to the window of its app.
    final from = Offset(_macArea.center.dx, _macArea.bottom + 50);
    final to = Offset(kBarPc.right + 14, 420);
    final path = Path()
      ..moveTo(from.dx, from.dy)
      ..cubicTo(from.dx, from.dy + 130, from.dx - 20, to.dy, to.dx, to.dy);
    final metric = path.computeMetrics().first;
    final dash = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..color = palette.accent;
    for (var at = 0.0; at < metric.length - 8; at += 13) {
      canvas.drawPath(metric.extractPath(at, at + 6), dash);
    }
    canvas.drawPath(
      Path()
        ..moveTo(to.dx + 9, to.dy - 7)
        ..lineTo(to.dx, to.dy)
        ..lineTo(to.dx + 9, to.dy + 7),
      dash..strokeJoin = StrokeJoin.round,
    );
    final icon = metric.getTangentForOffset(metric.length * 0.42)!.position;
    final plate = Rect.fromCenter(center: icon, width: 58, height: 58);
    canvas
      ..drawRRect(
        RRect.fromRectAndRadius(plate.shift(const Offset(0, 5)), const Radius.circular(17)),
        Paint()
          ..color = const Color(0x33101C3C)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9),
      )
      ..drawRRect(
        RRect.fromRectAndRadius(plate, const Radius.circular(17)),
        Paint()..color = Colors.white,
      );
    paintDemoIcon(canvas, plate.deflate(9), DemoIconKind.notes);
  }

  @override
  bool shouldRepaint(_ComputersPainter old) => false;
}

/// Gives what it holds an overlay of its own, as a window of its own has.
class _OwnOverlay extends StatefulWidget {
  const _OwnOverlay({required this.builder});

  final WidgetBuilder? builder;

  @override
  State<_OwnOverlay> createState() => _OwnOverlayState();
}

class _OwnOverlayState extends State<_OwnOverlay> {
  late final _entry = OverlayEntry(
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
