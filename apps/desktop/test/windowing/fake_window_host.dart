import 'dart:async';
import 'dart:typed_data';
import 'dart:ui';

import 'package:kubedesk_desktop/windowing/window_host.dart';

/// In-memory [WindowHost] for tests. Windows are plain rectangles and the
/// pointer is set by the test.
class FakeWindowHost implements WindowHost {
  FakeWindowHost({
    this.caps = const WindowCapabilities(platform: 'windows', multiView: true),
  });

  final WindowCapabilities caps;
  final _events = StreamController<WindowEvent>.broadcast();

  /// Windows front to back.
  final List<ScreenWindow> windows = [];
  Offset pointer = Offset.zero;
  int _nextViewId = 1;

  final List<String> calls = [];
  bool ghostVisible = false;
  final Map<int, String> titles = {};
  final Map<int, Uint8List?> icons = {};

  void emit(WindowEvent e) => _events.add(e);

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
        kind: spec.kind == WindowKind.aux ? WindowKind.aux : WindowKind.session,
        frame: rect,
        content: rect,
      ),
    );
    calls.add(spec.activate ? 'create:$id' : 'create:$id:quiet');
    return id;
  }

  @override
  Future<void> closeWindow(int viewId) async {
    windows.removeWhere((w) => w.viewId == viewId);
    calls.add('close:$viewId');
  }

  @override
  Future<void> focusWindow(int viewId) async {
    final i = windows.indexWhere((w) => w.viewId == viewId);
    if (i > 0) windows.insert(0, windows.removeAt(i));
    calls.add('focus:$viewId');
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
  Future<void> startWindowDrag(int viewId) async => calls.add('drag:$viewId');
  @override
  Future<void> zoomWindow(int viewId) async => calls.add('zoom:$viewId');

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
