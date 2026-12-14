import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/animation.dart' show Curves;
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:kd_bridge/kd_bridge.dart'
    show MomentumPhase, MouseButton, RemoteSession, ScrollPhase;

import '../../shell/mobile_prefs.dart' show TouchMode;
import 'scroll_bar_controller.dart';
import 'scroll_stick_controller.dart';
import 'view_controller.dart';

/// Where the engine sends mouse input. Positions are remote display pixels.
abstract interface class MouseSink {
  void moveTo(Offset remote);
  void button(MouseButton button, bool down);

  /// Wheel movement in remote pixels; positive `dy` scrolls the content up
  /// (the view moves down), like `RemoteSession.sendMouseWheel`.
  void wheel(double dx, double dy);

  /// Pixel scrolling of the scroll bar, with the same direction as [wheel].
  /// While the finger is down [phase] says how the gesture goes (a start and an
  /// end carry no distance); after it lifted the glide is sent frame by frame
  /// with [momentum] instead.
  void scroll(double dx, double dy, {ScrollPhase? phase, MomentumPhase? momentum});
}

/// A [MouseSink] that forwards to a session.
class SessionMouseSink implements MouseSink {
  const SessionMouseSink(this.session);

  final RemoteSession session;

  @override
  void moveTo(Offset remote) => session.sendMouseMove(remote.dx, remote.dy);

  @override
  void button(MouseButton button, bool down) => session.sendMouseButton(button, down);

  @override
  void wheel(double dx, double dy) => session.sendMouseWheel(dx, dy);

  @override
  void scroll(double dx, double dy, {ScrollPhase? phase, MomentumPhase? momentum}) =>
      session.sendScroll(dx, dy, phase: phase, momentum: momentum);
}

/// A [MouseSink] that exchanges the left and right buttons while [swapped]
/// says so. A release goes to the button that was pressed, so switching in the
/// middle of a press cannot leave one stuck.
class SwappingMouseSink implements MouseSink {
  SwappingMouseSink(this.inner, this.swapped);

  final MouseSink inner;
  final bool Function() swapped;
  final Map<MouseButton, MouseButton> _pressed = {};

  @override
  void moveTo(Offset remote) => inner.moveTo(remote);

  @override
  void button(MouseButton button, bool down) {
    if (down) {
      final sent = swapped()
          ? switch (button) {
              MouseButton.left => MouseButton.right,
              MouseButton.right => MouseButton.left,
              _ => button,
            }
          : button;
      _pressed[button] = sent;
      inner.button(sent, true);
    } else {
      inner.button(_pressed.remove(button) ?? button, false);
    }
  }

  @override
  void wheel(double dx, double dy) => inner.wheel(dx, dy);

  @override
  void scroll(double dx, double dy, {ScrollPhase? phase, MomentumPhase? momentum}) =>
      inner.scroll(dx, dy, phase: phase, momentum: momentum);
}

/// Moments at which a short vibration is appropriate.
enum TouchHaptic {
  /// The long press that brings up the magnifier (in direct mode it is the
  /// right click itself).
  longPress,
  rightClick,

  /// Direct mode: a tap clicked, and the second of two quick taps double clicked.
  tap,
  doubleTap,

  /// The scroll stick has gone a whole line further.
  scrollLine,
}

/// What a [TouchEcho] says happened.
enum TouchEchoKind { tap, doubleTap, longPress, rightClick }

/// A click of the direct mode, for the phone to show where it landed. [at] is a
/// place in view space; [id] tells one echo from the next.
@immutable
class TouchEcho {
  const TouchEcho(this.id, this.kind, this.at);

  final int id;
  final TouchEchoKind kind;
  final Offset at;
}

/// What the magnifier of a long press is doing.
enum MagnifierStage {
  /// The finger has not moved yet: lifting it right clicks.
  armed,

  /// The finger moved: the left button is held, the cursor drags with it and
  /// lifting lets go.
  dragging,
}

/// Thresholds and gains of the touch engine. The defaults are tuned for a
/// phone; tests pass plain numbers to keep the arithmetic readable.
@immutable
class TouchConfig {
  const TouchConfig({
    this.slop = 8,
    this.longPress = const Duration(milliseconds: 350),
    this.tapTimeout = const Duration(milliseconds: 500),
    this.gain = 1.4,
    this.acceleration = 0.6,
    this.accelerationRange = 14,
    this.scrollGain = 1,
    this.edgeBand = 40,
    this.edgeSpeed = 600,
    this.cursorMargin = 4,
    this.followQuiet = const Duration(seconds: 1),
    this.followTime = const Duration(milliseconds: 280),
    this.axisLockRatio = 2,
    this.barSlop = 3,
    this.barGain = 2,
    this.barLines = 3,
    this.lineHeight = 40,
    this.barChase = 0.28,
    this.barHoldDelay = const Duration(milliseconds: 400),
    this.barHoldSpeed = 480,
    this.barHoldMax = 3600,
    this.barHoldRamp = const Duration(milliseconds: 2400),
    this.momentumMinVelocity = 200,
    this.momentumDrag = 0.1,
    this.momentumStopVelocity = 30,
    this.restBeforeLift = const Duration(milliseconds: 60),
    this.doubleTapWindow = const Duration(milliseconds: 400),
    this.doubleTapSlop = 24,
    this.stickRadius = 44,
    this.stickDeadZone = 8,
    this.stickMinSpeed = 100,
    this.stickMaxSpeed = 3000,
    this.stickCurve = 2.5,
    this.stickTickGap = const Duration(milliseconds: 80),
    this.stickEdgeGap = 6,
  });

