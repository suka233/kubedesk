import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart' show ScrollPhase;

import 'touch_engine.dart';

/// What the scroll stick of the toolbar does, apart from drawing itself.
///
/// The finger goes down on the stick and slides: how far it is from where it
/// touched (up to [TouchConfig.stickRadius]) is the speed of the scroll, and
/// the direction it is in is the direction of the scroll; lifting the finger
/// stops it. Close to the middle (the dead zone) nothing happens, and just past
/// it the scroll crawls at [TouchConfig.stickMinSpeed], a line or two a second,
/// so that it can be stopped on a single line; the speed then grows towards
/// [TouchConfig.stickMaxSpeed] the further the finger goes. A slide that is
/// mostly along one axis scrolls along it only, a diagonal one scrolls both ways.
///
/// The scroll is sent as pixel scrolling with phases, like that of the scroll
/// bar: a run starts when the finger leaves the dead zone and ends when it comes
/// back or lifts. The wheel acts under the pointer, so [onBegin] runs before a
/// run starts, to let the owner put the pointer at the cursor.
class ScrollStickController extends ChangeNotifier {
  ScrollStickController({
    required this.sink,
    required this.config,
    required this.enabled,
    required this.onBegin,
    required this.onEnd,
    this.onLine,
  });

  final MouseSink sink;
  final TouchConfig config;

  /// False while nothing may be sent (view only).
  final bool Function() enabled;

  /// A run is about to start: the pointer must be at the cursor.
  final VoidCallback onBegin;

  /// A run is over.
  final VoidCallback onEnd;

  /// The scroll has gone a whole line further: a light tap on the finger.
  final VoidCallback? onLine;

  /// Time between two steps of the scroll.
  static const Duration frame = Duration(milliseconds: 16);

  bool _pressed = false;
  bool _open = false;
  Offset _origin = Offset.zero;
  Offset _deflection = Offset.zero;
  double _downReach = 0;
  Timer? _timer;
  double _travelled = 0;
  int _lines = 0;
  int _sinceLine = 1 << 20;

  /// A finger is on the stick (it may be in the dead zone).
  bool get pressed => _pressed;

  /// How far the finger can go down: [TouchConfig.stickRadius] unless the stick
  /// was touched near the bottom of the screen.
  double get downReach => _downReach;

  /// A run of scrolling is open: the finger is out of the dead zone.
  bool get scrolling => _open;

  /// Where the finger touched, in the coordinates it was reported in.
  Offset get origin => _origin;

  /// How far the finger is from where it touched, held to the rim: where the knob
  /// is drawn.
  Offset get deflection => _deflection;

  /// [deflection] as if the stick had its whole radius in every direction (see
  /// [downReach]): a push to the rim is as long as [TouchConfig.stickRadius]
  /// whichever way and however near the bottom of the screen the finger is. This is
  /// what an indicator of the push shows.
  Offset get level => _level(_deflection);

  /// How hard the stick is pushed, from 0 in the dead zone to 1 at the rim.
  double get push => _push(_level(_deflection));

  /// The scroll in remote pixels per second, with the direction of
  /// [MouseSink.scroll]: positive `dy` moves the view down.
  Offset get velocity => _velocity(_level(_deflection));

  /// [d] as if the stick had its whole radius downwards as well: a stick with
  /// less room below stretches that way, so that a push down to the edge of the
  /// screen counts as much as one up by the full radius. The dead zone stays as it
  /// is, the stretch is of what is past it.
  Offset _level(Offset d) {
    if (d.dy <= config.stickDeadZone) return d;
    return Offset(d.dx, config.stickDeadZone + (d.dy - config.stickDeadZone) * _stretch);
  }

  Offset _unlevel(Offset d) {
    if (d.dy <= config.stickDeadZone) return d;
    return Offset(d.dx, config.stickDeadZone + (d.dy - config.stickDeadZone) / _stretch);
  }

  double get _stretch =>
      (config.stickRadius - config.stickDeadZone) / (_downReach - config.stickDeadZone);

  // The finger -----------------------------------------------------------------

