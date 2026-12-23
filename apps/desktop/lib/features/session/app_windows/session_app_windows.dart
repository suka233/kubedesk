import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart';

import '../../../windowing/remote_app_windows.dart';
import '../app_shell/remote_app_shell.dart';
import '../session_app_view.dart';
import 'app_pointer_sender.dart';
import 'app_window_geometry.dart';
import 'app_window_presence.dart';
import 'app_window_registry.dart';
import 'app_window_view.dart';

/// How long after the last change of the size of a window the other computer is asked
/// for it: a drag of the edge is one request, not a hundred.
const Duration kAppWindowResizeDebounce = Duration(milliseconds: 120);

/// How long the application has no window before it is ended: its last window was
/// closed, and nothing else is there to use. (A window that closes and another that
/// opens in its place do not end it.)
const Duration kAppWindowsEmptyEnd = Duration(milliseconds: 1500);

/// How long the other computer has to show a first window after the application was
/// started.
const Duration kAppWindowsFirstWait = Duration(seconds: 15);

/// One window of the remote application, as this computer has it: what the other
/// computer says it is, and the native window that stands for it.
class AppLocalWindow extends ChangeNotifier {
  AppLocalWindow(this.id, this._info, this._children);

  /// The window's ID on the other computer.
  final int id;

  /// The view of the native window; null until it is open.
  int? viewId;
  AppViewWindow _info;
  List<AppViewWindow> _children;

  /// The picture of the application's icon, where it has one.
  Uint8List? icon;

  /// The window has the keyboard (it is the one the user is in).
  bool focused = false;
  Future<void>? _activation;
  bool get activating => _activation != null;
  RemoteAppWindowState state = RemoteAppWindowState.normal;

  /// Where the window's content starts on the screen; unknown until the native layer
  /// says.
  Offset? screenPosition;

  /// The size the native window has, and the one the other computer has for it.
  Size? localSize;
  Size? hostSize;

  /// What the native window is, as far as this side knows: what it was last told to be,
  /// and the size the user gave it since.
  RemoteAppWindowSpec? applied;

  /// The size this side last set the native window to, which it reports back.
  Size? setSize;

  /// The user is changing the size: a request is waiting or on its way. The picture is the
  /// old one, stretched, until the other computer has laid the window out again.
  bool get sizing => _sizing;
  set sizing(bool value) {
    if (_sizing == value) return;
    _sizing = value;
    notifyListeners();
  }

  bool _sizing = false;
  Timer? _resizeTimer;
  bool _closing = false;
  bool _nativeDragging = false;
  bool? _visible;
  (int, AppWindowPresence)? _reportedPresence;
  double? _framesPerSecond;

  AppViewWindow get info => _info;

  /// The local view no longer accepts input while its native window closes.
  bool get closing => _closing;

  /// How much of this window is visible and whether it has keyboard focus.
  AppWindowPresence get presence {
    if (state == RemoteAppWindowState.minimized || _visible == false) {
      return AppWindowPresence.hidden;
    }
    return focused ? AppWindowPresence.foreground : AppWindowPresence.background;
  }

  /// Decoded frame rate of this window's video stream, when available.
  double? get framesPerSecond => _framesPerSecond;

  /// The menus and sheets that belong to the window.
  List<AppViewWindow> get children => _children;

  /// The picture of the window is not there: the other computer has no stream for it
  /// now.
  bool get paused => _info.paused;

  /// Whether the runner still owns the primary-button gesture.
  bool get nativeDragging => _nativeDragging;

  bool get maximized =>
      state == RemoteAppWindowState.maximized || state == RemoteAppWindowState.fullscreen;

  void setInfo(AppViewWindow info, List<AppViewWindow> children) {
    if (_info == info && listEquals(_children, children)) return;
    _info = info;
    _children = children;
    notifyListeners();
  }

  void touch() => notifyListeners();
}

/// A menu or drop-down list of the remote application that reaches out of its
/// window, in a native window of its own.
class AppLocalPopup extends ChangeNotifier {
  AppLocalPopup(this.id, this._info, this._parent);

  final int id;
  int? viewId;
  AppViewWindow _info;
  AppViewWindow _parent;
  Offset? screenPosition;

  AppViewWindow get info => _info;
  AppViewWindow get parent => _parent;

