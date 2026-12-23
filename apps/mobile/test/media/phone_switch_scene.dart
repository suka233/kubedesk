import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/session/open_session_widgets.dart';
import 'package:kubedesk_mobile/features/session/open_sessions.dart';
import 'package:kubedesk_mobile/features/session/remote_surface.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/l10n/l10n.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:kubedesk_mobile/shell/mobile_theme.dart';
import 'package:kubedesk_mobile/shell/routes.dart';
import 'package:kubedesk_mobile/shell/settings_controller.dart';

import '../../../desktop/test/media/recorder.dart';
import '../../../desktop/test/media/signature_stage.dart';
import 'phone_link_desktops.dart';
import 'phone_link_stage.dart';

/// Scenes for the website slot `phone-switch` and the README clip: one phone is connected to
/// three computers at once. The switch button and a card bring another one to the phone, and
/// the first is as it was left.
void registerPhoneSwitchScenes() {
  mediaScene('phone-switch', linkSpec(14.6, 3.7), (run) => _phoneSwitch(run, _long));
  mediaScene('phone-switch-short', linkSpec(8, 2.1, fps: 20), (run) => _phoneSwitch(run, _short));
}

/// When things happen, in seconds from the start.
class _Beats {
  const _Beats({
    this.tick,
    required this.arrive,
    required this.zoom,
    required this.open,
    required this.pick,
    required this.checkIn,
    required this.zoomAgain,
    required this.openAgain,
    required this.pickAgain,
    required this.wide,
    this.undo,
    required this.captions,
  });

  /// The finger ticks an entry on the Mac; null where it is ticked from the start.
  final double? tick;

  /// Somebody comes to the front desk.
  final double arrive;

  /// The camera goes to the phone, the finger opens the list and picks the front desk.
  final double zoom;
  final double open;
  final double pick;

  /// The finger checks the visitor in on the front desk computer.
  final double checkIn;

  /// The same way back to the Mac.
  final double zoomAgain;
  final double openAgain;
  final double pickAgain;

  /// The camera shows all the computers again.
  final double wide;

  /// The front desk goes back to how it was, for a clip that starts again.
  final double? undo;
  final List<StageCaption> captions;
}

const _pickWords = Words('点切换，选要去的那台', 'Tap Switch, pick a computer');
const _wakeWords = Words('约 1 秒，画面就跟上', 'Live again in about a second');
const _endWords = Words('几台电脑，点一下就切换', 'Several computers, one tap apart');

const _long = _Beats(
  tick: 0.95,
  arrive: 1.45,
  zoom: 2.15,
  open: 3.15,
  pick: 4.5,
  checkIn: 6.4,
  zoomAgain: 7.1,
  openAgain: 8.0,
  pickAgain: 9.3,
  wide: 11.8,
  captions: [
    StageCaption(0.15, 2.15, Words('一部手机，同时连着三台电脑', 'One phone, three computers at once')),
    StageCaption(2.9, 4.55, _pickWords),
    StageCaption(5.05, 7.05, _wakeWords),
    StageCaption(10.2, 11.95, Words('刚才勾的那项，还在原处', 'Just as you left it')),
    StageCaption(12.5, 15, _endWords, note: Words('最多同时连 4 台', 'up to 4 at once')),
  ],
);

const _short = _Beats(
  arrive: 0.2,
  zoom: 0.4,
  open: 1.25,
  pick: 2.4,
  checkIn: 3.8,
  zoomAgain: 4.1,
  openAgain: 4.95,
  pickAgain: 5.9,
  wide: 6.0,
  undo: 7.6,
  captions: [
    StageCaption(0.95, 2.45, _pickWords),
    StageCaption(2.95, 4.2, _wakeWords),
    StageCaption(4.75, 5.95, Words('再点一下，切回来', 'One more tap, and back')),
    StageCaption(6.55, 7.95, _endWords),
  ],
);

const _never = 1e6;

// The computers in a row at the top, and the phone on its side below them.
const _screenSize = Size(392, 220.5);
const _centers = [290.0, 800.0, 1310.0];
const _screenTop = 94.0;
const _phone = Size(915, 412);
const _bezel = 13.0;
const _phoneAt = Offset((1600 - 915 - 26) / 2, 460);