  /// Finger travel (logical pixels) that turns a touch into a movement: a touch
  /// that stays within it is a tap, or a long press.
  final double slop;

  /// A touch that lasts this long without moving is a long press (touchpad
  /// mode).
  final Duration longPress;

  /// Direct mode: a touch that lasts this long without moving is a long press.
  /// Two fingers that stay down longer than this are no tap.
  final Duration tapTimeout;

  /// Cursor travel on screen per unit of finger travel (touchpad mode).
  final double gain;

  /// Extra gain for fast strokes: a stroke of [accelerationRange] pixels per
  /// frame or more is multiplied by `1 + acceleration`.
  final double acceleration;
  final double accelerationRange;

  /// Direct mode: content travel per unit of finger travel when two fingers
  /// scroll.
  final double scrollGain;

  /// A zoomed-in picture moves on by itself while the cursor is this close
  /// (logical pixels) to the edge of the view, at up to [edgeSpeed] (pixels per
  /// second) right at the edge.
  final double edgeBand;
  final double edgeSpeed;

  /// How far (logical pixels) from the edge of the view the cursor is kept
  /// when something pushes it out of sight.
  final double cursorMargin;

  /// The other computer moved its own pointer: the cursor goes there once the
  /// phone has seen no operation for [followQuiet], and takes [followTime] to
  /// get there.
  final Duration followQuiet;
  final Duration followTime;

  /// A drag on the scroll bar that starts this many times more along one axis
  /// than along the other scrolls along that axis only.
  final double axisLockRatio;

  /// Finger travel on the scroll bar before it starts to scroll.
  final double barSlop;

  /// Remote pixels scrolled per pixel of the finger on the bar, as a multiple
  /// of what it would take for the picture to follow the finger.
  final double barGain;

  /// A tap of an arrow scrolls [barLines] lines of [lineHeight] remote pixels.
  final int barLines;
  final double lineHeight;

  /// The share of the distance left that each step of that scroll covers.
  final double barChase;

  /// An arrow held this long scrolls on, from [barHoldSpeed] up to
  /// [barHoldMax] (remote pixels per second) over [barHoldRamp].
  final Duration barHoldDelay;
  final double barHoldSpeed;
  final double barHoldMax;
  final Duration barHoldRamp;

  /// The finger must leave the bar at this speed (pixels per second) for the
  /// content to glide on.
  final double momentumMinVelocity;

  /// Fraction of the glide's speed left after one second, and the speed under
  /// which it stops.
  final double momentumDrag;
  final double momentumStopVelocity;

  /// A finger that stays still this long before it lifts does not flick.
  final Duration restBeforeLift;

  /// Direct mode: a tap that follows another one within [doubleTapWindow] and
  /// [doubleTapSlop] logical pixels of it is shown as a double click.
  final Duration doubleTapWindow;
  final double doubleTapSlop;

  /// The scroll stick: the finger can go [stickRadius] logical pixels from where it
  /// touched, nothing happens within [stickDeadZone] of that place, and just past
  /// it the scroll goes at [stickMinSpeed] (remote pixels per second), growing to
  /// [stickMaxSpeed] at the rim as the share of the way to it raised to
  /// [stickCurve]. A tap on the finger for a line scrolled comes at most once in
  /// [stickTickGap].
  final double stickRadius;
  final double stickDeadZone;
  final double stickMinSpeed;
  final double stickMaxSpeed;
  final double stickCurve;
  final Duration stickTickGap;

  /// A stick held near the bottom of the screen has less room to go down: its
  /// downward reach is what is left of the screen less [stickEdgeGap], and the
  /// speed grows over that, so that the rim is as easy to reach there.
  final double stickEdgeGap;
}

enum _Phase {
  idle,

  /// One finger down, nothing decided yet.
  pendingOne,

  /// Touchpad: one finger moves the cursor.
  moving,

  /// Direct: one finger moves the picture.
  panning,

  /// Touchpad: a long press brought up the magnifier. Lifting the finger right
  /// clicks; sliding it holds the left button and drags.
  longPress,

  /// Two fingers down, nothing decided yet.
  pendingTwo,

  /// Direct: two fingers scroll the other computer.
  scrolling,

  /// Two fingers move and zoom the picture.
  zooming,

  /// The gesture is over for the engine; wait until every finger is up.
  ignored,
}

