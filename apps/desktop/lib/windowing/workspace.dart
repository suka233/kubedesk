import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/widgets.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart';

import '../features/connect/connection_tab.dart';
import '../features/rdp/rdp_tunnels.dart';
import '../features/session/display_names.dart';
import '../features/session/display_text.dart';
import '../features/session/session_clipboard.dart';
import '../features/session/session_displays.dart';
import '../features/session/session_match_window.dart';
import '../l10n/l10n.dart';
import '../shell/current_l10n.dart';
import '../shell/settings_controller.dart';
import '../shell/tab_pin_memory.dart';
import '../util/labels.dart' show nameOrId;
import 'drag_controller.dart';
import 'window_controls.dart';
import 'window_host.dart';

enum TabKind {
  home,
  connecting,
  session,

  /// The picture of the other computer's camera, next to the session it was
  /// asked on.
  camera,

  /// One display, sharing the connection with the tab that opened it.
  display,
}

/// One tab. The same [TabState] (and the [RemoteSession] it holds) is moved
/// between windows; it is never recreated.
class TabState extends ChangeNotifier {
  TabState({
    required this._id,
    required this._kind,
    this._session,
    this._connection,
    this.displayId,
    this.appView = false,
    this.appCatalogId,
    this.icon,
    String title = '',
    this.onClose,
  }) : _defaultTitle = title;

  String _id;
  TabKind _kind;
  RemoteSession? _session;
  ConnectionTab? _connection;
  GlobalKey? _loadingKey;
  bool _approvalSeen = false;

  String get id => _id;
  TabKind get kind => _kind;
  RemoteSession? get session => _session;
  ConnectionTab? get connection => _connection;
  GlobalKey? get loadingKey => _loadingKey;
  bool get approvalSeen => _approvalSeen;

  /// The cast this computer receives that the tab shows, when it is one: a cast has a look of
  /// its own, a picture with no toolbar.
  IncomingCast? get cast {
    final session = _session;
    return session == null ? null : Workspace._receivedCasts[session];
  }

  /// The second screen this computer is that the tab shows, when it is one: it has a look of its
  /// own, a picture with a small way out.
  SecondScreenSession? get secondScreen {
    final session = _session;
    return session == null ? null : Workspace._secondScreens[session];
  }

  /// The display a [TabKind.display] tab shows.
  final int? displayId;

  /// The tab shows one application of the other computer on a screen of its own,
  /// whichever display that is now: a display tab, but not of one display that
  /// is known when it opens.
  final bool appView;
  final int? appCatalogId;

  /// The picture of the application of an [appView] tab, for the tab strip.
  final Uint8List? icon;

  /// What closing the tab does instead of ending [session]: a camera tab
  /// closes the camera and leaves the session as it is; a display tab lets go
  /// of its display, and ends the session only when no other view of it is left.
  final FutureOr<void> Function()? onClose;
  String _defaultTitle;
  String? _customTitle;
  VoidCallback? _stopInitialDisplays;
  VoidCallback? _stopDisplayTitle;

  /// User-chosen title, or the default one.
  String get title => _customTitle ?? _defaultTitle;
  bool get isRenamed => _customTitle != null;

  /// The home tab: always first, and it cannot be closed, renamed, dragged or
  /// moved to another window.
  bool get isHome => kind == TabKind.home;

  bool _pinned = false;

  /// The user pinned this tab: it is kept in front of the others, and does not
  /// close by a stray click. The home tab is not pinned in this sense, it is
  /// [isHome].
  bool get pinned => _pinned;

  void _pin(bool value) {
    if (_pinned == value) return;
    _pinned = value;
    notifyListeners();
  }

  set defaultTitle(String v) {
    _defaultTitle = v;
    notifyListeners();
  }

  /// Empty or null resets to the default title.
  void rename(String? value) {
    final v = value?.trim();
    _customTitle = (v == null || v.isEmpty) ? null : v;
    notifyListeners();
  }
}

/// One top-level window and its tabs.
class WindowState extends ChangeNotifier {
  WindowState({
    required this.viewId,
    required this.isMain,
    required this.host,
  }) {
    controls = _WindowControlsImpl(this);
  }

  /// Flutter view identifier of the window.
  final int viewId;
  final bool isMain;
  final WindowHost host;
  final List<TabState> tabs = [];
  String? activeTabId;
  bool _visible = true;

  /// Whether the window is on screen: not minimized, not hidden in the tray.
  /// What a window nobody sees would draw is not worth the frames.
  bool get visible => _visible;
  Set<TabState> _mainTabs = {};

  /// Whether the window has keyboard focus.
  final ValueNotifier<bool> focused = ValueNotifier(false);
  final ValueNotifier<bool> fullscreen = ValueNotifier(false);

  /// Set when the user asked to close the window and a confirmation is needed.
  bool closeRequested = false;

  late final WindowControls controls;

  TabState? get activeTab {
    for (final t in tabs) {
      if (t.id == activeTabId) return t;
    }
    return tabs.isEmpty ? null : tabs.first;
  }

  int indexOf(String tabId) => tabs.indexWhere((t) => t.id == tabId);

  Iterable<TabState> get sessionTabs => tabs.where((t) => t.kind == TabKind.session);

  /// The window holds one remote app and nothing else. Such a window is meant to
  /// feel like the window of a local app: it has no tab strip, and takes no tab
  /// dragged to it. (Should another tab get in all the same, the strip is there
  /// again, so that tab can be reached.)
  bool get immersive =>
      !isMain && tabs.length == 1 && (tabs.first.appView || tabs.first.cast != null || tabs.first.secondScreen != null);

