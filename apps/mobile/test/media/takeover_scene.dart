import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
// The other computer runs the desktop app, which is in the same workspace.
// ignore: depend_on_referenced_packages
import 'package:kubedesk_desktop/features/session/session_state_overlay.dart';
// ignore: depend_on_referenced_packages
import 'package:kubedesk_desktop/l10n/l10n.dart' as desktop;
import 'package:kubedesk_mobile/features/remote_app/remote_apps_page.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';

import '../../../desktop/test/media/recorder.dart';
import '../../../desktop/test/media/remote_app_demo.dart';
import '../../../desktop/test/media/signature_stage.dart';
import 'phone_app_demo.dart';
import 'phone_app_stage.dart';

/// Scenes for the website slot `takeover` and the README clip: a computer at work still has an
/// app of the Mac at home. The phone, connected with the fixed password, takes over: it asks
/// once, the computer at work is disconnected and told by whom, and the app goes on on the phone.
void registerTakeoverScenes() {
  mediaScene('takeover', phoneStageSpec(14, 6.2), (run) => _takeover(run, _long));
  mediaScene('takeover-short', phoneStageSpec(8.7, 3.95), (run) => _takeover(run, _short));
}

/// Seconds into a scene at which each step happens.
class _Beats {
  const _Beats({
    required this.typeFrom,
    required this.typeTo,
    this.toolbarZoom,
    this.openList,
    required this.listZoom,
    required this.pickApp,
    required this.sheetZoom,
    required this.confirm,
    required this.wide,
    required this.cut,
    required this.opened,
    this.noteZoom,
    this.wideAgain,
    required this.end,
    required this.lines,
  });

  /// Somebody writes in the note at the computer at work.
  final double typeFrom;
  final double typeTo;

  /// The camera goes to the toolbar of the phone, and the finger opens the list of apps; null
  /// where the scene starts with the list.
  final double? toolbarZoom;
  final double? openList;

  final double listZoom;
  final double pickApp;

  /// The camera follows to the question at the foot of the phone.
  final double sheetZoom;
  final double confirm;
  final double wide;

  /// The computer at work is disconnected, and the app comes to the phone.
  final double cut;
  final double opened;
  final double? noteZoom;
  final double? wideAgain;
  final double end;
  final List<StageLine> lines;
}

const _wideLine = Offset(400, 612);
const _highLine = Offset(638, 270);
const _lowLine = Offset(638, 500);
const _lowNote = Offset(638, 542);

const _working = ('公司的电脑，还在用家里的 Mac', 'Your work PC is still using your home Mac');
const _who = ('手机连上，看到谁在用', 'Your phone shows who is using it');
const _oneTap = ('点一下，就接管', 'One tap takes over');
const _password = ('用固定密码连接，可以接管', 'Connected with the fixed password, so it can take over');
const _moves = ('那边自动断开，应用来到手机', 'The PC disconnects, the app moves over');
const _kept = ('刚写的字都在', 'What you just typed is still there');
const _closing = ('人在哪，就在哪接着用', 'Wherever you are, pick up right there');

const _long = _Beats(
  typeFrom: 0.4,
  typeTo: 1.7,
  toolbarZoom: 2.1,
  openList: 3.25,
  listZoom: 3.35,
  pickApp: 5.15,
  sheetZoom: 5.25,
  confirm: 7.0,
  wide: 7.2,
  cut: 8.1,
  opened: 9.4,
  noteZoom: 9.7,
  wideAgain: 11.6,
  end: 14,
  lines: [
    StageLine(_working, 0.2, 2.3, at: _wideLine),
    StageLine(_who, 3.7, 5.3, at: _highLine, near: true),
    StageLine(_oneTap, 5.75, 7.4, at: _lowLine, near: true),
    StageLine(_password, 5.75, 7.4, at: _lowNote, near: true, icon: Icons.key_rounded),
    StageLine(_moves, 7.95, 9.95, at: _wideLine),
    StageLine(_kept, 10.5, 11.75, at: _highLine, near: true),
    StageLine(_closing, 12.0, 14, at: _wideLine, closing: true),
  ],
);