  void set(AppViewWindow info, AppViewWindow parent) {
    if (_info == info && _parent == parent) return;
    _info = info;
    _parent = parent;
    notifyListeners();
  }
}

/// The windows of a remote application on this computer, one for each of the other
/// computer's.
///
/// It follows the list of windows the other computer sends: a window that is new gets
/// a native window of its size, one that is gone has its window closed, and a menu that
/// reaches out of its window gets a window of its own where it belongs on the screen.
/// Size and keyboard focus follow the user's local window. A window closed here
/// stays out of the local window list until it or the application is opened again.
///
/// Like [SessionAppView], which owns it, one is kept per session.
class SessionAppWindows extends ChangeNotifier {
  SessionAppWindows(this.session, this.access, this.appView) {
    _sender = AppPointerSender(access.sendAppViewPointer);
    _subscriptions
      ..add(access.appViewWindowListChanges.listen(_onSnapshots))
      ..add(session.stats.listen(_onStats));
    _latest = access.appViewWindowLists[appView.appViewId ?? 0];
    appView.addListener(_onAppView);
  }

  final RemoteSession session;
  final AppViewWindowsAccess access;
  final SessionAppView appView;

  final List<StreamSubscription<Object?>> _subscriptions = [];
  late final AppPointerSender _sender;
  AppViewWindows? _latest;
  final Map<int, AppLocalWindow> _windows = {};
  // A closed window keeps its entry while its subscription request is pending.
  final Map<int, Future<void>?> _locallyClosed = {};
  final Map<int, AppLocalWindow> _byView = {};
  final Map<int, AppLocalPopup> _popups = {};
  final Map<int, AppLocalPopup> _popupsByView = {};
  RemoteAppWindows? _host;
  StreamSubscription<RemoteAppWindowEvent>? _hostEvents;
  List<RemoteAppWindowEvent>? _openingEvents;
  bool _syncing = false;
  bool _again = false;
  bool _raiseAfterSync = false;
  bool _disposed = false;
  bool _hadWindows = false;
  Timer? _emptyTimer;
  Timer? _firstTimer;
  bool _wasOn = false;
  int? _lastFocused;

  /// What the input of the windows is sent through.
  AppPointerSender get sender => _sender;

  /// The windows, in no particular order.
  Iterable<AppLocalWindow> get windows => _windows.values;

  /// Windows still on the stage that the user closed on this computer.
  Iterable<AppViewWindow> get locallyClosedWindows {
    if (!on) return const [];
    return _latest?.topLevel.where((window) => _locallyClosed.containsKey(window.windowId)) ??
        const [];
  }

  /// Whether this top-level window is already on the active stage.
  bool hasStagedWindow(int windowId) => on && _latest?.byId(windowId)?.isTopLevel == true;

  /// The popups that have a window of their own.
  Iterable<AppLocalPopup> get popups => _popups.values;

  AppLocalWindow? windowById(int id) => _windows[id];

  /// The window the user is in, or the one that was last.
  AppLocalWindow? get focusedWindow {
    for (final window in _windows.values) {
      if (window.focused) return window;
    }
    return _windows[_lastFocused];
  }

  /// Whether the application is shown as windows, and there is a layer to make them.
  bool get on =>
      appView.seamless && RemoteAppViewRegistry.instance.windows != null && appView.display != null;

  // The news of the other computer ---------------------------------------------

  void _onSnapshots(Map<int, AppViewWindows> snapshots) {
    final next = snapshots[appView.appViewId ?? 0];
    if (_latest == next) return;
    if (_latest?.appViewId != next?.appViewId || _latest?.windows.length != next?.windows.length) {
      _log(
        'window_list',
        'display_id=${next?.displayId} window_count=${next?.windows.length ?? 0} '
            'available_app_view_ids=[${snapshots.keys.join(',')}]',
      );
    }
    _latest = next;
    _requestSync();
  }

  void _onAppView() {
    _onSnapshots(access.appViewWindowLists);
    final now = on;
    if (now == _wasOn) return;
    _wasOn = now;
    if (now) {
      _firstTimer?.cancel();
      _hadWindows = false;
      _firstTimer = Timer(kAppWindowsFirstWait, _noWindowCame);
    } else {
      _firstTimer?.cancel();
      _locallyClosed.clear();
    }
    _requestSync();
  }

