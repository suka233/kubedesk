import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/session/open_sessions.dart';
import 'package:kubedesk_mobile/features/session/session_overlays.dart';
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

/// Scenes for the website slot `phone-resume` and the README clip: the phone writes on a Mac,
/// leaves for another app until the connection is gone, and comes back to the same line
/// without a password.
void registerPhoneResumeScenes() {
  mediaScene('phone-resume', linkSpec(15, 9.4), (run) => _phoneResume(run, _long));
  mediaScene('phone-resume-short', linkSpec(8, 4.3, fps: 20), (run) => _phoneResume(run, _short));
}

/// When things happen, in seconds from the start.
class _Beats {
  const _Beats({
    this.writeFirst,
    required this.message,
    required this.leave,
    this.chatZoom,
    this.chatWide,
    required this.reply,
    required this.skip,
    required this.skipped,
    required this.back,
    required this.zoom,
    required this.restored,
    required this.keyboard,
    required this.write,
    required this.wide,
    this.undo,
    required this.captions,
  });

  /// The first words are typed; null where they are there from the start.
  final double? writeFirst;

  /// A message comes in, and the finger opens it.
  final double message;
  final double leave;

  /// The camera looks at the chat for a while; null to stay with the whole stage.
  final double? chatZoom;
  final double? chatWide;
  final double reply;

  /// The clock runs on by five minutes.
  final double skip;
  final double skipped;

  /// The finger brings the app back, and the camera goes to the phone.
  final double back;
  final double zoom;

  /// The session is there again, the finger opens the keyboard, and the text goes on.
  final double restored;
  final double keyboard;
  final double write;
  final double wide;

  /// How far the connection is lost at [now], and how far it is back.
  (double, double) link(double now) => (
    ramp(now, skip + _lostAfter, skip + _lostAfter + 0.3, Curves.easeIn),
    ramp(now, restored - 0.45, restored + 0.05),
  );

  /// Everything goes back to how it was, for a clip that starts again.
  final double? undo;
  final List<StageCaption> captions;
}

const _awayWords = Words('切出去回个消息', 'Off to answer a message');
const _lostWords = Words('过了 5 分钟，连接断了', '5 minutes later: disconnected');
const _backWords = Words('自动接回，不用密码', 'Reconnects itself, no password');
const _endWords = Words('离开几分钟，回来接着用', 'Step away, pick up where you left off');

const _long = _Beats(
  writeFirst: 0.35,
  message: 1.9,
  leave: 2.75,
  chatZoom: 2.8,
  chatWide: 4.9,
  reply: 3.9,
  skip: 5.5,
  skipped: 6.9,
  back: 7.8,
  zoom: 7.7,
  restored: 9.9,
  keyboard: 10.75,
  write: 11.15,
  wide: 12.7,
  captions: [
    StageCaption(0.15, 1.95, Words('手机连着 Mac 写稿子', 'Writing on a Mac from a phone')),
    StageCaption(2.95, 4.9, _awayWords),
    StageCaption(6.2, 7.75, _lostWords),
    StageCaption(8.4, 10.45, _backWords),
    StageCaption(10.65, 12.7, Words('断开 10 分钟内都有效', 'Good for 10 minutes after a drop')),
    StageCaption(13.2, 16, _endWords),
  ],
);

const _short = _Beats(
  message: 0.1,
  leave: 0.75,
  reply: 1.2,
  skip: 1.6,
  skipped: 2.55,
  back: 3.05,
  zoom: 3.0,
  restored: 4.6,
  keyboard: 5.2,
  write: 5.5,
  wide: 5.75,
  undo: 7.55,
  captions: [
    StageCaption(0.85, 1.9, _awayWords),
    StageCaption(2.0, 3.1, _lostWords),
    StageCaption(3.6, 5.5, _backWords),
    StageCaption(6.5, 7.95, _endWords),
  ],
);

/// The connection is lost this long after the clock starts to run.
const _lostAfter = 0.3;