Future<void> _phoneSwitch(MediaRecorder run, _Beats b) async {
  final zh = run.locale.languageCode == 'zh';
  final client = await run.startClient(DevicePlatform.android);
  final settings = SettingsController.instance = SettingsController(client);
  await settings.load();
  addTearDown(settings.dispose);
  final prefs = MobilePrefs.instance = MobilePrefs();
  await prefs.setTouchMode(TouchMode.direct);
  await prefs.markKeptNoteSeen();
  skipSessionCoach();
  OpenSessions.instance = OpenSessions();

  final brush = DeskBrush(chinese: zh, fontFamily: client.options.demoData!.fontFamily!);
  final clock = ValueNotifier<double>(0);
  addTearDown(clock.dispose);
  var ticked = b.tick == null ? -1.0 : _never;
  var checked = _never;
  final pictures = <DesktopPicture>[
    (canvas, now) => brush.mac(canvas, now, ticked: ticked),
    (canvas, now) => brush.frontDesk(
      canvas,
      now,
      arrived: b.arrive,
      checked: checked,
      undo: b.undo == null ? 0 : ramp(now, b.undo!, b.undo! + 0.3, Curves.easeIn),
    ),
    brush.server,
  ];

  PictureSession session(int i, String id, Words name, DevicePlatform platform) {
    final s = PictureSession(
      options: client.options,
      sessionId: 'switch-$i',
      peerId: id,
      peerName: name.of(zh),
      viewerName: zh ? MockDemo.mia.zh : MockDemo.mia.en,
      peerPlatform: platform,
      picture: pictures[i],
      clock: clock,
    );
    addTearDown(s.release);
    return s..simulateUnknownCursorShape(true);
  }

  final sessions = [
    session(
      0,
      MockDemo.macBook.id,
      Words(MockDemo.macBook.zh, MockDemo.macBook.en),
      DevicePlatform.macos,
    ),
    session(
      1,
      MockDemo.frontDesk.id,
      Words(MockDemo.frontDesk.zh, MockDemo.frontDesk.en),
      DevicePlatform.windows,
    ),
    session(
      2,
      MockDemo.server.id,
      Words(MockDemo.server.zh, MockDemo.server.en),
      DevicePlatform.linux,
    ),
  ];
  sessions[0].onClick = (at) {
    if (DeskBrush.jobRow.contains(at)) ticked = clock.value + 0.08;
  };
  sessions[1].onClick = (at) {
    if (DeskBrush.checkIn.contains(at)) checked = clock.value + 0.08;
  };

  final camera = StageCamera(run);
  final finger = StageFinger(run);
  addTearDown(finger.dispose);
  final navigator = GlobalKey<NavigatorState>();
  await run.mount(
    const SizedBox.expand(),
    theme: mobileTheme(run.dark ? KdTheme.dark() : KdTheme.light()),
    localizations: AppLocalizations.delegate,
    supportedLocales: AppLocalizations.supportedLocales,
    navigatorKey: navigator,
    builder: (context, app) => Material(
      child: Stack(
        fit: StackFit.expand,
        children: [
          const StageBackdrop(),
          CustomPaint(
            painter: _ComputersPainter(
              clock: clock,
              brush: brush,
              names: [for (final s in sessions) s.peerName],
              pictures: pictures,
              beats: b,
            ),
          ),
          ValueListenableBuilder<double>(
            valueListenable: clock,
            builder: (context, now, _) => _Bell(now: now, beats: b, chinese: zh),
          ),
          Positioned(
            left: _phoneAt.dx,
            top: _phoneAt.dy,
            child: PhoneShell(
              screen: _phone,
              bezel: _bezel,
              child: MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  size: _phone,
                  padding: EdgeInsets.zero,
                  viewPadding: EdgeInsets.zero,
                  viewInsets: EdgeInsets.zero,
                ),
                child: app!,
              ),
            ),
          ),
          IgnorePointer(child: CustomPaint(painter: FingerPainter(finger))),
          OnPicture(
            clock: clock,
            camera: camera,
            child: StageCaptions(
              clock: clock,
              captions: b.captions,
              chinese: zh,
              at: const Offset(800, 954),
            ),
          ),
        ],
      ),
    ),
  );

  // The three were opened one after the other, the Mac last.
  for (final i in [2, 1, 0]) {
    final context = navigator.currentContext!;
    final open = OpenSessions.instance.add(sessions[i]);
    if (!context.mounted) return;
    unawaited(AppRoutes.showSession(navigator.currentState!.context, open));
    await run.tester.pump(const Duration(milliseconds: 100));
    await run.tester.pump(const Duration(milliseconds: 600));
    open.engine.resetCursor(const Offset(1130, 830));
  }
  for (final s in sessions) {
    s.liveFrom = 0;
  }
  await run.tester.pump(const Duration(seconds: 2));

  run.beforeFrame = () {
    clock.value = run.elapsed.inMicroseconds / 1000000;
    finger.tick();
    for (final s in sessions) {
      s.refresh();
    }
    camera.cues.fire();
  };

  // The whole phone, where the list of the open sessions comes up, and the entry that was
  // ticked.
  const phone = Offset(800, 735);
  camera
    ..moveAt(b.zoom, phone, 1.62)
    ..wideAt(b.pick + 0.12, 0.85)
    ..moveAt(b.zoomAgain, phone, 1.62)
    ..wideAt(b.wide, 0.85);

  Offset onPicture(Offset remote) =>
      run.tester.getTopLeft(find.byType(RemoteSurface)) +
      OpenSessions.instance.current!.view.toView(remote);
  final button = find.byKey(const ValueKey('toolbar-switch'));

  Future<void> switchTo(double open, double pick) async {
    await finger.tap(run.tester.getCenter(button), open);
    await run.until(pick - 0.5);
    // The current one is first, and the one used before it second.
    await finger.tap(run.tester.getCenter(find.byType(SessionThumbnail).at(1)), pick, travel: 0.5);
    await run.wait(const Duration(milliseconds: 200));
    finger.leave();
  }

  if (b.tick case final tick?) {
    await finger.tap(onPicture(DeskBrush.jobRow.center + const Offset(300, 6)), tick);
    await run.wait(const Duration(milliseconds: 260));
    finger.leave();
  }
  await switchTo(b.open, b.pick);
  await finger.tap(onPicture(DeskBrush.checkIn.center), b.checkIn, travel: 0.5);
  await run.wait(const Duration(milliseconds: 150));
  if (b.tick != null) finger.leave();
  await switchTo(b.openAgain, b.pickAgain);
}