  void _noWindowCame() {
    if (_disposed || !on || _hadWindows) return;
    _log(
      'no_window_timeout',
      'window_count=${_latest?.windows.length ?? 0} '
          'available_app_view_ids=[${access.appViewWindowLists.keys.join(',')}]',
    );
    appView.failOpening('app_view_no_window');
  }

  String get _logScope => 'session_id=${session.sessionId} app_view_id=${appView.appViewId ?? 0}';

  void _log(String event, String fields) =>
      NativeKubeDeskClient.logAppView('event=$event $_logScope $fields');

  void _requestSync() {
    if (_disposed) return;
    _again = true;
    if (!_syncing) unawaited(_run());
  }

  Future<void> _run() async {
    _syncing = true;
    try {
      while (_again && !_disposed) {
        _again = false;
        await _syncOnce();
      }
      if (_raiseAfterSync && !_disposed) {
        _raiseAfterSync = false;
        _raiseWindows();
      }
    } finally {
      _syncing = false;
    }
  }

  RemoteAppWindows? _hostNow() {
    final host = RemoteAppViewRegistry.instance.windows;
    if (!identical(host, _host)) {
      unawaited(_hostEvents?.cancel());
      _host = host;
      _hostEvents = host?.events.listen(_onHostEvent);
    }
    return host;
  }

  Future<void> _syncOnce() async {
    final host = _hostNow();
    if (host == null) return;
    final snapshot = on ? _latest : null;
    if (snapshot == null) {
      await _closeAll(host);
      if (!on) {
        unawaited(_hostEvents?.cancel());
        _hostEvents = null;
        _host = null;
      }
      return;
    }
    final tops = snapshot.topLevel;
    final alive = {for (final top in tops) top.windowId};
    for (final id in _windows.keys.where((id) => !alive.contains(id)).toList()) {
      await _closeWindow(host, _windows[id]!);
    }
    // The one in front is opened last, so that it is in front.
    for (final top in tops.reversed) {
      if (_locallyClosed.containsKey(top.windowId)) continue;
      final children = snapshot.childrenOf(top.windowId);
      final known = _windows[top.windowId];
      if (known == null) {
        await _open(host, top, children, snapshot);
      } else {
        _follow(host, known, top, children, snapshot);
      }
    }
    await _syncPopups(host);
    _watchEmpty();
    notifyListeners();
  }

  Future<void> _closeAll(RemoteAppWindows host) async {
    _emptyTimer?.cancel();
    _emptyTimer = null;
    for (final window in _windows.values.toList()) {
      await _closeWindow(host, window);
    }
    if (!on && _hadWindows) {
      _hadWindows = false;
      unawaited(_safe(host.quitIfNoWindows()));
    }
    notifyListeners();
  }

  bool get _hasWindowsToShow =>
      _latest?.topLevel.any(
        (top) => !_locallyClosed.containsKey(top.windowId) || _locallyClosed[top.windowId] != null,
      ) ??
      false;

  void _watchEmpty() {
    if (_hasWindowsToShow || !_hadWindows) {
      _emptyTimer?.cancel();
      _emptyTimer = null;
      return;
    }
    _emptyTimer ??= Timer(kAppWindowsEmptyEnd, () {
      _emptyTimer = null;
      if (_disposed || !on || _windows.isNotEmpty || _hasWindowsToShow) return;
      unawaited(appView.endNow());
    });
  }

  // Windows --------------------------------------------------------------------

  RemoteAppWindowSpec _spec(AppLocalWindow window, {Size? size}) {
    final info = window.info;
    return RemoteAppWindowSpec(
      role: RemoteAppWindowRole.window,
      title: info.title.isEmpty ? (appView.appName ?? '') : info.title,
      iconPng: window.icon,
      contentSizePx: size ?? window.localSize ?? appWindowSizePx(info),
      cornerRadiusPx: appWindowCornerPx(info),
      activate: false,
    );
  }