  void _setVisible(bool visible) {
    if (_visible == visible) return;
    _visible = visible;
    touch();
  }

  void _syncMainTabs(Set<TabState> mainTabs) {
    for (final tab in _mainTabs.difference(mainTabs)) {
      SessionDisplayViews.of(tab.session!)?.removeMainTab(tab);
    }
    final active = activeTab;
    for (final tab in mainTabs) {
      SessionDisplayViews.of(tab.session!)?.setMainTabVisibility(
        tab,
        _visible && identical(tab, active),
      );
    }
    _mainTabs = mainTabs;
  }

  void _forgetDesktops() {
    _setVisible(false);
    _syncMainTabs({});
  }

  void touch() {
    _syncMainTabs(sessionTabs.toSet());
    final active = activeTab;
    for (final tab in tabs) {
      if (tab.displayId case final id?) {
        final views = SessionDisplayViews.of(tab.session!);
        views?.setDisplayVisible(id, _visible && identical(tab, active));
      }
    }
    notifyListeners();
  }
}

class _WindowControlsImpl implements WindowControls {
  _WindowControlsImpl(this._window);

  final WindowState _window;

  @override
  int get viewId => _window.viewId;
  @override
  ValueListenable<bool> get focused => _window.focused;
  @override
  ValueListenable<bool> get fullscreen => _window.fullscreen;
  @override
  Future<void> setFullscreen(bool value) => _window.host.setFullscreen(_window.viewId, value);
  @override
  void closeTab(String tabId) => unawaited(Workspace.instance.closeTab(tabId));
  @override
  void openCameraTab(
    RemoteSession session, {
    required String title,
    required FutureOr<void> Function() onClose,
  }) => Workspace.instance.openCamera(session, title: title, onClose: onClose);
  @override
  Future<bool> openDisplayWindow(
    RemoteSession session, {
    required int displayId,
    required String title,
    required FutureOr<void> Function() onClose,
  }) => Workspace.instance.openDisplayWindow(
    session,
    displayId: displayId,
    title: title,
    onClose: onClose,
  );
  @override
  Future<bool> openDisplayTab(
    RemoteSession session, {
    required int displayId,
    required String title,
    required FutureOr<void> Function() onClose,
    required bool activate,
  }) => Workspace.instance.openDisplayTab(
    session,
    viewId: viewId,
    displayId: displayId,
    title: title,
    onClose: onClose,
    activate: activate,
  );
  @override
  Future<bool> openAppViewWindow(
    RemoteSession session, {
    required String title,
    Uint8List? icon,
    int? catalogId,
    required FutureOr<void> Function() onClose,
  }) => Workspace.instance.openAppViewWindow(
    session,
    title: title,
    icon: icon,
    catalogId: catalogId,
    onClose: onClose,
  );
  @override
  void showSessionTab(RemoteSession session) => Workspace.instance.showSessionTab(session);
}

/// A small separate window opened with [Workspace.openAuxWindow].
class AuxWindowState {
  AuxWindowState({
    required this.viewId,
    required this.title,
    required this.builder,
    this.onClosed,
  });

  final int viewId;
  final String title;
  final WidgetBuilder builder;
  final VoidCallback? onClosed;

  /// Whether the window is on screen, as far as the native layer tells.
  final ValueNotifier<bool> visible = ValueNotifier(true);
}

/// Identifier of the home tab.
const homeTabId = 'home';

/// The set of windows and tabs of the process.
///
/// All windows live in one Flutter engine and one isolate, so a [TabState]
/// can be handed from one [WindowState] to another directly.
class Workspace extends ChangeNotifier {
  Workspace({
    WindowHost? host,
    this._settings,
    Future<void> Function()? stopSessions,
    this._beginExit,
    this._installOnExit,
  }) : host = host ?? NativeWindowHost(),
       _stopSessions = stopSessions ?? NativeKubeDeskClient.stopForExit {
    drag = DragController(this);
  }

  /// Process-wide instance, created at start-up (or by tests).
  static late Workspace instance;

  final WindowHost host;
  final SettingsController? _settings;
  final Future<void> Function() _stopSessions;
  final VoidCallback? _beginExit;
  final Future<void> Function()? _installOnExit;
  late final DragController drag;
  final List<WindowState> windows = [];
  final Map<int, AuxWindowState> auxWindows = {};
  WindowCapabilities capabilities = const WindowCapabilities();

  /// Incremented whenever the user asked for a new window that this system
  /// cannot open; window shells show a notice.
  final ValueNotifier<int> newWindowUnsupported = ValueNotifier(0);
  StreamSubscription<WindowEvent>? _events;
  int _focusedViewId = -1;
  Future<void>? _quitting;

  /// Maximum time the native session shutdown can delay quitting.
  static const quitSessionTimeout = Duration(seconds: 2);

  /// Default size of windows created for torn-off tabs.
  static const sessionWindowSize = Size(1100, 720);
  static const sessionWindowMinSize = Size(640, 420);

  /// Reads the capabilities and creates the main window with the home tab.
  Future<void> init() async {
    capabilities = await host.capabilities();
    final main = WindowState(
      viewId: capabilities.mainViewId,
      isMain: true,
      host: host,
    );
    main.tabs.add(TabState(id: homeTabId, kind: TabKind.home));
    main.activeTabId = homeTabId;
    main.focused.value = true;
    windows.add(main);
    _focusedViewId = main.viewId;
    addListener(_syncClipboardFocus);
    _events = host.events.listen(_onEvent);
    // The system can have put the window in full screen before the interface
    // started (a window restored as it was left): no event tells of that.
    try {
      final screen = await host.snapshot();
      if (screen.byViewId(main.viewId)?.fullscreen ?? false) main.fullscreen.value = true;
    } on Object {
      // Without native windows there is nothing to ask.
    }
    notifyListeners();
  }

