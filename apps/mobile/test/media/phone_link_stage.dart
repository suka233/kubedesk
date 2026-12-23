import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

import '../../../desktop/test/media/camera_math.dart';
import '../../../desktop/test/media/recorder.dart';
import '../../../desktop/test/media/signature_stage.dart';

// What the scenes with a phone and the computers it controls stand on: the stage, the
// phone, the computers, the finger, the captions and the camera.

/// The stage in logical pixels, one for each pixel of the recording. The phone stands on it
/// at the size its app is laid out for.
const kLinkStage = Size(1600, 1000);

/// A clip of [seconds]. The short ones are animated pictures with a limit on their size: with
/// fewer frames each can be sharper.
MediaSpec linkSpec(double seconds, double poster, {int fps = 30}) => MediaSpec(
  size: kLinkStage,
  pixelRatio: 1,
  fps: fps,
  duration: span(seconds),
  posterAt: span(poster),
  touch: true,
  fixedPointerSize: true,
);

Duration span(double seconds) => Duration(microseconds: (seconds * 1000000).round());

/// How far [now] is from [from] to [to], eased.
double ramp(double now, double from, double to, [Curve curve = Curves.easeInOutCubic]) =>
    curve.transform(((now - from) / (to - from)).clamp(0.0, 1.0));

/// A thing in each language of the recordings.
class Words {
  const Words(this.zh, this.en);
  final String zh;
  final String en;

  String of(bool chinese) => chinese ? zh : en;
}

/// The camera of the recorder, told what to frame, which also says what it frames now, so
/// that captions can keep their place in the picture.
class StageCamera {
  StageCamera(this.run) : cues = CameraCues(run);

  final MediaRecorder run;
  final CameraCues cues;
  static final _wide = CameraPose(math.Point(kLinkStage.width / 2, kLinkStage.height / 2), 1);
  CameraPose _from = _wide;
  CameraPose _to = _wide;
  double _start = 0;
  double _length = 1;

  double get _now => run.elapsed.inMicroseconds / 1000000;

  CameraPose get _pose => _from.interpolate(_to, cameraEaseInOutCubic((_now - _start) / _length));

  /// The part of the stage in the picture.
  Rect get crop {
    final r = _pose.crop(kLinkStage.width, kLinkStage.height);
    return Rect.fromLTWH(r.left, r.top, r.width, r.height);
  }

  /// From [at] on the picture goes to the part of the stage around [center] that is [zoom]
  /// times as large, in [length] seconds.
  void moveAt(double at, Offset center, double zoom, [double length = 0.9]) => cues.at(at, () {
    _from = _pose;
    _to = CameraPose(math.Point(center.dx, center.dy), zoom).clampedTo(
      kLinkStage.width,
      kLinkStage.height,
    );
    _start = _now;
    _length = length;
    final target = Rect.fromCenter(center: center, width: 10, height: 10);
    run.camera.focusRect(() => target, zoom: zoom, duration: span(length));
  });

  void wideAt(double at, [double length = 0.9]) =>
      moveAt(at, kLinkStage.center(Offset.zero), 1, length);
}

/// Puts what is behind it out of focus while the camera is close.
class StageVeil extends StatelessWidget {
  const StageVeil({super.key, required this.clock, required this.camera});

  final Listenable clock;
  final StageCamera camera;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: clock,
    builder: (context, _) {
      final close = ((kLinkStage.width / camera.crop.width - 1) / 0.5).clamp(0.0, 1.0);
      if (close == 0) return const SizedBox.shrink();
      return ClipRect(
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 5 * close, sigmaY: 5 * close),
          child: ColoredBox(color: const Color(0xFF16244F).withValues(alpha: 0.42 * close)),
        ),
      );
    },
  );
}

/// Lays [child] out over the recorded picture rather than on the stage: the camera does not
/// move it.
class OnPicture extends StatelessWidget {
  const OnPicture({super.key, required this.clock, required this.camera, required this.child});