  Future<void> _open(
    RemoteAppWindows host,
    AppViewWindow top,
    List<AppViewWindow> children,
    AppViewWindows snapshot,
  ) async {
    final window = AppLocalWindow(top.windowId, top, children)
      ..icon = snapshot.iconPng ?? appView.launch?.icon
      ..hostSize = appWindowSizePx(top)
      .._framesPerSecond = session.currentStats.displayFps[top.streamId];
    window.localSize = window.hostSize;
    final spec = _spec(window);
    window.applied = spec;
    window.setSize = spec.contentSizePx;
    _windows[window.id] = window;
    // Native events can arrive before the create reply identifies this view.
    final openingEvents = _openingEvents = [];
    final int viewId;
    try {
      viewId = await _openNative(host, spec, top);
    } on Object {
      _windows.remove(window.id);
      return;
    } finally {
      _openingEvents = null;
    }
    if (_disposed || window._closing || !on || appView.phase == AppViewPhase.failed) {
      _windows.remove(window.id);
      unawaited(_safe(host.close(viewId)));
      return;
    }
    window.viewId = viewId;
    _byView[viewId] = window;
    RemoteAppViewRegistry.instance.register(
      viewId,
      (context) => AppWindowView(windows: this, window: window),
    );
    _hadWindows = true;
    _firstTimer?.cancel();
    // The window joins the app's group on the task bar, and wears its number.
    unawaited(RemoteAppShell.instance?.windowOpened(appView, viewId, icon: window.icon));
    for (final event in openingEvents) {
      if (event.viewId == viewId) _onHostEvent(event);
    }
    _reportPresence(window);
    if (!window._closing && window.info.active) unawaited(_safe(host.activate(viewId)));
  }

  Future<int> _openNative(
    RemoteAppWindows host,
    RemoteAppWindowSpec spec,
    AppViewWindow remote,
  ) async {
    final event =
        'event=window_open $_logScope '
        'role=${spec.role.name} window_id=${remote.windowId} stream_id=${remote.streamId}';
    NativeKubeDeskClient.logAppView('$event status=starting');
    try {
      final viewId = await host.open(spec);
      NativeKubeDeskClient.logAppView('$event status=created view_id=$viewId');
      return viewId;
    } on Object catch (error) {
      final platform = error is PlatformException ? error : null;
      final details = platform?.details;
      final stage = details is Map ? details['stage'] : null;
      final win32 = details is Map ? details['win32_error'] : null;
      NativeKubeDeskClient.logAppView(
        '$event status=failed error_code=${platform?.code ?? error.runtimeType}'
        '${stage is String ? ' native_stage=$stage' : ''}'
        '${win32 is int ? ' win32_error=$win32' : ''}',
      );
      rethrow;
    }
  }

  /// A window that is there already: what changed is passed on to its native window.
  void _follow(
    RemoteAppWindows host,
    AppLocalWindow window,
    AppViewWindow top,
    List<AppViewWindow> children,
    AppViewWindows snapshot,
  ) {
    final before = window.info;
    if (before.streamId != top.streamId) window._framesPerSecond = null;
    window.setInfo(top, children);
    window.icon = snapshot.iconPng ?? window.icon;
    final viewId = window.viewId;
    final hostSize = appWindowSizePx(top);
    final hostChanged = window.hostSize == null || !sameWindowSize(window.hostSize!, hostSize);
    window.hostSize = hostSize;
    if (before.streamId != top.streamId) {
      _reportPresence(window);
      if (window.focused) {
        // Its picture came from another stream: the keyboard is to follow it.
        appView.reportFocus(window, focused: true, displayId: top.streamId);
        if (appView.appViewId != null) _bringRemoteForward(window);
      }
    }
    if (viewId == null) return;
    // The size the other computer made of the window is the window's, unless the user
    // is changing it just now: that is asked for when they stop.
    Size? size;
    if (hostChanged &&
        window.state == RemoteAppWindowState.normal &&
        !window.sizing &&
        !sameWindowSize(window.localSize ?? hostSize, hostSize)) {
      size = hostSize;
    }
    final spec = _spec(window, size: size);
    final applied = window.applied;
    if (applied != null &&
        applied.title == spec.title &&
        applied.cornerRadiusPx == spec.cornerRadiusPx &&
        identical(applied.iconPng, spec.iconPng) &&
        sameWindowSize(applied.contentSizePx, spec.contentSizePx)) {
      return;
    }
    window.applied = spec;
    window.setSize = spec.contentSizePx;
    if (size != null) window.localSize = size;
    unawaited(_safe(host.update(viewId, spec)));
  }

