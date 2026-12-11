import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'app_window_geometry.dart';

/// The longest a window is taken to wait for the picture of its new size. A picture that
/// has not come by then is not going to; the island does not go on saying it is waiting.
const Duration kAppWindowPictureWait = Duration(seconds: 6);

/// Whether the picture a window shows is still the one of its old size.
///
/// Window geometry can arrive before its video. The old picture stays stretched until the
/// decoder produces the new capture size or [timeout] elapses.
class AppWindowPictureWait extends ChangeNotifier {
  AppWindowPictureWait({this.timeout = kAppWindowPictureWait});

  /// How long to wait for a picture at the most.
  final Duration timeout;

  Size? _size;
  Size? _pictureSize;
  bool _waiting = false;
  Timer? _timer;

  /// The picture shown is not yet the one of the window's size.
  bool get waiting => _waiting;

  /// Begins waiting when the window's content changes size. The expected [pictureSize] can
  /// include content outside the window, such as a menu, or capture padding.
  void sizeIs(Size size, {Size? pictureSize}) {
    final before = _size;
    _size = size;
    _pictureSize = pictureSize ?? size;
    if (before == null || sameWindowSize(before, size)) return;
    _timer?.cancel();
    _timer = Timer(timeout, _end);
    if (!_waiting) {
      _waiting = true;
      notifyListeners();
    }
  }

  /// The window has no picture to wait for (it is paused, or it has no stream).
  void noPicture() {
    _size = null;
    _pictureSize = null;
    _end();
  }

  /// The latest decoded frame dimensions for this window's current stream.
  void sampled(Size? decodedSize) {
    if (_waiting && decodedSize == _pictureSize) _end();
  }

  void _end() {
    _timer?.cancel();
    _timer = null;
    if (!_waiting) return;
    _waiting = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
