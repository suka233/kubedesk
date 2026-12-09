import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart' show NativeKubeDeskClient;

import '../../../windowing/window_host.dart';
import '../remote_keyboard.dart';

/// The keyboard of one window of a remote app: the keys of the focused window, and the
/// text the input method of this computer composes for it, sent to the other computer
/// the way a session picture does (see [RemoteKeyboard]). Where the other computer's
/// own input method composes, this computer's is kept out of the window.
class AppWindowKeys {
  AppWindowKeys(RemoteSession session) : _keyboard = RemoteKeyboard(session: session) {
    _ime = ImeBridge(keyboard: _keyboard);
  }

  static int _nextOwner = 0;

  final RemoteKeyboard _keyboard;
  late final ImeBridge _ime;
  final int _owner = ++_nextOwner;
  int? _suppressedView;
  bool _live = false;

  bool get live => _live;

  /// Handles a key of the window; ignored (it goes on) while the window does not send.
  KeyEventResult handle(KeyEvent event) =>
      _live ? _keyboard.handleKeyEvent(event) : KeyEventResult.ignored;

  /// Tells whether the window's keys go to the other computer now, and whose input
  /// method composes the text. [viewId] is the view of the window.
  void update({required bool live, required InputMethodMode mode, required int viewId}) {
    final lost = _live && !live;
    _live = live;
    if (live && mode == InputMethodMode.local) {
      _suppress(null);
      _ime.attach(viewId: viewId);
    } else {
      _ime.detach();
      _suppress(live && defaultTargetPlatform == TargetPlatform.windows ? viewId : null);
    }
    if (lost) _keyboard.releaseAll();
  }

  /// Where the caret is, so that the candidate window of the input method opens next
  /// to it: [caret] is in the space of the box that has [size] and [transform] to the
  /// window.
  void place({required Size size, required Matrix4 transform, required Rect caret}) {
    if (!_ime.attached) return;
    _ime.updateGeometry(size: size, transform: transform, caret: caret);
  }

  /// A caret box of the usual size at [at].
  static Rect caretAt(Offset at, Size bounds) {
    final x = at.dx.clamp(0.0, math.max(0.0, bounds.width - 2)).toDouble();
    final y = at.dy.clamp(0.0, math.max(0.0, bounds.height - 20)).toDouble();
    return Rect.fromLTWH(x, y, 2, 20);
  }

  /// Fits a reported caret into the visible surface while keeping a usable width.
  static Rect fitCaret(Rect caret, Rect bounds) {
    final width = caret.width.clamp(math.min(1.0, bounds.width), bounds.width).toDouble();
    final height = caret.height.clamp(math.min(1.0, bounds.height), bounds.height).toDouble();
    return Rect.fromLTWH(
      caret.left.clamp(bounds.left, bounds.right - width),
      caret.top.clamp(bounds.top, bounds.bottom - height),
      width,
      height,
    );
  }

  void dispose() {
    _ime.detach();
    _suppress(null);
    _keyboard.dispose();
  }

  void _suppress(int? viewId) {
    final before = _suppressedView;
    if (before == viewId) return;
    _suppressedView = viewId;
    if (before != null) unawaited(_setSuppressed(before, false));
    if (viewId != null) unawaited(_setSuppressed(viewId, true));
  }

  Future<void> _setSuppressed(int viewId, bool suppressed) async {
    final diagnostic = 'event=system_ime view_id=$viewId suppressed=$suppressed';
    try {
      final applied = await NativeWindowHost.setImeSuppressed(viewId, _owner, suppressed);
      NativeKubeDeskClient.logViewerIme('$diagnostic applied=$applied');
    } on PlatformException catch (error) {
      NativeKubeDeskClient.logViewerIme('$diagnostic error=${error.code}');
    } on MissingPluginException {
      NativeKubeDeskClient.logViewerIme('$diagnostic error=missing_channel');
    }
  }
}
