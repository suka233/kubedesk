import 'package:flutter/services.dart' show Uint8List;
import 'package:flutter/widgets.dart' show Offset, Size, immutable;

import 'window_host.dart';

export 'window_host.dart' show RemoteAppWindowState;

/// Whether a view hosts an application window or its owned popup.
enum RemoteAppWindowRole { window, popup }

/// The appearance and placement of one native remote app view.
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
  final Size contentSizePx;
  final double cornerRadiusPx;

  /// Required for popups. Identifies a live top-level remote app view.
  final int? ownerViewId;

  /// The top-left in physical screen pixels, with y increasing downwards.
  /// Required for popups. Null centres a new window or leaves its position
  /// alone when updating it.
  final Offset? screenPositionPx;

  CreateWindowSpec _toHostSpec() {
    final popup = role == RemoteAppWindowRole.popup;
    return CreateWindowSpec(
      kind: popup ? WindowKind.remoteAppPopup : WindowKind.remoteApp,
      size: contentSizePx,
      topLeft: screenPositionPx,
      title: title,
      resizable: !popup,
      minimizable: !popup,
      activate: !popup,
      cornerRadiusPx: cornerRadiusPx,
      ownerViewId: ownerViewId,
      iconPng: iconPng,
    );
  }
}

/// An event from one native remote app view.
sealed class RemoteAppWindowEvent {
  const RemoteAppWindowEvent(this.viewId);
  final int viewId;
}

/// The native content's top-left position in physical screen pixels.
class RemoteAppWindowMoved extends RemoteAppWindowEvent {
  const RemoteAppWindowMoved(super.viewId, this.screenPositionPx);
  final Offset screenPositionPx;
}

/// The content's backing pixel size and the current pixel ratio.
class RemoteAppWindowResized extends RemoteAppWindowEvent {
  const RemoteAppWindowResized(super.viewId, this.contentSizePx, this.scale);
  final Size contentSizePx;
  final double scale;
}

/// A change in the native window's presentation state.
class RemoteAppWindowStateChanged extends RemoteAppWindowEvent {
  const RemoteAppWindowStateChanged(super.viewId, this.state);
  final RemoteAppWindowState state;
}

/// The top-level window gained or lost keyboard focus.
class RemoteAppWindowActivated extends RemoteAppWindowEvent {
  const RemoteAppWindowActivated(super.viewId, this.active);
  final bool active;
}

/// The user asked to close the window. Call [RemoteAppWindows.close] when ready.
class RemoteAppWindowCloseRequested extends RemoteAppWindowEvent {
  const RemoteAppWindowCloseRequested(super.viewId);
}

/// Native remote app windows on the same engine as the rest of the workspace.
abstract class RemoteAppWindows {
  /// Uses the workspace's existing host and its window event stream.
  factory RemoteAppWindows(WindowHost host) = _HostedRemoteAppWindows;

  /// Opens a native window and returns its Flutter view id.
  Future<int> open(RemoteAppWindowSpec spec);

  /// Updates the view's spec. Its role is fixed for the lifetime of the view.
  /// Maximized, minimized and fullscreen windows keep their OS-managed bounds.
  Future<void> update(int viewId, RemoteAppWindowSpec spec);

  Future<void> close(int viewId);
  Future<void> moveBy(int viewId, Offset deltaPx);
  Future<void> setState(int viewId, RemoteAppWindowState state);

  /// Hands the current primary-button gesture to the native window manager.
  Future<void> startNativeDrag(int viewId);

  Future<void> activate(int viewId);

  /// A broadcast stream. Subscribe before [open] to observe initial events.
  Stream<RemoteAppWindowEvent> get events;
}

class _HostedRemoteAppWindows implements RemoteAppWindows {
  _HostedRemoteAppWindows(this._host);

  final WindowHost _host;

  @override
  Future<int> open(RemoteAppWindowSpec spec) => _host.createWindow(spec._toHostSpec());

  @override
  Future<void> update(int viewId, RemoteAppWindowSpec spec) =>
      _host.updateRemoteAppWindow(viewId, spec._toHostSpec());

  @override
  Future<void> close(int viewId) => _host.closeWindow(viewId);

  @override
  Future<void> moveBy(int viewId, Offset deltaPx) => _host.moveRemoteAppWindowBy(viewId, deltaPx);

  @override
  Future<void> setState(int viewId, RemoteAppWindowState state) =>
      _host.setRemoteAppWindowState(viewId, state);

  @override
  Future<void> startNativeDrag(int viewId) => _host.startWindowDrag(viewId);

  @override
  Future<void> activate(int viewId) => _host.focusWindow(viewId);

  @override
  late final Stream<RemoteAppWindowEvent> events = _host.events.expand(_remoteEvents);

  Iterable<RemoteAppWindowEvent> _remoteEvents(WindowEvent event) sync* {
    switch (event) {
      case WindowGeometryChanged(:final viewId, :final screenPositionPx, :final resize):
        if (screenPositionPx != null) yield RemoteAppWindowMoved(viewId, screenPositionPx);
        if (resize != null) {
          yield RemoteAppWindowResized(viewId, resize.contentSizePx, resize.scale);
        }
      case WindowStateChanged(:final viewId, :final state):
        yield RemoteAppWindowStateChanged(viewId, state);
      case WindowFocusChanged(:final viewId, :final focused, remoteApp: true):
        yield RemoteAppWindowActivated(viewId, focused);
      case WindowCloseRequested(:final viewId, remoteApp: true):
        yield RemoteAppWindowCloseRequested(viewId);
      default:
        break;
    }
  }
}