const _phone = Size(390, 844);
const _bezel = 13.0;
const _phoneAt = Offset(196, 65);
const _keysHeight = 292.0;
const _mac = Rect.fromLTWH(820, 268, 656, 369);
const _clockAt = Offset(1148, 118);

/// One step at the phone's keyboard: the keys, and the text they make.
typedef _Stroke = (String, String);

const _firstWords = Words('第一件作品，叫做', 'The first one is called');

/// The words of the long scene, which types all but the start of the line itself.
const _firstStart = Words('第一件', 'The first one');
const _firstStrokes = <bool, List<_Stroke>>{
  true: [('zuopin', '作品'), (',', '，'), ('jiaozuo', '叫做')],
  false: [
    (' ', ' '),
    ('i', 'i'),
    ('s', 's'),
    (' ', ' '),
    ('c', 'c'),
    ('a', 'a'),
    ('l', 'l'),
    ('l', 'l'),
    ('e', 'e'),
    ('d', 'd'),
  ],
};
const _nextStrokes = <bool, List<_Stroke>>{
  true: [('chenguang', '“晨光”'), ('taideng', '台灯'), ('.', '。')],
  false: [
    (' ', ' '),
    ('d', 'D'),
    ('a', 'a'),
    ('y', 'y'),
    ('b', 'b'),
    ('r', 'r'),
    ('e', 'e'),
    ('a', 'a'),
    ('k', 'k'),
    ('.', '.'),
  ],
};

