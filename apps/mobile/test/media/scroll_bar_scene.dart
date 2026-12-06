import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/session/remote_surface.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/l10n/l10n.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:kubedesk_mobile/shell/mobile_theme.dart';
import 'package:kubedesk_mobile/shell/settings_controller.dart';

import '../../../desktop/test/media/recorder.dart';
import '../../../desktop/test/media/signature_stage.dart';
import 'scroll_document.dart';

/// Scenes for the website slot `mobile-scrollbar` and the README clip: the
/// phone held sideways controls a long page. One finger on the picture moves
/// the cursor and scrolls nothing; the bar at the right edge scrolls, with
/// momentum when flicked, a small step for a tap on an arrow, and without end
/// for a hold.
void registerMobileScrollBarScenes() {
  mediaScene(
    'mobile-scrollbar',
    stageSpec(const Duration(milliseconds: 11200), const Duration(milliseconds: 3750), touch: true),
    (run) => _scrollBarScene(run, _long),
  );
  mediaScene(
    'mobile-scrollbar-short',
    stageSpec(const Duration(milliseconds: 8000), const Duration(milliseconds: 2500), touch: true),
    (run) => _scrollBarScene(run, _short),
  );
}

/// What a caption says, in each language.
class _Words {
  const _Words(this.zh, this.en);
  final String zh;
  final String en;
}

/// A caption on the stage: the words, the icon and when it is on, in seconds.
class _Caption {
  const _Caption(this.words, this.icon, this.from, this.to);
  final _Words words;
  final IconData icon;
  final double from;
  final double to;
}

/// When each step of a scene happens, in seconds from its start. The scroll
/// that a flick causes runs on for a couple of seconds by itself, so the thumb
/// does not come back to the arrows before [approach].
class _Beats {
  const _Beats({
    required this.dragIn,
    required this.dragOut,
    required this.barZoom,
    required this.flickStart,
    required this.flickSpeed,
    required this.approach,
    required this.tapAt,
    this.tapAgain,
    required this.holdFrom,
    required this.holdTo,
    required this.finalZoom,
    required this.captions,
  });

  /// The first finger moves the cursor from [dragIn] to [dragOut].
  final double dragIn;
  final double dragOut;

  /// The camera goes to the right half of the phone, where the bar is.
  final double barZoom;

  /// The thumb touches the bar and flicks it, at [flickSpeed] logical pixels
  /// per second when it leaves. That sets how far the page glides on.
  final double flickStart;
  final double flickSpeed;

  /// The thumb comes back over the lower arrow, taps it at [tapAt] (and again
  /// at [tapAgain]), and holds it from [holdFrom] to [holdTo].
  final double approach;
  final double tapAt;
  final double? tapAgain;
  final double holdFrom;
  final double holdTo;

  /// The camera goes to the bar and its call-out, and the bar lights up.
  final double finalZoom;
  final List<_Caption> captions;
}

const _cursorWords = _Words('单指拖动：移动光标，页面不会滚', 'One finger moves the cursor; the page stays');
const _startWords = _Words('从滚动条上起手，才会滚动', 'Start on the bar to scroll');
const _flickWords = _Words('一甩带惯性，滚的是光标所在处', 'Flick for momentum; it scrolls under the cursor');
const _barWords = _Words('从滚动条起手，一甩带惯性', 'Start on the bar; a flick carries on');
const _tapWords = _Words('轻点箭头：滚一小格', 'Tap an arrow: a small step');
const _holdWords = _Words('长按箭头：连续滚动，越滚越快', 'Hold an arrow: it keeps going, faster and faster');
const _tapHoldWords = _Words('轻点滚一小格，长按连续滚', 'Tap for a small step, hold to keep going');
const _endWords = _Words('右侧滚动条：拇指一甩就滚', 'The side bar: one thumb flick');