const _short = _Beats(
  typeFrom: 0,
  typeTo: 0.8,
  listZoom: 1.1,
  pickApp: 2.7,
  sheetZoom: 2.8,
  confirm: 4.55,
  wide: 4.7,
  cut: 5.4,
  opened: 6.45,
  end: 8.7,
  lines: [
    StageLine(_working, 0, 1.35, at: _wideLine),
    StageLine(_who, 1.6, 2.85, at: _highLine, near: true),
    StageLine(_oneTap, 3.15, 4.85, at: _lowLine, near: true),
    StageLine(_password, 3.15, 4.85, at: _lowNote, near: true, icon: Icons.key_rounded),
    StageLine(_closing, 6.2, 8.7, at: _wideLine, closing: true),
  ],
);

Future<void> _takeover(MediaRecorder run, _Beats b) async {
  final zh = run.locale.languageCode == 'zh';
  final office = zh ? MockDemo.frontDesk.zh : MockDemo.frontDesk.en;
  final mac = await connectPhone(run, occupant: office);
  final written = mac.desktop.words.typedLine;
  // The notes are on the hidden screen for the other computer, so the desktop is without them.
  mac.desktop.rects[DemoPage.notes] = const Rect.fromLTWH(-3000, 0, 470, 330);
  final stage = PhoneStage(const Offset(1284, 518));
  final hand = StageHand(run);
  final first = FirstFrame();
  addTearDown(() {
    stage.dispose();
    hand.dispose();
    first.dispose();
  });
  await mountPhoneStage(
    run,
    PhoneStageView(
      stage: stage,
      behind: [
        _Office(stage: stage, mac: mac, beats: b, chinese: zh),
      ],
      phone: StagePhone(
        stage: stage,
        locale: run.locale,
        screenKey: GlobalKey(),
        home: SessionPage(session: mac),
      ),
      lines: StageLines(stage: stage, lines: b.lines, chinese: zh),
      hand: hand,
      first: first,
    ),
  );
  // The icons of the apps are there from the first frame on.
  await run.tester.runAsync(() async {
    final context = run.tester.element(find.byType(SessionPage));
    for (final app in mac.options.appView.apps!) {
      await precacheImage(MemoryImage(app.iconPng!), context);
    }
  });
  final apps = find.byKey(const ValueKey('toolbar-apps'));
  if (b.openList == null) {
    await run.tester.tap(apps);
    for (var i = 0; i < 20; i++) {
      await run.tester.pump(const Duration(milliseconds: 40));
    }
    stage
      ..statusBar = true
      ..tick(0);
    await run.tester.pump();
  }
  await first.keep(run.tester);

  final camera = CameraCues(run);
  run.beforeFrame = () {
    final now = run.elapsed.inMicroseconds / 1000000;
    final near = b.toolbarZoom ?? b.listZoom;
    var focus = ramp(now, near, near + 0.8) * (1 - ramp(now, b.wide, b.wide + 0.8));
    if ((b.noteZoom, b.wideAgain) case (final from?, final to?)) {
      focus += ramp(now, from, from + 0.8) * (1 - ramp(now, to, to + 0.8));
    }
    stage
      ..statusBar = find.byType(RemoteAppsPage).evaluate().isNotEmpty
      ..focus = focus
      ..tick(now);
    first.opacity = ramp(now, b.end - 0.45, b.end - 0.08, Curves.easeInOut);
    mac.desktop.seconds = now;
    // The note is the same one on both.
    mac.typed = written.substring(
      0,
      (written.length * ramp(now, b.typeFrom, b.typeTo, Curves.linear)).floor(),
    );
    mac.refresh();
    hand.tick();
    camera.fire();
  };

  const low = Rect.fromLTRB(800, 640, 1500, 660);
  const high = Rect.fromLTRB(800, 370, 1500, 372);
  void go(double? at, Rect target, double duration) {
    if (at == null) return;
    camera.at(
      at,
      () => run.camera.focusRect(() => target, zoom: kPhoneZoom, duration: seconds(duration)),
    );
  }

  go(b.toolbarZoom, low, 0.85);
  go(b.listZoom, high, b.toolbarZoom == null ? 0.85 : 0.6);
  go(b.sheetZoom, low, 0.55);
  camera.at(b.wide, () => run.camera.reset(duration: seconds(0.8)));
  go(b.noteZoom, high, 0.85);
  if (b.wideAgain case final at?) {
    camera.at(at, () => run.camera.reset(duration: seconds(0.8)));
  }

  Offset center(Finder finder) => run.tester.getCenter(finder);
  if (b.openList case final at?) {
    await run.until(at - 0.7);
    await hand.tap(() => center(apps), at);
  }
  await run.until(b.pickApp - 0.6);
  await hand.tap(
    () => center(find.byKey(const ValueKey('remote-app-$kNotesApp'))) - const Offset(40, 0),
    b.pickApp,
  );
  await run.until(b.confirm - 0.6);
  await hand.tap(() => center(find.byKey(const ValueKey('remote-app-confirm'))), b.confirm);
  hand.leave();
  // The Mac disconnects the other computer, and only then opens the app for the phone.
  await run.until(b.cut);
  await mac.room.leave();
  await run.until(b.opened);
  mac.opening.complete();
  await run.until(b.end - 0.04);
}