  @override
  void dispose() {
    SessionClipboard.activate(null);
    unawaited(_events?.cancel());
    for (final window in windows) {
      window._forgetDesktops();
    }
    super.dispose();
  }

  // Lookup -------------------------------------------------------------------

  WindowState get mainWindow => windows.firstWhere((w) => w.isMain);

  WindowState? windowByView(int viewId) {
    for (final w in windows) {
      if (w.viewId == viewId) return w;
    }
    return null;
  }

  WindowState? windowOfTab(String tabId) {
    for (final w in windows) {
      if (w.indexOf(tabId) >= 0) return w;
    }
    return null;
  }

  TabState? tabById(String tabId) => windowOfTab(tabId)?.tabs.firstWhere((t) => t.id == tabId);

  /// The window that currently has keyboard focus, if it is one of ours.
  WindowState? get focusedWindow => windowByView(_focusedViewId);

  void _syncClipboardFocus() {
    final tab = focusedWindow?.activeTab;
    SessionClipboard.activate(tab?.kind == TabKind.camera ? null : tab?.session);
  }

  /// Whether this system can show more than one window.
  bool get canCreateWindows => capabilities.multiView;

  // Tabs ---------------------------------------------------------------------

  int _nextConnection = 0;

  /// Inserts a pending connection in the window before starting its handshake.
  TabState openConnection(ConnectionTab connection, {int? viewId}) {
    final window = _sessionWindow(viewId);
    final tab = TabState(
      id: 'connecting-${++_nextConnection}',
      kind: TabKind.connecting,
      connection: connection,
      title: connection.label,
    );
    window.tabs.add(tab);
    window.activeTabId = tab.id;
    window.touch();
    notifyListeners();
    unawaited(host.focusWindow(window.viewId));
    return tab;
  }

  /// Gives a pending tab its session in the window that holds it now.
  /// Returns false if the user closed the tab before the session arrived.
  bool completeConnection(TabState pending, RemoteSession session) {
    final window = windowOfTab(pending.id);
    if (window == null) return false;
    _openSession(session, viewId: window.viewId, initial: true, pending: pending);
    return true;
  }

  WindowState _sessionWindow(int? viewId) {
    final asked = viewId == null ? null : windowByView(viewId);
    return asked == null || asked.immersive ? mainWindow : asked;
  }

  /// The casts this computer receives, by the session that carries them.
  static final Expando<IncomingCast> _receivedCasts = Expando('receivedCasts');

  /// The second screens this computer is, by the session that carries them.
  static final Expando<SecondScreenSession> _secondScreens = Expando('secondScreens');

  /// Opens [cast] in a new tab of the main window and activates it. The tab shows the cast
  /// the way a cast is shown, and comes back that way where it was closed and is asked for
  /// again.
  TabState openCast(IncomingCast cast) {
    _receivedCasts[cast.session] = cast;
    return _openSession(cast.session, title: cast.sourceName, initial: true);
  }

  /// Opens [session] in a new tab of the main window (or of [viewId]) and
  /// activates it.
  TabState openSession(RemoteSession session, {int? viewId, String? title}) {
    return _openSession(session, viewId: viewId, title: title, initial: true);
  }

  /// Opens an extended display in its own full-screen viewing window.
  Future<({TabState tab, WindowState window})?> openSecondScreen(SecondScreenSession screen) async {
    final session = screen.session;
    if (session == null || session.currentState.isClosed) return null;
    _secondScreens[session] = screen;
    if (!canCreateWindows) {
      if (screen.physicalDisplayId != null) return null;
      final tab = _openSession(session, initial: false);
      final window = windowOfTab(tab.id)!;
      await window.controls.setFullscreen(true);
      return (tab: tab, window: window);
    }
    final title = '${screen.peerName} (${screen.id})';
    final viewId = await host.createWindow(
      CreateWindowSpec(
        kind: WindowKind.session,
        size: sessionWindowSize,
        title: title,
        minSize: sessionWindowMinSize,
        activate: screen.physicalDisplayId == null,
      ),
    );
    final window = WindowState(viewId: viewId, isMain: false, host: host);
    windows.add(window);
    try {
      if (screen.physicalDisplayId != null) await screen.pinWindow(title);
      if (session.currentState.isClosed) {
        await _destroyWindow(window);
        await screen.unpinWindow();
        return null;
      }
      await window.controls.setFullscreen(true);
      final tab = _openSession(session, viewId: viewId, initial: false);
      return (tab: tab, window: window);
    } on Object {
      await _destroyWindow(window);
      await screen.unpinWindow();
      rethrow;
    }
  }

