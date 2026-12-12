import 'package:flutter/foundation.dart' show ValueChanged;
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:kd_bridge/kd_bridge.dart';

import 'video_geometry.dart';

/// Turns pointer events over the remote picture into mouse input for the
/// session.
///
/// Positions are converted to remote display pixels with the current
/// [layout]. Moves and wheel deltas are coalesced so that at most one of each
/// is sent per frame in ordinary mode. Game mode sends them immediately.
/// A locked picture forwards buttons and wheel deltas without positions.
///
/// Wheel convention: `sendMouseWheel(dx, dy)` uses the direction of Flutter's
/// `PointerScrollEvent.scrollDelta`: a positive `dy` scrolls the content up
/// (the view moves down), a positive `dx` moves the view to the right. Values
/// are in remote pixels (view pixels divided by the picture scale). Trackpad
/// pan/zoom events are converted with the same convention: the content follows
/// the fingers, so the wheel delta is the negated pan delta.
class RemotePointer {
  RemotePointer({
    required this.session,
    required this.layout,
    required this.scrollOffset,
    required this.acceptsPosition,
    this.swapButtons = _never,
    this.isLocked = _never,
    this.onMoveSent,
    this.sendMove,
  });

  static bool _never() => false;

  final RemoteSession session;

  /// Current layout, or null while no display size is known.
  final VideoLayout? Function() layout;

  /// Scroll offset of the viewport inside the canvas (original size mode).
  final Offset Function() scrollOffset;

  /// Whether a viewport position may start a click (false over scrollbars).
  final bool Function(Offset viewportPosition) acceptsPosition;

  /// Whether the left and right buttons are exchanged. Asked when a button is
  /// pressed; the release goes to the button that was pressed.
  final bool Function() swapButtons;

  final bool Function() isLocked;

  /// Told, with the remote position, each time a move was sent.
  final ValueChanged<Offset>? onMoveSent;

  /// Sends a move to the other computer; the session's own pointer where null.
  /// A picture that shows a display of its own, or several, sends it there.
  final ValueChanged<Offset>? sendMove;

  int _held = 0;
  final Map<int, MouseButton> _sent = {};
  int? _activePointer;
  Offset? _pendingMove;
  Offset? _lastMove;
  double _wheelDx = 0;
  double _wheelDy = 0;
  bool _flushScheduled = false;
  bool _disposed = false;

  /// Buttons currently held down on the remote side.
  int get heldButtons => _held;

  /// Handles one pointer event from a `Listener` that covers the viewport.
  void handle(PointerEvent e) {
    final l = layout();
    if (l == null || l.picture.isEmpty) return;
    final locked = isLocked();
    final canvasPoint = e.localPosition + scrollOffset();
    switch (e) {
      case PointerDownEvent():
        if (_activePointer != null) return;
        if (!locked && (!acceptsPosition(e.localPosition) || !l.hits(canvasPoint))) return;
        _activePointer = e.pointer;
        if (!locked) {
          _queueMove(l.toRemote(canvasPoint));
          _flushMove(force: true);
        }
        _applyButtons(_maskOf(e, isDown: true));
      case PointerMoveEvent():
        if (e.pointer != _activePointer) return;
        if (!locked) _queueMove(l.toRemote(canvasPoint));
        _applyButtons(_maskOf(e));
      case PointerHoverEvent():
        if (!locked && l.hits(canvasPoint) && acceptsPosition(e.localPosition)) {
          _queueMove(l.toRemote(canvasPoint));
        }
      case PointerUpEvent():
        if (e.pointer != _activePointer) return;
        if (!locked) {
          _queueMove(l.toRemote(canvasPoint));
          _flushMove();
        }
        _applyButtons(0);
        _activePointer = null;
      case PointerCancelEvent():
        if (e.pointer != _activePointer) return;
        releaseButtons();
      case PointerScrollEvent():
        if (!locked && !l.hits(canvasPoint)) return;
        if (!locked) _queueMove(l.toRemote(canvasPoint));
        _queueWheel(e.scrollDelta.dx / l.scaleX, e.scrollDelta.dy / l.scaleY);
      case PointerPanZoomStartEvent():
        if (!locked && l.hits(canvasPoint)) _queueMove(l.toRemote(canvasPoint));
      case PointerPanZoomUpdateEvent():
        if (!locked && !l.hits(canvasPoint)) return;
        _queueWheel(-e.panDelta.dx / l.scaleX, -e.panDelta.dy / l.scaleY);
      default:
        break;
    }
  }

