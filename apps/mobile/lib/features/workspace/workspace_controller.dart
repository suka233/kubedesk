import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// The user-facing operations, so that a failed result can be worded for the
/// operation it belongs to.
enum WorkspaceAction {
  select,
  openApp,
  newWindow,
  closeWindow,
  quitApp,
  screenshot,
  clipboard,
  zoom,
}

/// State of the window workspace of one session: whether the phone is in it,
/// which window it shows, the last list of apps and windows, and the phone
/// screen that was reported to the other computer.
///
/// Reports of the phone screen are rate limited here. The first one goes out
/// at once; later ones wait until the size has been still for a moment, so
/// that the on-screen keyboard sliding in does not resize the window on the
/// other computer over and over. A turn of the phone waits much less.
class WorkspaceController extends ChangeNotifier {
  WorkspaceController({
    required this.workspace,
    required this.inputAllowed,
    required this.clipboardAllowed,
    this._permissions,
    this.sizeDebounce = const Duration(milliseconds: 450),
    this.turnDebounce = const Duration(milliseconds: 120),
    this.followUpRefresh = const Duration(milliseconds: 900),
    this.entryTimeout = const Duration(seconds: 4),
  }) {
    _target = workspace.currentTarget;
    _targetSub = workspace.targetChanges.listen(_onTarget);
    _permissions?.addListener(notifyListeners);
  }

  final SessionWorkspace workspace;

  /// Keyboard and mouse are allowed (granted by the other side and not
  /// switched to view only here).
  final bool Function() inputAllowed;

  /// The other side lets this phone write its clipboard.
  final bool Function() clipboardAllowed;
  final Listenable? _permissions;

  /// How long a change of the usable size must stay still before it is sent.
  final Duration sizeDebounce;

  /// The same for a change of orientation.
  final Duration turnDebounce;

  /// How long after an operation the list is refreshed once more.
  final Duration followUpRefresh;

  /// How long entering waits for the first report to be answered.
  final Duration entryTimeout;

  /// Called when the window being shown disappeared on the other computer.
  VoidCallback? onTargetLost;

  StreamSubscription<WorkspaceTarget?>? _targetSub;
  WorkspaceTarget? _target;
  WorkspaceCatalog? _catalog;
  WorkspaceStatus? _catalogError;
  Future<void>? _refreshing;
  bool _active = false;
  bool _leaving = false;
  bool _paused = false;
  bool _disposed = false;
  WorkspaceScreen? _latest;
  WorkspaceScreen? _reported;
  Completer<WorkspaceStatus>? _entry;
  Timer? _entryTimer;
  Timer? _debounce;
  Timer? _followUp;
  final Map<int, ({Uint8List bytes, ImageProvider image})> _icons = {};

  /// The phone is in the workspace (a report was asked for and has not been
  /// refused, and the workspace was not left).
  bool get active => _active;

  /// The window being shown, null while none is chosen.
  WorkspaceTarget? get target => _target;

  /// The last list that arrived; kept while a refresh runs or has failed.
  WorkspaceCatalog? get catalog => _catalog;

  /// Why the last refresh failed, null when it worked.
  WorkspaceStatus? get catalogError => _catalogError;

  bool get refreshing => _refreshing != null;

  /// A list was asked for, but nothing has arrived yet.
  bool get loadingFirst => _catalog == null && _catalogError == null;

  bool supports(WorkspaceCapability capability) => workspace.capabilities.contains(capability);

  /// Whether to offer [capability]: the other computer implements it and the
  /// session may do it. Operations that act on the computer need keyboard and
  /// mouse; writing its clipboard needs the clipboard grant.
  bool can(WorkspaceCapability capability) {
    if (!supports(capability)) return false;
    return switch (capability) {
      WorkspaceCapability.openApp ||
      WorkspaceCapability.newWindow ||
      WorkspaceCapability.closeWindow ||
      WorkspaceCapability.quitApp => inputAllowed(),
      WorkspaceCapability.clipboard => clipboardAllowed(),
      _ => true,
    };
  }