const _long = _Beats(
  dragIn: 0.7,
  dragOut: 2.15,
  barZoom: 2.45,
  flickStart: 3.4,
  flickSpeed: 800,
  approach: 5.45,
  tapAt: 6.1,
  tapAgain: 6.65,
  holdFrom: 7.25,
  holdTo: 8.95,
  finalZoom: 9.15,
  captions: [
    _Caption(_cursorWords, Icons.mouse_rounded, 0.3, 2.55),
    _Caption(_startWords, Icons.swipe_vertical_rounded, 2.7, 3.95),
    _Caption(_flickWords, Icons.swipe_vertical_rounded, 4.0, 5.7),
    _Caption(_tapWords, Icons.touch_app_rounded, 5.8, 7.05),
    _Caption(_holdWords, Icons.keyboard_double_arrow_down_rounded, 7.2, 9.05),
    _Caption(_endWords, Icons.vertical_align_center_rounded, 9.6, 11.2),
  ],
);

const _short = _Beats(
  dragIn: 0.4,
  dragOut: 1.45,
  barZoom: 1.55,
  flickStart: 2.15,
  flickSpeed: 650,
  approach: 4.2,
  tapAt: 4.6,
  holdFrom: 5.0,
  holdTo: 6.3,
  finalZoom: 6.45,
  captions: [
    _Caption(_cursorWords, Icons.mouse_rounded, 0.2, 1.7),
    _Caption(_barWords, Icons.swipe_vertical_rounded, 1.85, 4.25),
    _Caption(_tapHoldWords, Icons.touch_app_rounded, 4.35, 6.4),
    _Caption(_endWords, Icons.vertical_align_center_rounded, 6.9, 8.0),
  ],
);

// The phone, held sideways: the screen and the bezel around it.
const _screenHeight = 396.0;
const _screen = Size(860, _screenHeight);
const _bezel = 14.0;
const _phoneTop = 178.0;

/// The finger on the stage: where it is, how hard it presses, and how far a
/// ring that starts at the moment of touching has spread.
class _Touch {
  const _Touch({this.at, this.press = 0, this.ring = 1});
  final Offset? at;
  final double press;
  final double ring;
}

/// The hand of the scene: a finger that hovers, lands, drags and lifts, and
/// sends what a real finger would to the app, with time stamps.
class _Hand {
  _Hand(this.run, this.look);

  final MediaRecorder run;
  final ValueNotifier<_Touch> look;
  TestGesture? _gesture;
  Offset? _at;
  double _press = 0;
  double _ring = 1;
  Duration _landed = Duration.zero;

  Offset get at => _at ?? Offset.zero;

  bool get touching => _gesture != null;

  /// Moves the marker and the finger once for each frame; run before a frame.
  void tick() {
    _press += ((touching ? 1.0 : 0.0) - _press) * 0.5;
    if (!touching && _press < 0.02) _press = 0;
    _ring = ((run.elapsed - _landed).inMicroseconds / 380000).clamp(0.0, 1.0);
    look.value = _Touch(at: _at, press: _press, ring: _ring);
  }

  /// Puts the finger in the air over [point], at once.
  void appear(Offset point) {
    _at = point;
    tick();
  }

  void hide() {
    _at = null;
    tick();
  }

  /// Slides the finger to [to] in [duration], touching the screen if it is down.
  Future<void> slide(
    Offset to,
    Duration duration, {
    Curve curve = Curves.easeInOutCubic,
    Offset Function(double t, Offset from, Offset to)? path,
  }) async {
    final from = _at ?? to;
    await run.animate(duration, (t) async {
      final e = curve.transform(t);
      final point = path != null ? path(e, from, to) : Offset.lerp(from, to, e)!;
      _at = point;
      await _gesture?.moveTo(point, timeStamp: run.elapsed);
    });
  }

  /// Slides to [to], arriving at [seconds] of the scene.
  Future<void> slideTo(Offset to, double seconds, {Curve curve = Curves.easeInOutCubic}) {
    final left = Duration(microseconds: (seconds * 1000000).round()) - run.elapsed;
    return slide(
      to,
      left < const Duration(milliseconds: 34) ? const Duration(milliseconds: 34) : left,
      curve: curve,
    );
  }

