import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:kd_bridge/kd_bridge.dart' show MomentumPhase, ScrollPhase;

import 'scroll_glide.dart';
import 'touch_engine.dart';
import 'view_controller.dart';

/// The two ends of the scroll bar.
enum ScrollArrow { up, down }

/// The axis a drag on the scroll bar is held to.
enum _Lock { vertical, horizontal }

/// What the scroll bar at the right edge does, apart from drawing itself.
///
/// The other computer never animates a scroll for us, so the phone plays the
/// motion and sends it as pixel scrolling with phases: a drag follows the
/// finger and glides on when the finger leaves fast, a tap of an arrow moves
/// about three lines in a short smooth step, and holding an arrow scrolls on,
/// faster and faster, until it is let go. The wheel acts under the pointer, so
/// [onBegin] runs before anything is sent, to let the owner put the pointer at
/// the cursor.
class ScrollBarController extends ChangeNotifier {
  ScrollBarController({
    required this.view,
    required this.sink,
    required this.config,
    required this.enabled,
    required this.onBegin,
    required this.onEnd,
  }) {
    _glide = ScrollGlide(
      drag: config.momentumDrag,
      stopSpeed: config.momentumStopVelocity,
      onFrame: _glideFrame,
      onEnd: _glideEnd,
    );
  }

  final RemoteViewController view;
  final MouseSink sink;
  final TouchConfig config;

  /// False while nothing may be sent (view only).
  final bool Function() enabled;

  /// A scroll is about to start: the pointer must be at the cursor.
  final VoidCallback onBegin;

  /// A scroll is over.
  final VoidCallback onEnd;

  /// Time between two steps of the motion it plays.
  static const Duration frame = ScrollGlide.frame;

  late final ScrollGlide _glide;

  // Drag.
  bool _dragging = false;
  bool _begun = false;
  Offset _start = Offset.zero;
  Offset _last = Offset.zero;
  Duration _lastSample = Duration.zero;
  _Lock? _axis;
  VelocityTracker _velocity = VelocityTracker.withKind(PointerDeviceKind.touch);
  bool _gliding = false;
  bool _glideOpen = false;

  // Arrows.
  ScrollArrow? _arrow;
  Timer? _holdDelay;
  Timer? _holdTimer;
  int _holdTicks = 0;
  Timer? _chaseTimer;
  double _chasePending = 0;

  /// A finger is on the bar, or the content is still moving on its account.
  bool get active =>
      _dragging || _gliding || _arrow != null || _holdTimer != null || _chaseTimer != null;

  /// A finger is on the bar or on one of its arrows.
  bool get holdsFinger => _dragging || _arrow != null;

  /// Whether the content is gliding after a flick.
  bool get isGliding => _gliding;

  /// Whether an arrow is held down and has begun to scroll on.
  bool get isHolding => _holdTimer != null;

  // Dragging the bar ---------------------------------------------------------

  /// A finger touched the bar. [time] is the timestamp of the event; the speed
  /// of a flick is measured with it.
  void dragStart(Offset position, [Duration time = Duration.zero]) {
    if (!enabled()) return;
    _stopMotion();
    _dragging = true;
    _begun = false;
    _axis = null;
    _start = _last = position;
    _velocity = VelocityTracker.withKind(PointerDeviceKind.touch)..addPosition(time, position);
    _lastSample = time;
  }

  void dragMove(Offset position, [Duration time = Duration.zero]) {
    if (!_dragging) return;
    _velocity.addPosition(_lastSample = time, position);
    if (!_begun) {
      final total = position - _start;
      if (total.distance < config.barSlop) return;
      _axis = total.dy.abs() >= config.axisLockRatio * total.dx.abs()
          ? _Lock.vertical
          : (total.dx.abs() >= config.axisLockRatio * total.dy.abs() ? _Lock.horizontal : null);
      _begun = true;
      onBegin();
      sink.scroll(0, 0, phase: ScrollPhase.began);
      _last = _start;
    }
    _scrollBy(position - _last, phase: ScrollPhase.changed);
    _last = position;
  }