  final Listenable clock;
  final StageCamera camera;
  final Widget child;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ListenableBuilder(
      listenable: clock,
      child: child,
      builder: (context, child) {
        final crop = camera.crop;
        return Transform(
          transform: Matrix4.translationValues(crop.left, crop.top, 0)
            ..scaleByDouble(crop.width / kLinkStage.width, crop.width / kLinkStage.width, 1, 1),
          child: SizedBox.fromSize(size: kLinkStage, child: child),
        );
      },
    ),
  );
}

/// A line of text under the action, from one second to another.
class StageCaption {
  const StageCaption(this.from, this.to, this.words, {this.note});
  final double from;
  final double to;
  final Words words;

  /// A second, quieter line.
  final Words? note;
}

/// The captions, centred on [at] of the picture.
class StageCaptions extends StatelessWidget {
  const StageCaptions({
    super.key,
    required this.clock,
    required this.captions,
    required this.chinese,
    required this.at,
  });

  final ValueListenable<double> clock;
  final List<StageCaption> captions;
  final bool chinese;
  final Offset at;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<double>(
    valueListenable: clock,
    builder: (context, now, _) => Stack(
      clipBehavior: Clip.none,
      children: [
        for (final c in captions)
          if (now >= c.from && now < c.to)
            () {
              final enter = ramp(now, c.from, c.from + 0.3, Curves.easeOutCubic);
              final leave = ramp(now, c.to - 0.22, c.to, Curves.easeIn);
              return Positioned(
                left: at.dx - 800,
                width: 1600,
                top: at.dy - 60 + (1 - enter) * 16,
                height: 120,
                child: Opacity(
                  opacity: enter * (1 - leave),
                  child: Center(child: _pill(context, c)),
                ),
              );
            }(),
      ],
    ),
  );

