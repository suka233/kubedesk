import 'package:flutter/services.dart';

/// The Esc that leaves full screen: the second of two within a second.
///
/// The first Esc is an ordinary key and goes to the other computer. The second
/// is taken by the window, which has to say so before the key reaches the
/// picture, because the picture must not send it on: the other computer then
/// sees the pair as the one press that it was.
abstract final class ExitFullscreenKey {
  static KeyEvent? _taken;

  /// Marks [event] as the key that leaves full screen.
  static void take(KeyEvent event) => _taken = event;

  /// Whether [event] is the key that leaves full screen.
  static bool takes(KeyEvent event) => identical(_taken, event);
}