  TabState _openSession(
    RemoteSession session, {
    int? viewId,
    String? title,
    required bool initial,
    TabState? pending,
  }) {
    final window = _sessionWindow(viewId);
    final defaultTitle = title ?? nameOrId(session.peerName, session.peerId);
    final index = pending == null ? window.tabs.length : window.indexOf(pending.id);
    final wasActive = pending == null || window.activeTabId == pending.id;
    final pin =
        (TabPinMemory.instance?.isPinned(session.peerId) ?? false) &&
        !_hasLiveSessionTab(session.peerId);
    final tab =
        pending ??
        TabState(
          id: sessionTabId(session),
          kind: TabKind.session,
          session: session,
          title: defaultTitle,
        );
    if (pending != null) {
      final connection = pending.connection!;
      window.tabs.removeAt(index);
      tab
        .._loadingKey = connection.loadingKey
        .._approvalSeen = connection.approvalSeen
        .._connection = null
        .._id = sessionTabId(session)
        .._kind = TabKind.session
        .._session = session
        ..defaultTitle = defaultTitle;
    }
    final views = SessionDisplayViews.of(session);
    views?.trackDesktop();
    if (pin) tab._pin(true);
    window.tabs.insert(tab.pinned ? _pinnedEnd(window) : index, tab);
    if (wasActive) window.activeTabId = tab.id;
    window.touch();
    notifyListeners();
    if (pending == null) unawaited(host.focusWindow(window.viewId));
    if (initial && views != null && _settings?.value.openDisplayTabs == true) {
      _openInitialDisplays(tab, views);
    }
    return tab;
  }

  void _openInitialDisplays(TabState tab, SessionDisplayViews views) {
    final session = views.session;
    final subscriptions = <StreamSubscription<Object?>>[];
    void stop() {
      for (final subscription in subscriptions) {
        unawaited(subscription.cancel());
      }
      tab._stopInitialDisplays = null;
    }

    void openWhenReady() {
      if (session.currentState.isClosed) {
        stop();
      } else if (session.currentState.kind == SessionStateKind.connected &&
          session.currentDisplays.isNotEmpty) {
        stop();
        final l = currentL10n(language: _settings!.value.language);
        unawaited(openAllDisplays(tab.id, l).catchError((Object _) {}));
      }
    }

    tab._stopInitialDisplays = stop;
    subscriptions.addAll([
      session.state.listen((_) => openWhenReady()),
      session.displays.listen((_) => openWhenReady()),
    ]);
    openWhenReady();
  }

  /// Whether this tab's session can show its displays together.
  bool canOpenAllDisplays(TabState tab) {
    if (tab.kind != TabKind.session && tab.displayId == null) return false;
    final session = tab.session!;
    final views = SessionDisplayViews.of(session);
    return views != null &&
        views.multi &&
        !views.matchOnly &&
        session.currentState.kind == SessionStateKind.connected &&
        SessionDisplayViews.normalDisplays(session.currentDisplays).length > 1;
  }

  /// Opens displays that do not have a view yet, without changing the active tab.
  Future<void> openAllDisplays(String tabId, AppLocalizations l) async {
    final tab = tabById(tabId);
    if (tab == null || !canOpenAllDisplays(tab)) return;
    final session = tab.session!;
    final views = SessionDisplayViews.of(session)!;
    final entries = displayEntries(
      l,
      SessionDisplayViews.normalDisplays(session.currentDisplays),
      matchedId: views.access.matchWindow?.matchWindowState.display?.id,
    );
    final main = tabById(sessionTabId(session));
    if (main != null) _labelMainDisplay(main, views, l);
    for (final entry in entries) {
      final window = windowOfTab(tabId);
      if (window == null) return;
      final id = entry.display.id;
      if ((!views.tiled && main != null && views.mainDisplayId == id) ||
          tabById(displayTabId(session, id)) != null) {
        continue;
      }
      await views.openTab(
        id,
        controls: window.controls,
        title: displayWindowTitle(l, session, entry.name),
        activate: false,
      );
    }
  }

  void _labelMainDisplay(TabState tab, SessionDisplayViews views, AppLocalizations l) {
    if (tab._stopDisplayTitle != null) return;
    final base = tab._defaultTitle;
    void updateTitle() {
      final displays = SessionDisplayViews.normalDisplays(views.session.currentDisplays);
      final shown = views.tiled ? null : views.mainDisplayId;
      final display = displays.where((display) => display.id == shown).firstOrNull;
      final title = display == null
          ? base
          : l.sessionDisplayWindowTitle(
              base,
              displayNameOf(
                l,
                displays,
                display,
                matchedId: views.access.matchWindow?.matchWindowState.display?.id,
              ),
            );
      if (tab._defaultTitle != title) {
        tab.defaultTitle = title;
        windowOfTab(tab.id)?.touch();
      }
    }

    views.addListener(updateTitle);
    final inventory = views.session.displays.listen((_) => updateTitle());
    tab._stopDisplayTitle = () {
      views.removeListener(updateTitle);
      unawaited(inventory.cancel());
    };
    updateTitle();
  }

  /// Opens the tab that shows the camera of [session], right after the tab of
  /// the session itself, and brings it forward; one that is open already is only
  /// brought forward. Closing it calls [onClose], and does not end the session.
  TabState openCamera(
    RemoteSession session, {
    required String title,
    required FutureOr<void> Function() onClose,
  }) {
    final id = 'camera-${session.sessionId}';
    final open = tabById(id);
    if (open != null) {
      activateTab(id);
      final window = windowOfTab(id);
      if (window != null) unawaited(host.focusWindow(window.viewId));
      return open;
    }
    final sessionTab = sessionTabId(session);
    final window = windowOfTab(sessionTab) ?? mainWindow;
    final tab = TabState(
      id: id,
      kind: TabKind.camera,
      session: session,
      title: title,
      onClose: onClose,
    );
    final after = window.indexOf(sessionTab);
    // Not among the pinned tabs, if the session's own tab is one of them.
    final at = after < 0 ? window.tabs.length : math.max(after + 1, _pinnedEnd(window));
    window.tabs.insert(at, tab);
    window.activeTabId = tab.id;
    window.touch();
    notifyListeners();
    unawaited(host.focusWindow(window.viewId));
    return tab;
  }