  Widget _pill(BuildContext context, StageCaption c) {
    final style = Theme.of(context).textTheme.titleLarge!.copyWith(
      color: Colors.white,
      fontSize: 35,
      height: 1.25,
      fontWeight: FontWeight.w700,
    );
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 36, vertical: c.note == null ? 13 : 11),
      decoration: BoxDecoration(
        color: const Color(0xF00F1A33),
        borderRadius: BorderRadius.circular(40),
        // No soft shadow: an animated picture keeps a trace of one after it is gone.
        border: Border.all(color: const Color(0x3DFFFFFF), width: 1.5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(c.words.of(chinese), style: style),
          if (c.note case final note?) ...[
            Container(
              width: 2,
              height: 26,
              margin: const EdgeInsets.symmetric(horizontal: 20),
              color: const Color(0x4DFFFFFF),
            ),
            Text(
              note.of(chinese),
              style: style.copyWith(
                fontSize: 27,
                fontWeight: FontWeight.w500,
                color: const Color(0xFFB9C6EA),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The finger of the scene. It sends the app what a real one would, and shows itself.
class StageFinger extends ChangeNotifier {
  StageFinger(this.run);

  final MediaRecorder run;
  TestGesture? _gesture;
  Offset _at = Offset.zero;
  double _shown = 0;
  double _press = 0;
  double _landed = -10;
  bool _here = false;

  double get _now => run.elapsed.inMicroseconds / 1000000;

  /// One step of its fading and pressing; run before each frame.
  void tick() {
    _shown += ((_here ? 1 : 0) - _shown) * 0.35;
    _press += ((_gesture != null ? 1 : 0) - _press) * 0.55;
    notifyListeners();
  }

  Future<void> _slide(Offset to, double until, {Curve curve = Curves.easeInOutCubic}) async {
    final from = _at;
    final left = math.max(0.034, until - _now);
    await run.animate(span(left), (t) async {
      _at = Offset.lerp(from, to, curve.transform(t))!;
      await _gesture?.moveTo(_at, timeStamp: run.elapsed);
    });
  }

  Future<void> _down() async {
    _landed = _now;
    _gesture = await run.tester.createGesture();
    await _gesture!.down(_at, timeStamp: run.elapsed);
  }

  Future<void> _up() async {
    final gesture = _gesture;
    _gesture = null;
    await gesture?.up(timeStamp: run.elapsed);
  }

  /// Comes from [from] (or where it is) and touches [target] at [seconds].
  Future<void> tap(Offset target, double seconds, {Offset? from, double travel = 0.55}) async {
    await run.until(seconds - travel);
    if (!_here) _at = target + (from ?? const Offset(70, 90));
    _here = true;
    await _slide(target, seconds - 0.08);
    await run.until(seconds);
    await _down();
    await run.wait(const Duration(milliseconds: 100));
    await _up();
  }

  /// Drags from [from] to [to] between two seconds.
  Future<void> drag(Offset from, Offset to, double start, double end) async {
    await run.until(start - 0.25);
    if (!_here) _at = from + const Offset(0, 40);
    _here = true;
    await _slide(from, start);
    // The gesture belongs to the phone's system, so the app is not told of it.
    _landed = _now;
    _systemPress = true;
    await _slide(to, end, curve: Curves.easeInOut);
    _systemPress = false;
  }

  bool _systemPress = false;

  void leave() => _here = false;
}

class FingerPainter extends CustomPainter {
  FingerPainter(this.finger) : super(repaint: finger);

  final StageFinger finger;

  @override
  void paint(Canvas canvas, Size size) {
    final alpha = finger._shown;
    if (alpha < 0.02) return;
    final at = finger._at;
    final press = math.max(finger._press, finger._systemPress ? 1.0 : 0.0);
    final radius = 24 - 3 * press;
    final ring = ((finger._now - finger._landed) / 0.45).clamp(0.0, 1.0);
    if (ring < 1) {
      canvas.drawCircle(
        at,
        radius + 44 * Curves.easeOut.transform(ring),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5 * (1 - ring) + 0.5
          ..color = const Color(0xFF3F6BF5).withValues(alpha: 0.95 * (1 - ring)),
      );
    }
    canvas
      ..drawCircle(
        at + const Offset(0, 4),
        radius + 3,
        Paint()
          ..color = const Color(0xFF101828).withValues(alpha: 0.34 * alpha)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3),
      )
      ..drawCircle(
        at,
        radius,
        Paint()
          ..color = Color.lerp(
            const Color(0x8CFFFFFF),
            const Color(0xCC5B82FF),
            press,
          )!.withValues(alpha: (0.5 + 0.3 * press) * alpha),
      )
      ..drawCircle(
        at,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..color = Colors.white.withValues(alpha: 0.96 * alpha),
      )
      ..drawCircle(
        at,
        radius + 2,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..color = const Color(0xFF2B4FD0).withValues(alpha: 0.55 * alpha),
      );
  }

  @override
  bool shouldRepaint(FingerPainter old) => old.finger != finger;
}

/// A phone around [child]: a plain dark case with a camera in its edge.
class PhoneShell extends StatelessWidget {
  const PhoneShell({
    super.key,
    required this.screen,
    required this.bezel,
    required this.child,
  });

  final Size screen;
  final double bezel;
  final Widget child;

  bool get _lies => screen.width > screen.height;

  @override
  Widget build(BuildContext context) {
    const key = Color(0xFF2A2F38);
    Widget button(double at, double length) => Positioned(
      left: _lies ? at : screen.width + 2 * bezel - 1,
      top: _lies ? -4 : at,
      child: Container(
        width: _lies ? length : 5,
        height: _lies ? 5 : length,
        decoration: BoxDecoration(color: key, borderRadius: BorderRadius.circular(3)),
      ),
    );
    return SizedBox(
      width: screen.width + 2 * bezel,
      height: screen.height + 2 * bezel,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          button(170, 96),
          button(290, 60),
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xFF0B0D12),
                borderRadius: BorderRadius.circular(58),
                border: Border.all(color: const Color(0xFF4A505C), width: 2),
                boxShadow: stageShadows(dark: false),
              ),
            ),
          ),
          Positioned(
            left: bezel,
            top: bezel,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(58 - bezel),
              child: SizedBox.fromSize(size: screen, child: child),
            ),
          ),
          Positioned(
            left: _lies ? bezel / 2 - 4 : bezel + screen.width / 2 - 4,
            top: _lies ? bezel + screen.height / 2 - 4 : bezel / 2 - 4,
            child: Container(
              width: 9,
              height: 9,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: const Color(0xFF020306),
                border: Border.all(color: const Color(0xFF39435A), width: 1.5),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// What stands under the screen of a computer.
enum ComputerKind { laptop, monitor, rack }

/// Paints a computer whose picture is [screen] on the stage. [light] is 1 when the phone uses
/// it and 0 when it waits.
void paintComputer(
  Canvas canvas,
  ComputerKind kind,
  Rect screen,
  double seconds, {
  required void Function(Canvas canvas) picture,
  required double light,
}) {
  const bezel = 11.0;
  const glow = Color(0xFF2F5BFF);
  final frame = RRect.fromRectAndRadius(
    screen.inflate(bezel),
    Radius.circular(kind == ComputerKind.laptop ? 20 : 15),
  );
  final foot = screen.bottom + bezel;
  final cx = screen.center.dx;
  final metal = Paint()
    ..shader = ui.Gradient.linear(
      Offset(0, foot),
      Offset(0, foot + 44),
      const [Color(0xFFB9C2D3), Color(0xFFE9EDF5)],
    );

  // The ground under it.
  canvas.drawOval(
    Rect.fromCenter(center: Offset(cx, foot + 34), width: screen.width * 1.02, height: 34),
    Paint()
      ..color = const Color(0x4D1B2A55)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 16),
  );
  switch (kind) {
    case ComputerKind.laptop:
      final base = Path()
        ..moveTo(screen.left - 44, foot + 4)
        ..lineTo(screen.right + 44, foot + 4)
        ..lineTo(screen.right + 40, foot + 15)
        ..quadraticBezierTo(screen.right + 36, foot + 22, screen.right + 18, foot + 22)
        ..lineTo(screen.left - 18, foot + 22)
        ..quadraticBezierTo(screen.left - 36, foot + 22, screen.left - 40, foot + 15)
        ..close();
      canvas
        ..drawPath(base, metal)
        ..drawRRect(
          RRect.fromRectAndCorners(
            Rect.fromCenter(center: Offset(cx, foot + 7), width: 84, height: 7),
            bottomLeft: const Radius.circular(6),
            bottomRight: const Radius.circular(6),
          ),
          Paint()..color = const Color(0xFF9AA5BA),
        );
    case ComputerKind.monitor:
      canvas
        ..drawRect(Rect.fromCenter(center: Offset(cx, foot + 13), width: 66, height: 30), metal)
        ..drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(center: Offset(cx, foot + 31), width: 190, height: 10),
            const Radius.circular(5),
          ),
          Paint()..color = const Color(0xFFDDE3EE),
        );
    case ComputerKind.rack:
      final box = Rect.fromLTWH(screen.left - 2, foot + 2, screen.width + 4, 38);
      canvas.drawRRect(
        RRect.fromRectAndRadius(box, const Radius.circular(7)),
        Paint()
          ..shader = ui.Gradient.linear(box.topLeft, box.bottomLeft, const [
            Color(0xFF39425A),
            Color(0xFF1D2436),
          ]),
      );
      for (var i = 0; i < 8; i++) {
        final bay = Rect.fromLTWH(box.left + 14 + i * 32, box.top + 8, 27, 22);
        canvas
          ..drawRRect(
            RRect.fromRectAndRadius(bay, const Radius.circular(3)),
            Paint()..color = const Color(0xFF111726),
          )
          ..drawCircle(
            bay.topRight + const Offset(-5, 5),
            2,
            Paint()
              ..color =
                  const Color(
                    0xFF3DE0A2,
                  ).withValues(
                    alpha:
                        0.45 + 0.55 * (math.sin(seconds * math.pi * 2 * 1.5 + i * 2) > 0 ? 1 : 0),
                  ),
          );
      }
      for (var i = 0; i < 3; i++) {
        canvas.drawCircle(
          Offset(box.right - 26 - i * 22, box.center.dy),
          5,
          Paint()
            ..color = [
              const Color(0xFF3DE0A2),
              const Color(0xFF4DA3FF),
              const Color(0xFFF7B955),
            ][i],
        );
      }
  }

  if (light > 0) {
    canvas.drawRRect(
      frame.inflate(5),
      Paint()
        ..color = glow.withValues(alpha: 0.85 * light)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 20),
    );
  }
  canvas
    ..drawRRect(
      frame.shift(const Offset(0, 14)),
      Paint()
        ..color = const Color(0x47101C3C)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18),
    )
    ..drawRRect(frame, Paint()..color = const Color(0xFF10131A));
  if (light > 0) {
    canvas.drawRRect(
      frame.inflate(1.5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5
        ..color = glow.withValues(alpha: light),
    );
  }
  canvas
    ..save()
    ..clipRRect(RRect.fromRectAndRadius(screen, const Radius.circular(6)))
    ..translate(screen.left, screen.top)
    ..scale(screen.width / kRemote.width);
  picture(canvas);
  canvas.restore();
  if (light < 1) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(screen, const Radius.circular(6)),
      Paint()..color = const Color(0xFF141C38).withValues(alpha: 0.3 * (1 - light)),
    );
  }
}