/// Turns finger events into mouse input and view changes.
///
/// Touchpad mode (the default; the cursor moves relatively, like on a laptop
/// touchpad):
///  * one finger moves the cursor, faster the faster the stroke goes, and
///    never further than the other computer's screen;
///  * a tap is a left click at the cursor, two quick taps a double click;
///  * a long press brings up the magnifier. Lifting without having moved is a
///    right click; sliding holds the left button from that moment, the cursor
///    drags with the finger and lifting lets go;
///  * two fingers move the picture anywhere (a quarter of it stays on screen)
///    and zoom it, and a tap with two fingers fits it to the screen again;
///  * scrolling is done with the bar at the right edge (see
///    [ScrollBarController]).
///
/// The cursor is the engine's own: it is where the finger put it, at once, and
/// drawn by the phone. A report of the other computer moving its pointer by
/// itself is followed only when the phone has been left alone for a while.
///
/// Direct mode (the cursor goes where the finger is): a tap is a left click
/// there, a long press is a right click, one finger sliding moves the picture,
/// two fingers tapping are a right click and two fingers sliding scroll the
/// other computer (a zoomed-in picture moves first), or pinch to zoom. Each
/// click is shown at the finger as a [TouchEcho]. The scroll bar at the right
/// edge works as in the touchpad mode.
///
/// While a zoomed-in picture is steered by the touchpad cursor it moves on by
/// itself when the cursor comes near the edge of the view, up to the edge of
/// the picture. A pinch never produces a click, and a click needs the finger to
/// stay within [TouchConfig.slop].
class TouchEngine extends ChangeNotifier {
  TouchEngine({
    required this.view,
    required this.sink,
    TouchMode mode = TouchMode.touchpad,
    this.config = const TouchConfig(),
    this.speed = 1,
    this.naturalScroll = true,
    this.onHaptic,
    Offset? initialCursor,
  }) : _mode = mode, // ignore: prefer_initializing_formals
       _cursor = initialCursor,
       _inSync = initialCursor != null {
    _edge = Ticker(_edgeTick);
    _follow = Ticker(_followTick);
    scrollBar = ScrollBarController(
      view: view,
      sink: sink,
      config: config,
      // The stick and the bar do not scroll at the same time: whichever has a
      // finger on it first has the wheel.
      enabled: () => !viewOnly && !scrollStick.pressed,
      onBegin: _beginScroll,
      onEnd: _noteOperation,
    );
    scrollStick = ScrollStickController(
      sink: sink,
      config: config,
      enabled: () => !viewOnly && !scrollBar.holdsFinger,
      onBegin: () {
        // What the bar was still gliding or easing through is over.
        scrollBar.settle();
        _beginScroll();
      },
      onEnd: _noteOperation,
      onLine: () => onHaptic?.call(TouchHaptic.scrollLine),
    );
  }

  final RemoteViewController view;
  final MouseSink sink;
  final TouchConfig config;
  final void Function(TouchHaptic haptic)? onHaptic;

  /// The scroll bar at the right edge of the picture; it scrolls where the
  /// cursor is.
  late final ScrollBarController scrollBar;

  /// The scroll stick of the toolbar: a finger held on it and slid scrolls the
  /// window under the cursor, faster the further it goes.
  late final ScrollStickController scrollStick;

  /// The last click of the direct mode, for the phone to show at the finger.
  final ValueNotifier<TouchEcho?> echo = ValueNotifier(null);
  int _echoes = 0;

  /// Where the last tap was, until the time for a double click is over.
  Offset? _lastTap;
  Timer? _lastTapTimer;

  TouchMode _mode;

  /// Multiplier on cursor travel in touchpad mode (the user's setting).
  double speed;

  /// Direct mode: content follows the fingers when two of them scroll.
  bool naturalScroll;

  /// No mouse input is sent: one finger (or two) moves the zoomed picture
  /// instead and a pinch still zooms.
  bool viewOnly = false;

  /// Where the cursor is (remote pixels); null until the other side or a
  /// finger says.
  Offset? _cursor;

  bool _independentPointer = false;

  /// The other computer's pointer is at [_cursor]: the last move was sent or
  /// reported and nothing has pulled the cursor away since.
  bool _inSync;

  /// A finger moved the cursor: from now on the other side's own movements are
  /// the only reports that count.
  bool _placed = false;

  /// A finger put the cursor somewhere since the other computer last said that
  /// its pointer is hidden.
  bool _woken = false;

  _Phase _phase = _Phase.idle;
  final Map<int, Offset> _pos = {};
  final Map<int, Offset> _start = {};
  int? _primary;
  Timer? _timer;
  bool _tapEligible = false;
  bool _leftHeld = false;
  Offset _lastCentroid = Offset.zero;
  Offset _startCentroid = Offset.zero;
  double _startDistance = 1;
  double _startZoom = 1;
  Duration _lastMoveTime = Duration.zero;
  bool _disposed = false;

  /// The touch that stopped a glide of the scroll bar: it only stops the
  /// content, it is no click.
  bool _stoppedGlide = false;

  // Magnifier state: the stage of the long press.
  MagnifierStage? _stage;

  // Edge following: runs while a cursor steered by a finger is near the edge.
  late final Ticker _edge;
  Duration _edgeLast = Duration.zero;

  // Following the other computer's pointer. [_target] is where it moved to.
  // The cursor goes there once no operation has been seen for a while.
  late final Ticker _follow;
  Offset? _target;
  Offset _followFrom = Offset.zero;
  Duration? _followStart;
  bool _quiet = true;
  Timer? _quietTimer;

  /// The cursor is this phone's own pointer, not the other computer's: somebody
  /// else holds the mouse, so what the finger does is shown to the others as a
  /// pointer and the real cursor goes where its holder takes it. Nothing the
  /// other computer reports about its pointer moves the cursor then.
  bool get independentPointer => _independentPointer;