  /// A workspace is only useful when windows can be listed and chosen.
  bool get usable => supports(WorkspaceCapability.list) && supports(WorkspaceCapability.select);

  /// Icon of [app], decoded once per list.
  ImageProvider? iconOf(WorkspaceApp app) {
    final bytes = app.iconPng;
    if (bytes == null || bytes.isEmpty) return null;
    final known = _icons[app.id];
    if (known != null && listEquals(known.bytes, bytes)) return known.image;
    final image = MemoryImage(bytes);
    _icons[app.id] = (bytes: bytes, image: image);
    return image;
  }

  // Zoom ----------------------------------------------------------------------

  /// How far the window of the other computer is zoomed in the app that shows
  /// it, null while that app has no zoom shortcuts (or no window is shown).
  /// Changes arrive with the target, so listeners hear about them.
  WorkspaceZoomState? get zoomState =>
      _target == null || !supports(WorkspaceCapability.zoom) ? null : workspace.zoom.current;

  Future<WorkspaceResult> zoomIn() => _call(workspace.zoom.zoomIn);

  Future<WorkspaceResult> zoomOut() => _call(workspace.zoom.zoomOut);

  /// Back to the app's own size; the saved level of the app is cleared as well.
  Future<WorkspaceResult> zoomRestore() => _call(workspace.zoom.restore);

  WorkspaceApp? appOf(int id) {
    for (final app in _catalog?.apps ?? const <WorkspaceApp>[]) {
      if (app.id == id) return app;
    }
    return null;
  }

  // Entering and leaving ----------------------------------------------------

  /// Starts the workspace: the page lays out the usable area and calls
  /// [viewportChanged], whose first call is reported at once. Completes with
  /// the answer to that report; anything but success leaves the workspace
  /// again.
  Future<WorkspaceStatus> enter() {
    final pending = _entry;
    if (pending != null) return pending.future;
    if (_active) return Future.value(WorkspaceStatus.success);
    _active = true;
    final entry = _entry = Completer<WorkspaceStatus>();
    _entryTimer = Timer(entryTimeout, () => _finishEntry(WorkspaceStatus.unavailable));
    notifyListeners();
    return entry.future;
  }

  void _finishEntry(WorkspaceStatus status) {
    final entry = _entry;
    if (entry == null) return;
    _entry = null;
    _entryTimer?.cancel();
    if (status != WorkspaceStatus.success) {
      _active = false;
      _reported = null;
      _debounce?.cancel();
    }
    if (!_disposed) notifyListeners();
    entry.complete(status);
  }

  /// Back to the whole screen. The other computer restores the window itself.
  Future<void> leave() async {
    if (!_active) return;
    _active = false;
    _reported = null;
    _debounce?.cancel();
    _followUp?.cancel();
    final pending = _entry;
    if (pending != null) {
      _entry = null;
      _entryTimer?.cancel();
      pending.complete(WorkspaceStatus.unavailable);
    }
    _leaving = true;
    notifyListeners();
    try {
      await workspace.leave();
    } on Object {
      // The other side restores the window when the session ends anyway.
    } finally {
      _leaving = false;
    }
  }

  // The phone screen ----------------------------------------------------------

  /// Holds back reports while another page covers the session (its keyboard
  /// would resize the window), and sends what changed when it is uncovered.
  set reportingPaused(bool paused) {
    if (_paused == paused) return;
    _paused = paused;
    if (paused) {
      _debounce?.cancel();
    } else if (_active && _latest != null) {
      _schedule();
    }
  }

  /// The usable area of the phone (after the system bars, the bar above the
  /// picture and the toolbar) in physical pixels.
  void viewportChanged(WorkspaceScreen screen) {
    _latest = screen;
    if (_active && !_paused) _schedule();
  }

  static bool _same(WorkspaceScreen a, WorkspaceScreen b) =>
      a.width == b.width &&
      a.height == b.height &&
      a.scale == b.scale &&
      a.orientation == b.orientation;