/// The screen of the computer at work and of the Mac at home on the stage.
const _pcAt = Offset(32, 172);
const _pcDesktop = Size(768, 512);
const _pcScale = 0.5;
const _macAt = Offset(470, 172);
const _macScale = 0.2;

/// The windows on the computer at work, in its own pixels: the app, and the notes in front.
const _appWindow = Rect.fromLTWH(24, 34, 520, 404);
const _notesWindow = Rect.fromLTWH(384, 20, 360, 420);
const _notesPoints = Size(600, 700);

/// The computer at work with what it uses, the Mac at home, and the line between them.
class _Office extends StatelessWidget {
  const _Office({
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
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    clipBehavior: Clip.none,
    children: [
      CustomPaint(painter: _RoomPainter(stage, mac, beats)),
      StageName(
        at: const Offset(26, 118),
        name: chinese ? MockDemo.frontDesk.zh : MockDemo.frontDesk.en,
        role: chinese ? '公司' : 'At work',
      ),
      StageName(
        at: const Offset(464, 118),
        name: mac.peerName,
        role: chinese ? '家里' : 'At home',
      ),
      StageName(
        at: const Offset(804, 42),
        name: chinese ? MockDemo.phone.zh : MockDemo.phone.en,
        role: chinese ? '在外面' : 'On the go',
      ),
      Positioned(
        left: _pcAt.dx,
        top: _pcAt.dy,
        width: _pcDesktop.width * _pcScale,
        height: _pcDesktop.height * _pcScale,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: FittedBox(
            child: SizedBox.fromSize(
              size: _pcDesktop,
              child: ListenableBuilder(listenable: stage, builder: (context, _) => _desktop()),
            ),
          ),
        ),
      ),
    ],
  );

  Widget _desktop() {
    final cut = ramp(stage.now, beats.cut, beats.cut + 0.22, Curves.easeIn);
    return Stack(
      children: [
        CustomPaint(size: _pcDesktop, painter: _PcPainter(cut)),
        Positioned.fromRect(
          rect: _appWindow,
          child: _AppWindow(mac: mac, ended: cut > 0, chinese: chinese),
        ),
        if (cut < 1)
          Positioned.fromRect(
            rect: _notesWindow,
            child: Opacity(
              opacity: 1 - cut,
              child: Transform.scale(
                scale: 1 - 0.06 * cut,
                child: CustomPaint(painter: _NotesPainter(mac)),
              ),
            ),
          ),
      ],
    );
  }
}

/// The window of the app on the computer at work: the Mac, and at the end who disconnected it.
class _AppWindow extends StatelessWidget {
  const _AppWindow({required this.mac, required this.ended, required this.chinese});