  /// Identifier of the tab of [session].
  static String sessionTabId(RemoteSession session) => 'tab-${session.sessionId}';

  /// Identifier of the tab that shows [displayId] of [session].
  static String displayTabId(RemoteSession session, int displayId) =>
      'display-${session.sessionId}-$displayId';

  /// Adds one display of [session] to [viewId], reusing an open view of it.
  Future<bool> openDisplayTab(
    RemoteSession session, {
    required int viewId,
    required int displayId,
    required String title,
    required FutureOr<void> Function() onClose,
    required bool activate,
  }) async {
    final window = windowByView(viewId);
    if (window == null ||
        window.immersive ||
        session.currentState.isClosed ||
        !_viewed(session, {})) {
      return false;
    }
    final id = displayTabId(session, displayId);
    final current = windowOfTab(id);
    if (current != null) {
      if (activate) await moveTab(id, viewId);
    } else {
      window.tabs.add(
        TabState(
          id: id,
          kind: TabKind.display,
          session: session,
          displayId: displayId,
          title: title,
          onClose: onClose,
        ),
      );
      window.touch();
      notifyListeners();
    }
    if (activate) activateTab(id);
    return true;
  }

  /// Opens a window that shows one display of [session] and nothing else. The
  /// window shares the session with the tab that is open already; closing it
  /// runs [onClose], and ends the session only when it was the last view of it.
  ///
  /// A window for that display that is open already is brought forward. Returns
  /// false when this system cannot open another window.
  Future<bool> openDisplayWindow(
    RemoteSession session, {
    required int displayId,
    required String title,
    required FutureOr<void> Function() onClose,
  }) async {
    final id = displayTabId(session, displayId);
    if (tabById(id) != null) {
      final detached = await detachTab(id);
      if (detached == null) return false;
      activateTab(id);
      return true;
    }
    if (!canCreateWindows) {
      newWindowUnsupported.value++;
      return false;
    }
    final viewId = await host.createWindow(
      CreateWindowSpec(
        kind: WindowKind.session,
        size: sessionWindowSize,
        title: title,
        minSize: sessionWindowMinSize,
        minimizable: true,
      ),
    );
    final window = WindowState(viewId: viewId, isMain: false, host: host);
    final tab = TabState(
      id: id,
      kind: TabKind.display,
      session: session,
      displayId: displayId,
      title: title,
      onClose: onClose,
    );
    window.tabs.add(tab);
    window.activeTabId = tab.id;
    windows.add(window);
    window.touch();
    notifyListeners();
    return true;
  }

  /// Identifier of the tab that shows one application of [session].
  static String appViewTabId(RemoteSession session, {int? catalogId}) =>
      'app-view-${session.sessionId}${catalogId == null ? '' : '-$catalogId'}';

  /// Opens a window that shows one application of the other computer and nothing
  /// else. Like [openDisplayWindow], it shares the session with the tab that is
  /// open already, and ends it only when it was the last view of it. The window
  /// has no tab strip (see [WindowState.immersive]); which display it shows is up
  /// to the application's screen, which changes when the other computer has to
  /// rebuild it. Where [icon] is a picture, the window wears it in the task bar.
  Future<bool> openAppViewWindow(
    RemoteSession session, {
    required String title,
    Uint8List? icon,
    int? catalogId,
    required FutureOr<void> Function() onClose,
  }) async {
    final id = appViewTabId(session, catalogId: catalogId);
    final open = tabById(id);
    if (open != null) {
      open.defaultTitle = title;
      activateTab(id);
      final window = windowOfTab(id);
      if (window != null) unawaited(host.focusWindow(window.viewId));
      return true;
    }
    if (!canCreateWindows) {
      newWindowUnsupported.value++;
      return false;
    }
    final viewId = await host.createWindow(
      CreateWindowSpec(
        kind: WindowKind.session,
        size: sessionWindowSize,
        title: title,
        minSize: sessionWindowMinSize,
        minimizable: true,
      ),
    );
    if (icon != null) unawaited(host.setIcon(viewId, icon));
    final window = WindowState(viewId: viewId, isMain: false, host: host);
    final tab = TabState(
      id: id,
      kind: TabKind.display,
      session: session,
      appView: true,
      appCatalogId: catalogId,
      icon: icon,
      title: title,
      onClose: onClose,
    );
    window.tabs.add(tab);
    window.activeTabId = tab.id;
    windows.add(window);
    notifyListeners();
    return true;
  }

  /// Brings the tab of [session] forward in the window it is in, and opens it
  /// again in the main window where it was closed.
  void showSessionTab(RemoteSession session) {
    final id = sessionTabId(session);
    final window = windowOfTab(id);
    if (window == null) {
      _openSession(session, initial: false);
      return;
    }
    activateTab(id);
    unawaited(host.focusWindow(window.viewId));
  }

  void activateTab(String tabId) {
    final w = windowOfTab(tabId);
    if (w == null || w.activeTabId == tabId) return;
    w.activeTabId = tabId;
    w.touch();
    notifyListeners();
  }

  void renameTab(String tabId, String? title) => tabById(tabId)?.rename(title);

  /// Smallest index a tab may take in [w]; the home tab stays first.
  int _minIndex(WindowState w) => w.isMain ? 1 : 0;