  Future<void> _closeWindow(
    RemoteAppWindows host,
    AppLocalWindow window, {
    bool nativeClosed = false,
    bool userInitiated = false,
  }) async {
    window._closing = true;
    window._resizeTimer?.cancel();
    window.touch();
    _windows.remove(window.id);
    appView.forgetFocus(window);
    final viewId = window.viewId;
    if (viewId != null) {
      _byView.remove(viewId);
      RemoteAppViewRegistry.instance.unregister(viewId);
      RemoteAppShell.instance?.windowClosed(appView, viewId);
    }
    for (final popup in _popups.values.where((p) => p.parent.windowId == window.id).toList()) {
      await _closePopup(host, popup);
    }
    if (viewId != null && !nativeClosed) {
      await _safe(host.close(viewId, userInitiated: userInitiated));
    }
  }

  Future<void> _safe(Future<void> work) async {
    try {
      await work;
    } on Object catch (error) {
      if (kDebugMode) debugPrint('remote app window call failed: $error');
    }
  }

  // Menus that reach out ---------------------------------------------------------

  Future<void> _syncPopups(RemoteAppWindows host) async {
    final wanted = <int, (AppLocalWindow, AppViewWindow)>{};
    for (final window in _windows.values) {
      final popups = window.info.stageCrop == null
          ? popupsReachingOut(window.info, window.children)
          : window.children.where(
              (child) =>
                  child.stageCrop != null &&
                  (child.kind == AppViewWindowKind.popup || popupReachesOut(window.info, child)),
            );
      for (final popup in popups) {
        wanted[popup.windowId] = (window, popup);
      }
    }
    for (final popup in _popups.values.toList()) {
      if (!wanted.containsKey(popup.id)) await _closePopup(host, popup);
    }
    for (final entry in wanted.entries) {
      final (window, info) = entry.value;
      final position = window.screenPosition;
      final viewId = window.viewId;
      // Where it goes on the screen is only known once the window has said where it is.
      if (position == null || viewId == null) continue;
      final at = popupScreenPosition(position, window.info, info);
      final spec = RemoteAppWindowSpec(
        role: RemoteAppWindowRole.popup,
        title: '',
        contentSizePx: appWindowSizePx(info),
        cornerRadiusPx: appPopupCornerPx(window.info),
        ownerViewId: viewId,
        screenPositionPx: at,
      );
      final known = _popups[info.windowId];
      if (known == null) {
        final popup = AppLocalPopup(info.windowId, info, window.info)..screenPosition = at;
        _popups[popup.id] = popup;
        try {
          final popupView = await _openNative(host, spec, info);
          if (!_popups.containsKey(popup.id)) {
            unawaited(_safe(host.close(popupView)));
            continue;
          }
          popup.viewId = popupView;
          _popupsByView[popupView] = popup;
          RemoteAppViewRegistry.instance.register(
            popupView,
            (context) => AppPopupView(windows: this, popup: popup),
            popup: true,
          );
        } on Object {
          _popups.remove(popup.id);
        }
      } else {
        final changed =
            known.screenPosition != at ||
            known.parent.windowId != window.id ||
            appWindowSizePx(known.info) != spec.contentSizePx ||
            appPopupCornerPx(known.parent) != spec.cornerRadiusPx;
        known.set(info, window.info);
        known.screenPosition = at;
        final popupView = known.viewId;
        if (changed && popupView != null) unawaited(_safe(host.update(popupView, spec)));
      }
    }
  }

  Future<void> _closePopup(
    RemoteAppWindows host,
    AppLocalPopup popup, {
    bool nativeClosed = false,
  }) async {
    _popups.remove(popup.id);
    final viewId = popup.viewId;
    if (viewId == null) return;
    _popupsByView.remove(viewId);
    RemoteAppViewRegistry.instance.unregister(viewId);
    if (!nativeClosed) await _safe(host.close(viewId));
  }

  // What happens to the native windows -------------------------------------------

