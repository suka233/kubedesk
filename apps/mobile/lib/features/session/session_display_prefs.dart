import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// The display choices of one session. They start from the saved settings and
/// change only this session: the options sheet edits them, the settings never
/// hear of it.
class SessionDisplayPrefs extends ChangeNotifier {
  SessionDisplayPrefs(AppSettings defaults)
    : _showRemoteCursor = defaults.showRemoteCursor,
      _swapMouseButtons = defaults.swapMouseButtons;

  bool _showRemoteCursor;
  bool _swapMouseButtons;

  /// Draw the cursor on the picture.
  bool get showRemoteCursor => _showRemoteCursor;
  set showRemoteCursor(bool value) {
    if (value == _showRemoteCursor) return;
    _showRemoteCursor = value;
    notifyListeners();
  }

  /// Left and right clicks are exchanged: a tap acts as a right click and a
  /// two-finger tap as a left click.
  bool get swapMouseButtons => _swapMouseButtons;
  set swapMouseButtons(bool value) {
    if (value == _swapMouseButtons) return;
    _swapMouseButtons = value;
    notifyListeners();
  }
}