Future<void> _phoneResume(MediaRecorder run, _Beats b) async {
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
  final base = _firstWords.of(zh);
  // What stands on the last line, by when it came.
  final typed = <(double, String)>[(-1, b.writeFirst == null ? base : _firstStart.of(zh))];
  String textAt(double now) => [
    for (final (at, text) in typed)
      if (now >= at) text,
  ].join();
  double undone(double now) =>
      b.undo == null ? 0 : ramp(now, b.undo!, b.undo! + 0.3, Curves.easeIn);

  void picture(Canvas canvas, double now) {
    final text = textAt(now);
    final undo = undone(now);
    brush.writer(
      canvas,
      now,
      time: _timeAt(b, now),
      typed: undo > 0 ? base : text,
      fading: undo > 0 ? text.substring(base.length) : '',
      fade: 1 - undo,
    );
  }

  final session = PictureSession(
    options: client.options,
    sessionId: 'resume',
    peerId: MockDemo.macBook.id,
    peerName: zh ? MockDemo.macBook.zh : MockDemo.macBook.en,
    viewerName: zh ? MockDemo.mia.zh : MockDemo.mia.en,
    peerPlatform: DevicePlatform.macos,
    picture: picture,
    clock: clock,
    raster: 1.5,
  );
  addTearDown(session.release);
  session
    ..simulateUnknownCursorShape(true)
    ..onText = (text) => typed.add((clock.value + 0.05, text));

  final camera = StageCamera(run);
  final finger = StageFinger(run);
  final keys = ValueNotifier<_Keys>(const _Keys());
  final inset = ValueNotifier<double>(0);
  addTearDown(() {
    finger.dispose();
    keys.dispose();
    inset.dispose();
  });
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
            painter: _MacPainter(
              clock: clock,
              brush: brush,
              beats: b,
              name: session.peerName,
              picture: picture,
            ),
          ),
          StageVeil(clock: clock, camera: camera),
          CustomPaint(
            painter: _LinkPainter(clock: clock, beats: b),
          ),
          Positioned(
            left: _phoneAt.dx,
            top: _phoneAt.dy,
            child: PhoneShell(
              screen: _phone,
              bezel: _bezel,
              child: _PhoneScreen(
                clock: clock,
                beats: b,
                keys: keys,
                inset: inset,
                chinese: zh,
                app: ValueListenableBuilder<double>(
                  valueListenable: inset,
                  child: app,
                  builder: (context, inset, app) => MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      size: _phone,
                      padding: const EdgeInsets.only(top: 10),
                      viewPadding: const EdgeInsets.only(top: 10),
                      viewInsets: EdgeInsets.only(bottom: inset),
                    ),
                    child: app!,
                  ),
                ),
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
              at: const Offset(1148, 868),
            ),
          ),
        ],
      ),
    ),
  );

  final open = OpenSessions.instance.add(session);
  unawaited(AppRoutes.showSession(navigator.currentState!.context, open));
  await run.tester.pump(const Duration(milliseconds: 100));
  await run.tester.pump(const Duration(milliseconds: 600));
  // The keyboard is open, and the picture is large enough to read the text.
  await run.tester.tap(find.byIcon(Icons.keyboard_outlined));
  await run.tester.pump(const Duration(milliseconds: 100));
  expect(run.tester.testTextInput.isVisible, isTrue);
  inset.value = _keysHeight;
  await run.tester.pump(const Duration(milliseconds: 100));
  await run.tester.pump(const Duration(milliseconds: 400));
  final view = open.view;
  view.zoomBy(
    _phone.width / (DeskBrush.writerColumn.width + 60) / view.fitScale,
    view.viewport.center(Offset.zero),
  );
  // The top of the display at the top of the phone, where it is again after the keyboard was
  // away.
  view.panBy(
    Offset(view.viewport.width / 2 - view.toView(DeskBrush.writerColumn.center).dx, 1000),
  );
  open.engine.resetCursor(const Offset(1290, 800));
  await run.tester.pump(const Duration(seconds: 2));

  var keyboard = 1.0;
  var before = 0.0;
  var lost = false;
  var restored = false;
  run.beforeFrame = () {
    final now = clock.value = run.elapsed.inMicroseconds / 1000000;
    if (!lost && now >= b.skip + _lostAfter) {
      lost = true;
      session.simulateReopening();
    }
    if (!restored && now >= b.restored) {
      restored = true;
      session.simulateReopened();
    }
    // The phone puts the keyboard away with the app it belongs to, and the app takes it as
    // closed; it is there again when the app asks for it.
    final away = now >= b.leave + 0.2 && now < b.back;
    final wanted = !away && run.tester.testTextInput.isVisible;
    keyboard = (keyboard + (now - before) / (wanted ? 0.25 : -0.25)).clamp(0.0, 1.0);
    before = now;
    inset.value = _keysHeight * Curves.easeOutCubic.transform(keyboard);
    finger.tick();
    session.refresh();
    camera.cues.fire();
  };

  if (b.chatZoom case final at?) {
    camera
      ..moveAt(at, const Offset(600, 300), 1.5)
      ..wideAt(b.chatWide!);
  }
  camera
    ..moveAt(b.zoom, const Offset(600, 640), 1.5)
    ..wideAt(b.wide);

  Future<void> write(List<_Stroke> strokes, double from, double each) async {
    var at = from;
    for (final (letters, text) in strokes) {
      for (var i = 0; i < letters.length; i++) {
        await run.until(at);
        final pinyin = zh && letters.length > 1;
        keys.value = _Keys(
          pressed: letters[i],
          spelled: pinyin ? letters.substring(0, i + 1) : '',
          offered: pinyin ? text : '',
        );
        at += each;
      }
      await run.until(at);
      // What the keyboard of the phone hands to the app.
      run.tester.testTextInput.updateEditingValue(TextEditingValue(text: '  $text'));
      keys.value = const _Keys();
    }
  }

  if (b.writeFirst case final at?) await write(_firstStrokes[zh]!, at, zh ? 0.08 : 0.11);
  final screen = _phoneAt + const Offset(_bezel, _bezel);
  await finger.tap(screen + const Offset(215, 62), b.leave);
  await run.wait(const Duration(milliseconds: 150));
  finger.leave();
  await finger.drag(
    screen + const Offset(70, 826),
    screen + const Offset(320, 826),
    b.back,
    b.back + 0.4,
  );
  finger.leave();
  await run.until(b.restored - 0.1);
  expect(find.byType(RestoringOverlay), findsOneWidget);
  expect(find.byType(TextField), findsNothing);
  await finger.tap(
    run.tester.getCenter(find.byIcon(Icons.keyboard_outlined)),
    b.keyboard,
    from: const Offset(120, 40),
    travel: 0.4,
  );
  finger.leave();
  await write(
    _nextStrokes[zh]!,
    b.write,
    b.undo != null ? (zh ? 0.05 : 0.08) : (zh ? 0.075 : 0.12),
  );
  expect(find.byType(RestoringOverlay), findsNothing);
}