  void _onHostEvent(RemoteAppWindowEvent event) {
    final viewId = event.viewId;
    final window = _byView[viewId];
    if (window == null) {
      final popup = _popupsByView[viewId];
      if (popup == null) {
        _openingEvents?.add(event);
      } else if (_host case final host? when event is RemoteAppWindowClosed) {
        unawaited(_closePopup(host, popup, nativeClosed: true));
      }
      return;
    }
    switch (event) {
      case RemoteAppWindowMoved(:final screenPositionPx):
        final first = window.screenPosition == null;
        window.screenPosition = screenPositionPx;
        // The menus that stand outside follow the window (and are placed once it is
        // known where it is).
        if (first || _popups.values.any((p) => p.parent.windowId == window.id)) _requestSync();
      case RemoteAppWindowResized(:final contentSizePx):
        _onResized(window, contentSizePx);
      case RemoteAppWindowDragEnded():
        _finishNativeDrag(window);
      case RemoteAppWindowStateChanged(:final state):
        _onState(window, state);
      case RemoteAppWindowVisibilityChanged(:final visible):
        final before = window.presence;
        window._visible = visible;
        if (window.presence != before) window.touch();
        _reportPresence(window);
      case RemoteAppWindowActivated(:final active):
        _setFocused(window, active);
      case RemoteAppWindowCloseRequested():
        unawaited(closeLocal(window));
      case RemoteAppWindowClosed():
        unawaited(_closeLocal(window, nativeClosed: true));
    }
  }

  void _reportPresence(AppLocalWindow window) {
    if (window._closing) return;
    final streamId = window.info.streamId;
    final presence = window.presence;
    final report = streamId == null ? null : (streamId, presence);
    if (window._reportedPresence == report) return;
    window._reportedPresence = report;
    if (streamId != null) {
      unawaited(
        _safe(
          access.reportAppViewWindowVisibility(
            window.id,
            streamId,
            presence != AppWindowPresence.hidden,
            presence: AppViewWindowPresence.values.byName(presence.name),
          ),
        ),
      );
    }
  }

  void _onStats(SessionStats stats) {
    for (final window in _windows.values) {
      final fps = stats.displayFps[window.info.streamId];
      if (window._framesPerSecond == fps) continue;
      window._framesPerSecond = fps;
      window.touch();
    }
  }

  void _onResized(AppLocalWindow window, Size size) {
    final echo = window.setSize != null && sameWindowSize(window.setSize!, size);
    // A size this side set is echoed once. A later change to the same size is the
    // user's: restoring a window to the size it opened with.
    window.setSize = null;
    window.localSize = size;
    window.applied = _spec(window, size: size);
    if (echo && !window.sizing) return;
    window.sizing = true;
    window._resizeTimer?.cancel();
    window._resizeTimer = Timer(kAppWindowResizeDebounce, () => unawaited(_commitSize(window)));
  }

  /// The user stopped changing the size: the other computer is asked for it.
  Future<void> _commitSize(AppLocalWindow window) async {
    window._resizeTimer = null;
    final size = window.localSize;
    if (_disposed ||
        window._closing ||
        window.state == RemoteAppWindowState.minimized ||
        size == null) {
      window.sizing = false;
      return;
    }
    final settled = window.hostSize != null && sameWindowSize(window.hostSize!, size);
    if (settled) {
      window.sizing = false;
      return;
    }
    final action = window.maximized ? AppViewWindowAction.zoom : AppViewWindowAction.resize;
    final wide = size.width.round();
    final high = size.height.round();
    try {
      final reply = await access.operateAppViewWindow(
        window.id,
        action,
        widthPx: wide,
        heightPx: high,
        appViewId: appView.appViewId,
      );
      if (reply != null) _answered(window, reply, Size(wide.toDouble(), high.toDouble()));
    } on KdError catch (error) {
      if (error.code == 'app_view_window_not_found') {
        await _dropLocal(window);
        return;
      }
      appView.reportWindowFailure(error.code);
    } on Object {
      // The session is going; there is nobody to ask.
    } finally {
      if (window._resizeTimer == null) {
        window.sizing = false;
        _requestSync();
      }
    }
  }

