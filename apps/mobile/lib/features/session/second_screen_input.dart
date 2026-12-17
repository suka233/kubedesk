import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:kd_bridge/kd_bridge.dart';

import 'touch_engine.dart' show MouseSink;
import 'view_controller.dart';

enum _Touch { idle, one, two, drag, scroll, ignore }

/// A stream may encode fewer pixels than the display. Allow rounding at the
/// encoded edges while keeping old-orientation frames out of input routing.
bool secondScreenPictureMatches(Size picture, Size display) =>
    (picture.width * display.height / display.width - picture.height).abs() <= 2;

/// Direct input for the virtual display shown by the full-screen viewer.
class SecondScreenInput {
  SecondScreenInput({
    required this.view,
    required this.mouse,
    required this.platform,
    required this.canSend,
    required this.naturalScroll,
    required this.moveCursor,
    this.pen,
  }) {
    _momentum = Ticker(_advanceMomentum);
  }

  final RemoteViewController view;
  final MouseSink mouse;
  final TargetPlatform platform;
  final bool Function() canSend;
  final bool Function() naturalScroll;
  final void Function(Offset) moveCursor;
  final SecondScreenPenAccess? pen;

  final _fingers = <int, Offset>{};
  _Touch _touch = _Touch.idle;
  Timer? _longPress;
  Duration _started = Duration.zero;
  Offset _anchor = Offset.zero;
  Offset _second = Offset.zero;
  Offset _lastCentroid = Offset.zero;
  bool _twoMoved = false;
  int? _primaryFinger;
  VelocityTracker? _velocity;
  Duration _lastScroll = Duration.zero;
  late final Ticker _momentum;
  Simulation? _horizontal;
  Simulation? _vertical;
  Offset _momentumOffset = Offset.zero;
  bool _momentumStarted = false;
  int _mouseButtons = 0;
  bool _mouseCaptured = false;
  int? _penPointer;
  Offset? _lastPenPoint;
  bool _hasTilt = false;

  static const _buttons = {
    kPrimaryMouseButton: MouseButton.left,
    kSecondaryMouseButton: MouseButton.right,
    kMiddleMouseButton: MouseButton.middle,
    kBackMouseButton: MouseButton.back,
    kForwardMouseButton: MouseButton.forward,
  };

  bool _stylus(PointerEvent event) =>
      event.kind == PointerDeviceKind.stylus || event.kind == PointerDeviceKind.invertedStylus;

  void configure(Size viewport, Size remote) {
    if (view.viewport != viewport || view.remote != remote) cancelAll();
    view.configure(viewport: viewport, remote: remote);
  }

  void pointerDown(PointerDownEvent event) {
    if (!canSend() || !view.hasPicture) return;
    _stopMomentum();
    if (_stylus(event)) {
      if (_penPointer != null || !view.hits(event.localPosition)) return;
      _cancelTouch();
      _releaseMouse();
      _penPointer = event.pointer;
      _sendPen(PenPhase.down, event);
      return;
    }
    if (event.kind == PointerDeviceKind.mouse) {
      _mouseCaptured = view.hits(event.localPosition);
      _mouse(event);
      return;
    }
    if (event.kind != PointerDeviceKind.touch) return;
    final point = event.localPosition;
    _fingers[event.pointer] = point;
    if (_penPointer != null || !view.hits(point) || _fingers.length > 2) {
      _cancelTouch();
    } else if (_fingers.length == 1) {
      _touch = _Touch.one;
      _primaryFinger = event.pointer;
      _anchor = point;
      _started = event.timeStamp;
      _longPress = Timer(kLongPressTimeout, () {
        if (_touch != _Touch.one || !canSend()) return;
        _click(MouseButton.right, _anchor);
        _touch = _Touch.ignore;
      });
    } else if (_touch == _Touch.one) {
      _longPress?.cancel();
      _touch = _Touch.two;
      _anchor = _fingers.values.first;
      _second = point;
      _lastCentroid = (_anchor + _second) / 2;
      _twoMoved = false;
      _velocity = platform == TargetPlatform.iOS
          ? IOSScrollViewFlingVelocityTracker(PointerDeviceKind.touch)
          : VelocityTracker.withKind(PointerDeviceKind.touch);
      _velocity!.addPosition(event.timeStamp, _lastCentroid);
    }
  }