  /// A stroke downwards that speeds up to [speed] (pixels per second) and
  /// lifts while still moving at that speed, as the thumb does when it flicks.
  /// The marker flies on a little after the lift.
  Future<void> flick(double speed) async {
    const ramp = 0.32;
    const flight = 0.14;
    const after = 0.12;
    const total = ramp + flight + after;
    final start = at;
    final first = speed * ramp / 2;
    await run.animate(const Duration(milliseconds: 580), (t) async {
      final seconds = t * total;
      final dy = seconds < ramp
          ? first * math.pow(seconds / ramp, 2)
          : first + speed * (seconds - ramp);
      final point = start + Offset(0, dy.toDouble());
      _at = point;
      await _gesture?.moveTo(point, timeStamp: run.elapsed);
      // The finger leaves the glass while it is still moving.
      if (seconds >= ramp + flight && _gesture != null) await up();
    });
    if (_gesture != null) await up();
  }

  Future<void> down() async {
    final gesture = await run.tester.createGesture();
    _gesture = gesture;
    _landed = run.elapsed;
    await gesture.down(at, timeStamp: run.elapsed);
  }

  Future<void> up() async {
    final gesture = _gesture;
    _gesture = null;
    await gesture?.up(timeStamp: run.elapsed);
  }
}

/// A seconds-to-fraction ramp.
double _ramp(double now, double from, double to, [Curve curve = Curves.easeInOutCubic]) =>
    curve.transform(((now - from) / (to - from)).clamp(0.0, 1.0));