/// The minute the clocks show: five of them pass while the phone is away.
double _minutesAt(_Beats b, double now) => 5 * ramp(now, b.skip, b.skipped, Curves.easeInOutSine);

String _timeAt(_Beats b, double now) => now > (b.undo ?? double.infinity) + 0.15
    ? '10:08'
    : '10:${(8 + _minutesAt(b, now).floor()).toString().padLeft(2, '0')}';

/// The Mac, its name and state, and the clock.
class _MacPainter extends CustomPainter {
  _MacPainter({
    required this.clock,
    required this.brush,
    required this.beats,
    required this.name,
    required this.picture,
  }) : super(repaint: clock);

  final ValueNotifier<double> clock;
  final DeskBrush brush;
  final _Beats beats;
  final String name;
  final DesktopPicture picture;

  @override
  void paint(Canvas canvas, Size size) {
    final now = clock.value;
    final (lost, back) = beats.link(now);
    paintComputer(
      canvas,
      ComputerKind.laptop,
      _mac,
      now,
      light: math.max(1 - lost, back),
      picture: (canvas) => picture(canvas, now),
    );
    // At the end of a clip that starts again, the first state fades in over the last.
    final undo = beats.undo == null
        ? 0.0
        : ramp(now, beats.undo!, beats.undo! + 0.3, Curves.easeIn);
    _faded(canvas, 1 - undo, () {
      _name(canvas, lost, back);
      _clock(canvas, now, _minutesAt(beats, now));
    });
    _faded(canvas, undo, () {
      _name(canvas, 0, 0);
      _clock(canvas, now, 0);
    });
  }

  void _faded(Canvas canvas, double alpha, VoidCallback paint) {
    if (alpha == 0) return;
    if (alpha < 1) canvas.saveLayer(null, Paint()..color = Color.fromRGBO(0, 0, 0, alpha));
    paint();
    if (alpha < 1) canvas.restore();
  }

  void _name(Canvas canvas, double lost, double back) {
    const connected = Words('已连接', 'Connected');
    const gone = Words('连接已断开', 'Disconnected');
    const again = Words('已接回', 'Reconnected');
    final (words, back2, front) = back > 0.5
        ? (again, const Color(0xFF12A06F), Colors.white)
        : lost > 0.5
        ? (gone, const Color(0xFFD9415A), Colors.white)
        : (connected, const Color(0xE6FFFFFF), const Color(0xFF0F6B4C));
    final text = words.of(brush.chinese);
    final nameWidth = brush.width(name, 32, weight: FontWeight.w700);
    final chipWidth = brush.width(text, 25, weight: FontWeight.w700) + 54;
    final left = _mac.center.dx - (nameWidth + 16 + chipWidth) / 2;
    const y = 706.0;
    brush.text(
      canvas,
      name,
      Offset(left, y),
      32,
      weight: FontWeight.w700,
      color: const Color(0xFF13224A),
    );
    final chip = Rect.fromLTWH(left + nameWidth + 16, y - 22, chipWidth, 44);
    brush.box(canvas, chip, back2, 22);
    canvas.drawCircle(chip.centerLeft + const Offset(22, 0), 6, Paint()..color = front);
    brush.text(
      canvas,
      text,
      chip.centerLeft + const Offset(36, 0),
      25,
      color: front,
      weight: FontWeight.w700,
    );
  }