  /// How many tabs at the start of [w] are the home tab or pinned: the others
  /// come after them.
  int _pinnedEnd(WindowState w) {
    var n = 0;
    while (n < w.tabs.length && (w.tabs[n].isHome || w.tabs[n].pinned)) {
      n++;
    }
    return n;
  }

  /// Whether a tab of the device [peerId] is open and its session not over.
  bool _hasLiveSessionTab(String peerId) {
    final id = peerId.trim().toLowerCase();
    return windows.any(
      (w) => w.tabs.any(
        (t) =>
            t.kind == TabKind.session &&
            t.session!.peerId.trim().toLowerCase() == id &&
            !t.session!.currentState.isClosed,
      ),
    );
  }

  void reorderTab(String tabId, int index) {
    final w = windowOfTab(tabId);
    if (w == null) return;
    final from = w.indexOf(tabId);
    final tab = w.tabs[from];
    if (tab.isHome) return;
    // Pinned tabs keep to the front, the others to what comes after them.
    final end = _pinnedEnd(w);
    final to = tab.pinned
        ? index.clamp(_minIndex(w), end - 1)
        : index.clamp(end, w.tabs.length - 1);
    if (to == from) return;
    w.tabs
      ..removeAt(from)
      ..insert(to, tab);
    w.touch();
    notifyListeners();
  }

  /// Moves a tab into window [toViewId] at [index] (end when null).
  Future<void> moveTab(String tabId, int toViewId, {int? index}) async {
    final src = windowOfTab(tabId);
    final dst = windowByView(toViewId);
    if (src == null || dst == null) return;
    if (src == dst) {
      if (index != null) reorderTab(tabId, index);
      return;
    }
    // A window that is one remote app takes no other tab.
    if (dst.immersive) return;
    final tab = src.tabs.firstWhere((t) => t.id == tabId);
    if (tab.isHome) return;
    _removeFromWindow(src, tab);
    final end = _pinnedEnd(dst);
    final at = tab.pinned
        ? (index ?? end).clamp(_minIndex(dst), end)
        : (index ?? dst.tabs.length).clamp(end, dst.tabs.length);
    dst.tabs.insert(at, tab);
    dst.activeTabId = tab.id;
    dst.touch();
    notifyListeners();
    unawaited(host.focusWindow(dst.viewId));
    if (src.tabs.isEmpty && !src.isMain) await _destroyWindow(src);
  }

  /// Gives the tab a window of its own with its top-left corner at [topLeft]
  /// (screen units). A non-main window that only holds this tab is moved
  /// instead. Returns the window now holding the tab.
  Future<WindowState?> detachTab(String tabId, {Offset? topLeft}) async {
    final src = windowOfTab(tabId);
    if (src == null) return null;
    final tab = src.tabs.firstWhere((t) => t.id == tabId);
    if (tab.isHome) return null;
    if (src.tabs.length == 1 && !src.isMain) {
      if (topLeft != null) await host.moveWindow(src.viewId, topLeft);
      await host.focusWindow(src.viewId);
      return src;
    }
    if (!canCreateWindows) {
      newWindowUnsupported.value++;
      return null;
    }
    final viewId = await host.createWindow(
      CreateWindowSpec(
        kind: WindowKind.session,
        size: sessionWindowSize,
        topLeft: topLeft,
        title: tab.title,
        minSize: sessionWindowMinSize,
        minimizable: true,
      ),
    );
    if (windowOfTab(tab.id) != src) {
      await host.closeWindow(viewId);
      return null;
    }
    final dst = WindowState(viewId: viewId, isMain: false, host: host);
    windows.add(dst);
    _removeFromWindow(src, tab);
    dst.tabs.add(tab);
    dst.activeTabId = tab.id;
    dst.touch();
    notifyListeners();
    return dst;
  }

  /// Closes a tab. A session ends with its last view; the last tab of a
  /// secondary window closes that window. The home tab cannot be closed.
  Future<void> closeTab(String tabId) async {
    final w = windowOfTab(tabId);
    if (w == null) return;
    final tab = w.tabs.firstWhere((t) => t.id == tabId);
    if (tab.isHome) return;
    _removeFromWindow(w, tab);
    final ended = _endTab(tab, {tab});
    notifyListeners();
    if (w.tabs.isEmpty && !w.isMain) await _destroyWindow(w);
    // The camera of a session that is over has nothing left to show.
    if (ended) await _closeCameraTabsOf(tab.session);
  }

  Future<void> _closeCameraTabsOf(RemoteSession? session) async {
    if (session == null) return;
    final open = [
      for (final w in windows)
        for (final t in w.tabs)
          if (t.kind == TabKind.camera && t.session == session) t.id,
    ];
    for (final id in open) {
      await closeTab(id);
    }
  }

  /// The tabs of the window of [tabId] that "close other tabs" would close: not
  /// the home tab and not the pinned ones, which stay.
  List<TabState> otherClosableTabs(String tabId) {
    final w = windowOfTab(tabId);
    if (w == null) return const [];
    return [
      for (final t in w.tabs)
        if (t.id != tabId && !t.isHome && !t.pinned) t,
    ];
  }

  /// The tabs after [tabId] in its window that "close tabs to the right" would
  /// close: not the pinned ones, which stay.
  List<TabState> closableTabsToRight(String tabId) {
    final w = windowOfTab(tabId);
    if (w == null) return const [];
    return [
      for (final t in w.tabs.skip(w.indexOf(tabId) + 1))
        if (!t.isHome && !t.pinned) t,
    ];
  }