  /// The finger left the bar. A fast one lets the content glide on.
  void dragEnd([Duration time = Duration.zero]) {
    if (!_dragging) return;
    _dragging = false;
    if (!_begun) return;
    sink.scroll(0, 0, phase: ScrollPhase.ended);
    // A finger that rested before it lifted does not fling, however fast it
    // moved earlier.
    if (time - _lastSample <= config.restBeforeLift) {
      final v = _alongAxis(_velocity.getVelocity().pixelsPerSecond);
      final capped = v.distance > kMaxFlingVelocity ? v / v.distance * kMaxFlingVelocity : v;
      if (capped.distance >= config.momentumMinVelocity) {
        _gliding = true;
        _glide.start(capped);
        if (_gliding) return;
      }
    }
    onEnd();
  }

  /// The system took the finger back: no glide.
  void dragCancel() {
    if (!_dragging) return;
    _dragging = false;
    if (_begun) sink.scroll(0, 0, phase: ScrollPhase.cancelled);
    onEnd();
  }

  Offset _alongAxis(Offset d) => switch (_axis) {
    _Lock.vertical => Offset(0, d.dy),
    _Lock.horizontal => Offset(d.dx, 0),
    null => d,
  };

  /// Remote pixels for [d] pixels of the finger. A bar moves the view the way
  /// the finger goes, as a scroll bar does (the opposite of dragging the
  /// content), faster than the picture on the screen moves.
  Offset _toScroll(Offset d) => _alongAxis(d) * (config.barGain / view.scale);

  void _scrollBy(Offset d, {required ScrollPhase phase}) {
    final s = _toScroll(d);
    if (s == Offset.zero) return;
    sink.scroll(s.dx, s.dy, phase: phase);
  }

  void _glideFrame(Offset delta, {required bool first}) {
    _glideOpen = true;
    final s = _toScroll(delta);
    sink.scroll(s.dx, s.dy, momentum: first ? MomentumPhase.began : MomentumPhase.continued);
  }

  void _glideEnd() {
    final wasGliding = _gliding;
    _gliding = false;
    if (_glideOpen) {
      _glideOpen = false;
      sink.scroll(0, 0, momentum: MomentumPhase.ended);
    }
    if (wasGliding) onEnd();
  }

  /// Brings a glide or the motion of a tap to an end before something else
  /// scrolls.
  void settle() => _stopMotion();

  /// Stops a glide that is running and tells the other side. Returns whether
  /// there was one: the touch that stopped it is no click.
  bool stopGlide() {
    if (!_gliding) return false;
    _glide.cancel();
    _glideEnd();
    return true;
  }

  // The arrows ---------------------------------------------------------------

  /// A finger went down on an arrow. Lifting it soon scrolls a few lines;
  /// keeping it there for [TouchConfig.barHoldDelay] scrolls on until it lifts.
  void arrowDown(ScrollArrow arrow) {
    if (!enabled() || _arrow != null) return;
    stopGlide();
    _arrow = arrow;
    _holdDelay = Timer(config.barHoldDelay, _startHold);
  }

  /// The finger left the arrow.
  void arrowUp() {
    final arrow = _arrow;
    if (arrow == null) return;
    _arrow = null;
    if (_holdTimer != null) {
      _endHold();
    } else {
      _holdDelay?.cancel();
      _holdDelay = null;
      tap(arrow);
    }
  }

  /// The system took the finger back from the arrow.
  void arrowCancel() {
    if (_arrow == null) return;
    _arrow = null;
    _holdDelay?.cancel();
    _holdDelay = null;
    if (_holdTimer != null) _endHold(cancelled: true);
  }

  /// Scrolls [TouchConfig.barLines] lines up or down in a short smooth step.
  /// Taps that come while one is under way add to it.
  void tap(ScrollArrow arrow) {
    if (!enabled()) return;
    stopGlide();
    _chasePending += (arrow == ScrollArrow.down ? 1 : -1) * config.barLines * config.lineHeight;
    if (_chaseTimer != null) return;
    onBegin();
    sink.scroll(0, 0, phase: ScrollPhase.began);
    _chaseTimer = Timer.periodic(frame, (_) => _chaseStep());
    notifyListeners();
  }