  /// The time, in figures that roll on while the phone is away.
  void _clock(Canvas canvas, double now, double minutes) {
    final running =
        ramp(now, beats.skip - 0.1, beats.skip + 0.15) *
        (1 - ramp(now, beats.skipped, beats.skipped + 0.3, Curves.easeIn));
    const size = 118.0;
    final figure = brush.width('0', size, weight: FontWeight.w800);
    final colon = brush.width(':', size, weight: FontWeight.w800);
    final box = Rect.fromCenter(center: _clockAt, width: figure * 4 + colon + 96, height: 150);
    if (running > 0) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(box.inflate(6), const Radius.circular(48)),
        Paint()
          ..color = const Color(0xFF2F5BFF).withValues(alpha: 0.7 * running)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18),
      );
    }
    brush.box(canvas, box, const Color(0xF00F1A33), 42);
    brush.edge(canvas, box, const Color(0x3DFFFFFF), 1.5, 42);
    canvas
      ..save()
      ..clipRect(box.deflate(6));
    var x = box.left + 48;
    void still(String text) {
      brush.text(
        canvas,
        text,
        Offset(x, box.center.dy),
        size,
        color: Colors.white,
        weight: FontWeight.w800,
      );
      x += text == ':' ? colon : figure;
    }

    /// The figure of [value], which moves on to the next in its last part.
    void rolling(double value, double share) {
      final whole = value.floor();
      final part = ((value - whole - (1 - share)) / share).clamp(0.0, 1.0);
      for (final (n, dy) in [(whole, -part * 130), (whole + 1, (1 - part) * 130)]) {
        if (dy.abs() >= 129) continue;
        brush.text(
          canvas,
          '${n % 10}',
          Offset(x, box.center.dy + dy),
          size,
          color: Colors.white,
          weight: FontWeight.w800,
        );
      }
      x += figure;
    }

    still('1');
    still('0');
    still(':');
    final last = 8 + minutes;
    rolling(last < 9 ? 0 : math.min(1, last - 9), 1);
    rolling(last, 1);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MacPainter old) => false;
}

/// The line between the phone and the Mac, which breaks and closes again.
class _LinkPainter extends CustomPainter {
  _LinkPainter({required this.clock, required this.beats}) : super(repaint: clock);

  final ValueNotifier<double> clock;
  final _Beats beats;

  @override
  void paint(Canvas canvas, Size size) {
    final now = clock.value;
    final (lost, back) = beats.link(now);
    final from = Offset(_mac.left - 22, 452);
    final to = Offset(_phoneAt.dx + _phone.width + 2 * _bezel - 2, 452);
    final length = from.dx - to.dx;
    Paint stroke(Color color, double width) => Paint()
      ..strokeCap = StrokeCap.round
      ..strokeWidth = width
      ..color = color;
    canvas.drawLine(
      from,
      to,
      stroke(const Color(0x40274A9C), 12)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
    );
    final whole = lost == 0 || back == 1;
    // Broken, it draws back from the middle; restored, it closes again.
    final open = whole ? 0.0 : lost * (1 - back);
    final half = length / 2 - open * 62;
    final color = Color.lerp(const Color(0xFF2F5BFF), const Color(0xFF8A97B5), open)!;
    final halves = [(from, from - Offset(half, 0)), (to, to + Offset(half, 0))];
    for (final paint in [
      stroke(const Color(0xFF2F5BFF).withValues(alpha: 0.5 * (1 - open)), 24)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10),
      stroke(Colors.white, 16),
      stroke(color, 11),
    ]) {
      for (final (end, tip) in halves) {
        canvas.drawLine(end, tip, paint);
      }
    }
    if (whole) {
      const gap = 34.0;
      for (var d = (now * 120) % gap; d < length; d += gap) {
        canvas.drawCircle(from - Offset(d, 0), 3.4, Paint()..color = const Color(0xF2FFFFFF));
      }
    }
    if (open > 0.02) {
      final c = Offset((from.dx + to.dx) / 2, 452);
      final r = 25 * Curves.easeOutBack.transform(open);
      canvas
        ..drawCircle(c, r + 4, Paint()..color = Colors.white)
        ..drawCircle(c, r, Paint()..color = const Color(0xFFD9415A));
      final x = stroke(Colors.white, 6);
      final d = r * 0.38;
      canvas
        ..drawLine(c + Offset(-d, -d), c + Offset(d, d), x)
        ..drawLine(c + Offset(-d, d), c + Offset(d, -d), x);
    }
  }

  @override
  bool shouldRepaint(_LinkPainter old) => false;
}