  set independentPointer(bool value) {
    if (value == _independentPointer) return;
    _independentPointer = value;
    // What the other side did while the cursor was not following is not caught up.
    if (value) _dropFollow();
    notifyListeners();
  }

  TouchMode get mode => _mode;

  set mode(TouchMode value) {
    if (value == _mode) return;
    cancelAll();
    _mode = value;
  }

  /// Whether the cursor goes to where the finger touches, instead of moving
  /// relatively.
  bool get _pointerFollowsFinger => _mode == TouchMode.direct;

  /// Where the engine believes the cursor is (remote pixels). The middle of the
  /// display until the other side or a finger says otherwise. It stays on the
  /// display when that gets smaller.
  Offset get cursor {
    final c = _cursor ?? _centre;
    if (!view.hasPicture) return c;
    return Offset(
      c.dx.clamp(0, math.max(0, view.remote.width - 1)).toDouble(),
      c.dy.clamp(0, math.max(0, view.remote.height - 1)).toDouble(),
    );
  }

  Offset get _centre => Offset(view.remote.width / 2, view.remote.height / 2);

  /// Whether any finger is down.
  bool get isTouching => _pos.isNotEmpty;

  /// Whether the left button is held by the engine.
  bool get isDragging => _leftHeld;

  /// Whether the cursor is on its way to where the other computer moved its
  /// pointer.
  bool get isFollowing => _follow.isActive;

  /// Whether the cursor is drawn although the other computer says its pointer is
  /// hidden (it hides it while somebody types): the phone's cursor is the one the
  /// finger moves, and where it is matters as soon as the finger has put it
  /// somewhere.
  bool get shownDespiteHidden => _woken;

  /// The other computer reports that its pointer is hidden: the cursor goes
  /// with it until a finger moves it again.
  void remoteCursorHidden() {
    if (!_woken) return;
    _woken = false;
    notifyListeners();
  }

  /// The magnifier of a long press, or null when there is none. [finger] and
  /// [pointer] are places in view space: the finger, and the cursor.
  ({MagnifierStage stage, Offset finger, Offset pointer})? get magnifier {
    final stage = _stage;
    final finger = _pos[_primary];
    if (stage == null || finger == null) return null;
    return (stage: stage, finger: finger, pointer: view.toView(cursor));
  }

  // The other side ---------------------------------------------------------

  /// Puts the cursor at [remote] (the middle of the display without it) without
  /// sending anything, for a new picture: another display or window. A position
  /// is where the other computer's pointer is, so the cursor is in step with it.
  void resetCursor([Offset? remote]) {
    _dropFollow();
    _cursor = remote;
    _inSync = remote != null;
    _placed = false;
    notifyListeners();
  }

  /// Takes a pointer position reported by the other computer. [external] says
  /// that somebody else moved it (the cursor is wherever a finger last put it
  /// otherwise: the report only echoes that).
  ///
  /// Until a finger has moved the cursor the report is taken at once. After
  /// that only an external move counts, and the cursor goes there smoothly once
  /// the phone has been left alone for [TouchConfig.followQuiet]; whatever the
  /// user does before that wins.
  void syncCursor(Offset remote, {bool external = false}) {
    if (_independentPointer) return;
    if (!_placed) {
      if (_cursor == remote) return;
      _cursor = remote;
      _inSync = true;
      notifyListeners();
      return;
    }
    if (!external) return;
    if (_target == null && (_cursor == remote || (cursor - remote).distance < 0.5)) return;
    _target = remote;
    _inSync = false;
    if (_quiet && !isTouching && !scrollBar.active && !scrollStick.pressed) _startFollow();
  }

  /// Something is being done on the phone: the other side's moves wait for a
  /// quiet moment, and whatever moves the cursor or needs the other computer's
  /// pointer where it is (a click, a scroll) puts that pointer at the cursor,
  /// which drops what the other side did.
  void _noteOperation() {
    if (_disposed) return;
    // A glide under way stops where it is; the goal stays, and the glide goes on
    // after the quiet moment unless the phone put the pointer somewhere else.
    if (_follow.isActive) _follow.stop();
    _quiet = false;
    _quietTimer?.cancel();
    _quietTimer = Timer(config.followQuiet, _onQuiet);
  }

  void _onQuiet() {
    if (isTouching || scrollBar.active || scrollStick.pressed) {
      _quietTimer = Timer(config.followQuiet, _onQuiet);
      return;
    }
    _quiet = true;
    _quietTimer = null;
    if (_target != null) _startFollow();
  }

  void _startFollow() {
    if (_disposed || _target == null) return;
    _followFrom = cursor;
    _followStart = null;
    if (!_follow.isActive) _follow.start();
  }

  /// Gives up on the other side's move: the cursor stays where it is, and the
  /// other computer's pointer is put there when it matters.
  void _dropFollow() {
    if (_follow.isActive) _follow.stop();
    if (_target != null) {
      _target = null;
      _inSync = false;
    }
  }

