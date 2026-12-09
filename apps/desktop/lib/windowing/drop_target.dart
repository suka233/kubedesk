import 'package:flutter/painting.dart';

import 'window_host.dart';

/// What releasing the dragged tab at the current pointer position would do.
enum DropKind {
  /// Over a window that takes no tabs; releasing does nothing.
  none,

  /// Over the window the tab came from; the tab is reordered in place.
  reorder,

  /// Over another of our windows; the tab moves into it.
  merge,

  /// Over empty screen or another application; the tab gets a new window.
  newWindow,
}

/// Result of [resolveDrop].
class DropResolution {
  const DropResolution(this.kind, {this.window});

  final DropKind kind;

  /// The window under the pointer for [DropKind.reorder] and [DropKind.merge].
  final ScreenWindow? window;

  static const outside = DropResolution(DropKind.newWindow);
  static const nothing = DropResolution(DropKind.none);

  @override
  bool operator ==(Object other) =>
      other is DropResolution && other.kind == kind && other.window?.viewId == window?.viewId;

  @override
  int get hashCode => Object.hash(kind, window?.viewId);
}

/// Decides where a tab dragged from [sourceViewId] would land.
///
/// [frontToBack] lists every visible window, topmost first, including windows
/// of other applications ([WindowKind.foreign]) so that something covering one
/// of our windows is respected. Only the topmost window containing [pointer]
/// counts; the source window is a valid target (it means "reorder").
DropResolution resolveDrop({
  required Offset pointer,
  required List<ScreenWindow> frontToBack,
  required int sourceViewId,
}) {
  for (final w in frontToBack) {
    if (!w.frame.contains(pointer)) continue;
    if (w.kind == WindowKind.foreign) return DropResolution.outside;
    if (w.kind == WindowKind.aux || w.kind.isRemoteApp) return DropResolution.nothing;
    if (w.viewId == sourceViewId) {
      return DropResolution(DropKind.reorder, window: w);
    }
    return DropResolution(DropKind.merge, window: w);
  }
  return DropResolution.outside;
}