  void _schedule() {
    final latest = _latest!;
    final reported = _reported;
    if (reported == null) {
      unawaited(_flush());
      return;
    }
    if (_same(latest, reported)) {
      // Back to what the other side already has (a keyboard that came and went).
      _debounce?.cancel();
      return;
    }
    _debounce?.cancel();
    _debounce = Timer(
      latest.orientation != reported.orientation ? turnDebounce : sizeDebounce,
      () => unawaited(_flush()),
    );
  }

  Future<void> _flush() async {
    _debounce?.cancel();
    final screen = _latest;
    if (!_active || screen == null || _paused) return;
    final reported = _reported;
    if (reported != null && _same(screen, reported)) return;
    final first = reported == null;
    _reported = screen;
    final status = (await _call(() => workspace.reportScreen(screen))).status;
    if (first) _finishEntry(status);
  }

  // Catalog -------------------------------------------------------------------

  /// Asks for a fresh list. Concurrent calls share one request.
  Future<void> refresh() {
    final running = _refreshing;
    if (running != null) return running;
    final future = _refreshNow().whenComplete(() {
      _refreshing = null;
      if (!_disposed) notifyListeners();
    });
    _refreshing = future;
    notifyListeners();
    return future;
  }

  Future<void> _refreshNow() async {
    final result = await _call(workspace.refresh);
    if (_disposed) return;
    final catalog = result.catalog;
    if (result.succeeded && catalog != null) {
      _catalog = catalog;
      _catalogError = null;
    } else {
      _catalogError = result.succeeded ? WorkspaceStatus.unavailable : result.status;
    }
  }

  void _followUpRefresh() {
    _followUp?.cancel();
    _followUp = Timer(followUpRefresh, () {
      if (!_disposed) unawaited(refresh());
    });
  }

  // Operations ----------------------------------------------------------------

  /// Runs a request; an error from the bridge becomes `unavailable` so that
  /// callers deal with one kind of answer.
  Future<WorkspaceResult> _call(Future<WorkspaceResult> Function() request) async {
    try {
      return await request();
    } on KdError {
      return const WorkspaceResult(WorkspaceStatus.unavailable);
    }
  }

  Future<WorkspaceResult> select(int windowId) async {
    final result = await _call(() => workspace.selectWindow(windowId));
    if (result.status == WorkspaceStatus.windowNotFound) unawaited(refresh());
    return result;
  }

  Future<WorkspaceResult> openApp(int appId) => _then(() => workspace.openApp(appId));

  Future<WorkspaceResult> newWindow(int appId) => _then(() => workspace.newWindow(appId));

  Future<WorkspaceResult> closeWindow(int windowId) => _then(() => workspace.closeWindow(windowId));

  /// Only after the user confirmed it on screen.
  Future<WorkspaceResult> quitApp(int appId) =>
      _then(() => workspace.quitApp(appId, confirmed: true));

  /// An operation that changes the other computer: the list is refreshed once
  /// more a moment later, when the app has had time to show or drop windows.
  Future<WorkspaceResult> _then(Future<WorkspaceResult> Function() request) async {
    final result = await _call(request);
    if (result.succeeded) {
      _followUpRefresh();
    } else if (result.status == WorkspaceStatus.windowNotFound ||
        result.status == WorkspaceStatus.appNotFound) {
      unawaited(refresh());
    }
    return result;
  }

  Future<WorkspaceResult> screenshot({bool toHostClipboard = false}) =>
      _call(() => workspace.screenshot(toHostClipboard: toHostClipboard));

  // Target --------------------------------------------------------------------

  void _onTarget(WorkspaceTarget? next) {
    final lost = next == null && _target != null && _active && !_leaving;
    _target = next;
    if (!_disposed) notifyListeners();
    if (lost) onTargetLost?.call();
  }

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    _followUp?.cancel();
    _entryTimer?.cancel();
    _permissions?.removeListener(notifyListeners);
    unawaited(_targetSub?.cancel());
    final pending = _entry;
    _entry = null;
    if (pending != null && !pending.isCompleted) pending.complete(WorkspaceStatus.unavailable);
    super.dispose();
  }
}
