import 'dart:async';
import 'dart:ui';

import 'app_window_geometry.dart';

/// What a press of the main button in a window needs from the window.
abstract interface class AppPressHost {
  /// Whether the press at [at] is on the window's own title bar, which the system
  /// drags. Asks the other computer.
  Future<bool> probe(Offset at);

  /// Sends the main button going [down] or up at [at] (a position of the other
  /// computer's pixels), and where the pointer is.
  void sendButton(Offset at, {required bool down});
  void sendMove(Offset at);

  /// The system takes the gesture over, which moves the window.
  void startNativeDrag();

  /// A double click on the title bar: the window is maximised or put back.
  void toggleMaximized();
}

enum _Route { idle, probing, waiting, dragging, forwarding }

/// Decides where one press of the main button goes: to the other computer (the
/// press, the moves and the release, as they are), or to the system, which drags the
/// window by what it takes to be the title bar.
///
/// A press in the top part of a window is first asked about, as the other computer
/// knows what is a title bar and this side does not. While the answer is on its way
/// nothing is sent. If it is a title bar, the press waits until the pointer has moved
/// as far as a drag needs, and then the window is dragged by the system and no press
/// is sent at all; released before that, it was a click, which is sent whole (two of
/// them in a row maximise the window, as on any title bar). If it is not, the press
/// is sent now, as it was, followed by the moves that were held back and, if the
/// button is up already, the release.
class AppWindowPress {
  AppWindowPress(this._host, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final AppPressHost _host;
  final DateTime Function() _clock;
  _Route _route = _Route.idle;
  Offset _downAt = Offset.zero;
  Offset _last = Offset.zero;
  bool _silent = false;
  bool _released = false;
  Offset _releasedAt = Offset.zero;
  int _generation = 0;
  DateTime? _clickTime;
  Offset _clickAt = Offset.zero;

  /// How long to wait for the answer to a question about the title bar.
  static const Duration probeLimit = Duration(milliseconds: 600);

  /// The button is down and not sent (yet): the system may take it.
  bool get holding => _route == _Route.probing || _route == _Route.waiting;

  /// The system is dragging the window.
  bool get dragging => _route == _Route.dragging;

  bool get forwarding => _route == _Route.forwarding;

  /// The main button went down at [at]. With [maybeTitle] it may be on the title bar
  /// (it is asked); with [viewOnly] nothing is ever sent, so the top part of the window
  /// is where it is dragged by without asking.
  void down(Offset at, {required bool maybeTitle, required bool viewOnly}) {
    if (_route != _Route.idle) cancel();
    _downAt = at;
    _last = at;
    _released = false;
    _silent = viewOnly;
    if (viewOnly) {
      _route = maybeTitle ? _Route.waiting : _Route.idle;
      return;
    }
    if (!maybeTitle) {
      _route = _Route.forwarding;
      _host.sendButton(at, down: true);
      return;
    }
    _route = _Route.probing;
    final generation = ++_generation;
    _host
        .probe(at)
        .timeout(probeLimit)
        .then<void>(
          (native) => _answered(generation, native),
          onError: (Object _) => _answered(generation, false),
        );
  }

  void _answered(int generation, bool native) {
    if (generation != _generation || _route != _Route.probing) return;
    if (native) {
      if (_released) {
        _route = _Route.idle;
        _click(_downAt, _releasedAt);
      } else {
        _route = _Route.waiting;
        if ((_last - _downAt).distance >= kAppDragThresholdPx) _drag();
      }
      return;
    }
    // Not the system's title bar: the press goes as it was, late.
    _route = _released ? _Route.idle : _Route.forwarding;
    _host.sendButton(_downAt, down: true);
    if (_last != _downAt) _host.sendMove(_last);
    if (_released) _host.sendButton(_releasedAt, down: false);
  }

  /// The pointer moved, with the main button down or not.
  void move(Offset at) {
    _last = at;
    switch (_route) {
      case _Route.idle:
        _host.sendMove(at);
      case _Route.forwarding:
        _host.sendMove(at);
      case _Route.waiting:
        if ((at - _downAt).distance >= kAppDragThresholdPx) _drag();
      case _Route.probing || _Route.dragging:
        break;
    }
  }

  void _drag() {
    _route = _Route.dragging;
    _clickTime = null;
    _host.startNativeDrag();
  }

  /// The main button went up at [at].
  void up(Offset at) {
    _last = at;
    switch (_route) {
      case _Route.probing:
        _released = true;
        _releasedAt = at;
      case _Route.waiting:
        _route = _Route.idle;
        _click(_downAt, at);
      case _Route.forwarding:
        _route = _Route.idle;
        _host.sendButton(at, down: false);
      case _Route.dragging || _Route.idle:
        break;
    }
  }

  /// The runner finished handling the gesture handed over for a native drag.
  void nativeDragEnded() {
    if (_route == _Route.dragging) _route = _Route.idle;
  }

  /// The pointer moved with no button down.
  void hover(Offset at) {
    _last = at;
    if (_route == _Route.idle) _host.sendMove(at);
  }

  /// The press is called off (the window lost the pointer or the keyboard, the
  /// session went): a button that was sent is let go.
  void cancel() {
    _generation++;
    if (_route == _Route.forwarding) _host.sendButton(_last, down: false);
    _route = _Route.idle;
  }

  /// Forgets a press that the remote host released to start a local file drag.
  void handoff() {
    _generation++;
    _route = _Route.idle;
  }

  void _click(Offset downAt, Offset upAt) {
    final now = _clock();
    final before = _clickTime;
    if (before != null &&
        now.difference(before) <= kAppDoubleClickTime &&
        (downAt - _clickAt).distance <= kAppDoubleClickSlopPx) {
      _clickTime = null;
      _host.toggleMaximized();
      return;
    }
    _clickTime = now;
    _clickAt = downAt;
    if (_silent) return;
    _host.sendButton(downAt, down: true);
    _host.sendButton(upAt, down: false);
  }
}
