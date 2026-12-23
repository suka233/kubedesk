import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_mobile/features/remote_app/remote_apps_page.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';

import '../../../desktop/test/media/recorder.dart';
import '../../../desktop/test/media/remote_app_demo.dart';
import '../../../desktop/test/media/signature_stage.dart';
import 'phone_app_demo.dart';
import 'phone_app_stage.dart';

/// Scenes for the website slot `phone-app` and the README clip: a whole desktop is too small to
/// read on a phone, so the phone opens one app of the Mac. Its window moves to a screen of the
/// phone's shape that the Mac does not show, fills the phone, and stays readable while the
/// keyboard is up; turned sideways, the app follows.
void registerPhoneAppScenes() {
  mediaScene(
    'phone-app',
    phoneStageSpec(15, 7),
    (run) => _phoneApp(run, _long),
  );
  mediaScene(
    'phone-app-short',
    phoneStageSpec(8.75, 5),
    (run) => _phoneApp(run, _short),
  );
}

/// Seconds into a scene at which each step happens.
class _Beats {
  const _Beats({
    required this.toolbarZoom,
    required this.openList,
    required this.listZoom,
    required this.pickApp,
    required this.wide,
    required this.fly,
    required this.opened,
    required this.noteZoom,
    required this.tapNote,
    required this.tapKeyboard,
    required this.typeFrom,
    required this.typeTo,
    this.turn,
    required this.end,
    required this.lines,
  });

  /// The camera goes to the toolbar of the phone, then to the list of apps.
  final double toolbarZoom;
  final double openList;
  final double listZoom;
  final double pickApp;

  /// The camera shows the whole stage, and the window leaves the desktop of the Mac.
  final double wide;
  final double fly;

  /// The first picture of the app reaches the phone.
  final double opened;
  final double noteZoom;
  final double tapNote;
  final double tapKeyboard;
  final double typeFrom;
  final double typeTo;

  /// The phone is turned sideways.
  final double? turn;

  /// The last frame, when the scene is back at its first one.
  final double end;
  final List<StageLine> lines;
}

const _macAt = Offset(40, 160);
const _macScale = 0.325;

/// Where the screen out of sight stands, and its scale: as large as the Mac's.
const _hiddenAt = Offset(563, 160);

/// Lines in the wide picture, and beside the phone in the close-ups.
const _wideLine = Offset(386, 570);
const _highLine = Offset(638, 260);
const _lowLine = Offset(638, 520);

/// Below the phone when it is held sideways.
const _belowLine = Offset(560, 520);

const _tooSmall = ('整个桌面塞进手机，字太小', 'A whole desktop on a phone is too small');
const _onlyOne = ('只打开其中一个应用', 'Open just one of its apps');
const _moves = ('窗口移到看不见的屏幕', 'Its window moves to a hidden screen');
const _typing = ('打字时，光标一直看得见', 'The cursor stays in view as you type');
const _sideways = ('手机横过来，应用跟着变宽', 'Turn the phone and the app widens too');
const _closing = ('一个应用，铺满手机', 'One app, your whole phone');

const _long = _Beats(
  toolbarZoom: 1.7,
  openList: 2.85,
  listZoom: 2.95,
  pickApp: 4.1,
  wide: 4.25,
  fly: 5.1,
  opened: 6.1,
  noteZoom: 7.3,
  tapNote: 8.45,
  tapKeyboard: 9.05,
  typeFrom: 9.55,
  typeTo: 10.85,
  turn: 11.35,
  end: 15,
  lines: [
    StageLine(_tooSmall, 0.2, 1.95, at: _wideLine),
    StageLine(_onlyOne, 2.4, 4.3, at: _highLine, near: true),
    StageLine(_moves, 5.0, 7.45, at: _wideLine),
    StageLine(_typing, 9.2, 11.3, at: _lowLine, near: true),
    StageLine(_sideways, 11.9, 13.1, at: _belowLine),
    StageLine(_closing, 13.15, 15, at: _belowLine, closing: true),
  ],
);