/// What the keyboard shows: the key that is down, the letters that were spelled and the word
/// they make.
class _Keys {
  const _Keys({this.pressed = '', this.spelled = '', this.offered = ''});
  final String pressed;
  final String spelled;
  final String offered;
}

/// The phone's screen: the app, the chat beside it, the keyboard of the phone and the note of
/// a new message.
class _PhoneScreen extends StatelessWidget {
  const _PhoneScreen({
    required this.clock,
    required this.beats,
    required this.keys,
    required this.inset,
    required this.chinese,
    required this.app,
  });

  final ValueNotifier<double> clock;
  final _Beats beats;
  final ValueNotifier<_Keys> keys;

  /// How far the keyboard is in.
  final ValueNotifier<double> inset;
  final bool chinese;
  final Widget app;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<double>(
    valueListenable: clock,
    child: Stack(
      children: [
        Positioned.fill(child: app),
        ListenableBuilder(
          listenable: Listenable.merge([keys, inset]),
          builder: (context, _) => Positioned(
            left: 0,
            right: 0,
            bottom: inset.value - _keysHeight,
            height: _keysHeight,
            child: _Keyboard(keys: keys.value, chinese: chinese),
          ),
        ),
      ],
    ),
    builder: (context, now, session) {
      final b = beats;
      final opened = ramp(now, b.leave + 0.1, b.leave + 0.45, Curves.easeOutCubic);
      final swiped = ramp(now, b.back + 0.05, b.back + 0.5, Curves.easeInOutCubic);
      // Both apps draw back a little while one slides away for the other.
      final apart = math.sin(swiped * math.pi);
      final note =
          ramp(now, b.message, b.message + 0.35, Curves.easeOutCubic) *
          (1 - ramp(now, b.leave + 0.05, b.leave + 0.25));
      Widget card(double dx, Widget child) => Transform.translate(
        offset: Offset(dx * (_phone.width + 24), 0),
        child: Transform.scale(
          scale: 1 - 0.09 * apart,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(apart > 0 ? 34 : 0),
            child: child,
          ),
        ),
      );
      final chat = opened * (swiped < 1 ? 1 : 0);
      return ColoredBox(
        color: const Color(0xFF27305A),
        child: Stack(
          fit: StackFit.expand,
          children: [
            card(swiped > 0 && swiped < 1 ? swiped - 1 : 0, session!),
            if (chat > 0)
              // It comes up as a whole: an animated picture keeps a trace of what fades slowly.
              Transform.translate(
                offset: Offset(0, (1 - opened) * _phone.height),
                child: card(
                  swiped,
                  _Chat(now: now, beats: b, chinese: chinese),
                ),
              ),
            if (note > 0)
              Positioned(
                left: 12,
                right: 12,
                top: ui.lerpDouble(-100, 18, note),
                child: _MessageNote(chinese: chinese),
              ),
          ],
        ),
      );
    },
  );
}

const _from = Words('周远', 'Leo Zhou');
const _question = Words('彩排几点开始？', 'When is the rehearsal?');

class _Face extends StatelessWidget {
  const _Face({required this.size, required this.chinese});