  Future<void> closeOtherTabs(String tabId) async {
    for (final t in otherClosableTabs(tabId)) {
      await closeTab(t.id);
    }
  }

  Future<void> closeTabsToRight(String tabId) async {
    for (final t in closableTabsToRight(tabId)) {
      await closeTab(t.id);
    }
  }

  /// Pins the tab of a session to the front of its window, or lets it go back
  /// among the others. The device is remembered, so that its next connection
  /// opens pinned too. Only session tabs can be pinned.
  void setPinned(String tabId, bool pinned) {
    final w = windowOfTab(tabId);
    if (w == null) return;
    final tab = w.tabs.firstWhere((t) => t.id == tabId);
    if (tab.kind != TabKind.session || tab.pinned == pinned) return;
    w.tabs.remove(tab);
    tab._pin(pinned);
    // At the end of the pinned tabs, or at the front of the others.
    w.tabs.insert(_pinnedEnd(w), tab);
    TabPinMemory.instance?.remember(tab.session!.peerId, pinned: pinned);
    w.touch();
    notifyListeners();
  }

  /// Lets the tab [replacementId], which opened for the same device, take the
  /// place of [tabId]: its spot, its pin and its name. Then [tabId] is closed.
  Future<void> replaceTab(String tabId, String replacementId) async {
    final w = windowOfTab(tabId);
    final old = tabById(tabId);
    final next = tabById(replacementId);
    if (w == null || old == null || next == null || old == next) return;
    if (windowOfTab(replacementId) == w) {
      next._pin(old.pinned);
      if (old.isRenamed) next.rename(old.title);
      w.tabs.remove(next);
      w.tabs.insert(w.indexOf(tabId), next);
      w.activeTabId = next.id;
      w.touch();
      notifyListeners();
    }
    await closeTab(tabId);
  }

  void _removeFromWindow(WindowState w, TabState tab) {
    final i = w.indexOf(tab.id);
    if (i < 0) return;
    w.tabs.removeAt(i);
    if (w.activeTabId == tab.id) {
      w.activeTabId = w.tabs.isEmpty ? null : w.tabs[(i - 1).clamp(0, w.tabs.length - 1)].id;
    }
    w.touch();
  }

  /// Whether a tab of another kind than camera shows [session], not counting
  /// the tabs in [closing].
  bool _viewed(RemoteSession session, Set<TabState> closing) => windows.any(
    (w) => w.tabs.any(
      (t) =>
          t.session == session &&
          (t.kind == TabKind.session || t.kind == TabKind.display) &&
          !closing.contains(t),
    ),
  );

  /// Ends what a tab stands for: its own way (a camera is closed, a display is
  /// let go), and its session unless another tab still shows it ([closing] are
  /// the tabs that go away together with this one). Returns whether the session
  /// was ended.
  bool _endTab(TabState tab, Set<TabState> closing, {Set<RemoteSession>? ended}) {
    tab.connection?.close();
    if (tab.kind == TabKind.session) {
      tab._stopInitialDisplays?.call();
      tab._stopDisplayTitle?.call();
    }
    final onClose = tab.onClose;
    if (onClose != null) {
      unawaited(Future<void>.sync(onClose).catchError((Object _) {}));
      if (tab.kind != TabKind.display) return false;
    }
    final s = tab.session;
    if (s == null || _viewed(s, closing)) return false;
    if (tab.appView &&
        (s.appViewAccess?.appViewState.views.values.any((view) => view.display?.seamless == true) ??
            false)) {
      return false;
    }
    if (ended != null && !ended.add(s)) return false;
    unawaited(SessionMatchWindow.closeSession(s).catchError((Object _) {}));
    return true;
  }

  /// [_endTab] for tabs that are closed together.
  Set<RemoteSession> _endTabs(Iterable<TabState> tabs) {
    final closing = tabs.toSet();
    final ended = <RemoteSession>{};
    for (final tab in closing) {
      _endTab(tab, closing, ended: ended);
    }
    return ended;
  }

  Future<void> _destroyWindow(WindowState w, {bool userInitiated = false}) async {
    w._forgetDesktops();
    windows.remove(w);
    notifyListeners();
    await host.closeWindow(w.viewId, userInitiated: userInitiated);
  }

  // Window closing -----------------------------------------------------------

  /// Number of open sessions that closing [w] would end: those that have no
  /// view left outside it (all of them for the main window, which quits the
  /// application, and with it what is open in Remote Desktop).
  int sessionsAffectedByClosing(WindowState w) {
    final closing = (w.isMain ? windows : [w]).expand((x) => x.tabs).toSet();
    final ending = {
      for (final t in closing)
        if ((t.kind == TabKind.session || t.kind == TabKind.display) &&
            !(t.session?.currentState.isClosed ?? true) &&
            !_viewed(t.session!, closing))
          t.session,
    };
    return ending.length + (w.isMain ? RdpTunnels.instance.inUse : 0);
  }

  /// How many people control this computer right now. Set by whoever hosts
  /// sessions; null when nobody can.
  int Function()? hostSessionCount;

  /// Number of people controlling this computer whom closing [w] would
  /// disconnect: quitting the application ends their sessions too.
  int hostSessionsAffectedByClosing(WindowState w) =>
      w.isMain ? (hostSessionCount?.call() ?? 0) : 0;