  void pointerMove(PointerMoveEvent event) {
    if (!canSend()) return;
    if (_stylus(event)) {
      if (_penPointer == event.pointer) _sendPen(PenPhase.move, event);
      return;
    }
    if (event.kind == PointerDeviceKind.mouse) {
      _mouse(event);
      return;
    }
    final previous = _fingers[event.pointer];
    if (previous == null) return;
    final point = event.localPosition;
    _fingers[event.pointer] = point;
    switch (_touch) {
      case _Touch.one:
        if ((point - _anchor).distance < kTouchSlop) return;
        _longPress?.cancel();
        _touch = _Touch.drag;
        _move(_anchor);
        mouse.button(MouseButton.left, true);
        _move(point);
      case _Touch.drag:
        if (event.pointer == _primaryFinger) _move(point);
      case _Touch.two:
        if (_fingers.length < 2) {
          final anchor = event.pointer == _primaryFinger ? _anchor : _second;
          _twoMoved |= (point - anchor).distance >= kTouchSlop;
          return;
        }
        final first = _fingers.values.first - _anchor;
        final second = _fingers.values.last - _second;
        _twoMoved |= first.distance >= kTouchSlop || second.distance >= kTouchSlop;
        final centroid = (_fingers.values.first + _fingers.values.last) / 2;
        if (first.dx * second.dx + first.dy * second.dy <= 0 ||
            (centroid - _lastCentroid).distance < kTouchSlop) {
          return;
        }
        _touch = _Touch.scroll;
        _move(_lastCentroid);
        mouse.scroll(0, 0, phase: ScrollPhase.began);
        _scrollTo(centroid, event.timeStamp);
      case _Touch.scroll:
        _scrollTo((_fingers.values.first + _fingers.values.last) / 2, event.timeStamp);
      case _Touch.idle || _Touch.ignore:
        break;
    }
  }

  void pointerUp(PointerUpEvent event) {
    if (_stylus(event)) {
      if (_penPointer == event.pointer) {
        _sendPen(PenPhase.up, event);
        _penPointer = null;
      }
      return;
    }
    if (event.kind == PointerDeviceKind.mouse) {
      _mouse(event);
      _mouseCaptured = event.buttons != 0;
      return;
    }
    final point = _fingers.remove(event.pointer);
    if (point == null) return;
    _longPress?.cancel();
    switch (_touch) {
      case _Touch.one:
        if (canSend() && (event.localPosition - _anchor).distance < kTouchSlop) {
          _click(MouseButton.left, event.localPosition);
        }
      case _Touch.two:
        if (_fingers.isEmpty &&
            !_twoMoved &&
            canSend() &&
            event.timeStamp - _started <= kLongPressTimeout) {
          _click(MouseButton.right, (_anchor + _second) / 2);
        }
      case _Touch.drag:
        if (event.pointer == _primaryFinger) {
          if (canSend()) _move(event.localPosition);
          mouse.button(MouseButton.left, false);
          _touch = _Touch.ignore;
        }
      case _Touch.scroll:
        mouse.scroll(0, 0, phase: ScrollPhase.ended);
        _touch = _Touch.ignore;
        if (canSend() && event.timeStamp - _lastScroll < const Duration(milliseconds: 80)) {
          _startMomentum(_velocity!.getVelocity().pixelsPerSecond);
        }
      case _Touch.idle || _Touch.ignore:
        break;
    }
    if (_fingers.isEmpty) _touch = _Touch.idle;
  }

  void pointerCancel(PointerCancelEvent event) {
    if (_penPointer == event.pointer) {
      _cancelPen();
    } else if (event.kind == PointerDeviceKind.mouse) {
      _releaseMouse();
    } else if (_fingers.remove(event.pointer) != null) {
      _cancelTouch();
      _stopMomentum();
    }
  }

