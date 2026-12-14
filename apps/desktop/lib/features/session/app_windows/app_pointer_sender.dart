import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

typedef AppPointerSend =
    Future<void> Function(int streamId, int x, int y, AppViewPointerEvent event);

/// Sends the input of the windows one at a time, in the order it happened. Moves
/// that wait behind a send are folded into one (only where the pointer is now
/// matters), and so are wheel turns that follow each other. A button is never
/// dropped or reordered.
class AppPointerSender {
  AppPointerSender(this._send);

  final AppPointerSend _send;
  final Queue<_Item> _queue = Queue();
  bool _pumping = false;
  bool _disposed = false;

  /// While set, nothing is sent until it completes (or [barrierLimit] has
  /// passed): the window the input is for is being brought to the front, and a click
  /// that overtakes that goes to the wrong window.
  Future<void>? barrier;

  /// The longest a send waits for [barrier].
  static const Duration barrierLimit = Duration(milliseconds: 300);

  void move(int stream, int x, int y, {int? windowId}) {
    final last = _queue.isEmpty ? null : _queue.last;
    if (last != null &&
        last.event is AppViewPointerMove &&
        last.stream == stream &&
        last.event.windowId == windowId) {
      _queue
        ..removeLast()
        ..add(_Item(stream, x, y, AppViewPointerMove(windowId: windowId)));
    } else {
      _queue.add(_Item(stream, x, y, AppViewPointerMove(windowId: windowId)));
    }
    _pump();
  }

  void button(int stream, int x, int y, MouseButton button, {required bool down, int? windowId}) {
    _queue.add(_Item(stream, x, y, AppViewPointerButton(button, down: down, windowId: windowId)));
    _pump();
  }

  void wheel(int stream, int x, int y, double dx, double dy, {int? windowId}) {
    final last = _queue.isEmpty ? null : _queue.last;
    final event = last?.event;
    if (last != null &&
        event is AppViewPointerWheel &&
        last.stream == stream &&
        event.windowId == windowId &&
        event.pixels) {
      _queue
        ..removeLast()
        ..add(
          _Item(
            stream,
            x,
            y,
            AppViewPointerWheel(event.dx + dx, event.dy + dy, windowId: windowId),
          ),
        );
    } else {
      _queue.add(_Item(stream, x, y, AppViewPointerWheel(dx, dy, windowId: windowId)));
    }
    _pump();
  }

  /// Completes once everything queued so far is sent.
  Future<void> get idle async {
    while (_pumping || _queue.isNotEmpty) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  void dispose() {
    _disposed = true;
    _queue.clear();
  }

  void _pump() {
    if (_pumping || _disposed) return;
    _pumping = true;
    unawaited(_run());
  }

  Future<void> _run() async {
    try {
      while (_queue.isNotEmpty && !_disposed) {
        final wait = barrier;
        if (wait != null) {
          await wait.timeout(barrierLimit, onTimeout: () {}).catchError((Object _) {});
          if (identical(barrier, wait)) barrier = null;
          continue;
        }
        final item = _queue.removeFirst();
        try {
          await _send(item.stream, item.x, item.y, item.event);
        } on Object catch (error) {
          // The window or the session is gone, or the other computer refused: the
          // next input is not worse off for it.
          if (kDebugMode) debugPrint('remote app input not sent: $error');
        }
      }
    } finally {
      _pumping = false;
    }
  }
}

class _Item {
  const _Item(this.stream, this.x, this.y, this.event);

  final int stream;
  final int x;
  final int y;
  final AppViewPointerEvent event;
}
