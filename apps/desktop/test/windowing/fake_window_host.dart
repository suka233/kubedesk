import 'dart:async';
import 'dart:typed_data';
import 'dart:ui';

import 'package:kubedesk_desktop/windowing/window_host.dart';

/// In-memory [WindowHost] for tests. Windows are plain rectangles and the
/// pointer is set by the test.
class FakeWindowHost implements WindowHost {
  FakeWindowHost({
    this.caps = const WindowCapabilities(platform: 'windows', multiView: true),
    int firstViewId = 1,
  }) : _nextViewId = firstViewId;

  final WindowCapabilities caps;
  final _events = StreamController<WindowEvent>.broadcast();

  /// Windows front to back.
  final List<ScreenWindow> windows = [];
  Offset pointer = Offset.zero;
  int _nextViewId;

  final List<String> calls = [];
  final List<int> userClosedWindows = [];
  int emptyQuitChecks = 0;
  bool ghostVisible = false;
  final Map<int, String> titles = {};

  /// The title bars that the interface drew itself.
  final Map<int, TitleBarLayout> titleBars = {};
  final Map<int, Uint8List?> icons = {};
  final Map<int, CreateWindowSpec> remoteAppSpecs = {};
  final Map<int, RemoteAppWindowState> remoteAppStates = {};
  int? _focusedRemoteApp;

  void emit(WindowEvent e) => _events.add(e);

  Iterable<int> remoteViewsOf(WindowKind kind) => [
    for (final entry in remoteAppSpecs.entries)
      if (entry.value.kind == kind) entry.key,
  ];

  void moved(int viewId, Offset position) => _remoteGeometry(viewId, position: position);

  void resized(int viewId, Size size, {double scale = 2}) =>
      _remoteGeometry(viewId, size: size, scale: scale);

  void stateChanged(int viewId, RemoteAppWindowState state) {
    if (remoteAppSpecs[viewId]?.kind != WindowKind.remoteApp || remoteAppStates[viewId] == state) {
      return;
    }
    remoteAppStates[viewId] = state;
    emit(WindowStateChanged(viewId, state));
  }

  void activatedBy(int viewId, {bool active = true}) {
    if (remoteAppSpecs[viewId]?.kind == WindowKind.remoteApp) {
      _focusRemoteApp(active ? viewId : null);
    }
  }

  void closeRequested(int viewId) => emit(WindowCloseRequested(viewId, remoteApp: true));

  @override
  Stream<WindowEvent> get events => _events.stream;

  @override
  Future<WindowCapabilities> capabilities() async => caps;

  @override
  Future<int> createWindow(CreateWindowSpec spec) async {
    final id = _nextViewId++;
    final topLeft = spec.topLeft ?? const Offset(100, 100);
    final rect = topLeft & spec.size;
    windows.insert(
      0,
      ScreenWindow(
        viewId: id,
        kind: spec.kind.isRemoteApp || spec.kind == WindowKind.aux ? spec.kind : WindowKind.session,
        frame: rect,
        content: rect,
      ),
    );
    calls.add(spec.activate ? 'create:$id' : 'create:$id:quiet');
    if (spec.kind.isRemoteApp) {
      remoteAppSpecs[id] = spec;
      remoteAppStates[id] = RemoteAppWindowState.normal;
      titles[id] = spec.title;
      icons[id] = spec.iconPng;
      if (spec.kind == WindowKind.remoteApp && spec.activate) _focusRemoteApp(id);
      emit(
        WindowGeometryChanged(
          id,
          screenPositionPx: topLeft,
          resize: (contentSizePx: spec.size, scale: 1),
        ),
      );
    }
    return id;
  }

  @override
  Future<void> quitIfNoWindows() async {
    emptyQuitChecks++;
  }

  @override
  Future<void> closeWindow(int viewId, {bool userInitiated = false}) async {
    if (userInitiated) userClosedWindows.add(viewId);
    if (remoteAppSpecs.remove(viewId) != null) {
      for (final child in [
        for (final entry in remoteAppSpecs.entries)
          if (entry.value.ownerViewId == viewId) entry.key,
      ]) {
        await closeWindow(child);
      }
      if (_focusedRemoteApp == viewId) _focusRemoteApp(null);
      remoteAppStates.remove(viewId);
      emit(WindowClosed(viewId, remoteApp: true));
    }
    windows.removeWhere((w) => w.viewId == viewId);
    calls.add('close:$viewId');
  }

  @override
  Future<void> focusWindow(int viewId) async {
    final kind = remoteAppSpecs[viewId]?.kind;
    if (kind == WindowKind.remoteAppPopup) return;
    final i = windows.indexWhere((w) => w.viewId == viewId);
    if (i > 0) windows.insert(0, windows.removeAt(i));
    calls.add('focus:$viewId');
    _focusRemoteApp(kind == WindowKind.remoteApp ? viewId : null);
  }