  void pointerHover(PointerHoverEvent event) {
    if (_stylus(event)) {
      penHover(event.localPosition, tilt: event.tilt, orientation: event.orientation);
    } else if (event.kind == PointerDeviceKind.mouse &&
        canSend() &&
        _penPointer == null &&
        !(platform == TargetPlatform.iOS &&
            _lastPenPoint != null &&
            (view.toRemote(event.localPosition) - _lastPenPoint!).distance < 1)) {
      _mouse(event);
    }
  }

  void pointerExit(PointerExitEvent event) {
    if (_stylus(event)) penHover(event.localPosition, left: true);
  }

  void pointerSignal(PointerSignalEvent event) {
    _stopMomentum();
    if (event is PointerScrollEvent && canSend() && view.hits(event.localPosition)) {
      _move(event.localPosition);
      final delta = event.scrollDelta / view.scale;
      mouse.wheel(delta.dx, delta.dy);
    }
  }

  void trackpadScroll(PointerPanZoomUpdateEvent event) {
    if (!canSend() || !view.hits(event.localPosition)) return;
    _stopMomentum();
    _move(event.localPosition);
    final delta = -event.panDelta / view.scale;
    if (delta != Offset.zero) mouse.wheel(delta.dx, delta.dy);
  }

  /// Stylus proximity updates, also used for native Apple Pencil hover.
  void penHover(Offset point, {bool left = false, double? tilt, double? orientation}) {
    if (_penPointer != null || pen?.supportsPen != true || !canSend()) return;
    if (left || !view.hits(point)) {
      if (_lastPenPoint case final last?) pen!.sendPen(PenSample(last, PenPhase.leave));
      _lastPenPoint = null;
      return;
    }
    _nativePen(PenPhase.hover, point, tilt: tilt, orientation: orientation);
  }

  void _sendPen(PenPhase phase, PointerEvent event) {
    final point = event.localPosition;
    if (pen?.supportsPen == true) {
      final range = event.pressureMax - event.pressureMin;
      final pressure = range > 0 && event.pressure.isFinite && phase != PenPhase.up
          ? ((event.pressure - event.pressureMin) / range).clamp(0.0, 1.0).toDouble()
          : null;
      _nativePen(
        phase,
        point,
        pressure: pressure,
        tilt: event.tilt,
        // UIKit's contact azimuth in Flutter describes the opposite direction
        // from the pen lean used by the Windows tilt fields.
        orientation: event.orientation + (platform == TargetPlatform.iOS ? math.pi : 0),
      );
    } else {
      _move(point);
      if (phase == PenPhase.down || phase == PenPhase.up) {
        mouse.button(MouseButton.left, phase == PenPhase.down);
      }
    }
  }

  void _nativePen(
    PenPhase phase,
    Offset local, {
    double? pressure,
    double? tilt,
    double? orientation,
  }) {
    final point = view.toRemote(local);
    _lastPenPoint = point;
    _hasTilt |= tilt != null && tilt.isFinite && (platform == TargetPlatform.iOS || tilt > 0);
    int? tiltX;
    int? tiltY;
    if (_hasTilt && tilt != null && tilt.isFinite && orientation != null && orientation.isFinite) {
      final inclination = tilt.clamp(0.0, math.pi / 2);
      final lateral = math.sin(inclination);
      final normal = math.cos(inclination);
      int degrees(double projection) => (math.atan2(projection, normal) * 180 / math.pi).round();
      tiltX = degrees(math.sin(orientation) * lateral);
      tiltY = degrees(-math.cos(orientation) * lateral);
    }
    pen!.sendPen(PenSample(point, phase, pressure: pressure, tiltX: tiltX, tiltY: tiltY));
    moveCursor(point);
  }