/// The display of every computer of these scenes, in its own pixels.
const kRemote = Size(1920, 1080);

/// Paints a desktop as it is at a second of the scene.
typedef DesktopPicture = void Function(Canvas canvas, double seconds);

/// A session that shows [picture] and tells the scene what the phone sends. Like the real
/// one it stops the picture while it is in the background and has a new one most of a second
/// after it comes back; until then its last picture stays.
class PictureSession extends MockRemoteSession {
  PictureSession({
    required super.options,
    required super.sessionId,
    required super.peerId,
    required super.peerName,
    required super.viewerName,
    required super.peerPlatform,
    required this.picture,
    required this.clock,
    this.raster = 1,
  });

  final DesktopPicture picture;
  final ValueListenable<double> clock;
  final double raster;

  /// Where a click on the display landed.
  void Function(Offset at)? onClick;
  void Function(String text)? onText;

  /// When the picture moves again.
  double liveFrom = 0;

  final _pictures = StreamController<ui.Image>.broadcast();
  final _kept = <ui.Image>[];
  Offset _pointer = Offset.zero;

  bool get live =>
      !background && currentState.kind == SessionStateKind.connected && clock.value >= liveFrom;

  @override
  Stream<ui.Image>? get frames => _pictures.stream;

  @override
  ui.Image? get latestFrame {
    if (_kept.isEmpty) _render();
    return _kept.last;
  }

