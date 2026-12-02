import 'dart:async';
import 'dart:typed_data';

import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/workspace/workspace_screenshot.dart';

/// Wraps the workspace of the mock session: it records what the page asks, can
/// replace the answer to an operation, and can change what the list shows.
///
/// The mock desktop has Notes (two windows, one minimized), Terminal (resizing
/// is refused), Calculator (no new windows) and Files (not running).
class SpyWorkspace implements SessionWorkspace {
  SpyWorkspace(this.inner, {Set<WorkspaceCapability>? capabilities})
    : capabilities = Set.unmodifiable(capabilities ?? inner.capabilities);

  final SessionWorkspace inner;

  /// One line per call, for example `select 12` or `quit 1 confirmed`.
  final List<String> calls = [];

  /// Every screen the page reported.
  final List<WorkspaceScreen> screens = [];

  /// Replaces the answer of an operation (`refresh`, `select`, `open`, `new`,
  /// `close`, `quit`, `shot`, `clip`, `screen`, `zoomIn`, `zoomOut`,
  /// `zoomRestore`) without asking the mock.
  final Map<String, WorkspaceResult> scripted = {};

  /// Changes the list that `refresh` returns.
  WorkspaceCatalog Function(WorkspaceCatalog catalog)? reshape;

  /// While set, `refresh` waits for it.
  Completer<void>? refreshGate;

  @override
  final Set<WorkspaceCapability> capabilities;

  int count(String prefix) => calls.where((c) => c.startsWith(prefix)).length;

  @override
  WorkspaceTarget? get currentTarget => inner.currentTarget;

  @override
  Stream<WorkspaceTarget?> get targetChanges => inner.targetChanges;

  @override
  late final WorkspaceZoom zoom = _SpyZoom(this);

  @override
  Future<WorkspaceResult> reportScreen(WorkspaceScreen screen) {
    screens.add(screen);
    calls.add('screen ${screen.width}x${screen.height} ${screen.orientation.name}');
    return scripted['screen'] != null
        ? Future.value(scripted['screen'])
        : inner.reportScreen(screen);
  }

  @override
  Future<WorkspaceResult> refresh() async {
    calls.add('refresh');
    await refreshGate?.future;
    final answer = scripted['refresh'] ?? await inner.refresh();
    final catalog = answer.catalog;
    if (catalog == null || reshape == null) return answer;
    return WorkspaceResult(answer.status, catalog: reshape!(catalog));
  }

  Future<WorkspaceResult> _do(String op, String line, Future<WorkspaceResult> Function() real) {
    calls.add(line);
    final fake = scripted[op];
    return fake != null ? Future.value(fake) : real();
  }

  @override
  Future<WorkspaceResult> selectWindow(int windowId) =>
      _do('select', 'select $windowId', () => inner.selectWindow(windowId));

  @override
  Future<WorkspaceResult> leave() => _do('leave', 'leave', inner.leave);

  @override
  Future<WorkspaceResult> openApp(int appId) =>
      _do('open', 'open $appId', () => inner.openApp(appId));

  @override
  Future<WorkspaceResult> newWindow(int appId) =>
      _do('new', 'new $appId', () => inner.newWindow(appId));

  @override
  Future<WorkspaceResult> closeWindow(int windowId) =>
      _do('close', 'close $windowId', () => inner.closeWindow(windowId));

  @override
  Future<WorkspaceResult> quitApp(int appId, {required bool confirmed}) => _do(
    'quit',
    'quit $appId${confirmed ? ' confirmed' : ''}',
    () => inner.quitApp(appId, confirmed: confirmed),
  );

  @override
  Future<WorkspaceResult> screenshot({bool toHostClipboard = false}) => _do(
    toHostClipboard ? 'clip' : 'shot',
    toHostClipboard ? 'screenshot clipboard' : 'screenshot',
    () => inner.screenshot(toHostClipboard: toHostClipboard),
  );
}

/// The zoom of the mock, recorded as `zoom in`, `zoom out` and `zoom restore`.
class _SpyZoom implements WorkspaceZoom {
  _SpyZoom(this._spy);

  final SpyWorkspace _spy;

  @override
  WorkspaceZoomState? get current => _spy.inner.zoom.current;

  @override
  Future<WorkspaceResult> zoomIn() => _spy._do('zoomIn', 'zoom in', _spy.inner.zoom.zoomIn);

  @override
  Future<WorkspaceResult> zoomOut() => _spy._do('zoomOut', 'zoom out', _spy.inner.zoom.zoomOut);

  @override
  Future<WorkspaceResult> restore() =>
      _spy._do('zoomRestore', 'zoom restore', _spy.inner.zoom.restore);
}

/// A mock session whose workspace is a [SpyWorkspace], or none at all.
class SpySession extends MockRemoteSession {
  SpySession({
    this._capabilities,
    bool workspace = true,
    super.options = const MockOptions.test(),

    /// Levels the other side remembers, by app identifier (Terminal is
    /// `com.apple.Terminal` on this desktop).
    super.workspaceZoomPreferences,
  }) : _offered = workspace,
       super(
         sessionId: 'workspace-spy',
         peerId: 'example-window-host',
         peerName: 'Example desktop',
       );

  final bool _offered;
  final Set<WorkspaceCapability>? _capabilities;
  SpyWorkspace? _spy;
  final StreamController<SessionState> _states = StreamController.broadcast();
  StreamSubscription<SessionState>? _forward;

  @override
  Stream<SessionState> get state {
    _forward ??= super.state.listen(_states.add);
    return _states.stream;
  }

  /// The session came back after a reconnect: its workspace is a new one.
  void simulateReconnected() {
    _spy = null;
    _states.add(const SessionState(SessionStateKind.connected));
  }

  /// The wrapped workspace; null when the session offers none.
  SpyWorkspace? get spy => workspace as SpyWorkspace?;

  @override
  SessionWorkspace? get workspace {
    final real = super.workspace;
    if (!_offered || real == null) return null;
    return _spy ??= SpyWorkspace(real, capabilities: _capabilities);
  }
}

/// The names of the mock desktop in Chinese, so that pinyin can be searched.
WorkspaceCatalog chineseCatalog(WorkspaceCatalog catalog) {
  const apps = {1: '备忘录', 2: '终端', 3: '计算器', 4: '微信'};
  const titles = {
    'Project notes': '项目笔记',
    'Personal notes': '个人笔记',
    'Terminal': '终端',
    'Calculator': '计算器',
  };
  return WorkspaceCatalog(
    apps: [
      for (final app in catalog.apps)
        WorkspaceApp(
          id: app.id,
          name: apps[app.id] ?? app.name,
          running: app.running,
          launchable: app.launchable,
          iconPng: app.iconPng,
        ),
    ],
    windows: [
      for (final window in catalog.windows)
        WorkspaceWindow(
          id: window.id,
          appId: window.appId,
          title: titles[window.title] ?? window.title,
          minimized: window.minimized,
        ),
    ],
  );
}

/// Remembers what the page saved to the photo library.
class FakePhotos implements PhotoSaver {
  FakePhotos([this.outcome = PhotoSaveOutcome.saved]);

  PhotoSaveOutcome outcome;
  final List<({Uint8List png, String name})> saved = [];

  @override
  Future<PhotoSaveOutcome> save(Uint8List png, {required String name}) async {
    saved.add((png: png, name: name));
    return outcome;
  }
}