  void _mouse(PointerEvent event) {
    if (!canSend() || _penPointer != null || (!_mouseCaptured && !view.hits(event.localPosition))) {
      return;
    }
    _move(event.localPosition);
    final buttons = _mouseCaptured ? event.buttons : 0;
    for (final entry in _buttons.entries) {
      if (((buttons ^ _mouseButtons) & entry.key) != 0) {
        mouse.button(entry.value, (buttons & entry.key) != 0);
      }
    }
    _mouseButtons = buttons;
  }

  void _move(Offset point) {
    final position = view.toRemote(point);
    mouse.moveTo(position);
    moveCursor(position);
  }

  void _click(MouseButton button, Offset point) {
    _move(point);
    mouse.button(button, true);
    mouse.button(button, false);
  }

  Offset _wheelDelta(Offset delta) => delta * ((naturalScroll() ? -1 : 1) / view.scale);

  void _scrollTo(Offset centroid, Duration time) {
    final delta = _wheelDelta(centroid - _lastCentroid);
    _lastCentroid = centroid;
    _lastScroll = time;
    _velocity!.addPosition(time, centroid);
    if (delta != Offset.zero) mouse.scroll(delta.dx, delta.dy, phase: ScrollPhase.changed);
  }

  void _startMomentum(Offset velocity) {
    if (velocity.distance < kMinFlingVelocity) return;
    Simulation? axis(double speed) {
      if (speed.abs() < kMinFlingVelocity) return null;
      final bounded = speed.clamp(-kMaxFlingVelocity, kMaxFlingVelocity).toDouble();
      return platform == TargetPlatform.iOS
          ? FrictionSimulation(0.135, 0, bounded, tolerance: const Tolerance(velocity: 10))
          : ClampingScrollSimulation(position: 0, velocity: bounded);
    }

    _horizontal = axis(velocity.dx);
    _vertical = axis(velocity.dy);
    if (_horizontal != null || _vertical != null) _momentum.start();
  }

  void _advanceMomentum(Duration elapsed) {
    if (!canSend() || !view.hasPicture) {
      _stopMomentum();
      return;
    }
    final seconds = elapsed.inMicroseconds / Duration.microsecondsPerSecond;
    final next = Offset(_horizontal?.x(seconds) ?? 0, _vertical?.x(seconds) ?? 0);
    final delta = _wheelDelta(next - _momentumOffset);
    _momentumOffset = next;
    if (delta != Offset.zero) {
      mouse.scroll(
        delta.dx,
        delta.dy,
        momentum: _momentumStarted ? MomentumPhase.continued : MomentumPhase.began,
      );
      _momentumStarted = true;
    }
    if ((_horizontal?.isDone(seconds) ?? true) && (_vertical?.isDone(seconds) ?? true)) {
      _stopMomentum();
    }
  }

  void _stopMomentum() {
    _momentum.stop();
    _momentumOffset = Offset.zero;
    if (_momentumStarted) mouse.scroll(0, 0, momentum: MomentumPhase.ended);
    _momentumStarted = false;
  }

  void _cancelTouch() {
    _longPress?.cancel();
    if (_touch == _Touch.drag) mouse.button(MouseButton.left, false);
    if (_touch == _Touch.scroll) mouse.scroll(0, 0, phase: ScrollPhase.cancelled);
    _touch = _fingers.isEmpty ? _Touch.idle : _Touch.ignore;
  }

  void _cancelPen() {
    if (pen?.supportsPen == true && _lastPenPoint != null) {
      pen!.sendPen(
        PenSample(_lastPenPoint!, _penPointer == null ? PenPhase.leave : PenPhase.cancel),
      );
    } else if (_penPointer != null) {
      mouse.button(MouseButton.left, false);
    }
    _penPointer = null;
    _lastPenPoint = null;
  }

  void _releaseMouse() {
    for (final entry in _buttons.entries) {
      if ((_mouseButtons & entry.key) != 0) mouse.button(entry.value, false);
    }
    _mouseButtons = 0;
    _mouseCaptured = false;
  }

  void cancelAll() {
    _fingers.clear();
    _cancelTouch();
    _cancelPen();
    _releaseMouse();
    _stopMomentum();
  }

  void dispose() {
    cancelAll();
    _momentum.dispose();
  }
}