  void _followTick(Duration elapsed) {
    final target = _target;
    if (target == null) {
      _follow.stop();
      return;
    }
    final start = _followStart ??= elapsed;
    final t = config.followTime.inMicroseconds == 0
        ? 1.0
        : ((elapsed - start).inMicroseconds / config.followTime.inMicroseconds).clamp(0.0, 1.0);
    final eased = Curves.easeOutCubic.transform(t);
    _cursor = Offset.lerp(_followFrom, target, eased)!;
    // The picture goes along when it is the part of it that is out of sight.
    view.ensureVisible(_cursor!, margin: config.cursorMargin);
    if (t >= 1) {
      _cursor = target;
      _target = null;
      _inSync = true;
      _follow.stop();
    }
    notifyListeners();
  }

  /// Puts the other computer's pointer at the cursor when it is not there (a
  /// click, a scroll or a held button acts where it is).
  void _ensureRemoteAtCursor() {
    if (_inSync) return;
    _moveTo(cursor, force: true);
  }

  // Pointer input ----------------------------------------------------------

  /// [time] is the timestamp of the event; the speed of a stroke is measured
  /// with it.
  void pointerDown(int id, Offset position, [Duration time = Duration.zero]) {
    _noteOperation();
    // The phone's own pointer shows its name while a finger is on the screen.
    if (_independentPointer) notifyListeners();
    if (_pos.isEmpty) _stoppedGlide = scrollBar.stopGlide();
    _pos[id] = position;
    _start[id] = position;
    if (_phase == _Phase.ignored || _phase == _Phase.longPress) return;
    switch (_pos.length) {
      case 1:
        _primary = id;
        _phase = _Phase.pendingOne;
        _lastMoveTime = time;
        _timer?.cancel();
        _timer = Timer(
          _mode == TouchMode.touchpad ? config.longPress : config.tapTimeout,
          _onLongPress,
        );
      case 2:
        if (_holdsOneFinger) return;
        // A finger that joins one that moves the picture is the start of a pinch,
        // not of a tap.
        final wasPanning = _phase == _Phase.panning;
        _timer?.cancel();
        _phase = _Phase.pendingTwo;
        _tapEligible = !wasPanning;
        final (a, b) = _firstTwo();
        for (final id in _pos.keys) {
          _start[id] = _pos[id]!;
        }
        _startCentroid = _lastCentroid = (a + b) / 2;
        _startDistance = math.max(1, (a - b).distance);
        _startZoom = view.zoom;
        _timer = Timer(config.tapTimeout, () => _tapEligible = false);
      default:
        _abandon();
    }
  }

  /// A gesture of one finger is under way that a second finger does not join: a
  /// cursor that is being moved (a second finger only touches by accident then).
  bool get _holdsOneFinger => _phase == _Phase.moving && !viewOnly;

  void pointerMove(int id, Offset position, [Duration time = Duration.zero]) {
    final old = _pos[id];
    if (old == null) return;
    _noteOperation();
    _pos[id] = position;
    switch (_phase) {
      case _Phase.pendingOne:
        if ((position - _start[id]!).distance <= config.slop) return;
        _timer?.cancel();
        if (_mode == TouchMode.touchpad || viewOnly) {
          _phase = _Phase.moving;
          _lastMoveTime = time;
          _relative(position - _start[id]!);
        } else {
          // The picture goes with the finger from where it touched, anywhere
          // the touchpad mode lets two fingers put it.
          _phase = _Phase.panning;
          view.panBy(position - _start[id]!, free: true);
        }
      case _Phase.moving:
        if (id != _primary) return;
        _relative(position - old, _stroke(time));
        _lastMoveTime = time;
      case _Phase.longPress:
        if (id != _primary) return;
        if (_stage == MagnifierStage.armed) {
          // The left button goes down as the finger starts to move, not before.
          if ((position - _start[id]!).distance <= config.slop) return;
          _stage = MagnifierStage.dragging;
          _lastMoveTime = time;
          _ensureRemoteAtCursor();
          _pressLeft();
          _relative(position - _start[id]!);
        } else {
          _relative(position - old, _stroke(time));
          _lastMoveTime = time;
        }
        notifyListeners();
      case _Phase.panning:
        if (id != _primary) return;
        view.panBy(position - old, free: true);
      case _Phase.pendingTwo:
        _classifyTwo();
      case _Phase.scrolling:
        _scroll();
      case _Phase.zooming:
        _zoom();
      case _Phase.idle || _Phase.ignored:
        break;
    }
  }

  /// The time since the last move of the finger, or null without a clock.
  Duration? _stroke(Duration time) {
    final dt = time - _lastMoveTime;
    return time == Duration.zero || dt <= Duration.zero ? null : dt;
  }

  void pointerUp(int id, [Duration time = Duration.zero]) {
    final position = _pos.remove(id);
    if (position == null) return;
    _noteOperation();
    _start.remove(id);
    switch (_phase) {
      case _Phase.pendingOne:
        _timer?.cancel();
        if (!_stoppedGlide) _tap(position);
        _phase = _Phase.idle;
      case _Phase.moving:
        _phase = _Phase.idle;
      case _Phase.longPress:
        if (id == _primary) {
          // Without a move it is a right click; after one the button is let go.
          if (_leftHeld) {
            _releaseLeft();
          } else {
            _rightClick();
          }
          _clearMagnifier();
          _phase = _pos.isEmpty ? _Phase.idle : _Phase.ignored;
        }
      case _Phase.panning:
        if (id == _primary) _phase = _pos.isEmpty ? _Phase.idle : _Phase.ignored;
      case _Phase.pendingTwo:
        _timer?.cancel();
        if (_tapEligible) _twoFingerTap();
        _phase = _pos.isEmpty ? _Phase.idle : _Phase.ignored;
      case _Phase.scrolling || _Phase.zooming:
        _phase = _pos.isEmpty ? _Phase.idle : _Phase.ignored;
      case _Phase.idle || _Phase.ignored:
        break;
    }
    if (_pos.isEmpty) _finish();
  }