  /// A finger touched the stick at [position]; [roomBelow] is how much of the
  /// screen is under it. Returns whether the stick took it.
  bool press(Offset position, {double roomBelow = double.infinity}) {
    if (_pressed || !enabled()) return false;
    _pressed = true;
    _origin = position;
    _deflection = Offset.zero;
    _downReach = (roomBelow - config.stickEdgeGap).clamp(
      config.stickDeadZone + 12,
      config.stickRadius,
    );
    _timer = Timer.periodic(frame, (_) => _step());
    notifyListeners();
    return true;
  }

  void move(Offset position) {
    if (!_pressed) return;
    final d = _level(position - _origin);
    final far = d.distance;
    _deflection = _unlevel(far > config.stickRadius ? d / far * config.stickRadius : d);
    notifyListeners();
  }

  /// The finger left the stick: the scroll stops where it is.
  void release() {
    if (!_pressed) return;
    _finish(ScrollPhase.ended);
  }

  /// Drops everything in progress (focus lost, view only, closing): an open run is
  /// closed as cancelled.
  void cancel() {
    if (!_pressed) return;
    _finish(ScrollPhase.cancelled);
  }

  void _finish(ScrollPhase phase) {
    _timer?.cancel();
    _timer = null;
    _pressed = false;
    _deflection = Offset.zero;
    final wasOpen = _open;
    _open = false;
    if (wasOpen) {
      sink.scroll(0, 0, phase: phase);
      onEnd();
    }
    notifyListeners();
  }

  // The scroll -------------------------------------------------------------------

  /// Between 0 and 1: how far past the dead zone [d] is, as a share of what is left
  /// of the radius.
  double _push(Offset d) {
    final dead = config.stickDeadZone;
    final room = math.max(1.0, config.stickRadius - dead);
    return ((d.distance - dead) / room).clamp(0.0, 1.0).toDouble();
  }

  Offset _velocity(Offset d) {
    if (d.distance <= config.stickDeadZone) return Offset.zero;
    // A slide that is mostly along one axis keeps to it.
    final ax = d.dx.abs();
    final ay = d.dy.abs();
    final unit = ay >= config.axisLockRatio * ax
        ? Offset(0, d.dy.sign)
        : (ax >= config.axisLockRatio * ay ? Offset(d.dx.sign, 0) : d / d.distance);
    final t = _push(d);
    final speed =
        config.stickMinSpeed +
        (config.stickMaxSpeed - config.stickMinSpeed) * math.pow(t, config.stickCurve);
    return unit * speed;
  }

  void _step() {
    if (!_pressed) return;
    final v = velocity;
    if (v == Offset.zero) {
      // Back in the dead zone: this run is over, a new one starts when it leaves.
      if (_open) {
        _open = false;
        sink.scroll(0, 0, phase: ScrollPhase.ended);
        onEnd();
      }
      return;
    }
    if (!enabled()) {
      cancel();
      return;
    }
    if (!_open) {
      onBegin();
      _open = true;
      _travelled = 0;
      _lines = 0;
      sink.scroll(0, 0, phase: ScrollPhase.began);
    }
    final seconds = frame.inMicroseconds / Duration.microsecondsPerSecond;
    final step = v * seconds;
    sink.scroll(step.dx, step.dy, phase: ScrollPhase.changed);
    _travelled += step.dx.abs() + step.dy.abs();
    final lines = (_travelled / config.lineHeight).floor();
    _sinceLine++;
    if (lines > _lines) {
      _lines = lines;
      // A fast scroll crosses lines every frame: a tap on the finger for each
      // would be a buzz, so they are spaced out.
      if (_sinceLine * frame.inMicroseconds >= config.stickTickGap.inMicroseconds) {
        _sinceLine = 0;
        onLine?.call();
      }
    }
  }

  /// One line in [direction] (a unit step on each axis it names), for a screen
  /// reader that has no finger to slide: a run of its own.
  void nudge(Offset direction) {
    if (_pressed || !enabled()) return;
    onBegin();
    final step = direction * config.lineHeight;
    sink
      ..scroll(0, 0, phase: ScrollPhase.began)
      ..scroll(step.dx, step.dy, phase: ScrollPhase.changed)
      ..scroll(0, 0, phase: ScrollPhase.ended);
    onEnd();
  }

  @override
  void dispose() {
    cancel();
    super.dispose();
  }
}