  final PhoneAppMac mac;
  final bool ended;
  final bool chinese;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.canvas,
        borderRadius: BorderRadius.circular(10),
        boxShadow: stageShadows(dark: true),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: Column(
          children: [
            SizedBox(
              height: 40,
              child: Row(
                children: [
                  const SizedBox(width: 14),
                  const Icon(Icons.desktop_windows_outlined, size: 17, color: kStageAccent),
                  const SizedBox(width: 9),
                  Text(
                    mac.peerName,
                    style: stageStyle(context, 15, t.textPrimary, FontWeight.w600),
                  ),
                  const Spacer(),
                  for (final icon in const [
                    Icons.remove_rounded,
                    Icons.crop_square_rounded,
                    Icons.close_rounded,
                  ])
                    Padding(
                      padding: const EdgeInsets.only(right: 14),
                      child: Icon(icon, size: 16, color: t.textSecondary),
                    ),
                ],
              ),
            ),
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  CustomPaint(painter: _MacPicturePainter(mac.desktop)),
                  if (ended)
                    ExcludeFocus(
                      child: Localizations.override(
                        context: context,
                        delegates: const [desktop.AppLocalizations.delegate],
                        child: SessionStateOverlay(
                          state: SessionState(
                            SessionStateKind.closed,
                            closeReason: KdErrorCode.disconnectedByParticipant,
                            closedBy: chinese ? MockDemo.phone.zh : MockDemo.phone.en,
                          ),
                          peerName: mac.peerName,
                          hasPicture: true,
                          onReconnect: () {},
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The desktop of the Mac in a window: the notes are not on it.
class _MacPicturePainter extends CustomPainter {
  _MacPicturePainter(this.scene);

  final DemoMacScene scene;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = math.max(size.width / kMacScreen.width, size.height / kMacScreen.height);
    canvas
      ..clipRect(Offset.zero & size)
      ..scale(scale);
    paintMacBackdrop(canvas, scene);
    for (final placed in scene.windows) {
      if (placed.page != DemoPage.notes) paintMacWindow(canvas, placed, scene);
    }
  }

  @override
  bool shouldRepaint(_MacPicturePainter old) => false;
}

class _NotesPainter extends CustomPainter {
  _NotesPainter(this.mac);

  final PhoneAppMac mac;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..drawRRect(
        RRect.fromRectAndRadius(const Offset(0, 10) & size, const Radius.circular(9)),
        Paint()
          ..color = const Color(0x77060E1C)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 16),
      )
      ..scale(size.width / _notesPoints.width);
    paintNotesWindow(
      canvas,
      _notesPoints,
      mac.words,
      NoteState(typed: mac.typed, editing: true, caret: mac.desktop.caret),
    );
  }

  @override
  bool shouldRepaint(_NotesPainter old) => true;
}

/// The wallpaper and the task bar of the computer at work, which are no real system's.
class _PcPainter extends CustomPainter {
  _PcPainter(this.cut);

  /// How far the notes are gone from the task bar.
  final double cut;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = ui.Gradient.linear(
          rect.topLeft,
          rect.bottomRight,
          const [Color(0xFF12304F), Color(0xFF1C5F8C), Color(0xFF2B8C9E)],
          const [0, 0.55, 1],
        ),
    );
    for (final (at, color) in const [
      (Offset(60, 40), Color(0x6648BFF4)),
      (Offset(720, 440), Color(0x6635E8C4)),
    ]) {
      canvas.drawCircle(
        at,
        200,
        Paint()
          ..color = color
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 90),
      );
    }
    final bar = Rect.fromLTRB(0, size.height - 46, size.width, size.height);
    canvas.drawRect(bar, Paint()..color = const Color(0xE6101A2E));
    final y = bar.center.dy;
    final start = Offset(size.width / 2 - 52, y);
    canvas
      ..drawCircle(
        start,
        13,
        Paint()
          ..shader = ui.Gradient.linear(start.translate(-13, -13), start.translate(13, 13), const [
            Color(0xFF5BE3C8),
            Color(0xFF7C8CFF),
          ]),
      )
      ..drawCircle(start, 5, Paint()..color = const Color(0xCCFFFFFF));
    final app = Rect.fromCenter(center: Offset(size.width / 2, y - 2), width: 28, height: 28);
    canvas
      ..drawRRect(
        RRect.fromRectAndRadius(app, const Radius.circular(7)),
        Paint()
          ..shader = ui.Gradient.linear(app.topLeft, app.bottomRight, const [
            Color(0xFF35E8C4),
            Color(0xFF9A7DFF),
          ]),
      )
      ..drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: app.center, width: 15, height: 10),
          const Radius.circular(2),
        ),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = Colors.white,
      );
    if (cut < 1) {
      final notes = Rect.fromCenter(
        center: Offset(size.width / 2 + 52, y - 2),
        width: 28 * (1 - cut),
        height: 28 * (1 - cut),
      );
      paintDemoIcon(canvas, notes, DemoIconKind.notes);
    }
    final clock = TextPainter(
      text: const TextSpan(
        text: '10:08',
        style: TextStyle(fontFamily: kDemoFont, fontSize: 16, color: Color(0xE6FFFFFF)),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    clock.paint(canvas, Offset(size.width - 20 - clock.width, y - clock.height / 2));
    clock.dispose();
  }

  @override
  bool shouldRepaint(_PcPainter old) => old.cut != cut;
}