Future<void> _scrollBarScene(MediaRecorder run, _Beats b) async {
  final zh = run.locale.languageCode == 'zh';
  final client = await run.startClient(DevicePlatform.android);
  final settings = SettingsController.instance = SettingsController(client);
  await settings.load();
  addTearDown(settings.dispose);
  final prefs = MobilePrefs.instance = MobilePrefs();
  await prefs.setTouchMode(TouchMode.touchpad);
  skipSessionCoach();

  final fontFamily = client.options.demoData!.fontFamily!;
  final page = RemotePage(chinese: zh, fontFamily: fontFamily);
  final session = DocumentSession(
    options: client.options,
    sessionId: 'scroll-demo',
    peerId: MockDemo.frontDesk.id,
    peerName: zh ? MockDemo.frontDesk.zh : MockDemo.frontDesk.en,
    viewerName: zh ? MockDemo.mia.zh : MockDemo.mia.en,
    peerPlatform: DevicePlatform.windows,
    page: page,
  );
  addTearDown(session.releaseImages);
  session.simulateUnknownCursorShape(true);

  final seconds = ValueNotifier<double>(0);
  final look = ValueNotifier<_Touch>(const _Touch());
  final glow = ValueNotifier<double>(0);
  addTearDown(() {
    seconds.dispose();
    look.dispose();
    glow.dispose();
  });
  final screenKey = GlobalKey();
  final phoneKey = GlobalKey();
  final calloutKey = GlobalKey();
  final phoneBox = Size(_screen.width + 2 * _bezel, _screen.height + 2 * _bezel);
  final phoneLeft = (kStageSize.width - phoneBox.width) / 2;

  final base = run.dark ? KdTheme.dark() : KdTheme.light();
  final stage = Stack(
    fit: StackFit.expand,
    clipBehavior: Clip.none,
    children: [
      const StageBackdrop(),
      Positioned(
        left: phoneLeft,
        top: _phoneTop,
        child: KeyedSubtree(
          key: phoneKey,
          child: _Phone(
            screenKey: screenKey,
            locale: run.locale,
            home: SessionPage(session: session),
          ),
        ),
      ),
      Builder(
        builder: (context) => IgnorePointer(
          child: CustomPaint(
            size: Size.infinite,
            painter: _SpotlightPainter(
              glow: glow,
              seconds: seconds,
              bar: () => _barRect(run),
              accent: context.kd.accent,
            ),
          ),
        ),
      ),
      IgnorePointer(
        child: _Captions(
          captions: b.captions,
          seconds: seconds,
          zh: zh,
          right: phoneLeft + phoneBox.width - 8,
          top: _phoneTop - 66,
          callout: () => _barRect(run),
          calloutKey: calloutKey,
        ),
      ),
      IgnorePointer(
        child: CustomPaint(size: Size.infinite, painter: _FingerPainter(look)),
      ),
    ],
  );
  await run.mount(
    stage,
    theme: mobileTheme(base),
    localizations: AppLocalizations.delegate,
    supportedLocales: AppLocalizations.supportedLocales,
  );
  await run.tester.pump(const Duration(milliseconds: 400));

  final engine = run.tester.widget<RemoteSurface>(find.byType(RemoteSurface)).engine;
  final screen = run.tester.getRect(find.byKey(screenKey));
  final hand = _Hand(run, look);
  final camera = CameraCues(run);
  Duration length(double value) => Duration(microseconds: (value * 1000000).round());

  // The cursor starts low on the left of the picture.
  engine.resetCursor(const Offset(520, 700));

  run.beforeFrame = () {
    final now = run.elapsed.inMicroseconds / 1000000;
    seconds.value = now;
    glow.value = _ramp(now, b.finalZoom + 0.2, b.finalZoom + 0.9);
    hand.tick();
    session.refresh();
    camera.fire();
  };

  // The camera: the whole phone, then the right half of it with the bar and the
  // caption above it, then the bar and its call-out with the rest dimmed.
  final bar = _barRect(run);
  camera.at(b.barZoom, () {
    final focus = Rect.fromCenter(center: const Offset(720, 358), width: 800, height: 500);
    run.camera.focusRect(() => focus, zoom: 1.4, duration: length(0.85), vignette: 0.08);
  });
  camera.at(b.finalZoom, () {
    run.camera.focusRect(
      () {
        final note = calloutKey.currentContext;
        final box = note?.findRenderObject() as RenderBox?;
        final rect = box == null || !box.attached
            ? null
            : box.localToGlobal(Offset.zero) & box.size;
        return (rect == null ? bar : bar.expandToInclude(rect)).inflate(18);
      },
      zoom: 1.75,
      duration: length(0.95),
      dim: 0.4,
      vignette: 0.14,
      blur: 1.4,
    );
  });

  // Where the finger rests when it is not touching: off the phone, to the right.
  final resting = Offset(screen.right + 70, screen.center.dy + 40);
  final downArrow = run.tester.getCenter(find.byKey(const ValueKey('scroll-arrow-down')));
  final trackTop = run.tester.getRect(find.byKey(const ValueKey('scroll-track'))).top;

  // 1. One finger on the picture moves the cursor; the page does not scroll.
  await run.until(b.dragIn - 0.35);
  hand.appear(Offset(screen.left + 250, screen.center.dy + 60));
  await run.until(b.dragIn);
  await hand.down();
  final dragStart = hand.at;
  final dragEnd = dragStart + const Offset(250, -120);
  await hand.slide(
    dragEnd,
    length(b.dragOut - b.dragIn),
    curve: Curves.easeInOut,
    path: (t, from, to) {
      final line = Offset.lerp(from, to, t)!;
      // A gentle arc, as a hand makes.
      return line + Offset(0, -math.sin(t * math.pi) * 26);
    },
  );
  await hand.up();

  // 2. The thumb goes to the bar and flicks it.
  final barFinger = Offset(bar.center.dx, trackTop + 36);
  await hand.slideTo(barFinger + const Offset(26, -8), b.flickStart - 0.22);
  await hand.slideTo(barFinger, b.flickStart, curve: Curves.easeOut);
  await hand.down();
  await hand.flick(b.flickSpeed);
  // The thumb leaves while the page runs on by itself.
  await hand.slide(resting, const Duration(milliseconds: 520), curve: Curves.easeInOut);
  hand.hide();

  // 3. A tap on the lower arrow moves a small step, and a hold keeps going.
  await run.until(b.approach);
  hand.appear(resting);
  await hand.slideTo(downArrow + const Offset(0, -6), b.tapAt - 0.15);
  await run.until(b.tapAt);
  await hand.down();
  await run.wait(const Duration(milliseconds: 130));
  await hand.up();
  if (b.tapAgain case final again?) {
    await run.until(again);
    await hand.down();
    await run.wait(const Duration(milliseconds: 130));
    await hand.up();
  }
  await run.until(b.holdFrom);
  await hand.down();
  await run.until(b.holdTo);
  await hand.up();
  await hand.slide(resting, const Duration(milliseconds: 420), curve: Curves.easeInOut);
  hand.hide();
}