  final double size;
  final bool chinese;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: const BoxDecoration(
      shape: BoxShape.circle,
      gradient: LinearGradient(colors: [Color(0xFFFFB56B), Color(0xFFF0628D)]),
    ),
    child: Text(
      chinese ? '周' : 'L',
      style: Theme.of(context).textTheme.titleMedium!.copyWith(
        color: Colors.white,
        fontSize: size * 0.46,
        height: 1.2,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

class _MessageNote extends StatelessWidget {
  const _MessageNote({required this.chinese});

  final bool chinese;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme.titleMedium!;
    return Container(
      height: 88,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: const Color(0xFAFFFFFF),
        borderRadius: BorderRadius.circular(28),
        boxShadow: const [
          BoxShadow(color: Color(0x73101C3C), blurRadius: 26, offset: Offset(0, 10)),
        ],
      ),
      child: Row(
        children: [
          _Face(size: 52, chinese: chinese),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _from.of(chinese),
                  style: text.copyWith(
                    fontSize: 17,
                    height: 1.3,
                    color: const Color(0xFF5B6478),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  _question.of(chinese),
                  maxLines: 1,
                  style: text.copyWith(
                    fontSize: 21,
                    height: 1.35,
                    color: const Color(0xFF1C2333),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A plain chat that belongs to no product.
class _Chat extends StatelessWidget {
  const _Chat({required this.now, required this.beats, required this.chinese});

  final double now;
  final _Beats beats;
  final bool chinese;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme.titleMedium!;
    final b = beats;
    final length = b.skipped - b.skip;
    final messages = [
      (-1.0, false, '10:08', _question),
      (b.reply, true, '10:08', const Words('下午 3 点，在东厅', 'At 3 pm, in the East Hall')),
      (
        b.skip + length * 0.42,
        false,
        '10:10',
        const Words('好，灯光组先过去', 'Great, lighting goes first'),
      ),
      (
        b.skip + length * 0.8,
        true,
        '10:12',
        const Words('稿子写完就来', "I'll finish the speech and join"),
      ),
    ];
    return ColoredBox(
      color: const Color(0xFFEFF2F8),
      child: Column(
        children: [
          Container(
            height: 122,
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
            decoration: const BoxDecoration(
              color: Colors.white,
              border: Border(bottom: BorderSide(color: Color(0xFFE0E5EF))),
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    Text(
                      _timeAt(b, now),
                      style: text.copyWith(
                        fontSize: 17,
                        height: 1.3,
                        fontWeight: FontWeight.w700,
                        color: const Color(0xFF1C2333),
                      ),
                    ),
                    const Spacer(),
                    const Icon(
                      Icons.signal_cellular_alt_rounded,
                      size: 18,
                      color: Color(0xFF1C2333),
                    ),
                    const SizedBox(width: 5),
                    const Icon(Icons.battery_5_bar_rounded, size: 19, color: Color(0xFF1C2333)),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    const Icon(Icons.arrow_back_rounded, size: 26, color: Color(0xFF5B6478)),
                    const SizedBox(width: 14),
                    _Face(size: 46, chinese: chinese),
                    const SizedBox(width: 12),
                    Text(
                      _from.of(chinese),
                      style: text.copyWith(
                        fontSize: 23,
                        height: 1.3,
                        fontWeight: FontWeight.w700,
                        color: const Color(0xFF1C2333),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          for (final (at, mine, time, words) in messages)
            if (now >= at)
              _bubble(text, ramp(now, at, at + 0.25, Curves.easeOutCubic), mine, time, words),
          const Spacer(),
          Container(
            height: 84,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 22),
            color: Colors.white,
            child: Row(
              children: [
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    alignment: Alignment.centerLeft,
                    decoration: BoxDecoration(
                      color: const Color(0xFFEFF2F8),
                      borderRadius: BorderRadius.circular(25),
                    ),
                    child: Text(
                      chinese ? '输入消息' : 'Message',
                      style: text.copyWith(
                        fontSize: 18,
                        height: 1.3,
                        color: const Color(0xFF98A1B3),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Container(
                  width: 50,
                  height: 50,
                  decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0xFF12A08B)),
                  child: const Icon(Icons.arrow_upward_rounded, color: Colors.white, size: 26),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _bubble(TextStyle text, double shown, bool mine, String time, Words words) => Opacity(
    opacity: shown,
    child: Transform.translate(
      offset: Offset(0, (1 - shown) * 18),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
        child: Column(
          crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: mine ? MainAxisAlignment.end : MainAxisAlignment.start,
              children: [
                Flexible(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                    decoration: BoxDecoration(
                      color: mine ? const Color(0xFF12A08B) : Colors.white,
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Text(
                      words.of(chinese),
                      style: text.copyWith(
                        fontSize: 22,
                        height: 1.35,
                        fontWeight: FontWeight.w600,
                        color: mine ? Colors.white : const Color(0xFF1C2333),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 5, 10, 0),
              child: Text(
                time,
                style: text.copyWith(
                  fontSize: 15,
                  height: 1.3,
                  fontWeight: FontWeight.w600,
                  color: const Color(0xFF7B8498),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// The phone's own keyboard, drawn plain.
class _Keyboard extends StatelessWidget {
  const _Keyboard({required this.keys, required this.chinese});

  final _Keys keys;
  final bool chinese;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme.titleMedium!.copyWith(
      fontSize: 21,
      height: 1.2,
      fontWeight: FontWeight.w500,
      color: const Color(0xFF1C2333),
    );
    Widget key(String letter, {int flex = 10, Widget? child, bool quiet = false}) {
      final down = letter.isNotEmpty && letter == keys.pressed;
      return Expanded(
        flex: flex,
        child: Container(
          height: 46,
          margin: const EdgeInsets.symmetric(horizontal: 2.5, vertical: 4),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: down
                ? const Color(0xFF3B4FE0)
                : quiet
                ? const Color(0xFFBEC6D6)
                : Colors.white,
            borderRadius: BorderRadius.circular(8),
            boxShadow: const [BoxShadow(color: Color(0x33101828), offset: Offset(0, 1.5))],
          ),
          child: child ?? Text(letter, style: down ? text.copyWith(color: Colors.white) : text),
        ),
      );
    }

    Widget icon(IconData data) => Icon(data, size: 21, color: const Color(0xFF39425A));
    return Container(
      color: const Color(0xFFDDE2EC),
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 0),
      child: Column(
        children: [
          SizedBox(
            height: 42,
            child: Row(
              children: [
                const SizedBox(width: 12),
                if (keys.offered.isNotEmpty) ...[
                  Text(
                    keys.offered,
                    style: text.copyWith(
                      fontWeight: FontWeight.w700,
                      color: const Color(0xFF3B4FE0),
                    ),
                  ),
                  const SizedBox(width: 18),
                  Text(
                    keys.spelled,
                    style: text.copyWith(fontSize: 17, color: const Color(0xFF6B7488)),
                  ),
                ],
              ],
            ),
          ),
          Row(children: [for (final c in 'qwertyuiop'.split('')) key(c)]),
          Row(
            children: [
              const Spacer(flex: 5),
              for (final c in 'asdfghjkl'.split('')) key(c),
              const Spacer(flex: 5),
            ],
          ),
          Row(
            children: [
              key('', flex: 15, quiet: true, child: icon(Icons.arrow_upward_rounded)),
              for (final c in 'zxcvbnm'.split('')) key(c),
              key('', flex: 15, quiet: true, child: icon(Icons.backspace_outlined)),
            ],
          ),
          Row(
            children: [
              key(
                '',
                flex: 14,
                quiet: true,
                child: Text('123', style: text.copyWith(fontSize: 17)),
              ),
              key(','),
              key(' ', flex: 46, child: const SizedBox.shrink()),
              key('.'),
              key('', flex: 20, quiet: true, child: icon(Icons.keyboard_return_rounded)),
            ],
          ),
        ],
      ),
    );
  }
}
