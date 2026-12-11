import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'app_window_geometry.dart';

/// The longest a window is taken to wait for the picture of its new size. A picture that
/// has not come by then is not going to; the island does not go on saying it is waiting.
const Duration kAppWindowPictureWait = Duration(seconds: 6);

/// Whether the picture a window shows is still the one of its old size.
///
/// The other computer tells the window its new size (in the list of its windows) as soon as
/// the window has it, and that is before the first picture of that size: the picture is sent
/// after it, and on a slow link it is some seconds behind. Until it is there the old picture
/// is shown, stretched to the new size. The size of the picture that has come is not told to
/// this side, so it is gone by what is: the window waits from the moment its size changes
/// until the first sample of the pictures that came in on its stream after that has one in
/// it (or [timeout], if none does).
///
/// A window whose content does not move is sent a picture when it changes and not otherwise,
/// so the first picture after a resize is the one that ends the wait. A window whose content
/// moves keeps getting pictures of the old size for a while after the new size is told; the
/// first sample may have only those in it, and the wait ends a little early. (That is as
/// well as it can be told from here.)
class AppWindowPictureWait extends ChangeNotifier {
  AppWindowPictureWait({this.timeout = kAppWindowPictureWait});

  /// How long to wait for a picture at the most.
  final Duration timeout;

  Size? _size;
  bool _waiting = false;
  Timer? _timer;

  /// The picture shown is not yet the one of the window's size.
  bool get waiting => _waiting;

  /// The window is [size] now (pixels, as the other computer has it). Where it is not the
  /// size it was, the wait begins; the first size told is the one the picture comes with.
  void sizeIs(Size size) {
    final before = _size;
    _size = size;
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
    _end();
  }

  /// A sample of the pictures that came in has come: [fps] is how many of this window's
  /// stream a second, null where it has none to tell of.
  void sampled(double? fps) {
    if (_waiting && fps != null && fps > 0) _end();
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
