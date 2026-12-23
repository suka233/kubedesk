import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/l10n/l10n.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:kubedesk_mobile/shell/mobile_theme.dart';
import 'package:kubedesk_mobile/shell/settings_controller.dart';

import '../../../desktop/test/media/recorder.dart';
import '../../../desktop/test/media/remote_app_demo.dart';
import '../../../desktop/test/media/signature_stage.dart';
import 'phone_app_demo.dart';

// What the scenes with a single app on a phone have in common: the phone with its keyboard, the
// finger, the Mac, the captions and the way back to the first frame. The devices look like no
// real product.

/// The stage is as large as the phone needs in its own logical pixels: the app measures how far
/// the keyboard covers its picture, which only comes out right at its real size. Everything else
/// is laid out on the stage the other scenes have, and enlarged by [kPhoneStage].
const kPhoneStageSize = Size(1520, 950);
const kPhoneStage = 1520 / 1120;
const _stageRatio = 1600 / 1520;

MediaSpec phoneStageSpec(double duration, double posterAt) => MediaSpec(
  size: kPhoneStageSize,
  pixelRatio: _stageRatio,
  fps: 30,
  duration: seconds(duration),
  posterAt: seconds(posterAt),
  touch: true,
  fixedPointerSize: true,
);

const kStageInk = Color(0xFF12214A);
const kStageAccent = Color(0xFF3B4FE0);
const kStageGreen = Color(0xFF18A874);

/// The screen of the phone, held upright, in its own logical pixels.
const kPhoneScreen = Size(380, 780);
const _bezel = 12.0;
const _keyboardHeight = 238.0;

/// The phone with its bezel.
const kPhoneBody = Size(380 + 2 * _bezel, 780 + 2 * _bezel);

double ramp(double now, double from, double to, [Curve curve = Curves.easeInOutCubic]) =>
    curve.transform(((now - from) / (to - from)).clamp(0.0, 1.0));

Duration seconds(double value) => Duration(microseconds: (value * 1000000).round());

/// What moves on the stage besides the app itself. The script changes it, and [tick] tells the
/// widgets once per frame.
class PhoneStage extends ChangeNotifier {
  PhoneStage(this.home);

  /// Where the middle of the phone is while it is held upright.
  final Offset home;

  double now = 0;

  /// How far the phone is turned (1: sideways), and where it goes for that.
  double turn = 0;
  Offset turned = Offset.zero;

  /// The app is laid out sideways.
  bool sideways = false;

  /// How far the keyboard is up, and what is on it.
  double keyboard = 0;
  String composing = '';
  List<String> candidates = const [];
  String _key = '';
  double _keyAt = -1;

  /// How dark and blurred everything but the phone is.
  double focus = 0;

  /// The status bar shows: the picture of the other computer hides it.
  bool statusBar = false;

  void press(String key) {
    _key = key.toLowerCase();
    _keyAt = now;
  }

  double pressed(String key) =>
      key == _key && now >= _keyAt ? (1 - (now - _keyAt) / 0.2).clamp(0.0, 1.0) : 0;

  void tick(double seconds) {
    now = seconds;
    notifyListeners();
  }
}

// ---------------------------------------------------------------------------------
// The phone

/// The phone on the stage, with the app in it. The app has a navigator of its own, so that its
/// pages and sheets stay on the phone.
class StagePhone extends StatelessWidget {
  const StagePhone({
    super.key,
    required this.stage,
    required this.locale,
    required this.home,
    required this.screenKey,
  });

  final PhoneStage stage;
  final Locale locale;
  final Widget home;
  final GlobalKey screenKey;