  @override
  Future<void> setBackground(bool background) {
    if (this.background && !background) liveFrom = clock.value + 0.8;
    return super.setBackground(background);
  }

  @override
  void sendMouseMove(double x, double y) {
    super.sendMouseMove(x, y);
    _pointer = Offset(x, y);
  }

  @override
  void sendMouseButton(MouseButton button, bool down) {
    super.sendMouseButton(button, down);
    if (down && button == MouseButton.left) onClick?.call(_pointer);
  }

  @override
  void sendText(String text) {
    super.sendText(text);
    onText?.call(text);
  }

  void _render() {
    final recorder = ui.PictureRecorder();
    // What the phone shows is a moment behind the computer.
    picture(Canvas(recorder)..scale(raster), math.max(0, clock.value - 0.1));
    final done = recorder.endRecording();
    _kept.add(
      done.toImageSync((kRemote.width * raster).round(), (kRemote.height * raster).round()),
    );
    done.dispose();
    // An image is let go only after two newer ones were shown.
    if (_kept.length > 3) _kept.removeAt(0).dispose();
  }

  /// Sends the next picture if there is one; run before each frame.
  void refresh() {
    if (!live) return;
    _render();
    _pictures.add(_kept.last);
  }

  void release() {
    for (final image in _kept) {
      image.dispose();
    }
    _kept.clear();
    unawaited(_pictures.close());
  }
}
