// The native window layer the windows of a remote app are made of, as this part of the
// interface needs it. Everything about the windows goes through [RemoteAppWindows]: how
// they are made and drawn on the screen is for the layer below, which tells back what
// the user did to them.
import 'dart:ui';

import 'package:flutter/foundation.dart';

/// What a native window of a remote app is.
enum RemoteAppWindowRole {
  /// A window of the app: no title bar of the system, a task bar button of its own.
  window,

  /// A menu, drop-down list or tool tip that reaches out of its window: owned by
  /// that window, over it, never takes the keyboard and has no task bar button.
  popup,
}

enum RemoteAppWindowState { normal, minimized, maximized, fullscreen }

/// What a native window is asked to be.
@immutable
class RemoteAppWindowSpec {
  const RemoteAppWindowSpec({
    required this.role,
    required this.title,
    this.iconPng,
    required this.contentSizePx,
    this.cornerRadiusPx = 0,
    this.ownerViewId,
    this.screenPositionPx,
  });

  final RemoteAppWindowRole role;
  final String title;
  final Uint8List? iconPng;

  /// The size of the window's content, in physical pixels.
  final Size contentSizePx;

  /// The radius of the window's corners in physical pixels; 0 is square.
  final double cornerRadiusPx;

  /// The view of the window a popup belongs to.
  final int? ownerViewId;

  /// Where the window's content starts on the screen, in physical pixels. A popup
  /// needs it; a window may leave it to the system.
  final Offset? screenPositionPx;
}

/// What happened to a native window of a remote app.
sealed class RemoteAppWindowEvent {
  const RemoteAppWindowEvent(this.viewId);

  final int viewId;
}

class RemoteAppWindowMoved extends RemoteAppWindowEvent {
  const RemoteAppWindowMoved(super.viewId, this.screenPositionPx);

  final Offset screenPositionPx;
}

class RemoteAppWindowResized extends RemoteAppWindowEvent {
  const RemoteAppWindowResized(super.viewId, this.contentSizePx, this.scale);

  final Size contentSizePx;
  final double scale;
}

class RemoteAppWindowStateChanged extends RemoteAppWindowEvent {
  const RemoteAppWindowStateChanged(super.viewId, this.state);

  final RemoteAppWindowState state;
}

class RemoteAppWindowActivated extends RemoteAppWindowEvent {
  const RemoteAppWindowActivated(super.viewId, this.active);

  final bool active;
}

class RemoteAppWindowCloseRequested extends RemoteAppWindowEvent {
  const RemoteAppWindowCloseRequested(super.viewId);
}

/// The native windows of the remote apps. A window is a Flutter view; what it shows
/// is registered for its view ID (see `RemoteAppViewRegistry`).
abstract class RemoteAppWindows {
  /// Opens a window and returns the ID of its view.
  Future<int> open(RemoteAppWindowSpec spec);
  Future<void> update(int viewId, RemoteAppWindowSpec spec);
  Future<void> close(int viewId);

  /// Moves the window by [deltaPx] physical pixels from where it is.
  Future<void> moveBy(int viewId, Offset deltaPx);
  Future<void> setState(int viewId, RemoteAppWindowState state);

  /// Hands the gesture that is under way (the main button is down) to the system, as
  /// a drag by the title bar.
  Future<void> startNativeDrag(int viewId);
  Future<void> activate(int viewId);
  Stream<RemoteAppWindowEvent> get events;
}
