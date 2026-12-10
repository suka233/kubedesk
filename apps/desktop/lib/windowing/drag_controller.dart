import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'drop_target.dart';
import 'window_host.dart';
import 'workspace.dart';

/// Answers where, in a window's tab strip, a pointer position falls. Each
/// window's strip registers one so a dragged tab can be placed precisely.
abstract class StripGeometry {
  /// Slot index for [local] (logical pixels in the window), or null when the
  /// pointer is not over the strip.
  int? indexAt(Offset local);

  /// Centre of the tab with [tabId] in logical pixels of the window, or null
  /// when that tab is not in this strip.
  Offset? tabCenter(String tabId);
}

/// State of a tab drag, shared by all windows.
///
/// Every window's shell listens to this controller, so highlighting a target
/// window or hiding the lifted tab needs no cross-window messaging.
class DragController extends ChangeNotifier {
  DragController(this.workspace);

  final Workspace workspace;
  final Map<int, StripGeometry> _strips = {};

  TabState? _tab;
  int _sourceViewId = -1;
  int _originalIndex = 0;
  DropResolution _resolution = DropResolution.nothing;
  Offset _pointer = Offset.zero;
  bool _busy = false;
  bool _dirty = false;
  bool _ghostShown = false;
  bool _ending = false;
  bool _wantedNewWindow = false;
  double _sourceScale = 1;

  bool get active => _tab != null;
  TabState? get tab => _tab;
  int get sourceViewId => _sourceViewId;
  DropResolution get resolution => _resolution;

  /// Pointer position in screen units.
  Offset get pointer => _pointer;

  /// View id of the window under the pointer when it is one of ours.
  int? get hoverViewId => _resolution.window?.viewId;

  /// The pointer in logical pixels of the window it is over.
  Offset? get hoverLocal => _resolution.window?.toLocal(_pointer);

  /// The window that should show the "drop here" highlight, if any.
  int? get mergeTargetViewId => _resolution.kind == DropKind.merge ? hoverViewId : null;

  /// Centre of a tab in window logical pixels (used by the development driver
  /// and tests to know where to press).
  Offset? tabCenter(int viewId, String tabId) => _strips[viewId]?.tabCenter(tabId);

  void registerStrip(int viewId, StripGeometry geometry) => _strips[viewId] = geometry;

  void unregisterStrip(int viewId, StripGeometry geometry) {
    if (_strips[viewId] == geometry) _strips.remove(viewId);
  }

  /// Starts dragging [tab] out of the window [viewId].
  Future<void> begin(TabState tab, int viewId, {Offset? local}) async {
    if (active || tab.isHome) return;
    _tab = tab;
    _sourceViewId = viewId;
    _originalIndex = workspace.windowByView(viewId)?.indexOf(tab.id) ?? 0;
    _resolution = DropResolution.nothing;
    HardwareKeyboard.instance.addHandler(_onKey);
    notifyListeners();
    await update(local: local);
  }

  bool _onKey(KeyEvent e) {
    if (active && e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
      cancel();
      return true;
    }
    return false;
  }

  /// Re-reads the pointer and windows and updates the drop target. Calls that
  /// arrive while one is running are merged into a single follow-up.
  Future<void> update({Offset? local}) async {
    if (!active) return;
    if (!workspace.capabilities.screenPositions) {
      // Wayland supplies view-local events while the pointer is grabbed.
      final index = local == null ? null : _strips[_sourceViewId]?.indexAt(local);
      if (index != null) workspace.reorderTab(_tab!.id, index);
      return;
    }
    if (_busy) {
      _dirty = true;
      return;
    }
    _busy = true;
    try {
      do {
        _dirty = false;
        final snap = await workspace.host.snapshot();
        if (!active || _ending) break;
        _apply(snap);
      } while (_dirty && active);
    } finally {
      _busy = false;
    }
  }