  @override
  Widget build(BuildContext context) => Positioned(
    left: 0,
    top: 0,
    width: kPhoneBody.width,
    height: kPhoneBody.height,
    child: ListenableBuilder(
      listenable: stage,
      builder: (context, child) {
        final center = Offset.lerp(stage.home, stage.turned, stage.turn)!;
        return Transform(
          transform: Matrix4.identity()
            ..translateByDouble(center.dx, center.dy, 0, 1)
            ..rotateZ(-math.pi / 2 * stage.turn)
            ..translateByDouble(-kPhoneBody.width / 2, -kPhoneBody.height / 2, 0, 1),
          child: child,
        );
      },
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (final (top, height) in const [(150.0, 54.0), (222.0, 86.0)])
            Positioned(
              right: -3,
              top: top,
              child: Container(
                width: 6,
                height: height,
                decoration: BoxDecoration(
                  color: const Color(0xFF2A2F38),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0xFF0C0E12),
              borderRadius: BorderRadius.circular(56),
              border: Border.all(color: const Color(0xFF3A3F49), width: 2),
              boxShadow: stageShadows(dark: false),
            ),
            child: Padding(
              padding: const EdgeInsets.all(_bezel),
              child: ClipRRect(
                key: screenKey,
                borderRadius: BorderRadius.circular(44),
                child: SizedBox.fromSize(size: kPhoneScreen, child: _screen(context)),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _screen(BuildContext context) {
    final base = MediaQuery.of(context);
    final theme = Theme.of(context);
    // The font of the recordings has Chinese quotation marks, as wide as a character; English
    // takes its narrow ones.
    final quotes = locale.languageCode == 'en' ? const [ui.FontFeature('pwid')] : null;
    final text = theme.textTheme;
    final app = MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: theme.copyWith(
        textTheme: text.copyWith(
          bodyMedium: text.bodyMedium!.copyWith(fontFeatures: quotes),
          bodySmall: text.bodySmall!.copyWith(fontFeatures: quotes),
        ),
      ),
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: home,
    );
    return ListenableBuilder(
      listenable: stage,
      child: app,
      builder: (context, child) {
        final sideways = stage.sideways;
        final inset = sideways
            ? const EdgeInsets.only(left: 34, bottom: 10)
            : const EdgeInsets.only(top: 34, bottom: 14);
        // The app goes dark for a moment while it changes to the other way of holding it.
        final veil = 1 - ((stage.turn - 0.5).abs() / 0.16).clamp(0.0, 1.0);
        return Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Colors.black),
            RotatedBox(
              quarterTurns: sideways ? 1 : 0,
              child: MediaQuery(
                data: base.copyWith(
                  size: sideways ? kPhoneScreen.flipped : kPhoneScreen,
                  padding: inset.copyWith(bottom: stage.keyboard > 0 ? 0 : null),
                  viewPadding: inset,
                  viewInsets: EdgeInsets.only(bottom: _keyboardHeight * stage.keyboard),
                ),
                child: child!,
              ),
            ),
            if (stage.keyboard > 0)
              Positioned(
                left: 0,
                right: 0,
                bottom: -_keyboardHeight * (1 - stage.keyboard),
                height: _keyboardHeight,
                child: StageKeyboard(stage: stage, chinese: locale.languageCode == 'zh'),
              ),
            if (veil > 0)
              IgnorePointer(
                child: ColoredBox(color: Colors.black.withValues(alpha: veil)),
              ),
            // The camera, and the status bar where the app leaves it there.
            Positioned(
              top: 11,
              left: 28,
              right: 26,
              height: 18,
              child: IgnorePointer(
                child: Stack(
                  children: [
                    Center(
                      child: Container(
                        width: 15,
                        height: 15,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: const Color(0xFF05070A),
                          border: Border.all(color: const Color(0xFF2B3240), width: 1.5),
                        ),
                      ),
                    ),
                    if (stage.statusBar) ...[
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          '10:08',
                          style: theme.textTheme.labelMedium!.copyWith(
                            color: kStageInk,
                            fontWeight: FontWeight.w600,
                            fontSize: 13.5,
                          ),
                        ),
                      ),
                      const Align(
                        alignment: Alignment.centerRight,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.signal_cellular_alt_rounded, size: 15, color: kStageInk),
                            SizedBox(width: 4),
                            Icon(Icons.battery_5_bar_rounded, size: 16, color: kStageInk),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The keyboard of the phone. A key lights up when it is typed.
class StageKeyboard extends StatelessWidget {
  const StageKeyboard({super.key, required this.stage, required this.chinese});

  final PhoneStage stage;
  final bool chinese;

  static const _rows = ['qwertyuiop', 'asdfghjkl', 'zxcvbnm'];

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: const Color(0xFFDDE3F0),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 14),
      child: Column(
        children: [
          SizedBox(height: 40, child: _suggestions(context)),
          for (final (i, row) in _rows.indexed)
            Expanded(
              child: Row(
                children: [
                  if (i == 1) const Spacer(),
                  if (i == 2) _key(context, icon: Icons.arrow_upward_rounded, flex: 3, soft: true),
                  for (final letter in row.split('')) _key(context, label: letter),
                  if (i == 2) _key(context, icon: Icons.backspace_outlined, flex: 3, soft: true),
                  if (i == 1) const Spacer(),
                ],
              ),
            ),
          Expanded(
            child: Row(
              children: [
                _key(context, label: '123', flex: 3, soft: true),
                _key(context, icon: Icons.language_rounded, flex: 3, soft: true),
                _key(context, label: ' ', shown: chinese ? '空格' : 'space', flex: 9),
                _key(
                  context,
                  icon: Icons.keyboard_return_rounded,
                  flex: 5,
                  color: kStageAccent,
                  ink: Colors.white,
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );

  Widget _suggestions(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyMedium!.copyWith(fontSize: 18, color: kStageInk);
    return Row(
      children: [
        const SizedBox(width: 10),
        if (stage.composing.isNotEmpty) ...[
          Text(stage.composing, style: style.copyWith(color: kStageAccent)),
          const SizedBox(width: 18),
        ],
        for (final (i, word) in stage.candidates.indexed) ...[
          Text(
            word,
            style: i == 0
                ? style.copyWith(fontWeight: FontWeight.w700)
                : style.copyWith(color: const Color(0xFF5A6684)),
          ),
          const SizedBox(width: 22),
        ],
      ],
    );
  }

  Widget _key(
    BuildContext context, {
    String label = '',
    String? shown,
    IconData? icon,
    int flex = 2,
    bool soft = false,
    Color? color,
    Color ink = kStageInk,
  }) {
    final glow = label.isEmpty ? 0.0 : Curves.easeOut.transform(stage.pressed(label));
    final fill = color ?? (soft ? const Color(0xFFC6CFE2) : Colors.white);
    final front = Color.lerp(ink, Colors.white, glow)!;
    return Expanded(
      flex: flex,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2.5, vertical: 3.5),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Color.lerp(fill, kStageAccent, glow),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Center(
            child: icon != null
                ? Icon(icon, size: 19, color: front)
                : Text(
                    shown ?? label,
                    style: Theme.of(context).textTheme.bodyMedium!.copyWith(
                      fontSize: label.length == 1 && shown == null ? 20 : 14,
                      height: 1.1,
                      color: front,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------
// The finger

/// The hand that uses the phone: a finger that comes, taps and goes, and sends what a real one
/// would to the app.
class StageHand {
  StageHand(this.run);

  final MediaRecorder run;
  final look = ValueNotifier<({Offset? at, double press, double ring, double shown})>((
    at: null,
    press: 0,
    ring: 1,
    shown: 0,
  ));

  Offset? _at;
  bool _down = false;
  bool _here = false;
  double _press = 0;
  double _shown = 0;
  Duration _landed = Duration.zero;

  /// Once per frame.
  void tick() {
    _press += ((_down ? 1.0 : 0.0) - _press) * 0.5;
    _shown += ((_here ? 1.0 : 0.0) - _shown) * 0.4;
    look.value = (
      at: _shown < 0.02 ? null : _at,
      press: _press,
      ring: ((run.elapsed - _landed).inMicroseconds / 420000).clamp(0.0, 1.0),
      shown: _shown,
    );
  }

  /// Comes to [target], which is asked again on the way because the page may still be moving,
  /// and taps it at [at] seconds of the scene.
  Future<void> tap(Offset Function() target, double at) async {
    final from = _here ? _at! : target() + const Offset(100, 130);
    _here = true;
    final travel = at - 0.1 - run.elapsed.inMicroseconds / 1000000;
    await run.animate(seconds(math.max(travel, 0.034)), (t) {
      _at = Offset.lerp(from, target(), Curves.easeInOutCubic.transform(t));
    });
    await run.until(at);
    _down = true;
    _landed = run.elapsed;
    final gesture = await run.tester.startGesture(target());
    await run.wait(const Duration(milliseconds: 120));
    await gesture.up();
    _down = false;
  }

  void leave() => _here = false;

  void dispose() => look.dispose();
}

class StageFinger extends StatelessWidget {
  const StageFinger({super.key, required this.hand});

  final StageHand hand;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: CustomPaint(size: Size.infinite, painter: _FingerPainter(hand)),
  );
}

class _FingerPainter extends CustomPainter {
  _FingerPainter(this.hand) : super(repaint: hand.look);

  final StageHand hand;

  @override
  void paint(Canvas canvas, Size size) {
    final (:at, :press, :ring, :shown) = hand.look.value;
    if (at == null) return;
    final radius = 21 - 3 * press;
    if (ring < 1) {
      canvas.drawCircle(
        at,
        radius + 32 * ring,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.4 * (1 - ring) + 0.5
          ..color = kStageAccent.withValues(alpha: 0.9 * (1 - ring)),
      );
    }
    canvas
      ..drawCircle(
        at + const Offset(0, 2),
        radius + 2,
        Paint()
          ..color = const Color(0xFF101828).withValues(alpha: 0.3 * shown)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
      )
      ..drawCircle(
        at,
        radius,
        Paint()..color = Colors.white.withValues(alpha: (0.42 + 0.2 * press) * shown),
      )
      ..drawCircle(
        at,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.6
          ..color = kStageAccent.withValues(alpha: (0.6 + 0.4 * press) * shown),
      );
  }

  @override
  bool shouldRepaint(_FingerPainter old) => old.hand != hand;
}

// ---------------------------------------------------------------------------------
// The Mac

/// Draws the Mac on the stage, its screen at [at] with [scale] stage pixels per point, and the
/// windows of [scene] on it except the notes when [notes] is off.
void paintStageMac(
  Canvas canvas,
  DemoMacScene scene,
  Offset at,
  double scale, {
  bool notes = true,
}) {
  final screen = at & (kMacScreen * scale);
  paintStageBezel(canvas, screen);
  canvas
    ..save()
    ..clipRRect(RRect.fromRectAndRadius(screen, const Radius.circular(4)))
    ..translate(at.dx, at.dy)
    ..scale(scale);
  paintMacBackdrop(canvas, scene);
  for (final placed in scene.windows) {
    if (placed.page != DemoPage.notes || notes) paintMacWindow(canvas, placed, scene);
  }
  canvas.restore();
}

/// The frame of a screen that stands on the stage.
void paintStageBezel(Canvas canvas, Rect screen) {
  final body = RRect.fromRectAndRadius(screen.inflate(7), const Radius.circular(11));
  canvas
    ..drawRRect(
      body.shift(const Offset(0, 10)),
      Paint()
        ..color = const Color(0x55101C3C)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18),
    )
    ..drawRRect(body, Paint()..color = const Color(0xFF12151B))
    ..drawRRect(
      body,
      Paint()
        ..style = PaintingStyle.stroke
        ..color = const Color(0x33FFFFFF),
    );
}

/// Dots that run along [path] while something is sent, [grow] of it so far.
void paintStageStream(Canvas canvas, Path path, double now, double grow, Color color) {
  if (grow <= 0) return;
  for (final metric in path.computeMetrics()) {
    final length = metric.length * grow;
    final line = metric.extractPath(0, length);
    canvas
      ..drawPath(
        line,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 9
          ..strokeCap = StrokeCap.round
          ..color = Colors.white.withValues(alpha: 0.55),
      )
      ..drawPath(
        line,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.2
          ..strokeCap = StrokeCap.round
          ..color = color.withValues(alpha: 0.35),
      );
    for (var at = (now * 60) % 20; at < length; at += 20) {
      final point = metric.getTangentForOffset(at)!.position;
      canvas.drawCircle(point, 3, Paint()..color = color);
    }
  }
}

// ---------------------------------------------------------------------------------
// Words

TextStyle stageStyle(BuildContext context, double size, Color color, FontWeight weight) =>
    Theme.of(context).textTheme.bodyMedium!.copyWith(
      fontSize: size,
      fontWeight: weight,
      color: color,
      height: 1.2,
    );

/// The name of a device on the stage, with what it is beside it.
class StageName extends StatelessWidget {
  const StageName({super.key, required this.at, required this.name, required this.role});

  final Offset at;
  final String name;
  final String role;

  @override
  Widget build(BuildContext context) => Positioned(
    left: at.dx,
    top: at.dy,
    child: Row(
      children: [
        Text(name, style: stageStyle(context, 21, kStageInk, FontWeight.w700)),
        const SizedBox(width: 9),
        DecoratedBox(
          decoration: BoxDecoration(
            color: const Color(0x8012214A),
            borderRadius: BorderRadius.circular(99),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
            child: Text(role, style: stageStyle(context, 13, Colors.white, FontWeight.w600)),
          ),
        ),
      ],
    ),
  );
}

/// How far the camera goes in on the phone.
const kPhoneZoom = 1.75;

/// The same words in Chinese and in English.
typedef StageWords = (String, String);

/// Words that are on the stage from [from] to [to] seconds, their middle at [at].
class StageLine {
  const StageLine(
    this.words,
    this.from,
    this.to, {
    required this.at,
    this.near = false,
    this.icon,
    this.closing = false,
  });

  final StageWords words;
  final double from;
  final double to;
  final Offset at;

  /// For a close-up: small on the stage, so that they come out as large as the others.
  final bool near;

  /// Set for a side note, which is smaller.
  final IconData? icon;

  /// The last line of the scene.
  final bool closing;
}

class StageLines extends StatelessWidget {
  const StageLines({super.key, required this.stage, required this.lines, required this.chinese});

  final PhoneStage stage;
  final List<StageLine> lines;
  final bool chinese;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ListenableBuilder(
      listenable: stage,
      builder: (context, _) => Stack(
        clipBehavior: Clip.none,
        children: [
          for (final line in lines)
            if (stage.now > line.from && stage.now < line.to) _line(context, line),
        ],
      ),
    ),
  );

  Widget _line(BuildContext context, StageLine line) {
    final shown =
        ramp(stage.now, line.from, line.from + 0.26, Curves.easeOutCubic) *
        (1 - ramp(stage.now, line.to - 0.2, line.to, Curves.easeIn));
    final scale = line.near ? 1 / kPhoneZoom : 1.0;
    final note = line.icon != null;
    final size = note
        ? 16.0
        : line.closing
        ? 27.0
        : 21.0;
    return Positioned(
      left: line.at.dx,
      top: line.at.dy + (1 - shown) * 10 * scale,
      child: FractionalTranslation(
        translation: const Offset(-0.5, -0.5),
        child: Transform.scale(
          scale: scale,
          child: Opacity(
            opacity: shown,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: note ? const Color(0xF2FFFFFF) : const Color(0xF212214A),
                borderRadius: BorderRadius.circular(99),
                boxShadow: const [
                  BoxShadow(color: Color(0x40101C3C), blurRadius: 18, offset: Offset(0, 8)),
                ],
              ),
              child: Padding(
                padding: note
                    ? const EdgeInsets.fromLTRB(12, 7, 16, 7)
                    : EdgeInsets.symmetric(horizontal: size * 1.15, vertical: size * 0.55),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (line.icon case final icon?) ...[
                      Icon(icon, size: 18, color: kStageAccent),
                      const SizedBox(width: 7),
                    ],
                    Text(
                      chinese ? line.words.$1 : line.words.$2,
                      softWrap: false,
                      style: stageStyle(
                        context,
                        size,
                        note ? kStageInk : Colors.white,
                        FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------
// The whole stage

/// Everything of a scene: the devices behind, the phone, the words and the finger. At the end it
/// fades to its own first frame, so that a clip that repeats has no seam.
class PhoneStageView extends StatelessWidget {
  const PhoneStageView({
    super.key,
    required this.stage,
    required this.behind,
    required this.phone,
    required this.lines,
    required this.hand,
    required this.first,
  });

  final PhoneStage stage;
  final List<Widget> behind;
  final Widget phone;
  final StageLines lines;
  final StageHand hand;
  final FirstFrame first;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      RepaintBoundary(
        key: first._key,
        child: Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.none,
          children: [
            ListenableBuilder(
              listenable: stage,
              builder: (context, child) => ImageFiltered(
                enabled: stage.focus > 0,
                imageFilter: ui.ImageFilter.blur(
                  sigmaX: 2.2 * stage.focus,
                  sigmaY: 2.2 * stage.focus,
                  tileMode: TileMode.clamp,
                ),
                child: child,
              ),
              child: Stack(
                fit: StackFit.expand,
                clipBehavior: Clip.none,
                children: [const StageBackdrop(), _enlarged(behind)],
              ),
            ),
            ListenableBuilder(
              listenable: stage,
              builder: (context, _) => ColoredBox(
                color: const Color(0xFF0B1230).withValues(alpha: 0.34 * stage.focus),
              ),
            ),
            phone,
            _enlarged([lines]),
            StageFinger(hand: hand),
          ],
        ),
      ),
      ListenableBuilder(
        listenable: Listenable.merge([stage, first]),
        builder: (context, _) => first.opacity == 0
            ? const SizedBox.shrink()
            : IgnorePointer(
                child: Opacity(
                  opacity: first.opacity,
                  child: RawImage(
                    image: first._image,
                    fit: BoxFit.fill,
                    filterQuality: FilterQuality.medium,
                  ),
                ),
              ),
      ),
    ],
  );
}

Widget _enlarged(List<Widget> children) => Positioned(
  left: 0,
  top: 0,
  width: kStageSize.width,
  height: kStageSize.height,
  child: Transform.scale(
    scale: kPhoneStage,
    alignment: Alignment.topLeft,
    child: Stack(fit: StackFit.expand, clipBehavior: Clip.none, children: children),
  ),
);

/// The first frame of a scene, kept for its end.
class FirstFrame extends ChangeNotifier {
  final _key = GlobalKey();
  ui.Image? _image;
  double opacity = 0;

  Future<void> keep(WidgetTester tester) async {
    final boundary = _key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async => _image = await boundary.toImage(pixelRatio: _stageRatio));
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }
}

/// The app on the phone, connected to the Mac at home, which has the apps of the demonstration.
/// With [occupant] another device uses the notes there, and this phone may disconnect it.
Future<PhoneAppMac> connectPhone(MediaRecorder run, {String? occupant}) async {
  final zh = run.locale.languageCode == 'zh';
  final words = zh ? DemoWords.chinese : DemoWords.english;
  Future<WorkspaceApp> app(
    int id,
    String name, {
    DemoIconKind kind = DemoIconKind.other,
    Color? tint,
    bool running = false,
  }) async => WorkspaceApp(
    id: id,
    name: name,
    iconPng: await run.tester.runAsync(() => _iconPng(kind, tint)),
    running: running,
    launchable: true,
  );
  final options = MockOptions.demo(
    platform: DevicePlatform.android,
    chinese: zh,
    elapsed: () => run.elapsed,
    fontFamily: kDemoFont,
    remoteVirtualDisplays: true,
    appView: MockAppViewOptions(
      apps: [
        await app(kNotesApp, words.notesApp, kind: DemoIconKind.notes, running: true),
        await app(2, words.browserApp, kind: DemoIconKind.browser, running: true),
        await app(3, words.calendarApp, tint: const Color(0xFFF08A6B), running: true),
        await app(4, words.galleryApp, tint: const Color(0xFF8E7CE8)),
        await app(5, words.docsApp, tint: const Color(0xFF5BA9E8)),
      ],
      windowChoices: const {},
      occupantName: occupant,
    ),
  );
  final client = MockKubeDeskClient(options: options);
  KubeDeskClient.instance = client;
  addTearDown(client.dispose);
  final starting = client.start(dataDir: '.');
  await run.tester.pump(options.stepDelay);
  await starting;
  final settings = SettingsController.instance = SettingsController(client);
  await settings.load();
  addTearDown(settings.dispose);
  await (MobilePrefs.instance = MobilePrefs()).setTouchMode(TouchMode.direct);
  skipSessionCoach();

  final desktop = DemoMacScene(words);
  final mac = PhoneAppMac(
    options: options,
    peerId: MockDemo.macBook.id,
    peerName: zh ? '书房的 Mac' : 'Study Mac',
    viewerName: zh ? MockDemo.phone.zh : MockDemo.phone.en,
    desktop: desktop,
    words: NoteWords(words),
  );
  addTearDown(() {
    mac.releaseImages();
    desktop.dispose();
  });
  await mac.selectDisplay(2);
  if (mac.appViewState.occupantParticipantId case final id?) {
    mac.room
      ..simulateDisconnectPermission(true)
      ..simulateUse(id, remoteApps: [words.notesApp]);
  }
  return mac;
}

Future<Uint8List> _iconPng(DemoIconKind kind, Color? tint) async {
  final recorder = ui.PictureRecorder();
  paintDemoIcon(Canvas(recorder), const Rect.fromLTWH(0, 0, 160, 160), kind, tint: tint);
  final image = await recorder.endRecording().toImage(160, 160);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

/// The number of the notes app on the Mac.
const kNotesApp = 1;

/// Mounts [view] as the scene.
Future<void> mountPhoneStage(MediaRecorder run, Widget view) async {
  await run.mount(
    view,
    theme: mobileTheme(KdTheme.light()),
    localizations: AppLocalizations.delegate,
    supportedLocales: AppLocalizations.supportedLocales,
  );
  await run.tester.pump(const Duration(milliseconds: 400));
}

/// Types [chunks] on the keyboard of the phone from [from] to [to] seconds: the keys of each
/// chunk, then the text the keyboard enters for them.
Future<void> typeOnPhone(
  MediaRecorder run,
  PhoneStage stage,
  List<({String keys, String text, List<String> words})> chunks,
  double from,
  double to,
) async {
  final strokes = chunks.fold(0, (sum, chunk) => sum + chunk.keys.length);
  var stroke = 0;
  for (final chunk in chunks) {
    for (var i = 0; i < chunk.keys.length; i++) {
      await run.until(from + (to - from) * stroke++ / strokes);
      stage
        ..press(chunk.keys[i])
        ..candidates = chunk.words;
      final direct = chunk.keys == chunk.text;
      stage.composing = direct ? '' : chunk.keys.substring(0, i + 1);
      if (direct) _enter(run, chunk.keys[i]);
    }
    if (chunk.keys != chunk.text) {
      await run.until(from + (to - from) * (stroke - 0.35) / strokes);
      _enter(run, chunk.text);
      stage.composing = '';
    }
  }
  stage.candidates = const [];
}

/// The keyboard gives [text] to the app, after the two characters the app keeps before it.
void _enter(MediaRecorder run, String text) => run.tester.testTextInput.updateEditingValue(
  TextEditingValue(
    text: '  $text',
    selection: TextSelection.collapsed(offset: text.length + 2),
  ),
);