  void pointerCancel(int id) {
    if (!_pos.containsKey(id)) return;
    _pos.remove(id);
    _start.remove(id);
    _abandon();
    if (_pos.isEmpty) _finish();
  }

  /// Drops everything in progress and releases held buttons (focus lost,
  /// mode change, view-only, closing).
  void cancelAll() {
    _pos.clear();
    _start.clear();
    _abandon();
    _finish();
    scrollBar.cancel();
    scrollStick.cancel();
    _dropFollow();
    _quietTimer?.cancel();
    _quietTimer = null;
    _quiet = true;
    _lastTapTimer?.cancel();
    _lastTap = null;
  }

  @override
  void dispose() {
    if (_disposed) return;
    cancelAll();
    _disposed = true;
    _edge.dispose();
    _follow.dispose();
    scrollBar.dispose();
    scrollStick.dispose();
    echo.dispose();
    super.dispose();
  }

  // Gestures ---------------------------------------------------------------

  void _onLongPress() {
    if (_phase != _Phase.pendingOne || viewOnly) return;
    final p = _pos[_primary];
    if (p == null) return;
    onHaptic?.call(TouchHaptic.longPress);
    if (_mode == TouchMode.touchpad) {
      _phase = _Phase.longPress;
      _stage = MagnifierStage.armed;
      notifyListeners();
      return;
    }
    // Direct mode: press-and-hold is the context-menu click.
    if (view.hits(p)) {
      _moveTo(view.toRemote(p), force: true);
      sink
        ..button(MouseButton.right, true)
        ..button(MouseButton.right, false);
      _show(TouchEchoKind.longPress, p);
    }
    _phase = _Phase.ignored;
  }

  void _tap(Offset at) {
    if (viewOnly || !view.hasPicture) return;
    if (_pointerFollowsFinger) {
      if (!view.hits(at)) return;
      _moveTo(view.toRemote(at), force: true);
      _clickLeft();
      _echoTap(at);
      return;
    }
    _ensureRemoteAtCursor();
    _clickLeft();
  }

  /// Shows a tap of the direct mode; the second of two quick taps close to each
  /// other is shown as a double click, which is what the other computer makes
  /// of them.
  void _echoTap(Offset at) {
    final first = _lastTap;
    _lastTapTimer?.cancel();
    if (first != null && (at - first).distance <= config.doubleTapSlop) {
      _lastTap = null;
      onHaptic?.call(TouchHaptic.doubleTap);
      _show(TouchEchoKind.doubleTap, at);
      return;
    }
    _lastTap = at;
    _lastTapTimer = Timer(config.doubleTapWindow, () => _lastTap = null);
    onHaptic?.call(TouchHaptic.tap);
    _show(TouchEchoKind.tap, at);
  }

  /// Tells the phone to show a click at [at] (view space).
  void _show(TouchEchoKind kind, Offset at) => echo.value = TouchEcho(++_echoes, kind, at);

  /// A right click at the cursor, after a long press.
  void _rightClick() {
    if (viewOnly || !view.hasPicture) return;
    onHaptic?.call(TouchHaptic.rightClick);
    _ensureRemoteAtCursor();
    sink
      ..button(MouseButton.right, true)
      ..button(MouseButton.right, false);
  }

  /// A tap with two fingers: fits the picture to the screen in touchpad mode,
  /// right clicks between the fingers in direct mode.
  void _twoFingerTap() {
    if (_mode == TouchMode.touchpad) {
      view.reset();
      return;
    }
    if (viewOnly) return;
    onHaptic?.call(TouchHaptic.rightClick);
    final (a, b) = _lastTwo;
    final middle = (a + b) / 2;
    _moveTo(view.toRemote(middle), force: true);
    sink
      ..button(MouseButton.right, true)
      ..button(MouseButton.right, false);
    _show(TouchEchoKind.rightClick, middle);
  }

  void _clickLeft() {
    sink
      ..button(MouseButton.left, true)
      ..button(MouseButton.left, false);
  }

  /// The scroll bar is about to scroll: the wheel acts where the other
  /// computer's pointer is, so the pointer goes to the cursor. In the direct
  /// mode the cursor is where the last tap was; when the picture was moved so
  /// that it is out of sight, the middle of the screen is what scrolls.
  void _beginScroll() {
    _noteOperation();
    if (_pointerFollowsFinger && view.hasPicture && !view.visible.contains(view.toView(cursor))) {
      _moveTo(view.toRemote(view.visible.center), force: true);
      return;
    }
    _ensureRemoteAtCursor();
  }

  /// Positions of the two fingers; falls back to the last known pair when one
  /// of them was just lifted.
  (Offset, Offset) _lastTwo = (Offset.zero, Offset.zero);