  /// Without window support, "new window" degrades to "nothing"; the release
  /// then tells the user why.
  DropResolution _resolve(ScreenSnapshot snap) {
    final r = resolveDrop(
      pointer: snap.pointer,
      frontToBack: snap.windows,
      sourceViewId: _sourceViewId,
    );
    _wantedNewWindow = r.kind == DropKind.newWindow;
    if (_wantedNewWindow && !workspace.canCreateWindows) {
      return DropResolution.nothing;
    }
    // The window of a remote app takes no tabs: it is that app and nothing else.
    if (r.kind == DropKind.merge &&
        (workspace.windowByView(r.window!.viewId)?.immersive ?? false)) {
      return DropResolution.nothing;
    }
    return r;
  }

  void _apply(ScreenSnapshot snap) {
    _pointer = snap.pointer;
    _sourceScale = snap.byViewId(_sourceViewId)?.scale ?? _sourceScale;
    _resolution = _resolve(snap);
    if (_resolution.kind == DropKind.reorder) _liveReorder();
    _syncGhost();
    notifyListeners();
  }

  void _liveReorder() {
    final local = hoverLocal;
    final tab = _tab;
    if (local == null || tab == null) return;
    final index = _strips[_sourceViewId]?.indexAt(local);
    if (index != null) workspace.reorderTab(tab.id, index);
  }

  void _syncGhost() {
    final want = _resolution.kind == DropKind.newWindow && workspace.capabilities.ghost;
    if (want == _ghostShown) return;
    _ghostShown = want;
    unawaited(
      want ? workspace.host.showGhost(_tab?.title ?? '') : workspace.host.hideGhost(),
    );
  }

  /// Finishes the drag: performs the move or tear-off the pointer is over.
  Future<void> end({Offset? local}) async {
    final tab = _tab;
    if (tab == null) return;
    if (!workspace.capabilities.screenPositions) {
      await update(local: local);
      _reset();
      return;
    }
    _ending = true;
    // Wait for a running update, then read the final position once more.
    while (_busy) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    try {
      _applyFinal(await workspace.host.snapshot());
    } on Object {
      // Keep the last known target.
    }
    final resolution = _resolution;
    final pointer = _pointer;
    final wantedNewWindow = _wantedNewWindow;
    final scale = _sourceScale;
    _reset();
    if (wantedNewWindow && !workspace.canCreateWindows) {
      workspace.newWindowUnsupported.value++;
    }
    switch (resolution.kind) {
      case DropKind.merge:
        final target = resolution.window!;
        final index = _strips[target.viewId]?.indexAt(target.toLocal(pointer));
        await workspace.moveTab(tab.id, target.viewId, index: index);
      case DropKind.newWindow:
        // Place the new window so the pointer sits over its first tab.
        final caps = workspace.capabilities;
        // (logical pixels of the source window, converted to screen units).
        final anchor = Offset(caps.leadingInset + 70, caps.chromeHeight / 2) * scale;
        await workspace.detachTab(tab.id, topLeft: pointer - anchor);
      case DropKind.reorder:
      case DropKind.none:
        break;
    }
  }

  void _applyFinal(ScreenSnapshot snap) {
    _pointer = snap.pointer;
    _sourceScale = snap.byViewId(_sourceViewId)?.scale ?? _sourceScale;
    _resolution = _resolve(snap);
  }

  /// Abandons the drag without changing anything.
  void cancel() {
    final tab = _tab;
    if (tab == null) return;
    _ending = true;
    // Undo a live reorder.
    if (workspace.windowOfTab(tab.id)?.viewId == _sourceViewId) {
      workspace.reorderTab(tab.id, _originalIndex);
    }
    _reset();
  }

  void _reset() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    if (_ghostShown) unawaited(workspace.host.hideGhost());
    _ghostShown = false;
    _tab = null;
    _sourceViewId = -1;
    _resolution = DropResolution.nothing;
    _dirty = false;
    _ending = false;
    notifyListeners();
  }
}