  /// The other computer made the window what [reply] says. Where that is not what
  /// was asked for (the application has a smallest or a largest size), the window
  /// here is that size too.
  void _answered(AppLocalWindow window, AppViewWindow reply, Size asked) {
    final actual = appWindowSizePx(reply);
    window.hostSize = actual;
    final viewId = window.viewId;
    if (viewId == null ||
        _disposed ||
        window._closing ||
        window.state != RemoteAppWindowState.normal ||
        sameWindowSize(actual, asked) ||
        window._resizeTimer != null) {
      return;
    }
    final host = _host;
    if (host == null) return;
    window.localSize = actual;
    final spec = _spec(window, size: actual);
    window.applied = spec;
    window.setSize = actual;
    unawaited(_safe(host.update(viewId, spec)));
  }

  void _onState(AppLocalWindow window, RemoteAppWindowState state) {
    if (window.state == state) return;
    window.state = state;
    window.touch();
    _reportPresence(window);
    // The size that goes with the new state follows in a moment; asked for even where
    // it does not.
    window._resizeTimer?.cancel();
    window.sizing = state != RemoteAppWindowState.minimized;
    window._resizeTimer = window.sizing
        ? Timer(kAppWindowResizeDebounce, () => unawaited(_commitSize(window)))
        : null;
  }

  Future<void> _operate(AppLocalWindow window, AppViewWindowAction action) async {
    try {
      await access.operateAppViewWindow(window.id, action, appViewId: appView.appViewId);
    } on KdError catch (error) {
      if (error.code == 'app_view_window_not_found') await _dropLocal(window);
    } on Object {
      // Nobody left to tell.
    }
  }

  /// The window is gone on the other computer's side: its native window goes too.
  Future<void> _dropLocal(AppLocalWindow window) async {
    final host = _host;
    if (host != null) await _closeWindow(host, window);
    notifyListeners();
  }

  /// Closes this native window and removes its stream from the subscription.
  Future<void> closeLocal(AppLocalWindow window) => _closeLocal(window, nativeClosed: false);

  Future<void> _closeLocal(AppLocalWindow window, {required bool nativeClosed}) async {
    final host = _host;
    if (host == null || window._closing) return;
    _locallyClosed[window.id] = null;
    final closing = _closeWindow(
      host,
      window,
      nativeClosed: nativeClosed,
      userInitiated: !nativeClosed,
    );
    final unsubscribe = _safe(
      access.setAppViewWindowsSubscribed(
        [window.id],
        appViewId: appView.appViewId,
        subscribed: false,
      ),
    );
    _watchEmpty();
    notifyListeners();
    await Future.wait([closing, unsubscribe]);
  }

  /// Whether the host negotiated normal termination of the remote application.
  bool get canQuitApplication => appView.state.quitApplicationSupported;

  /// Asks the application to quit and leaves any confirmation to the application.
  Future<void> quitApplication() async {
    if (!on || !canQuitApplication) return;
    await access.operateAppViewWindow(
      0,
      AppViewWindowAction.quitApplication,
      appViewId: appView.appViewId,
    );
  }

  /// Requests a fresh keyframe for this window's video stream.
  void refreshPicture(AppLocalWindow window) {
    final streamId = window.info.streamId;
    if (streamId == null || window._closing) return;
    unawaited(_safe(access.refreshAppViewWindow(streamId)));
  }

  /// The keyboard went into [window] (it was activated), or left it.
  void _setFocused(AppLocalWindow window, bool focused) {
    if (window.focused == focused) return;
    window.focused = focused;
    if (focused) _lastFocused = window.id;
    _reportPresence(window);
    appView.reportFocus(window, focused: focused, displayId: window.info.streamId);
    if (focused) _bringRemoteForward(window);
    window.touch();
    notifyListeners();
  }

  /// The other computer puts the window in front and gives it the keyboard; input that
  /// follows waits for that.
  void _bringRemoteForward(AppLocalWindow window) {
    final scoped = appView.appViewId != null;
    final work = scoped && window.info.streamId != null
        ? window.info.stageCrop == null
              ? appView.focusSettled
              : appView.focusSettled.then((_) => _operate(window, AppViewWindowAction.activate))
        : _operate(window, AppViewWindowAction.activate);
    if (scoped) window._activation = work;
    _sender.barrier = work;
    unawaited(
      work.whenComplete(() {
        if (identical(_sender.barrier, work)) _sender.barrier = null;
        if (scoped && identical(window._activation, work)) {
          window._activation = null;
          if (!window._closing) window.touch();
        }
      }),
    );
  }