  /// Handles a close request from the user. Asks for confirmation (through
  /// [WindowState.closeRequested]) when sessions would be ended.
  Future<void> requestCloseWindow(int viewId) async {
    if (auxWindows.containsKey(viewId)) {
      closeAuxWindow(viewId, userInitiated: true);
      return;
    }
    final w = windowByView(viewId);
    if (w == null) {
      await host.closeWindow(viewId, userInitiated: true);
      return;
    }
    if (w.isMain && _quitting != null) {
      await _quitting;
      return;
    }
    if (sessionsAffectedByClosing(w) == 0 && hostSessionsAffectedByClosing(w) == 0) {
      await closeWindowNow(viewId);
      return;
    }
    w.closeRequested = true;
    w.touch();
    unawaited(host.focusWindow(viewId));
  }

  void cancelCloseRequest(int viewId) {
    final w = windowByView(viewId);
    if (w == null || !w.closeRequested) return;
    w.closeRequested = false;
    w.touch();
  }

  /// Closes the window without asking; quits the application for the main one.
  Future<void> closeWindowNow(int viewId) async {
    final w = windowByView(viewId);
    if (w == null) return;
    if (w.isMain) {
      await (_quitting ??= _quitApplication());
      return;
    }
    final gone = [...w.tabs.where((t) => !t.isHome)];
    final ended = _endTabs(gone);
    w.tabs.clear();
    await _destroyWindow(w, userInitiated: true);
    for (final session in ended) {
      await _closeCameraTabsOf(session);
    }
  }

  /// Exits normally after an installer has already taken ownership of the update.
  Future<void> quitForUpdate() => _quitting ??= _quitApplication(installUpdate: false);

  Future<void> _quitApplication({bool installUpdate = true}) async {
    final tabs = [
      for (final window in windows) ...window.tabs.where((tab) => !tab.isHome),
    ];
    for (final tab in tabs) {
      if (tab.session case final session?) SessionMatchWindow.beginSessionClose(session);
    }
    if (installUpdate) _beginExit?.call();
    _endTabs(tabs);
    try {
      // The runtime also owns sessions with no tab and closes already in progress.
      await _stopSessions().timeout(quitSessionTimeout);
    } on Object catch (error) {
      debugPrint('Could not finish session shutdown before quitting ($error)');
    }
    if (installUpdate) {
      try {
        await _installOnExit?.call();
      } on Object catch (error) {
        debugPrint('Could not install the update before quitting ($error)');
      }
    }
    await host.quit();
  }

  // Aux windows --------------------------------------------------------------

  /// Opens a small separate window (for example the confirmation window for an
  /// incoming connection) that shows [builder]. Returns its view id.
  ///
  /// [topLeft] is the screen position of the window (centred when null).
  /// With [activate] false the window appears without taking keyboard focus.
  Future<int> openAuxWindow({
    required String title,
    required Size size,
    required WidgetBuilder builder,
    bool alwaysOnTop = true,
    bool resizable = false,
    bool minimizable = false,
    bool activate = true,
    Offset? topLeft,
    VoidCallback? onClosed,
  }) async {
    final viewId = await host.createWindow(
      CreateWindowSpec(
        kind: WindowKind.aux,
        size: size,
        topLeft: topLeft,
        title: title,
        alwaysOnTop: alwaysOnTop,
        resizable: resizable,
        minimizable: minimizable,
        activate: activate,
        minSize: resizable ? size : Size.zero,
      ),
    );
    auxWindows[viewId] = AuxWindowState(
      viewId: viewId,
      title: title,
      builder: builder,
      onClosed: onClosed,
    );
    notifyListeners();
    return viewId;
  }

  /// Closes a window opened with [openAuxWindow].
  void closeAuxWindow(int viewId, {bool userInitiated = false}) {
    final aux = auxWindows.remove(viewId);
    if (aux == null) return;
    notifyListeners();
    unawaited(host.closeWindow(viewId, userInitiated: userInitiated));
    aux.onClosed?.call();
  }

  // Native events ------------------------------------------------------------

  void _onEvent(WindowEvent e) {
    switch (e) {
      case WindowFocusChanged(:final viewId, :final focused, remoteApp: false):
        windowByView(viewId)?.focused.value = focused;
        if (focused) {
          _focusedViewId = viewId;
        } else if (_focusedViewId == viewId) {
          _focusedViewId = -1;
        }
        _syncClipboardFocus();
      case WindowCloseRequested(:final viewId, remoteApp: false):
        unawaited(requestCloseWindow(viewId));
      case WindowClosed(:final viewId, remoteApp: false):
        final w = windowByView(viewId);
        if (w != null) {
          // Closed without going through us: end what it held.
          final gone = [...w.tabs.where((t) => !t.isHome)];
          final ended = _endTabs(gone);
          w.tabs.clear();
          w._forgetDesktops();
          windows.remove(w);
          notifyListeners();
          for (final session in ended) {
            unawaited(_closeCameraTabsOf(session));
          }
        }
        final aux = auxWindows.remove(viewId);
        if (aux != null) {
          notifyListeners();
          aux.onClosed?.call();
        }
      case WindowFullscreenChanged(:final viewId, :final value):
        windowByView(viewId)?.fullscreen.value = value;
      case WindowVisibilityChanged(:final viewId, :final visible):
        windowByView(viewId)?._setVisible(visible);
        auxWindows[viewId]?.visible.value = visible;
      case WindowFocusChanged() || WindowCloseRequested() || WindowClosed():
      case WindowGeometryChanged() || WindowDragEnded() || WindowStateChanged():
      case TitleBarButtonChanged():
        break;
      case QuitRequested():
        unawaited(requestCloseWindow(mainWindow.viewId));
    }
  }
}