  void _focusRemoteApp(int? viewId) {
    final previous = _focusedRemoteApp;
    if (viewId == previous) return;
    _focusedRemoteApp = viewId;
    if (previous != null) emit(WindowFocusChanged(previous, false, remoteApp: true));
    if (viewId != null) emit(WindowFocusChanged(viewId, true, remoteApp: true));
  }

  @override
  Future<void> setTitle(int viewId, String title) async => titles[viewId] = title;
  @override
  Future<void> setIcon(int viewId, Uint8List? png) async => icons[viewId] = png;
  @override
  Future<void> setFullscreen(int viewId, bool value) async =>
      calls.add('fullscreen:$viewId:$value');
  @override
  Future<void> setMinSize(int viewId, Size size) async {}

  @override
  Future<void> setContentSize(int viewId, Size size) async {
    calls.add('resize:$viewId:${size.width.round()}x${size.height.round()}');
    final i = windows.indexWhere((w) => w.viewId == viewId);
    if (i < 0) return;
    final w = windows[i];
    final r = w.content.topLeft & size;
    windows[i] = ScreenWindow(
      viewId: w.viewId,
      kind: w.kind,
      frame: r,
      content: r,
      scale: w.scale,
    );
  }

  @override
  Future<void> moveWindow(int viewId, Offset topLeft) async {
    calls.add('move:$viewId:${topLeft.dx.round()},${topLeft.dy.round()}');
    final i = windows.indexWhere((w) => w.viewId == viewId);
    if (i < 0) return;
    final w = windows[i];
    final r = topLeft & w.content.size;
    windows[i] = ScreenWindow(
      viewId: w.viewId,
      kind: w.kind,
      frame: r,
      content: r,
      scale: w.scale,
    );
  }

  @override
  Future<void> startWindowDrag(int viewId) async {
    if (remoteAppSpecs[viewId]?.kind != WindowKind.remoteAppPopup) calls.add('drag:$viewId');
  }

  @override
  Future<void> zoomWindow(int viewId) async => calls.add('zoom:$viewId');

  @override
  Future<({bool focused, bool maximized})?> setTitleBar(int viewId, TitleBarLayout layout) async {
    titleBars[viewId] = layout;
    return null;
  }

  @override
  Future<void> pressTitleBarButton(int viewId, TitleBarButton button) async =>
      calls.add('${button.name}:$viewId');

  @override
  Future<void> updateRemoteAppWindow(int viewId, CreateWindowSpec spec) async {
    if (!remoteAppSpecs.containsKey(viewId)) return;
    calls.add('update:$viewId');
    remoteAppSpecs[viewId] = spec;
    titles[viewId] = spec.title;
    icons[viewId] = spec.iconPng;
    if (remoteAppStates[viewId] != RemoteAppWindowState.normal) return;
    _remoteGeometry(viewId, position: spec.topLeft, size: spec.size);
  }

  void _remoteGeometry(int viewId, {Offset? position, Size? size, double? scale}) {
    final index = windows.indexWhere((w) => w.viewId == viewId);
    if (index < 0) return;
    final previous = windows[index];
    final origin = position ?? previous.content.topLeft;
    final contentSize = size ?? previous.content.size;
    final ratio = scale ?? previous.scale;
    if (origin == previous.content.topLeft &&
        contentSize == previous.content.size &&
        ratio == previous.scale) {
      return;
    }
    final bounds = origin & contentSize;
    windows[index] = ScreenWindow(
      viewId: viewId,
      kind: previous.kind,
      frame: bounds,
      content: bounds,
      scale: ratio,
    );
    emit(
      WindowGeometryChanged(
        viewId,
        screenPositionPx: origin == previous.content.topLeft ? null : origin,
        resize: contentSize == previous.content.size && ratio == previous.scale
            ? null
            : (contentSizePx: contentSize, scale: ratio),
      ),
    );
  }

  @override
  Future<void> setRemoteAppWindowState(int viewId, RemoteAppWindowState state) async =>
      stateChanged(viewId, state);

  @override
  Future<ScreenSnapshot> snapshot() async =>
      ScreenSnapshot(pointer: pointer, windows: List.of(windows));

  @override
  Future<void> showGhost(String title) async => ghostVisible = true;
  @override
  Future<void> hideGhost() async => ghostVisible = false;
  @override
  Future<void> setAppearance(String appearance) async => calls.add('appearance:$appearance');
  @override
  Future<void> quit() async => calls.add('quit');

  /// Adds a window the test controls directly.
  ScreenWindow addWindow(
    int viewId,
    Rect rect, {
    WindowKind kind = WindowKind.session,
    double scale = 1,
  }) {
    final w = ScreenWindow(
      viewId: viewId,
      kind: kind,
      frame: rect,
      content: rect,
      scale: scale,
    );
    windows.add(w);
    if (viewId >= _nextViewId) _nextViewId = viewId + 1;
    return w;
  }
}