  (Offset, Offset) _firstTwo() {
    final it = _pos.values.iterator..moveNext();
    final a = it.current;
    it.moveNext();
    final b = it.current;
    return _lastTwo = (a, b);
  }

  /// Decides what two fingers are doing once they have moved.
  ///
  /// In touchpad mode they only move and zoom the picture, whichever way they
  /// go. In direct mode fingers report one at a time, so the first event of a
  /// parallel stroke looks like a pinch (only one finger moved): the decision
  /// waits until both fingers have travelled a little and compares their
  /// directions, the same way is a scroll, opposite ways a pinch. A single
  /// finger that travels far while the other stays is a pinch.
  void _classifyTwo() {
    final (a, b) = _firstTwo();
    final ids = _pos.keys.take(2).toList();
    final d1 = a - _start[ids[0]]!;
    final d2 = b - _start[ids[1]]!;
    final m1 = d1.distance;
    final m2 = d2.distance;
    final centroid = (a + b) / 2;
    final distance = math.max(1.0, (a - b).distance);
    final byShape = (distance - _startDistance).abs() > (centroid - _startCentroid).distance;

    final big = math.max(m1, m2);
    if (big <= config.slop) return;
    final bool zoom;
    if (_mode == TouchMode.touchpad) {
      zoom = true;
    } else if (m1 >= config.slop / 2 && m2 >= config.slop / 2) {
      final cos = (d1.dx * d2.dx + d1.dy * d2.dy) / (m1 * m2);
      zoom = cos > 0.3 ? false : (cos < -0.3 ? true : byShape);
    } else if (big > 3 * config.slop) {
      zoom = byShape;
    } else {
      return;
    }
    _timer?.cancel();
    _tapEligible = false;
    _phase = zoom ? _Phase.zooming : _Phase.scrolling;
    _lastCentroid = _startCentroid;
    if (zoom) {
      _zoom();
    } else {
      _scroll();
    }
  }

  /// Direct mode: two fingers slide. A picture that is zoomed in moves first, as
  /// far as it can go the way the fingers go; what is left of the movement,
  /// because the picture reached its edge or was never larger than the screen on
  /// that axis, scrolls the other computer. Like a page inside a page on a
  /// phone: the inner one goes first, then the outer one.
  void _scroll() {
    final (a, b) = _firstTwo();
    final centroid = (a + b) / 2;
    final d = centroid - _lastCentroid;
    _lastCentroid = centroid;
    if (d == Offset.zero || !view.hasPicture) return;
    if (viewOnly) {
      view.panBy(d, free: true);
      return;
    }
    // The picture follows the fingers with natural scrolling and goes against
    // them without, the way the content does when it scrolls.
    final follow = naturalScroll ? 1.0 : -1.0;
    final rest = d * follow - view.panBy(d * follow);
    if (rest == Offset.zero) return;
    final k = config.scrollGain / view.scale;
    sink.wheel(-rest.dx * k, -rest.dy * k);
  }

  /// Two fingers pinch and slide. The picture point under the fingers stays
  /// under them, also while the picture is clamped. The picture may go anywhere
  /// (a quarter of it stays on screen); the touchpad mode also keeps the cursor
  /// on the screen.
  ///
  /// The zoom is that of the start times how much the fingers have gone apart
  /// since: fingers report one at a time, so a parallel slide changes their
  /// distance a little with every event, and a zoom that only ever went by the
  /// last step would creep up, as it cannot go below the whole picture.
  void _zoom() {
    final (a, b) = _firstTwo();
    final centroid = (a + b) / 2;
    final distance = math.max(1.0, (a - b).distance);
    final factor = _startZoom * distance / _startDistance / view.zoom;
    final pan = centroid - _lastCentroid;
    view
      ..zoomBy(factor, _lastCentroid, free: true)
      ..panBy(pan, free: true);
    _lastCentroid = centroid;
    if (_mode == TouchMode.touchpad) _pinCursor();
  }

  // Edge following -----------------------------------------------------------

  /// Where the cursor is in view space while a finger steers it, or null when
  /// none does.
  Offset? get _steered {
    if (viewOnly || _mode != TouchMode.touchpad) return null;
    return switch (_phase) {
      _Phase.moving || _Phase.longPress => view.toView(cursor),
      _ => null,
    };
  }

  /// How deep into the edge band of the view [p] is, per axis: -1 right at the
  /// left or top edge, 1 right at the right or bottom edge, 0 outside the band.
  /// The band lies inside the part of the view where the whole cursor can be
  /// seen, so it starts before the cursor runs into the toolbar or the edge.
  Offset _edgePush(Offset p) {
    double along(double v, double low, double high) {
      final band = math.min(config.edgeBand, (high - low) / 2);
      if (band <= 0) return 0;
      if (v < low + band) return -math.min(1.0, (low + band - v) / band);
      if (v > high - band) return math.min(1.0, (v - (high - band)) / band);
      return 0;
    }

    final area = view.cursorArea;
    return Offset(along(p.dx, area.left, area.right), along(p.dy, area.top, area.bottom));
  }