  /// Handles an open request for a window already on the stage.
  Future<bool> openStagedWindow(int windowId) async {
    if (_disposed || !hasStagedWindow(windowId)) return false;
    if (_locallyClosed.containsKey(windowId)) {
      await (_locallyClosed[windowId] ?? _reopenLocalWindows([windowId]));
    }
    return true;
  }

  Future<void> _reopenLocalWindows(List<int> ids) async {
    final request = Future<void>.sync(
      () => access.setAppViewWindowsSubscribed(ids, appViewId: appView.appViewId, subscribed: true),
    );
    for (final id in ids) {
      _locallyClosed[id] = request;
    }
    _watchEmpty();
    try {
      await request;
      _locallyClosed.removeWhere((_, pending) => identical(pending, request));
      _requestSync();
    } finally {
      for (final id in ids) {
        if (identical(_locallyClosed[id], request)) _locallyClosed[id] = null;
      }
      if (!_disposed) _watchEmpty();
    }
  }

  /// Reopens locally closed windows and brings the application to the front.
  void bringForward() {
    if (_locallyClosed.isEmpty || !on) {
      _raiseWindows();
      return;
    }
    final viewId = appView.appViewId;
    final pending = _locallyClosed.values.nonNulls.toSet();
    final ids = [
      for (final entry in _locallyClosed.entries)
        if (entry.value == null) entry.key,
    ];
    if (ids.isNotEmpty) pending.add(_reopenLocalWindows(ids));
    unawaited(
      _safe(Future.wait(pending)).then((_) {
        if (_disposed || !on || appView.appViewId != viewId) return;
        _raiseAfterSync = true;
        _requestSync();
      }),
    );
  }

  void _raiseWindows() {
    final host = _host;
    if (host == null) return;
    final last = focusedWindow;
    for (final window in _windows.values) {
      final viewId = window.viewId;
      if (viewId != null && window != last) unawaited(_safe(host.activate(viewId)));
    }
    final viewId = last?.viewId;
    if (viewId != null) unawaited(_safe(host.activate(viewId)));
  }

  // Input ------------------------------------------------------------------------

  Future<bool> probeDrag(AppLocalWindow window, int x, int y) async {
    final stream = window.info.streamId;
    if (stream == null) return false;
    return access.probeAppViewDrag(
      stream,
      x,
      y,
      windowId: window.info.stageCrop == null ? null : window.id,
    );
  }

  void startNativeDrag(AppLocalWindow window) {
    final viewId = window.viewId;
    final host = _host;
    if (viewId == null || host == null || window._nativeDragging) return;
    window._nativeDragging = true;
    unawaited(
      host
          .startNativeDrag(viewId)
          .then<void>(
            (_) {},
            onError: (Object error) {
              if (kDebugMode) debugPrint('remote app window drag failed: $error');
              if (!window._closing) _finishNativeDrag(window);
            },
          ),
    );
  }

  void _finishNativeDrag(AppLocalWindow window) {
    if (!window._nativeDragging) return;
    window._nativeDragging = false;
    window.touch();
  }

  /// Switches the local window between maximized and restored.
  void toggleMaximized(AppLocalWindow window) {
    unawaited(
      setWindowState(
        window,
        window.maximized ? RemoteAppWindowState.normal : RemoteAppWindowState.maximized,
      ),
    );
  }

  /// Minimizes the local window while leaving the remote window open.
  Future<void> minimize(AppLocalWindow window) =>
      setWindowState(window, RemoteAppWindowState.minimized);

  Future<void> setWindowState(AppLocalWindow window, RemoteAppWindowState state) async {
    final viewId = window.viewId;
    final host = _host;
    if (viewId != null && host != null) await _safe(host.setState(viewId, state));
  }

  // The end ----------------------------------------------------------------------

  @override
  void dispose() {
    _disposed = true;
    _emptyTimer?.cancel();
    _firstTimer?.cancel();
    appView.removeListener(_onAppView);
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    unawaited(_hostEvents?.cancel());
    _sender.dispose();
    final host = _host;
    if (host != null) {
      for (final window in _windows.values.toList()) {
        unawaited(_closeWindow(host, window));
      }
    }
    super.dispose();
  }
}