/// The computers, their names, and a line from each to the phone.
class _ComputersPainter extends CustomPainter {
  _ComputersPainter({
    required this.clock,
    required this.brush,
    required this.names,
    required this.pictures,
    required this.beats,
  }) : super(repaint: clock);

  final ValueNotifier<double> clock;
  final DeskBrush brush;
  final List<String> names;
  final List<DesktopPicture> pictures;
  final _Beats beats;

  /// How much computer [i] is the one on the phone: its light, and how far its picture has
  /// come down the line.
  (double, double) _use(int i, double now) {
    final there = beats.pick + 0.05;
    final back = beats.pickAgain + 0.05;
    double off(double at) => 1 - ramp(now, at, at + 0.35);
    double on(double at) => ramp(now, at + 0.05, at + 0.55);
    double run(double at) => ramp(now, at, at + 0.8, Curves.easeInOutSine);
    return switch (i) {
      0 => now < back ? (off(there), off(there)) : (on(back), run(back)),
      1 => now < back ? (on(there), run(there)) : (off(back), off(back)),
      _ => (0, 0),
    };
  }

  @override
  void paint(Canvas canvas, Size size) {
    final now = clock.value;
    for (var i = 0; i < 3; i++) {
      _link(canvas, i, now, _use(i, now).$2);
    }
    const kinds = [ComputerKind.laptop, ComputerKind.monitor, ComputerKind.rack];
    for (var i = 0; i < 3; i++) {
      final light = _use(i, now).$1;
      final screen = Rect.fromLTWH(
        _centers[i] - _screenSize.width / 2,
        _screenTop,
        _screenSize.width,
        _screenSize.height,
      );
      paintComputer(
        canvas,
        kinds[i],
        screen,
        now,
        light: light,
        picture: (canvas) => pictures[i](canvas, now),
      );
      _name(canvas, i, light);
    }
  }