/// The monitors, and the line that carries the app: from the Mac to the computer at work first,
/// then to the phone.
class _RoomPainter extends CustomPainter {
  _RoomPainter(this.stage, this.mac, this.beats) : super(repaint: stage);

  final PhoneStage stage;
  final PhoneAppMac mac;
  final _Beats beats;

  static final _toOffice = Path()
    ..moveTo(556, 362)
    ..cubicTo(556, 545, 352, 545, 352, 438);
  static final _toPhone = Path()
    ..moveTo(664, 362)
    ..cubicTo(664, 470, 700, 500, 792, 500);

  @override
  void paint(Canvas canvas, Size size) {
    final now = stage.now;
    final cut = ramp(now, beats.cut, beats.cut + 0.35);
    final move = ramp(now, beats.cut + 0.2, beats.cut + 1.0);
    paintStageStream(canvas, _toOffice, now, 1 - cut, kStageGreen);
    paintStageStream(
      canvas,
      _toPhone,
      now,
      ramp(now, beats.cut + 0.55, beats.cut + 1.05),
      kStageGreen,
    );

    final pc = _pcAt & (_pcDesktop * _pcScale);
    canvas
      ..drawPath(
        Path()
          ..moveTo(pc.center.dx - 20, pc.bottom + 6)
          ..lineTo(pc.center.dx + 20, pc.bottom + 6)
          ..lineTo(pc.center.dx + 27, pc.bottom + 34)
          ..lineTo(pc.center.dx - 27, pc.bottom + 34)
          ..close(),
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(pc.center.dx - 27, 0),
            Offset(pc.center.dx + 27, 0),
            const [Color(0xFFB9BFCC), Color(0xFFE9ECF2), Color(0xFFAEB5C3)],
            const [0, 0.5, 1],
          ),
      )
      ..drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(pc.center.dx, pc.bottom + 36), width: 116, height: 7),
          const Radius.circular(3.5),
        ),
        Paint()..color = const Color(0xFFC4CAD6),
      );
    paintStageBezel(canvas, pc);
    paintStageMac(canvas, mac.desktop, _macAt, _macScale, notes: false);

    // The app itself rides on the line.
    Offset middle(Path path) {
      final metric = path.computeMetrics().single;
      return metric.getTangentForOffset(metric.length / 2)!.position;
    }

    final from = middle(_toOffice);
    final to = middle(_toPhone);
    final at = Offset.lerp(from, to, move)! + Offset(0, 34 * math.sin(move * math.pi));
    final chip = Rect.fromCenter(center: at, width: 54, height: 54);
    canvas
      ..drawRRect(
        RRect.fromRectAndRadius(chip.shift(const Offset(0, 5)), const Radius.circular(16)),
        Paint()
          ..color = const Color(0x40101C3C)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9),
      )
      ..drawRRect(
        RRect.fromRectAndRadius(chip, const Radius.circular(16)),
        Paint()..color = Colors.white,
      );
    paintDemoIcon(canvas, chip.deflate(9), DemoIconKind.notes);
  }

  @override
  bool shouldRepaint(_RoomPainter old) => true;
}