const _short = _Beats(
  toolbarZoom: 0.95,
  openList: 1.95,
  listZoom: 2.05,
  pickApp: 3,
  wide: 3.1,
  fly: 3.7,
  opened: 4.55,
  noteZoom: 5.1,
  tapNote: 5.9,
  tapKeyboard: 6.45,
  typeFrom: 6.85,
  typeTo: 7.75,
  end: 8.75,
  lines: [
    StageLine(_tooSmall, 0, 1.3, at: _wideLine),
    StageLine(_onlyOne, 1.7, 3.2, at: _highLine, near: true),
    StageLine(_moves, 3.55, 5.2, at: _wideLine),
    StageLine(_closing, 6.55, 8.75, at: _lowLine, near: true, closing: true),
  ],
);

Future<void> _phoneApp(MediaRecorder run, _Beats b) async {
  final zh = run.locale.languageCode == 'zh';
  final mac = await connectPhone(run);
  final stage = PhoneStage(const Offset(1284, 518))..turned = const Offset(760, 420);
  final hand = StageHand(run);
  final first = FirstFrame();
  addTearDown(() {
    stage.dispose();
    hand.dispose();
    first.dispose();
  });
  final screenKey = GlobalKey();
  await mountPhoneStage(
    run,
    PhoneStageView(
      stage: stage,
      behind: [
        _Devices(stage: stage, mac: mac, beats: b, chinese: zh),
      ],
      phone: StagePhone(
        stage: stage,
        locale: run.locale,
        screenKey: screenKey,
        home: SessionPage(session: mac),
      ),
      lines: StageLines(stage: stage, lines: b.lines, chinese: zh),
      hand: hand,
      first: first,
    ),
  );
  await first.keep(run.tester);

  final camera = CameraCues(run);
  final turn = b.turn;
  run.beforeFrame = () {
    final now = run.elapsed.inMicroseconds / 1000000;
    stage
      ..statusBar = find.byType(RemoteAppsPage).evaluate().isNotEmpty
      ..focus =
          ramp(now, b.toolbarZoom, b.toolbarZoom + 0.8) * (1 - ramp(now, b.wide, b.wide + 0.8)) +
          // Sideways, the phone is alone on the stage.
          ramp(now, b.noteZoom, b.noteZoom + 0.8) * (1 - stage.turn)
      ..tick(now);
    first.opacity = ramp(now, b.end - 0.45, b.end - 0.08, Curves.easeInOut);
    mac.desktop.seconds = now;
    mac.refresh();
    hand.tick();
    camera.fire();
  };

  // The camera: the toolbar, the list of apps above it, the whole stage, the note.
  const low = Rect.fromLTRB(800, 655, 1500, 675);
  const high = Rect.fromLTRB(800, 370, 1500, 372);
  void go(double at, Rect target, double duration) => camera.at(
    at,
    () => run.camera.focusRect(() => target, zoom: kPhoneZoom, duration: seconds(duration)),
  );
  go(b.toolbarZoom, low, 0.85);
  go(b.listZoom, high, 0.6);
  camera.at(b.wide, () => run.camera.reset(duration: seconds(0.8)));
  go(b.noteZoom, high, 0.8);
  go(b.tapNote + 0.12, low, 0.5);
  if (turn != null) {
    camera.at(
      turn,
      () => run.camera.focusRect(
        () => const Rect.fromLTRB(260, 200, 1260, 780),
        zoom: 1.4,
        duration: seconds(0.95),
      ),
    );
  }
  camera.at(b.end - 0.6, () => run.camera.reset(duration: seconds(0.55)));

  Offset center(Finder finder) => run.tester.getCenter(finder);
  // 1. The whole desktop is tiny; the list of apps is in the toolbar.
  await run.until(b.openList - 0.7);
  await hand.tap(() => center(find.byKey(const ValueKey('toolbar-apps'))), b.openList);
  await run.until(b.pickApp - 0.6);
  // 2. The notes, and nothing else.
  await hand.tap(
    () => center(find.byKey(const ValueKey('remote-app-$kNotesApp'))) - const Offset(40, 0),
    b.pickApp,
  );
  hand.leave();
  await run.until(b.opened);
  mac.opening.complete();

  // 3. Into the note, below its last line; the keyboard comes up.
  Offset inNote() {
    final screen = run.tester.getRect(find.byKey(screenKey));
    return screen.topLeft + const Offset(265, 482);
  }

  await run.until(b.tapNote - 0.55);
  await hand.tap(inNote, b.tapNote);
  mac.editing = true;
  await hand.tap(() => center(find.byIcon(Icons.keyboard_outlined)), b.tapKeyboard);
  hand.leave();
  await run.animate(seconds(0.3), (t) => stage.keyboard = Curves.easeOutCubic.transform(t));
  await typeOnPhone(run, stage, _typed(zh), b.typeFrom, b.typeTo);

  // 4. Sideways: the keyboard goes, and the Mac needs a moment for the new shape.
  if (turn != null) {
    await run.until(turn - 0.25);
    await run.animate(
      seconds(0.25),
      (t) => stage.keyboard = 1 - Curves.easeInCubic.transform(t),
    );
    stage.keyboard = 0;
    await run.animate(seconds(0.85), (t) {
      stage
        ..turn = Curves.easeInOutCubic.transform(t)
        ..sideways = stage.turn > 0.5;
    });
    stage.turn = 1;
    await run.wait(seconds(0.35));
    mac.resizing.complete();
  }
  await run.until(b.end - 0.04);
}