  void _name(Canvas canvas, int i, double light) {
    const inUse = Words('手机正在用', 'In use');
    const waiting = Words('已连接', 'Connected');
    final name = names[i];
    final words = (light > 0.5 ? inUse : waiting).of(brush.chinese);
    final nameWidth = brush.width(name, 30, weight: FontWeight.w700);
    final chipWidth = brush.width(words, 22, weight: FontWeight.w700) + (light > 0.5 ? 30 : 48);
    final left = _centers[i] - (nameWidth + 14 + chipWidth) / 2;
    brush.text(
      canvas,
      name,
      Offset(left, 46),
      30,
      weight: FontWeight.w700,
      color: const Color(0xFF13224A),
    );
    final chip = Rect.fromLTWH(left + nameWidth + 14, 28, chipWidth, 37);
    if (light > 0.5) {
      brush
        ..box(canvas, chip, const Color(0xFF2F5BFF), 19)
        ..text(
          canvas,
          words,
          chip.center,
          22,
          color: Colors.white,
          weight: FontWeight.w700,
          align: 0,
        );
    } else {
      brush.box(canvas, chip, const Color(0xB3FFFFFF), 19);
      canvas.drawCircle(
        chip.centerLeft + const Offset(19, 0),
        5.5,
        Paint()..color = const Color(0xFF12A06F),
      );
      brush.text(
        canvas,
        words,
        chip.centerLeft + const Offset(32, 0),
        22,
        color: const Color(0xFF0F6B4C),
        weight: FontWeight.w700,
      );
    }
  }

  void _link(Canvas canvas, int i, double now, double use) {
    final from = Offset(_centers[i], 360);
    final to = Offset(800 + (i - 1) * 250, _phoneAt.dy + 2);
    final path = Path()
      ..moveTo(from.dx, from.dy)
      ..cubicTo(from.dx, from.dy + 62, to.dx, to.dy - 62, to.dx, to.dy);
    final metric = path.computeMetrics().first;
    Paint stroke(Color color, double width) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = width
      ..color = color;
    canvas
      ..drawPath(
        path,
        stroke(const Color(0x40274A9C), 9)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      )
      ..drawPath(path, stroke(const Color(0xF2FFFFFF), 6));
    if (use <= 0) return;
    final part = metric.extractPath(0, metric.length * use);
    canvas
      ..drawPath(
        part,
        stroke(const Color(0xB32F5BFF), 20)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
      )
      ..drawPath(part, stroke(const Color(0xFF2F5BFF), 10));
    // The picture comes down to the phone.
    const gap = 34.0;
    for (var d = (now * 120) % gap; d < metric.length * use; d += gap) {
      final at = metric.getTangentForOffset(d)!.position;
      canvas.drawCircle(at, 3.2, Paint()..color = const Color(0xF2FFFFFF));
    }
  }

  @override
  bool shouldRepaint(_ComputersPainter old) => false;
}

/// The note that somebody is at the front desk, beside its computer.
class _Bell extends StatelessWidget {
  const _Bell({required this.now, required this.beats, required this.chinese});

  final double now;
  final _Beats beats;
  final bool chinese;

  @override
  Widget build(BuildContext context) {
    final enter = ramp(now, beats.arrive, beats.arrive + 0.4, Curves.easeOutBack);
    final leave = ramp(now, beats.checkIn + 0.15, beats.checkIn + 0.45);
    if (enter <= 0 || leave >= 1) return const SizedBox.shrink();
    final ringing = math.max(0.0, 1 - (now - beats.arrive) / 1.4);
    return Stack(
      children: [
        Positioned(
          left: 872,
          top: 262,
          child: Opacity(
            opacity: (enter.clamp(0.0, 1.0)) * (1 - leave),
            child: Transform.scale(
              scale: ui.lerpDouble(0.6, 1, enter)!,
              alignment: Alignment.centerLeft,
              child: Container(
                padding: const EdgeInsets.fromLTRB(16, 10, 24, 10),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(32),
                  border: Border.all(color: const Color(0xFF9FB0D8), width: 2),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Transform.rotate(
                      angle: math.sin(now * 38) * 0.35 * ringing,
                      child: const Icon(
                        Icons.notifications_active_rounded,
                        color: Color(0xFFF08C00),
                        size: 34,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      chinese ? '送货的到了' : 'Delivery is here',
                      style: Theme.of(context).textTheme.titleLarge!.copyWith(
                        fontSize: 29,
                        height: 1.25,
                        fontWeight: FontWeight.w700,
                        color: const Color(0xFF1C2333),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