  /// Each step covers a share of what is left, so the motion eases out.
  void _chaseStep() {
    final rest = _chasePending;
    final step = rest.abs() <= 1 ? rest : rest * config.barChase;
    _chasePending -= step;
    if (step != 0) sink.scroll(0, step, phase: ScrollPhase.changed);
    if (_chasePending.abs() >= 0.5) return;
    _chaseTimer?.cancel();
    _chaseTimer = null;
    final left = _chasePending;
    _chasePending = 0;
    if (left != 0) sink.scroll(0, left, phase: ScrollPhase.changed);
    sink.scroll(0, 0, phase: ScrollPhase.ended);
    onEnd();
    notifyListeners();
  }

  void _startHold() {
    final arrow = _arrow;
    _holdDelay = null;
    if (arrow == null) return;
    _stopMotion();
    onBegin();
    sink.scroll(0, 0, phase: ScrollPhase.began);
    _holdTicks = 0;
    _holdTimer = Timer.periodic(frame, (_) => _holdStep(arrow));
    notifyListeners();
  }

  /// The speed grows from [TouchConfig.barHoldSpeed] to
  /// [TouchConfig.barHoldMax] over [TouchConfig.barHoldRamp], slowly at first.
  void _holdStep(ScrollArrow arrow) {
    _holdTicks++;
    final t = (_holdTicks * frame.inMicroseconds / config.barHoldRamp.inMicroseconds).clamp(
      0.0,
      1.0,
    );
    final speed = config.barHoldSpeed + (config.barHoldMax - config.barHoldSpeed) * t * t;
    final dy =
        (arrow == ScrollArrow.down ? 1 : -1) *
        speed *
        frame.inMicroseconds /
        Duration.microsecondsPerSecond;
    sink.scroll(0, dy, phase: ScrollPhase.changed);
  }

  void _endHold({bool cancelled = false}) {
    _holdTimer?.cancel();
    _holdTimer = null;
    sink.scroll(0, 0, phase: cancelled ? ScrollPhase.cancelled : ScrollPhase.ended);
    onEnd();
    notifyListeners();
  }

  // Everything ---------------------------------------------------------------

  /// Stops a glide or a tap's motion before something else starts; what was
  /// open is closed properly.
  void _stopMotion() {
    stopGlide();
    if (_chaseTimer != null) {
      _chaseTimer!.cancel();
      _chaseTimer = null;
      final left = _chasePending;
      _chasePending = 0;
      if (left != 0) sink.scroll(0, left, phase: ScrollPhase.changed);
      sink.scroll(0, 0, phase: ScrollPhase.ended);
    }
  }

  /// Drops everything in progress (focus lost, view only, closing): what was
  /// open is closed as cancelled and nothing glides on.
  void cancel() {
    final wasActive = active;
    if (_dragging) {
      _dragging = false;
      if (_begun) sink.scroll(0, 0, phase: ScrollPhase.cancelled);
    }
    _arrow = null;
    _holdDelay?.cancel();
    _holdDelay = null;
    if (_holdTimer != null) {
      _holdTimer!.cancel();
      _holdTimer = null;
      sink.scroll(0, 0, phase: ScrollPhase.cancelled);
    }
    if (_chaseTimer != null) {
      _chaseTimer!.cancel();
      _chaseTimer = null;
      _chasePending = 0;
      sink.scroll(0, 0, phase: ScrollPhase.cancelled);
    }
    if (_gliding) {
      _glide.cancel();
      _gliding = false;
      if (_glideOpen) {
        _glideOpen = false;
        sink.scroll(0, 0, momentum: MomentumPhase.ended);
      }
    }
    if (wasActive) onEnd();
  }

  @override
  void dispose() {
    cancel();
    super.dispose();
  }
}
