import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../api/workspace.dart';

/// Simulates a desktop with a resizable app, a resize refusal, and an app
/// that can open but does not create additional windows.
class MockWorkspace implements SessionWorkspace, WorkspaceZoom {
  MockWorkspace(
    this._inputAllowed,
    this._clipboardAllowed,
    this._targetChanged, {
    required this._zoomPreferences,
    required this._terminalIdentifier,
    required bool virtualDisplay,
    required this._virtualDisplayFails,
    this.demoChinese,
    this.paintDemoWindow,
  }) : capabilities = Set.unmodifiable(
         WorkspaceCapability.values.where(
           (capability) => capability != WorkspaceCapability.virtualDisplay || virtualDisplay,
         ),
       );

  /// Set for the public demonstration: its applications and windows, in the
  /// language selected.
  final bool? demoChinese;

  /// Draws the content of a demonstration window; the application is told by
  /// its number in the catalog.
  final void Function(ui.Canvas canvas, ui.Size size, int appId)? paintDemoWindow;

  static final _icon = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jQ1cAAAAASUVORK5CYII=',
  );
  late final Map<int, String> _apps = switch (demoChinese) {
    true => const {1: '设计稿', 5: '表格', 6: '聊天', 7: '文件夹'},
    false => const {1: 'Design', 5: 'Sheet', 6: 'Chat', 7: 'Files'},
    null => const {1: 'Notes', 2: 'Terminal', 3: 'Calculator', 4: 'Files'},
  };
  late final Set<int> _running = demoChinese == null ? {1, 2, 3} : {1, 5, 6, 7};
  late final _windows = demoChinese == null ? _defaultWindows() : _demoWindows();

  Map<int, WorkspaceWindow> _demoWindows() {
    final zh = demoChinese!;
    return {
      10: WorkspaceWindow(
        id: 10,
        appId: 1,
        title: zh ? '秋季发布会' : 'Autumn launch',
        minimized: false,
      ),
      11: WorkspaceWindow(id: 11, appId: 1, title: zh ? '品牌手册' : 'Brand guide', minimized: true),
      12: WorkspaceWindow(
        id: 12,
        appId: 5,
        title: zh ? '季度销售汇总' : 'Quarterly sales',
        minimized: false,
      ),
      13: WorkspaceWindow(id: 13, appId: 6, title: zh ? '设计部' : 'Design team', minimized: false),
      14: WorkspaceWindow(
        id: 14,
        appId: 7,
        title: zh ? '发布会素材' : 'Launch assets',
        minimized: false,
      ),
    };
  }

  Map<int, WorkspaceWindow> _defaultWindows() => <int, WorkspaceWindow>{
    10: const WorkspaceWindow(
      id: 10,
      appId: 1,
      title: 'Project notes',
      minimized: false,
    ),
    11: const WorkspaceWindow(
      id: 11,
      appId: 1,
      title: 'Personal notes',
      minimized: true,
    ),
    12: const WorkspaceWindow(
      id: 12,
      appId: 2,
      title: 'Terminal',
      minimized: false,
    ),
    13: const WorkspaceWindow(
      id: 13,
      appId: 3,
      title: 'Calculator',
      minimized: false,
    ),
  };

  final bool Function() _inputAllowed;
  final bool _clipboardAllowed;
  final void Function() _targetChanged;
  final Map<String, int> _zoomPreferences;
  final String _terminalIdentifier;
  final bool _virtualDisplayFails;
  final _changes = StreamController<WorkspaceTarget?>.broadcast();
  WorkspaceScreen? _screen;
  WorkspaceTarget? _target;
  late int _nextWindow = demoChinese == null ? 14 : 20;
  int _nextInput = 1 << 40;
  bool _closed = false;
  Uint8List? hostClipboardPng;

  static const _ok = WorkspaceResult(WorkspaceStatus.success);
  static const _unavailable = WorkspaceResult(WorkspaceStatus.unavailable);
  static const _denied = WorkspaceResult(WorkspaceStatus.permissionDenied);
  static const _unsupported = WorkspaceResult(WorkspaceStatus.unsupported);
  static const _noApp = WorkspaceResult(WorkspaceStatus.appNotFound);
  static const _noWindow = WorkspaceResult(WorkspaceStatus.windowNotFound);
  static const _invalid = WorkspaceResult(WorkspaceStatus.invalidRequest);

  @override
  final Set<WorkspaceCapability> capabilities;
  @override
  WorkspaceZoom get zoom => this;
  @override
  WorkspaceZoomState? get current => _target?.zoom;
  @override
  WorkspaceTarget? get currentTarget => _target;
  @override
  Stream<WorkspaceTarget?> get targetChanges => _changes.stream;

  void _publish(WorkspaceTarget? target) {
    _target = target;
    _changes.add(target);
    _targetChanged();
  }

  @override
  Future<WorkspaceResult> reportScreen(WorkspaceScreen screen) async {
    if (_closed) return _unavailable;
    if (screen.width <= 0 ||
        screen.height <= 0 ||
        screen.width > 16383 ||
        screen.height > 16383 ||
        screen.width * screen.height > 33554432 ||
        !screen.scale.isFinite ||
        screen.scale <= 0) {
      return _invalid;
    }
    _screen = screen;
    final active = _target;
    return active == null ? _ok : _select(active.window, focus: false);
  }

  @override
  Future<WorkspaceResult> refresh() async {
    if (_closed) return _unavailable;
    return WorkspaceResult(
      WorkspaceStatus.success,
      catalog: WorkspaceCatalog(
        apps: _apps.entries.map(
          (app) => WorkspaceApp(
            id: app.key,
            name: app.value,
            running: _running.contains(app.key),
            launchable: true,
            identifier: app.key == 2 ? _terminalIdentifier : null,
            iconPng: Uint8List.fromList(_icon),
          ),
        ),
        windows: _windows.values,
      ),
    );
  }

  @override
  Future<WorkspaceResult> selectWindow(int windowId) async {
    if (_closed) return _unavailable;
    final window = _windows[windowId];
    if (window == null) return _noWindow;
    if (_screen == null) return _invalid;
    final visible = WorkspaceWindow(
      id: window.id,
      appId: window.appId,
      title: window.title,
      minimized: false,
    );
    _windows[windowId] = visible;
    return _select(visible, focus: true);
  }

  WorkspaceResult _select(WorkspaceWindow window, {required bool focus}) {
    final ratio = _screen!.width / _screen!.height;
    final allowInput = _inputAllowed();
    final virtualRequested =
        allowInput && capabilities.contains(WorkspaceCapability.virtualDisplay);
    final virtual = virtualRequested && !_virtualDisplayFails;
    final resize = !allowInput
        ? WorkspaceStatus.permissionDenied
        : !virtual && window.appId == 2
        ? WorkspaceStatus.systemDenied
        : WorkspaceStatus.success;
    final adjusted = resize == WorkspaceStatus.success;
    final height = virtual
        ? _screen!.height
        : adjusted
        ? math.max(1, math.min(720, (960 / ratio).floor()))
        : 480;
    final width = virtual
        ? _screen!.width
        : adjusted
        ? math.max(360, (height * ratio).round())
        : 640;
    final zoom = window.appId == 2
        ? WorkspaceZoomState(
            appIdentifier: _terminalIdentifier,
            level: allowInput ? _zoomPreferences[_terminalIdentifier] ?? 0 : 0,
          )
        : null;
    _publish(
      WorkspaceTarget(
        window: window,
        inputId: ++_nextInput,
        width: width,
        height: height,
        adjusted: adjusted,
        captureMode: virtual
            ? WorkspaceCaptureMode.virtualDisplay
            : virtualRequested
            ? WorkspaceCaptureMode.virtualDisplayFallback
            : WorkspaceCaptureMode.window,
        zoom: zoom,
      ),
    );
    return WorkspaceResult(
      WorkspaceStatus.success,
      resizeStatus: resize,
      focusStatus: focus ? WorkspaceStatus.success : null,
      zoom: zoom,
      zoomStatus: focus && zoom != null && zoom.level != 0 ? WorkspaceStatus.success : null,
    );
  }

  Future<WorkspaceResult> _setZoom(int level, {required bool relative}) async {
    if (_closed) return _unavailable;
    if (!_inputAllowed()) return _denied;
    final target = _target;
    if (target == null) return _noWindow;
    final zoom = target.zoom;
    if (zoom == null) return _unsupported;
    final next = relative ? (zoom.level + level).clamp(-8, 8) : level;
    if (next == 0) {
      _zoomPreferences.remove(zoom.appIdentifier);
    } else {
      _zoomPreferences[zoom.appIdentifier] = next;
    }
    final state = WorkspaceZoomState(
      appIdentifier: zoom.appIdentifier,
      level: next,
    );
    _publish(
      WorkspaceTarget(
        window: target.window,
        inputId: target.inputId,
        width: target.width,
        height: target.height,
        adjusted: target.adjusted,
        captureMode: target.captureMode,
        zoom: state,
      ),
    );
    return WorkspaceResult(WorkspaceStatus.success, zoom: state);
  }

  @override
  Future<WorkspaceResult> zoomIn() => _setZoom(1, relative: true);
  @override
  Future<WorkspaceResult> zoomOut() => _setZoom(-1, relative: true);
  @override
  Future<WorkspaceResult> restore() => _setZoom(0, relative: false);

  @override
  Future<WorkspaceResult> leave() async {
    if (_closed) return _unavailable;
    _screen = null;
    if (_target != null) _publish(null);
    return _ok;
  }

  void _addWindow(int appId) {
    final id = _nextWindow++;
    _windows[id] = WorkspaceWindow(
      id: id,
      appId: appId,
      title: _apps[appId]!,
      minimized: false,
    );
  }

  @override
  Future<WorkspaceResult> openApp(int appId) async {
    if (_closed) return _unavailable;
    if (!_inputAllowed()) return _denied;
    if (!_apps.containsKey(appId)) return _noApp;
    if (_running.add(appId)) _addWindow(appId);
    return _ok;
  }

  @override
  Future<WorkspaceResult> newWindow(int appId) async {
    if (_closed) return _unavailable;
    if (!_inputAllowed()) return _denied;
    if (!_apps.containsKey(appId)) return _noApp;
    if (!_running.contains(appId) || appId == 3) return _unsupported;
    _addWindow(appId);
    return _ok;
  }

  @override
  Future<WorkspaceResult> closeWindow(int windowId) async {
    if (_closed) return _unavailable;
    if (!_inputAllowed()) return _denied;
    if (_windows.remove(windowId) == null) return _noWindow;
    if (_target?.window.id == windowId) _publish(null);
    return _ok;
  }

  @override
  Future<WorkspaceResult> quitApp(int appId, {required bool confirmed}) async {
    if (_closed) return _unavailable;
    if (!_inputAllowed()) return _denied;
    if (!confirmed) return const WorkspaceResult(WorkspaceStatus.confirmationRequired);
    if (!_apps.containsKey(appId)) return _noApp;
    if (!_running.remove(appId)) return _unsupported;
    _windows.removeWhere((_, window) => window.appId == appId);
    if (_target?.window.appId == appId) _publish(null);
    return _ok;
  }

  @override
  Future<WorkspaceResult> screenshot({bool toHostClipboard = false}) async {
    if (_closed) return _unavailable;
    if (toHostClipboard && !_clipboardAllowed) return _denied;
    final target = _target;
    if (target == null) return _noWindow;
    final image = renderTarget(target);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (_closed || data == null) return _unavailable;
      final png = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      if (toHostClipboard) {
        hostClipboardPng = png;
        return _ok;
      }
      return WorkspaceResult(WorkspaceStatus.success, png: png);
    } finally {
      image.dispose();
    }
  }

  /// Draws the target at [rasterScale] bitmap pixels per remote pixel for a
  /// demonstration window, or draws the plain placeholder.
  ui.Image renderTarget(WorkspaceTarget target, {int rasterScale = 1}) {
    final paint = paintDemoWindow;
    if (paint == null) return render(target);
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    if (rasterScale != 1) canvas.scale(rasterScale.toDouble());
    paint(
      canvas,
      ui.Size(target.width.toDouble(), target.height.toDouble()),
      target.window.appId,
    );
    final picture = recorder.endRecording();
    final image = picture.toImageSync(target.width * rasterScale, target.height * rasterScale);
    picture.dispose();
    return image;
  }

  static ui.Image render(WorkspaceTarget target) {
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    canvas.drawColor(const ui.Color(0xfff4f4f6), ui.BlendMode.src);
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, target.width.toDouble(), 48),
      ui.Paint()..color = const ui.Color(0xff252b37),
    );
    final title =
        (ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: 18))
              ..pushStyle(ui.TextStyle(color: const ui.Color(0xffffffff)))
              ..addText(target.window.title))
            .build()
          ..layout(
            ui.ParagraphConstraints(width: (target.width - 24).toDouble()),
          );
    canvas.drawParagraph(title, const ui.Offset(12, 12));
    final picture = recorder.endRecording();
    final image = picture.toImageSync(target.width, target.height);
    picture.dispose();
    return image;
  }

  void dispose() {
    _closed = true;
    if (_target != null) _publish(null);
    unawaited(_changes.close());
  }
}