  /// Starts or stops the walk of the picture, after the cursor moved.
  void _edgeFollow() {
    final p = _steered;
    final push = p == null ? Offset.zero : _edgePush(p);
    final near = push != Offset.zero && view.canPanBy(-push);
    if (!near) {
      _edge.stop();
    } else if (!_edge.isActive) {
      _edgeLast = Duration.zero;
      _edge.start();
    }
  }

  /// One frame of it: the picture moves so that more of what lies beyond the
  /// cursor comes into view, and the cursor stays where it is on the screen, so
  /// the remote pointer goes with the picture. Stops at the picture's edge,
  /// which is the edge of the other computer's screen.
  void _edgeTick(Duration elapsed) {
    final dt = math.min(
      0.05,
      (elapsed - _edgeLast).inMicroseconds / Duration.microsecondsPerSecond,
    );
    _edgeLast = elapsed;
    final p = _steered;
    final push = p == null ? Offset.zero : _edgePush(p);
    if (push == Offset.zero) {
      _edge.stop();
      return;
    }
    // The first frame only starts the clock.
    if (dt == 0) return;
    if (view.panBy(-push * (config.edgeSpeed * dt)) == Offset.zero) {
      _edge.stop();
      return;
    }
    _moveTo(view.toRemote(p!));
  }

  /// Ends whatever is running without clicking: used for a third finger, a
  /// system cancel and [cancelAll].
  void _abandon() {
    _timer?.cancel();
    _releaseLeft();
    _clearMagnifier();
    _phase = _pos.isEmpty ? _Phase.idle : _Phase.ignored;
  }

  void _clearMagnifier() {
    if (_stage == null) return;
    _stage = null;
    _edge.stop();
    notifyListeners();
  }

  void _finish() {
    if (_pos.isNotEmpty) return;
    if (_independentPointer) notifyListeners();
    _timer?.cancel();
    _edge.stop();
    _primary = null;
    _tapEligible = false;
    _stoppedGlide = false;
    _phase = _Phase.idle;
  }

  // Cursor -----------------------------------------------------------------

  /// Moves the cursor by [delta] finger pixels, scaled to remote pixels. A
  /// stroke made fast (per frame; [dt] is the time it took) moves it further.
  void _relative(Offset delta, [Duration? dt]) {
    if (!view.hasPicture || delta == Offset.zero) return;
    if (viewOnly) {
      view.panBy(delta, free: true);
      return;
    }
    var stroke = delta.distance;
    if (dt != null) {
      // Measured per frame, whatever the rate of the screen is.
      stroke *= Duration.microsecondsPerSecond / 60 / dt.inMicroseconds.clamp(4000, 64000);
    }
    final boost = 1 + config.acceleration * ((stroke - 1) / config.accelerationRange).clamp(0, 1);
    final k = config.gain * speed * boost / view.scale;
    final next = cursor + delta * k;
    _moveTo(
      Offset(
        next.dx.clamp(0, math.max(0, view.remote.width - 1)).toDouble(),
        next.dy.clamp(0, math.max(0, view.remote.height - 1)).toDouble(),
      ),
    );
    // However fast the finger goes, the cursor stays on the screen; the picture
    // then walks on by itself while the cursor is near the edge.
    view.ensureVisible(_cursor!, margin: config.cursorMargin);
    _pinCursor();
    _edgeFollow();
  }

  /// Keeps the cursor on the screen (and on the picture) when the picture was
  /// moved or zoomed from under it: it is stopped at the edge of the screen,
  /// which moves it over the other computer's screen as well. A cursor that is on
  /// the screen stays where it is, also at the very edge of the other screen.
  void _pinCursor() {
    if (viewOnly || !view.hasPicture) return;
    final at = view.toView(cursor);
    final seen = view.visible;
    if (seen.contains(at)) return;
    final inner = seen.deflate(math.min(config.cursorMargin, seen.shortestSide / 4));
    final area = inner.intersect(view.picture);
    if (area.width < 0 || area.height < 0) return;
    final pinned = Offset(
      at.dx.clamp(area.left, area.right).toDouble(),
      at.dy.clamp(area.top, area.bottom).toDouble(),
    );
    _moveTo(view.toRemote(pinned));
  }

  /// Brings the cursor back into view after the room for it changed under it (a
  /// keyboard came up, the screen turned, the toolbar grew): the picture moves
  /// on where it can, and what is still out of sight is pulled in.
  void keepInView() {
    if (_disposed || viewOnly || !view.hasPicture || _pointerFollowsFinger) return;
    view.ensureVisible(cursor, margin: config.cursorMargin);
    _pinCursor();
  }

  /// Sends a pointer move. A move to where the pointer is believed to be is
  /// skipped, except for [force]: before a click the position is stated, the
  /// belief may be stale.
  void _moveTo(Offset remote, {bool force = false}) {
    if (_cursor == remote && _inSync && !force) return;
    _cursor = remote;
    _inSync = true;
    _placed = true;
    _woken = true;
    _target = null;
    sink.moveTo(remote);
    notifyListeners();
  }

  void _pressLeft() {
    if (_leftHeld) return;
    _leftHeld = true;
    sink.button(MouseButton.left, true);
  }

  void _releaseLeft() {
    if (!_leftHeld) return;
    _leftHeld = false;
    sink.button(MouseButton.left, false);
  }
}