/// The whole bar with its two arrows, in stage coordinates; empty while the
/// page is not on screen yet.
Rect _barRect(MediaRecorder run) {
  final up = find.byKey(const ValueKey('scroll-arrow-up'));
  final down = find.byKey(const ValueKey('scroll-arrow-down'));
  if (up.evaluate().isEmpty || down.evaluate().isEmpty) return Rect.zero;
  return Rect.fromLTRB(
    run.tester.getRect(up).left,
    run.tester.getRect(up).top,
    run.tester.getRect(up).right,
    run.tester.getRect(down).bottom,
  );
}

/// The phone, held sideways: a bezel around the app, which has a navigator of
/// its own so that its sheets stay on the phone.
class _Phone extends StatelessWidget {
  const _Phone({required this.screenKey, required this.locale, required this.home});

  final GlobalKey screenKey;
  final Locale locale;
  final Widget home;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final base = MediaQuery.of(context);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        // The power and volume keys on the upper edge.
        Positioned(
          left: 150,
          top: -3,
          child: _Key(width: 62, color: dark ? const Color(0xFF3A4150) : const Color(0xFF2A2F38)),
        ),
        Positioned(
          left: 230,
          top: -3,
          child: _Key(width: 62, color: dark ? const Color(0xFF3A4150) : const Color(0xFF2A2F38)),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0xFF0C0E12),
            borderRadius: BorderRadius.circular(48),
            border: Border.all(color: const Color(0xFF3A3F49), width: 1.5),
            boxShadow: stageShadows(dark: dark),
          ),
          child: Padding(
            padding: const EdgeInsets.all(_bezel),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(36),
              child: KeyedSubtree(
                key: screenKey,
                child: SizedBox.fromSize(
                  size: _screen,
                  child: MediaQuery(
                    data: base.copyWith(
                      size: _screen,
                      padding: EdgeInsets.zero,
                      viewPadding: EdgeInsets.zero,
                      viewInsets: EdgeInsets.zero,
                    ),
                    child: MaterialApp(
                      debugShowCheckedModeBanner: false,
                      theme: Theme.of(context),
                      locale: locale,
                      supportedLocales: AppLocalizations.supportedLocales,
                      localizationsDelegates: AppLocalizations.localizationsDelegates,
                      home: home,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        // The front camera, in the bezel.
        const Positioned(
          left: 4,
          top: _screenHeight / 2 + _bezel - 5,
          child: _Lens(),
        ),
      ],
    );
  }
}

class _Key extends StatelessWidget {
  const _Key({required this.width, required this.color});

  final double width;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: 6,
    decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3)),
  );
}

class _Lens extends StatelessWidget {
  const _Lens();

  @override
  Widget build(BuildContext context) => Container(
    width: 10,
    height: 10,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: const Color(0xFF05070A),
      border: Border.all(color: const Color(0xFF2B3240), width: 1.5),
    ),
  );
}

/// The marker of a finger: a pale disc with a ring, which settles on touching
/// and sends a ring out.
class _FingerPainter extends CustomPainter {
  _FingerPainter(this.look) : super(repaint: look);

  final ValueListenable<_Touch> look;

  @override
  void paint(Canvas canvas, Size size) {
    final touch = look.value;
    final at = touch.at;
    if (at == null) return;
    final press = Curves.easeOut.transform(touch.press.clamp(0.0, 1.0));
    final radius = 22 - 3 * press;
    final alpha = 0.55 + 0.45 * press;
    if (touch.ring < 1) {
      canvas.drawCircle(
        at,
        radius + 30 * touch.ring,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3 * (1 - touch.ring) + 0.5
          ..color = const Color(0xFF547BFF).withValues(alpha: 0.9 * (1 - touch.ring)),
      );
    }
    canvas
      ..drawCircle(
        at + const Offset(0, 3),
        radius + 3,
        Paint()
          ..color = const Color(0x55101828)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5),
      )
      ..drawCircle(at, radius, Paint()..color = Color.fromRGBO(255, 255, 255, 0.34 * alpha))
      ..drawCircle(
        at,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.4
          ..color = Color.fromRGBO(255, 255, 255, 0.92 * alpha),
      )
      ..drawCircle(
        at,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = const Color(0xCC547BFF).withValues(alpha: 0.35 + 0.65 * press),
      );
  }

  @override
  bool shouldRepaint(_FingerPainter old) => old.look != look;
}

