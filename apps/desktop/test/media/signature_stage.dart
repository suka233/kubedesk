import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'recorder.dart';

/// Recording size shared by the signature scenes: a 1120 x 700 stage drawn at
/// 10/7, which is 1600 x 1000 pixels. Close-ups are drawn again at the target
/// scale, so only the pictures of the other computer need a raster scale.
const kStageSize = Size(1120, 700);
const kStageRatio = 10 / 7;

/// The recording of a signature scene at 30 frames per second.
MediaSpec stageSpec(Duration duration, Duration posterAt, {bool touch = false}) => MediaSpec(
  size: kStageSize,
  pixelRatio: kStageRatio,
  fps: 30,
  duration: duration,
  posterAt: posterAt,
  touch: touch,
  fixedPointerSize: true,
);

/// Absolute times on the clock of a scene, which keeps a long script in step
/// with its camera.
extension SceneClock on MediaRecorder {
  /// Waits until [seconds] after the start, if that time is still to come.
  Future<void> until(double seconds) async {
    final left = Duration(microseconds: (seconds * 1000000).round()) - elapsed;
    if (left > Duration.zero) await wait(left);
  }
}

/// A target for the camera that follows [target] a little behind, so that
/// whatever it follows moves within the picture instead of staying fixed in it.
Rect? Function() lagging(Rect? Function() target, {double rate = 0.2}) {
  Rect? shown;
  return () {
    final goal = target();
    if (goal == null) return shown;
    return shown = shown == null ? goal : Rect.lerp(shown, goal, rate)!;
  };
}

/// Camera moves that start at fixed times of a scene, whatever the pointer is
/// doing then. Call [fire] from [MediaRecorder.beforeFrame].
class CameraCues {
  CameraCues(this._run);

  final MediaRecorder _run;
  final _cues = <(double, VoidCallback)>[];
  var _next = 0;

  /// Runs [cue] on the first frame at or after [seconds].
  void at(double seconds, VoidCallback cue) {
    _cues
      ..add((seconds, cue))
      ..sort((a, b) => a.$1.compareTo(b.$1));
  }

  void fire() {
    final now = _run.elapsed.inMicroseconds;
    while (_next < _cues.length && now >= _cues[_next].$1 * 1000000) {
      _cues[_next++].$2();
    }
  }
}

/// The brand backdrop and an application window that stands on it. The window
/// keeps its place and takes [window] as its size, which a script can change
/// like somebody dragging its corner.
class SignatureStage extends StatelessWidget {
  const SignatureStage({
    super.key,
    required this.window,
    required this.child,
    this.windowKey,
    this.origin = const Offset(48, 40),
    this.floating = const [],
  });

  /// The size of the window, in logical pixels.
  final ValueListenable<Size> window;

  /// The content of the window.
  final Widget child;

  /// Marks the window, to ask where it is.
  final GlobalKey? windowKey;

  /// Where the top left corner of the window is on the stage.
  final Offset origin;

  /// Things that float on the stage above the window, placed by the caller.
  final List<Widget> floating;

  static const radius = 12.0;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: [
        const StageBackdrop(),
        ValueListenableBuilder<Size>(
          valueListenable: window,
          builder: (context, size, _) => Positioned(
            left: origin.dx,
            top: origin.dy,
            width: size.width,
            height: size.height,
            child: DecoratedBox(
              key: windowKey,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                boxShadow: stageShadows(dark: dark),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(radius),
                child: MediaQuery(
                  data: MediaQuery.of(context).copyWith(size: size),
                  child: child,
                ),
              ),
            ),
          ),
        ),
        ...floating,
      ],
    );
  }
}

/// The shadow of a window or a phone standing on the stage.
List<BoxShadow> stageShadows({required bool dark}) => [
  BoxShadow(
    color: Color(dark ? 0x99050A16 : 0x66101C3C),
    blurRadius: 48,
    offset: const Offset(0, 22),
  ),
  BoxShadow(color: Color(dark ? 0x66050A16 : 0x30101C3C), blurRadius: 5),
];

/// The brand backdrop of the stage.
class StageBackdrop extends StatelessWidget {
  const StageBackdrop({super.key});

  @override
  Widget build(BuildContext context) => SizedBox.expand(
    child: CustomPaint(
      painter: _BackdropPainter(dark: Theme.of(context).brightness == Brightness.dark),
    ),
  );
}

/// The aurora of the logo as a soft wash: teal at the top left through blue to
/// violet at the bottom right, with a few blurred lights, and the deep blue of
/// the logo's plate in the dark theme.
class _BackdropPainter extends CustomPainter {
  const _BackdropPainter({required this.dark});

  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = ui.Gradient.linear(
          rect.topLeft,
          rect.bottomRight,
          dark
              ? const [Color(0xFF0A1F3D), Color(0xFF123B66), Color(0xFF241F5E)]
              : const [Color(0xFF9BE9DC), Color(0xFF9DC4F7), Color(0xFFB7A6F6)],
          const [0, 0.5, 1],
        ),
    );
    void light(double x, double y, double r, Color color) => canvas.drawCircle(
      Offset(size.width * x, size.height * y),
      size.height * r,
      Paint()
        ..color = color
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, size.height * r * 0.45),
    );
    if (dark) {
      light(0.08, 0.1, 0.42, const Color(0x5535E8C4));
      light(0.62, 0.0, 0.32, const Color(0x4465AAFF));
      light(0.96, 0.96, 0.46, const Color(0x669A7DFF));
    } else {
      light(0.06, 0.04, 0.46, const Color(0x9935E8C4));
      light(0.66, 0.02, 0.34, const Color(0x88FFFFFF));
      light(0.98, 0.98, 0.5, const Color(0x889A7DFF));
      light(0.02, 0.98, 0.3, const Color(0x6648BFF4));
    }
  }

  @override
  bool shouldRepaint(_BackdropPainter oldDelegate) => oldDelegate.dark != dark;
}
