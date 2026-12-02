import 'dart:async';
import 'dart:convert';

import '../../kd_bridge.dart';
import 'generated/api.dart' as rust;
import 'native_features.dart';
import 'native_session.dart';

class NativeWorkspace implements SessionWorkspace, WorkspaceZoom {
  NativeWorkspace(this._id, this._call, List<String> capabilities)
    : capabilities = Set.unmodifiable(
        WorkspaceCapability.values.where(
          (capability) => capabilities.contains(_wire(capability)),
        ),
      );

  final String _id;
  final FeatureCall _call;
  final _changes = StreamController<WorkspaceTarget?>.broadcast();
  WorkspaceTarget? _target;

  @override
  final Set<WorkspaceCapability> capabilities;
  @override
  WorkspaceTarget? get currentTarget => _target;
  @override
  Stream<WorkspaceTarget?> get targetChanges => _changes.stream;
  @override
  WorkspaceZoom get zoom => this;
  @override
  WorkspaceZoomState? get current => _target?.zoom;

  static String _wire(Enum value) => value.name.replaceAllMapped(
    RegExp('[A-Z]'),
    (match) => '_${match[0]!.toLowerCase()}',
  );

  static WorkspaceStatus? _status(Object? value) =>
      WorkspaceStatus.values.where((status) => _wire(status) == value).firstOrNull;

  static WorkspaceZoomState? _zoom(Object? value) => value is Map<String, dynamic>
      ? WorkspaceZoomState(
          appIdentifier: value['app_identifier'] as String,
          level: value['level'] as int,
        )
      : null;

  static WorkspaceWindow _window(Map<String, dynamic> window) => WorkspaceWindow(
    id: window['id'] as int,
    appId: window['app_id'] as int,
    title: window['title'] as String,
    minimized: window['minimized'] as bool?,
  );

  static WorkspaceCatalog _catalog(Map<String, dynamic> catalog) => WorkspaceCatalog(
    apps: (catalog['apps'] as List<dynamic>).cast<Map<String, dynamic>>().map(
      (app) => WorkspaceApp(
        id: app['id'] as int,
        name: app['name'] as String,
        running: app['running'] as bool,
        launchable: app['launchable'] as bool,
        identifier: app['identifier'] as String?,
        iconPng: (app['icon_png'] as String).isEmpty
            ? null
            : base64Decode(app['icon_png'] as String),
      ),
    ),
    windows: (catalog['windows'] as List<dynamic>).cast<Map<String, dynamic>>().map(_window),
  );

  void update(String text) {
    final value = jsonDecode(text) as Map<String, dynamic>?;
    _target = value == null
        ? null
        : WorkspaceTarget(
            window: _window(value['window'] as Map<String, dynamic>),
            inputId: value['input_id'] as int,
            width: value['width'] as int,
            height: value['height'] as int,
            adjusted: value['adjusted'] as bool,
            captureMode:
                WorkspaceCaptureMode.values
                    .where((mode) => _wire(mode) == value['capture_mode'])
                    .firstOrNull ??
                WorkspaceCaptureMode.window,
            zoom: _zoom(value['zoom']),
          );
    _changes.add(_target);
  }

  Future<WorkspaceResult> _request(
    String kind, {
    Map<String, Object?> fields = const {},
  }) async {
    final value = await _call({'kind': 'workspace_$kind', ...fields}) as Map<String, dynamic>;
    final catalog = value['catalog'] as Map<String, dynamic>?;
    return WorkspaceResult(
      _status(value['status']) ?? WorkspaceStatus.systemDenied,
      resizeStatus: _status(value['resize_status']),
      focusStatus: _status(value['focus_status']),
      zoomStatus: _status(value['zoom_status']),
      zoom: _zoom(value['zoom']),
      catalog: catalog == null ? null : _catalog(catalog),
    );
  }

  Future<WorkspaceResult> _step(int level, {required bool relative}) {
    final target = _target;
    if (target == null) {
      return Future.value(
        const WorkspaceResult(WorkspaceStatus.windowNotFound),
      );
    }
    if (!capabilities.contains(WorkspaceCapability.zoom) || target.zoom == null) {
      return Future.value(const WorkspaceResult(WorkspaceStatus.unsupported));
    }
    return _request(
      'zoom',
      fields: {
        'input_id': target.inputId,
        'level': level,
        'relative': relative,
      },
    );
  }

  @override
  Future<WorkspaceResult> zoomIn() => _step(1, relative: true);
  @override
  Future<WorkspaceResult> zoomOut() => _step(-1, relative: true);
  @override
  Future<WorkspaceResult> restore() => _step(0, relative: false);

  @override
  Future<WorkspaceResult> reportScreen(WorkspaceScreen screen) => _request(
    'screen',
    fields: {
      'width': screen.width,
      'height': screen.height,
      'scale': screen.scale,
      'landscape': screen.orientation == WorkspaceOrientation.landscape,
    },
  );
  @override
  Future<WorkspaceResult> refresh() => _request('refresh');
  @override
  Future<WorkspaceResult> selectWindow(int windowId) =>
      _request('select', fields: {'id': windowId});
  @override
  Future<WorkspaceResult> leave() => _request('leave');
  @override
  Future<WorkspaceResult> openApp(int appId) => _request('open_app', fields: {'id': appId});
  @override
  Future<WorkspaceResult> newWindow(int appId) => _request('new_window', fields: {'id': appId});
  @override
  Future<WorkspaceResult> closeWindow(int windowId) =>
      _request('close_window', fields: {'id': windowId});
  @override
  Future<WorkspaceResult> quitApp(int appId, {required bool confirmed}) =>
      _request('quit_app', fields: {'id': appId, 'confirmed': confirmed});
  @override
  Future<WorkspaceResult> screenshot({bool toHostClipboard = false}) async {
    final result = await nativeCall(
      () => rust.workspaceScreenshot(sessionId: _id, clipboard: toHostClipboard),
    );
    return WorkspaceResult(
      _status(result.status) ?? WorkspaceStatus.systemDenied,
      png: result.png.isEmpty ? null : result.png,
    );
  }

  Future<void> dispose() async {
    if (_target != null) update('null');
    await _changes.close();
  }
}