/// A soft ring around the whole bar, for the closing shot.
class _SpotlightPainter extends CustomPainter {
  _SpotlightPainter({
    required this.glow,
    required this.seconds,
    required this.bar,
    required this.accent,
  }) : super(repaint: Listenable.merge([glow, seconds]));

  final ValueListenable<double> glow;
  final ValueListenable<double> seconds;
  final Rect Function() bar;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final g = glow.value;
    if (g <= 0) return;
    final pulse = 0.5 + 0.5 * math.sin(seconds.value * math.pi * 2.2);
    final shape = RRect.fromRectAndRadius(bar().inflate(7), const Radius.circular(18));
    canvas
      ..drawRRect(
        shape,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 8
          ..color = accent.withValues(alpha: (0.22 + 0.2 * pulse) * g)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9),
      )
      ..drawRRect(
        shape,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5
          ..color = accent.withValues(alpha: (0.75 + 0.2 * pulse) * g),
      );
  }

  @override
  bool shouldRepaint(_SpotlightPainter old) => false;
}

/// The captions of the scene. All but the last stand above the right half of
/// the phone; the last is a call-out to the left of the bar.
class _Captions extends StatelessWidget {
  const _Captions({
    required this.captions,
    required this.seconds,
    required this.zh,
    required this.right,
    required this.top,
    required this.callout,
    required this.calloutKey,
  });

  /// The key of the call-out, to ask where it is.
  final GlobalKey calloutKey;

  final List<_Caption> captions;
  final ValueListenable<double> seconds;
  final bool zh;
  final double right;
  final double top;
  final Rect Function() callout;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<double>(
    valueListenable: seconds,
    builder: (context, now, _) {
      final children = <Widget>[];
      for (var i = 0; i < captions.length; i++) {
        final c = captions[i];
        final enter = _ramp(now, c.from, c.from + 0.28, Curves.easeOutCubic);
        final leave = _ramp(now, c.to - 0.22, c.to, Curves.easeIn);
        final shown = enter * (1 - leave);
        final last = i == captions.length - 1;
        // The call-out stays laid out, so that the camera knows where it will be.
        if (shown <= 0 && !last) continue;
        final pill = _Pill(
          text: zh ? c.words.zh : c.words.en,
          icon: c.icon,
        );
        if (last) {
          final bar = callout();
          if (bar.isEmpty) continue;
          children.add(
            Positioned(
              right: kStageSize.width - bar.left + 14 + (1 - shown) * 16,
              top: bar.center.dy - 24,
              child: Opacity(
                opacity: shown,
                child: KeyedSubtree(key: calloutKey, child: pill),
              ),
            ),
          );
        } else {
          children.add(
            Positioned(
              right: kStageSize.width - right,
              top: top + (1 - shown) * 10,
              child: Opacity(opacity: shown, child: pill),
            ),
          );
        }
      }
      return Stack(clipBehavior: Clip.none, children: children);
    },
  );
}

class _Pill extends StatelessWidget {
  const _Pill({required this.text, required this.icon});

  final String text;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final accent = context.kd.accent;
    return Container(
      height: 48,
      padding: const EdgeInsets.fromLTRB(14, 0, 22, 0),
      decoration: BoxDecoration(
        color: const Color(0xE6101828),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: const Color(0x33FFFFFF)),
        boxShadow: const [
          BoxShadow(color: Color(0x40101C3C), blurRadius: 18, offset: Offset(0, 8)),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(shape: BoxShape.circle, color: accent),
            child: Icon(icon, size: 18, color: Colors.white),
          ),
          const SizedBox(width: 12),
          Text(
            text,
            style: Theme.of(context).textTheme.titleMedium!.copyWith(
              color: Colors.white,
              fontSize: 20,
              fontWeight: FontWeight.w600,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }
}