  /// Sends the pointer position again after the viewport scrolled under a
  /// pointer that did not move.
  void reposition(Offset viewportPosition) {
    if (isLocked()) return;
    final l = layout();
    if (l == null || l.picture.isEmpty) return;
    _queueMove(l.toRemote(viewportPosition + scrollOffset()));
  }

  /// Forgets where the remote pointer was last put, so that the next move is
  /// sent even when it is to the same place: the other side's cursor was moved
  /// by somebody else in the meantime.
  void forgetPosition() => _lastMove = null;

  /// Flushes input queued in ordinary mode before entering game mode.
  void flushPending() {
    _flushMove();
    _flushWheel();
  }

  /// Releases every held button (focus loss, view-only, cancel).
  void releaseButtons() {
    _flushMove();
    _applyButtons(0);
    _activePointer = null;
  }

  /// Forgets the pointer state after the remote host ended its file drag.
  void handoff() {
    _held = 0;
    _sent.clear();
    _activePointer = null;
    _pendingMove = null;
    forgetPosition();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    releaseButtons();
  }

  int _maskOf(PointerEvent e, {bool isDown = false}) {
    if (e.kind == PointerDeviceKind.touch || e.kind == PointerDeviceKind.stylus) {
      // Touch contact acts as the primary button for as long as it lasts.
      return kPrimaryButton;
    }
    var mask = e.buttons;
    if (isDown && mask == 0) mask = kPrimaryButton;
    return mask;
  }

  void _applyButtons(int mask) {
    final changed = mask ^ _held;
    if (changed == 0) return;
    for (final entry in _buttonBits.entries) {
      final bit = entry.key;
      if (changed & bit == 0) continue;
      final down = mask & bit != 0;
      if (down) {
        _sent[bit] = _mapped(entry.value);
        session.sendMouseButton(_sent[bit]!, true);
      } else {
        session.sendMouseButton(_sent.remove(bit) ?? entry.value, false);
      }
    }
    _held = mask;
  }

  MouseButton _mapped(MouseButton button) {
    if (!swapButtons()) return button;
    return switch (button) {
      MouseButton.left => MouseButton.right,
      MouseButton.right => MouseButton.left,
      _ => button,
    };
  }

  static const _buttonBits = <int, MouseButton>{
    kPrimaryButton: MouseButton.left,
    kSecondaryButton: MouseButton.right,
    kMiddleMouseButton: MouseButton.middle,
    kBackMouseButton: MouseButton.back,
    kForwardMouseButton: MouseButton.forward,
  };

  void _queueMove(Offset remote) {
    _pendingMove = remote;
    if (session.gameMode.value.enabled) {
      _flushMove(force: true);
    } else {
      _scheduleFlush();
    }
  }

  void _queueWheel(double dx, double dy) {
    _wheelDx += dx;
    _wheelDy += dy;
    if (session.gameMode.value.enabled) {
      _flushWheel();
    } else {
      _scheduleFlush();
    }
  }

  void _scheduleFlush() {
    if (_flushScheduled || _disposed) return;
    _flushScheduled = true;
    SchedulerBinding.instance.scheduleFrameCallback((_) {
      _flushScheduled = false;
      flushPending();
    });
  }

  /// Sends the pending move. A move to where the remote pointer already is
  /// is skipped unless [force] is set (a press always restates the position).
  void _flushMove({bool force = false}) {
    final m = _pendingMove;
    if (m == null) return;
    _pendingMove = null;
    if (!force && m == _lastMove) return;
    _lastMove = m;
    if (sendMove case final send?) {
      send(m);
    } else {
      session.sendMouseMove(m.dx, m.dy);
    }
    onMoveSent?.call(m);
  }

  void _flushWheel() {
    if (_wheelDx == 0 && _wheelDy == 0) return;
    final dx = _wheelDx;
    final dy = _wheelDy;
    _wheelDx = 0;
    _wheelDy = 0;
    session.sendMouseWheel(dx, dy);
  }
}