List<({String keys, String text, List<String> words})> _typed(bool chinese) => chinese
    ? const [
        (keys: 'yd', text: '预订', words: ['预订', '预定', '一定', '有的']),
        (keys: 'zl', text: '周六', words: ['周六', '资料', '这里', '这类']),
        (keys: 'd', text: '的', words: ['的', '到', '都', '大']),
        (keys: 'hc', text: '会场', words: ['会场', '划出', '回车', '合成']),
      ]
    : const [
        (keys: 'Book', text: 'Book', words: ['Book', 'Books', 'Booking']),
        (keys: ' the', text: ' the', words: ['the', 'them', 'then']),
        (keys: ' venue', text: ' venue', words: ['venue', 'venues']),
      ];

/// The Mac, the screen it keeps out of sight for the phone, and the window on its way there.
class _Devices extends StatelessWidget {
  const _Devices({
    required this.stage,
    required this.mac,
    required this.beats,
    required this.chinese,
  });

  final PhoneStage stage;
  final PhoneAppMac mac;
  final _Beats beats;
  final bool chinese;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: stage,
    builder: (context, _) {
      final hidden = ramp(stage.now, beats.fly - 0.3, beats.fly + 0.1);
      final gone = Curves.easeOut.transform((stage.turn * 1.8).clamp(0.0, 1.0));
      return Opacity(
        opacity: 1 - gone,
        child: Transform.translate(
          offset: Offset(-90 * gone, 0),
          child: Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.none,
            children: [
              CustomPaint(painter: _DevicesPainter(stage, mac, beats)),
              StageName(
                at: const Offset(34, 92),
                name: chinese ? '书房的 Mac' : 'Study Mac',
                role: chinese ? '在家里' : 'At home',
              ),
              StageName(
                at: const Offset(804, 42),
                name: chinese ? '你的手机' : 'Your phone',
                role: chinese ? '在手里' : 'In your hand',
              ),
              if (hidden > 0)
                Positioned(
                  left: _hiddenAt.dx + 89,
                  top: 102,
                  child: FractionalTranslation(
                    translation: const Offset(-0.5, 0),
                    child: Opacity(
                      opacity: hidden,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.visibility_off_outlined, size: 17, color: kStageAccent),
                          const SizedBox(width: 6),
                          Text(
                            chinese ? 'Mac 上看不见' : 'Hidden on the Mac',
                            softWrap: false,
                            style: stageStyle(context, 15, kStageInk, FontWeight.w600),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

class _DevicesPainter extends CustomPainter {
  _DevicesPainter(this.stage, this.mac, this.beats) : super(repaint: stage);

  final PhoneStage stage;
  final PhoneAppMac mac;
  final _Beats beats;

  @override
  void paint(Canvas canvas, Size size) {
    final now = stage.now;
    final fly = ramp(now, beats.fly, beats.fly + 0.8);
    paintStageMac(canvas, mac.desktop, _macAt, _macScale, notes: fly == 0);
    // The screen has the shape the phone asked for.
    final asked = mac.asked;
    final appear = ramp(now, beats.fly - 0.3, beats.fly + 0.1);
    if (asked == null || appear == 0) return;
    final points = Size(asked.width / 2, asked.height / 2);
    final screen = _hiddenAt & (points * _macScale);
    paintStageStream(
      canvas,
      Path()
        ..moveTo(screen.right + 8, screen.center.dy)
        ..lineTo(790, screen.center.dy),
      now,
      ramp(now, beats.opened - 0.3, beats.opened + 0.1),
      kStageGreen,
    );
    canvas
      ..saveLayer(null, Paint()..color = Colors.white.withValues(alpha: appear))
      ..drawRRect(
        RRect.fromRectAndRadius(screen.inflate(1), const Radius.circular(7)),
        Paint()..color = const Color(0xCC1B2140),
      );
    final border = Path()
      ..addRRect(RRect.fromRectAndRadius(screen.inflate(5), const Radius.circular(11)));
    for (final metric in border.computeMetrics()) {
      for (var at = 0.0; at < metric.length; at += 12) {
        canvas.drawPath(
          metric.extractPath(at, math.min(at + 7, metric.length)),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.8
            ..color = kStageAccent,
        );
      }
    }
    canvas
      ..restore()
      ..save()
      ..translate(_hiddenAt.dx, _hiddenAt.dy)
      ..scale(_macScale);
    if (fly == 1) {
      canvas.clipRRect(RRect.fromRectAndRadius(Offset.zero & points, const Radius.circular(12)));
      paintNotesScreen(canvas, points, mac.words, mac.note);
    } else if (fly > 0) {
      // In the points of that screen, the Mac is to its left.
      final from = mac.desktop.rects[DemoPage.notes]!.shift((_macAt - _hiddenAt) / _macScale);
      final to = Rect.fromLTRB(0, 32, points.width, points.height);
      final window = Rect.lerp(from, to, fly)!;
      // The old layout leaves the window before the new one comes.
      final fresh = ((fly - 0.02) / 0.3).clamp(0.0, 1.0);
      canvas
        ..translate(window.left, window.top)
        ..drawRRect(
          RRect.fromRectAndRadius(Offset.zero & window.size, const Radius.circular(12)),
          Paint()
            ..color = const Color(0x66101830)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 26),
        );
      canvas.drawRRect(
        RRect.fromRectAndRadius(Offset.zero & window.size, const Radius.circular(12)),
        Paint()..color = Colors.white,
      );
      final alpha = (2 * fresh - 1).abs();
      canvas.saveLayer(null, Paint()..color = Colors.white.withValues(alpha: alpha));
      if (fresh > 0.5) {
        paintNotesWindow(canvas, window.size, mac.words, mac.note);
      } else {
        canvas.scale(window.width / from.width, window.height / from.height);
        paintDemoWindow(canvas, DemoPage.notes, mac.desktop.words, active: true);
      }
      canvas.restore();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_DevicesPainter old) => true;
}
