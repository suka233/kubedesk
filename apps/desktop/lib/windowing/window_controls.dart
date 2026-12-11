import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:kd_bridge/kd_bridge.dart' show RemoteSession;

import 'workspace.dart';

/// What the content of a window can ask of its host window. Provided by the
/// window shell through [WindowScope]; widgets under test get
/// [WindowControls.fallback].
abstract class WindowControls {
  /// Flutter view identifier of the window.
  int get viewId;

  /// True while the window has keyboard focus.
  ValueListenable<bool> get focused;

  /// True while the window is in full screen.
  ValueListenable<bool> get fullscreen;
  Future<void> setFullscreen(bool value);

  /// Closes the tab with [tabId]; the window closes with its last tab.
  void closeTab(String tabId);

  /// Opens (or brings forward) the tab with the camera of [session], named
  /// [title]. Closing that tab runs [onClose] and leaves the session alone.
  void openCameraTab(
    RemoteSession session, {
    required String title,
    required FutureOr<void> Function() onClose,
  });

  /// Opens a window that shows only display [displayId] of [session], named
  /// [title]; the display's window that is open already is brought forward.
  /// Closing the window runs [onClose], and ends the session if it was the last
  /// view of it. Returns false when no window could be opened.
  Future<bool> openDisplayWindow(
    RemoteSession session, {
    required int displayId,
    required String title,
    required FutureOr<void> Function() onClose,
  });

  /// Opens a display in this window, moving its existing tab here if needed.
  Future<bool> openDisplayTab(
    RemoteSession session, {
    required int displayId,
    required String title,
    required FutureOr<void> Function() onClose,
    required bool activate,
  });

  /// Opens a window that shows one application of the other computer, named
  /// [title] and drawn with [icon] where there is one; the application's window
  /// that is open already is brought forward. Closing the window runs [onClose],
  /// and ends the session if it was the last view of it. Returns false when no
  /// window could be opened.
  Future<bool> openAppViewWindow(
    RemoteSession session, {
    required String title,
    Uint8List? icon,
    int? catalogId,
    required FutureOr<void> Function() onClose,
  });

  /// Brings the tab that shows [session] itself forward, in the window it is in
  /// (it is opened again in the main window where it was closed).
  void showSessionTab(RemoteSession session);

  /// Controls that do nothing, for tests and previews.
  static final WindowControls fallback = _FallbackWindowControls();
}

class _FallbackWindowControls implements WindowControls {
  final ValueNotifier<bool> _focused = ValueNotifier(true);
  final ValueNotifier<bool> _fullscreen = ValueNotifier(false);

  @override
  int get viewId => 0;
  @override
  ValueListenable<bool> get focused => _focused;
  @override
  ValueListenable<bool> get fullscreen => _fullscreen;
  @override
  Future<void> setFullscreen(bool value) async => _fullscreen.value = value;
  @override
  void closeTab(String tabId) {}
  @override
  void openCameraTab(
    RemoteSession session, {
    required String title,
    required FutureOr<void> Function() onClose,
  }) {}
  @override
  Future<bool> openDisplayWindow(
    RemoteSession session, {
    required int displayId,
    required String title,
    required FutureOr<void> Function() onClose,
  }) async => false;
  @override
  Future<bool> openDisplayTab(
    RemoteSession session, {
    required int displayId,
    required String title,
    required FutureOr<void> Function() onClose,
    required bool activate,
  }) async => false;
  @override
  Future<bool> openAppViewWindow(
    RemoteSession session, {
    required String title,
    Uint8List? icon,
    int? catalogId,
    required FutureOr<void> Function() onClose,
  }) async => false;
  @override
  void showSessionTab(RemoteSession session) {}
}

/// Gives descendants of a window shell access to [WindowControls] and, below
/// a tab, to that tab.
class WindowScope extends InheritedWidget {
  const WindowScope({super.key, required this.controls, required super.child});

  final WindowControls controls;

  static WindowControls of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WindowScope>()?.controls ??
      WindowControls.fallback;

  @override
  bool updateShouldNotify(WindowScope oldWidget) => controls != oldWidget.controls;
}

/// Tells tab content whether it is the visible tab of its window.
class TabScope extends InheritedWidget {
  const TabScope({
    super.key,
    required this.tab,
    required this.active,
    required super.child,
  });

  final TabState tab;
  final bool active;

  static TabScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<TabScope>();

  /// True when there is no surrounding tab (tests, previews).
  static bool isActive(BuildContext context) => maybeOf(context)?.active ?? true;

  @override
  bool updateShouldNotify(TabScope old) => tab != old.tab || active != old.active;
}
