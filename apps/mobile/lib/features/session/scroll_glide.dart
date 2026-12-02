import 'dart:async';
import 'dart:ui';

import 'package:flutter/physics.dart';

/// The glide that carries on after a flick: the finger has left, the content
/// keeps moving and slows down on its own.
///
/// The remote side never animates anything for us, so the phone plays the
/// motion and sends one small scroll step per frame. [start] takes the speed
/// of the finger in pixels per second; [onFrame] gets the distance to move in
/// each frame; [onEnd] runs once, when the glide has slowed down to
/// [stopSpeed]. [cancel] stops it without calling [onEnd].
class ScrollGlide {
  ScrollGlide({
    required this.drag,
    required this.stopSpeed,
    required this.onFrame,
    required this.onEnd,
  });

  /// Time between two frames.
  static const Duration frame = Duration(milliseconds: 16);

  /// Fraction of the speed left after one second.
  final double drag;

  /// Speed (pixels per second) below which the glide is over.
  final double stopSpeed;

  /// The distance to move in one frame; [first] is true for the first frame.
  final void Function(Offset delta, {required bool first}) onFrame;

  final VoidCallback onEnd;

  Timer? _timer;
  FrictionSimulation? _simulation;
  Offset _direction = Offset.zero;
  int _tick = 0;
  double _travelled = 0;

  bool get running => _timer != null;

  /// Starts gliding at [velocity] (pixels per second); a glide under way is
  /// replaced. A speed that is already below [stopSpeed] starts nothing.
  void start(Offset velocity) {
    cancel();
    final speed = velocity.distance;
    if (speed <= stopSpeed) return;
    _direction = velocity / speed;
    _simulation = FrictionSimulation(drag, 0, speed);
    _tick = 0;
    _travelled = 0;
    _timer = Timer.periodic(frame, (_) => _step());
  }

  void cancel() {
    _timer?.cancel();
    _timer = null;
    _simulation = null;
  }

  void _step() {
    final simulation = _simulation;
    if (simulation == null) return;
    _tick++;
    final t = _tick * frame.inMicroseconds / Duration.microsecondsPerSecond;
    final position = simulation.x(t);
    final delta = _direction * (position - _travelled);
    _travelled = position;
    final over = simulation.dx(t).abs() < stopSpeed;
    onFrame(delta, first: _tick == 1);
    if (!over) return;
    cancel();
    onEnd();
  }
}
