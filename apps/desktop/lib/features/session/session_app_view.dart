import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart';

import '../../shell/app_view_memory.dart';
import '../../shell/match_window_memory.dart' show MatchHiDpi;
import '../../windowing/window_controls.dart';
import '../../windowing/workspace.dart' show Workspace;
import '../collaboration/collaboration_live.dart';
import '../collaboration/participant_style.dart';
import 'app_shell/remote_app_shell.dart';
import 'app_windows/app_window_choice.dart';
import 'app_windows/app_window_registry.dart';
import 'app_windows/session_app_windows.dart';
import 'session_clipboard.dart';
import 'session_displays.dart';
import 'session_match_window.dart';

/// How long a reminder about a click that went nowhere stays.
const Duration kAppViewLightNoticeTime = Duration(seconds: 4);

/// How long a reminder that something else has the keyboard, or that a window of
/// the system hides what the app shows, stays unless the user answers it.
const Duration kAppViewLoudNoticeTime = Duration(seconds: 14);

/// Pauses after the last change of focus before the other computer is told. The
/// window that loses the keyboard and the one that gets it are told as one.
const Duration kAppViewFocusDelay = Duration(milliseconds: 80);

/// How long the picture keeps the shape it had after the other computer has
/// answered a new size, so that the old picture is not stretched before the
/// first one of the new size is there.
const Duration kAppViewSettleTime = Duration(milliseconds: 350);

/// What a remote app window was asked to open.
@immutable
class AppViewLaunch {
  const AppViewLaunch({required this.app, this.takeOver = false, this.windowChoice});

  final WorkspaceApp app;

  /// The screen another participant has is taken over first.
  final bool takeOver;
  final RemoteAppOpenChoice? windowChoice;

  int get appId => app.id;
  String get name => app.name;
  Uint8List? get icon => app.iconPng;

  /// What tells the app on this device: its identifier, else its name.
  String get memoryKey => app.identifier ?? app.name;
}

/// Window options and the opening decision for one catalog application.
@immutable
class RemoteAppOpenPlan {
  const RemoteAppOpenPlan({
    this.windows = const [],
    this.canOpenNewWindow = false,
    this.requiresChoice = false,
    this.choice,
  });

  final List<RemoteAppWindowChoice> windows;
  final bool canOpenNewWindow;
  final bool requiresChoice;

  /// The remembered choice, or null to use the host's default.
  final RemoteAppOpenChoice? choice;
}

/// Where the remote app of the session is.
enum AppViewPhase {
  /// None: nothing was asked for, or it was closed again.
  idle,

  /// The window is there and the other computer is opening the app.
  opening,

  /// The app is shown.
  active,

  /// It could not be opened.
  failed,

  /// It was up, and the other side ended it.
  ended,
}

/// Why a remote app that was up ended without the user's doing.
@immutable
class AppViewEnd {
  const AppViewEnd({required this.reason, required this.appName, this.failureCode, this.byId});

  final AppViewEndReason reason;
  final String appName;

  /// The `app_view_*` code behind a failure, where the host named one.
  final String? failureCode;

  /// The participant who took it over.
  final int? byId;
}

/// Something about the remote app that is worth a message outside its window.
enum AppViewEventKind {
  resizeFailed,
  endFailed,
  keyMappingFailed,
  ended,

  /// The app is being opened as windows of its own: there is no window to say so yet.
  opening,

  /// It could not be opened as windows of its own: there is no window to say so in.
  openFailed,
}

@immutable
class AppViewEvent {
  const AppViewEvent(this.kind, {this.code, this.end, this.name});

  final AppViewEventKind kind;
  final String? code;
  final AppViewEnd? end;

  /// The app the event is about, where it is a message of the session's tab.
  final String? name;
}

/// Showing one application of the other computer in a window of its own.
///
/// Like [SessionMatchWindow], one is kept per session, so it survives moving the
/// tab to another window. It holds what the window was asked for, asks the other
/// computer for the size the window has and follows the window as it changes (a
/// pause after the last change, like the matching of the window), keeps the
/// reminders the other computer sends, and tells it which display the keyboard
/// is at.
class SessionAppView extends ChangeNotifier {
  SessionAppView._(this.session, this.access, this._views, this._root, {this.catalogId}) {
    _wasActive = state.active;
    if (_wasActive) SessionClipboard.of(session);
    _setAppDisplay(state.display);
    _stateSub = access.appViewChanges.listen(_onState);
    final windowsAccess = session.appViewWindowsAccess;
    if (windowsAccess != null) windows = SessionAppWindows(session, windowsAccess, this);
    _connectionSub = session.state.listen((s) {
      if (s.isClosed) {
        _timer?.cancel();
        _noticeTimer?.cancel();
        _focusTimer?.cancel();
        if (_wasActive) {
          _pendingDisplay = null;
          _viewId = null;
          _wasActive = false;
          _onEnded(const AppViewState(endReason: AppViewEndReason.disconnected));
          notifyListeners();
        }
      }
    });
  }

  static final Expando<SessionAppView> _all = Expando('SessionAppView');

  /// Session commands and focus for [session], or the controller for a particular
  /// application identified by its catalog ID.
  static SessionAppView? of(RemoteSession session, {int? catalogId}) {
    if (defaultTargetPlatform == TargetPlatform.linux) return null;
    final access = session.appViewAccess;
    final views = SessionDisplayViews.of(session);
    if (access == null || views == null) return null;
    final root = _all[session] ??= SessionAppView._(session, access, views, null);
    return catalogId == null ? root : root._apps[catalogId];
  }

  final RemoteSession session;
  final AppViewAccess access;
  final SessionDisplayViews _views;
  final SessionAppView? _root;
  final int? catalogId;
  final _apps = <int, SessionAppView>{};
  late final StreamSubscription<AppViewState> _stateSub;
  late final StreamSubscription<SessionState> _connectionSub;
  int? _viewId;
  AppViewDisplay? _pendingDisplay;

  /// Address for operations on this view. Legacy connections omit the ID.
  int? get appViewId => _viewId == 0 ? null : _viewId;

  /// Whether the connection is in use by an application, including an opening app.
  bool get hasOpenApps =>
      _phase == AppViewPhase.opening || active || _apps.values.any((app) => app.hasOpenApps);

  /// Gets the controller that owns this application's windows and lifecycle.
  SessionAppView forApp(WorkspaceApp app) {
    final root = _root ?? this;
    if (!access.appViewState.multiSupported) return root;
    return root._apps.putIfAbsent(app.id, () {
      final child = SessionAppView._(session, access, _views, root, catalogId: app.id);
      child.addListener(root.notifyListeners);
      return child;
    });
  }

  void _setAppDisplay(AppViewDisplay? display) {
    _views.setAppDisplay(
      display?.seamless == true ? null : display?.id,
      owner: this,
    );
  }

  void _bind(AppViewDisplay shown) {
    _viewId = shown.appViewId;
    _setAppDisplay(shown);
    if (shown.appViewId != 0) {
      // The start reply and the state event arrive independently over the bridge.
      _pendingDisplay = shown;
      _onState(access.appViewState);
    }
  }

  void _emit(AppViewEvent event) {
    _events.add(event);
    _root?._events.add(event);
  }

  /// The windows of the app, where it is shown as windows of its own.
  SessionAppWindows? windows;

  AppViewLaunch? _launch;
  AppViewPhase _phase = AppViewPhase.idle;
  String? _failureCode;
  AppViewEnd? _end;
  MatchArea? _area;
  MatchWindowSize? _requested;
  bool _wasActive = false;
  bool _startAsked = false;
  bool _choosingWindows = false;
  bool _windowOpen = false;
  bool _closedWhileStarting = false;
  bool _userEnding = false;
  bool _busy = false;
  bool _again = false;
  bool _resizing = false;
  bool _mappingChecked = false;
  bool _seamless = false;
  WindowControls? _controls;
  String Function(String name)? _titleOf;
  Size? _hold;
  Timer? _timer;
  Timer? _settleTimer;
  Timer? _noticeTimer;
  int? _lastSeq;
  AppViewNotice? _notice;
  final _events = StreamController<AppViewEvent>.broadcast();

  // What the other computer says -----------------------------------------------

  AppViewState get state => _stateFor(access.appViewState);

  AppViewState _stateFor(AppViewState state) =>
      _root != null && !state.multiSupported ? const AppViewState() : state.forView(_viewId);

  /// The other computer can show one application on a screen of its own, and
  /// this session can ask for it at all.
  bool get supported => state.supported;

  AppViewPhase get phase => _phase;
  AppViewLaunch? get launch => _launch;

  /// The screen of the app, while it is up.
  AppViewDisplay? get display => state.display ?? _pendingDisplay;

  /// The app is up.
  bool get active => display != null;

  /// The app is shown as a window for each of its own, not as one screen in one
  /// window.
  bool get seamless => _seamless || (state.display?.seamless ?? false);

  /// The other computer can show the app as windows of its own, and this computer
  /// has what it takes to make them.
  bool get canShowWindows =>
      state.windowsSupported && windows != null && RemoteAppViewRegistry.instance.windows != null;

  /// What the window says the app is called: the screen's name once there is
  /// one, what was asked for before.
  String? get appName => display?.appName ?? _launch?.name ?? _end?.appName;

  /// A window for it is open (or being opened).
  bool get windowOpen => _windowOpen;

  /// Why the app ended, when it ended without the user's doing.
  AppViewEnd? get end => _end;

  /// The `app_view_*` code of the failure to open the app.
  String? get failureCode => _failureCode;

  /// The request for a new size is under way.
  bool get resizing => _resizing;

  /// While the other computer follows a new window size, the size of the
  /// picture it had before: the picture keeps that shape until the new one is
  /// there, so it is scaled and not stretched or blanked.
  Size? get pictureHold => _hold;

  /// Somebody else has the remote app, so it cannot be opened.
  bool get occupied => !active && state.unavailableCode == kAppViewOccupied;

  /// The person on the roster with [id]; null where the other computer did not
  /// say who, or the roster does not know them.
  CollaborationParticipant? participantOf(int? id) {
    final person = CollaborationLive.of(session)?.state.byId(id);
    return person?.kind == CollaborationParticipantKind.local ? null : person;
  }

  /// Whoever has the remote app now, if the roster knows them.
  CollaborationParticipant? get occupant => participantOf(state.occupantParticipantId);

  /// Whether this viewer may take the remote app over: it is for whoever
  /// operates, or for the only person connected. The other computer decides in
  /// the end.
  bool get canTakeOver => !(CollaborationLive.of(session)?.restricted ?? false);

  /// The key mapping the toolbar shows: only where it can matter.
  AppViewKeyMapping? get keyMapping {
    final mapping = state.keyMapping;
    return mapping != null && mapping.applies ? mapping : null;
  }

  /// The reminder that is up; null where there is none.
  AppViewNotice? get notice => _notice;

  /// Things to tell the user outside the window: a failure, the other side ending
  /// the app.
  Stream<AppViewEvent> get events => _events.stream;

  /// The applications of the other computer that can be opened.
  Future<List<WorkspaceApp>> loadApps() => access.listAppViewApps();

  /// Loads the window options for this app without starting a view.
  Future<RemoteAppOpenPlan> prepareOpen(WorkspaceApp app) async {
    if (!state.windowChoiceSupported) return const RemoteAppOpenPlan();
    final key = app.identifier ?? app.name;
    final remembered = AppViewMemory.instance?.openChoice(session.peerId, key);
    if (remembered == RememberedAppOpen.frontmost) return const RemoteAppOpenPlan();
    final catalog = await access.listAppViewChoices(app.id);
    return RemoteAppOpenPlan(
      windows: _windowChoices(catalog),
      canOpenNewWindow: catalog.canOpenNewWindow,
      requiresChoice: remembered == null && catalog.windows.length > 1,
      choice: remembered == RememberedAppOpen.newWindow && catalog.canOpenNewWindow
          ? const RemoteAppOpenChoice.newWindow()
          : null,
    );
  }

  AppViewWindowCatalog? get _windowCatalog =>
      active ? state.windowCatalogs[display?.appViewId] : null;

  /// Top-level windows that can be opened in this active view.
  List<RemoteAppWindowChoice> get otherWindows {
    final local = windows;
    return List.unmodifiable([
      for (final choice in _windowChoices(_windowCatalog))
        if (local?.hasStagedWindow(choice.windowId) != true) choice,
      for (final window in local?.locallyClosedWindows ?? const <AppViewWindow>[])
        RemoteAppWindowChoice(windowId: window.windowId, title: window.title),
    ]);
  }

  /// Whether this active view can make a window through the application's menu.
  bool get canOpenNewWindow => _windowCatalog?.canOpenNewWindow ?? false;

  /// Brings a window from [otherWindows] into the active view.
  Future<void> openWindow(int windowId) async {
    if (await windows?.openStagedWindow(windowId) ?? false) return;
    await _openWindows(AppViewWindowSelection.windows([windowId]));
  }

  /// Creates a new window in the active view.
  Future<void> openNewWindow() => _openWindows(const AppViewWindowSelection.newWindow());

  Future<void> _openWindows(AppViewWindowSelection selection) async {
    final shown = display;
    if (shown == null) throw const KdError('app_view_not_active', 'The app view has ended');
    await access.openAppViewWindows(shown.appViewId, selection);
  }

  static List<RemoteAppWindowChoice> _windowChoices(AppViewWindowCatalog? catalog) =>
      List.unmodifiable([
        for (final window in catalog?.windows ?? const <AppViewWindowChoice>[])
          RemoteAppWindowChoice(
            windowId: window.windowId,
            title: window.title,
            frontmost: window.frontmost,
            thumbnail: window.thumbnailPng,
          ),
      ]);

  // Opening ---------------------------------------------------------------------

  /// Opens [app] in a window of its own: the window is opened first, so that its
  /// area is what the other computer is asked for, and the window shows how it
  /// goes. While the app is up already, its window is brought forward.
  Future<void> open(
    WorkspaceApp app, {
    required WindowControls controls,
    required String Function(String name) title,
    bool takeOver = false,
    FlutterView? view,
    RemoteAppOpenChoice? windowChoice,
    Future<RemoteAppOpenChoice?> Function(RemoteAppOpenPlan plan)? chooseWindows,
  }) async {
    if (_root == null && state.multiSupported) {
      return forApp(
        app,
      ).open(
        app,
        controls: controls,
        title: title,
        takeOver: takeOver,
        view: view,
        windowChoice: windowChoice,
        chooseWindows: chooseWindows,
      );
    }
    if (_launch != null && (_phase == AppViewPhase.opening || _phase == AppViewPhase.active)) {
      await showWindow(controls, title);
      return;
    }
    if (_choosingWindows) return;
    if (windowChoice == null && state.windowChoiceSupported) {
      _choosingWindows = true;
      try {
        final plan = await prepareOpen(app);
        if (plan.requiresChoice && chooseWindows != null) {
          windowChoice = await chooseWindows(plan);
          if (windowChoice == null) return;
        } else {
          windowChoice = plan.choice;
        }
      } on Object catch (error) {
        _emit(AppViewEvent(AppViewEventKind.openFailed, code: _codeOf(error), name: app.name));
        return;
      } finally {
        _choosingWindows = false;
      }
      if (session.currentState.isClosed) return;
    }
    final launch = AppViewLaunch(app: app, takeOver: takeOver, windowChoice: windowChoice);
    _controls = controls;
    _titleOf = title;
    if (canShowWindows) {
      await _openAsWindows(launch, view: view);
      return;
    }
    _launch = launch;
    _begin();
    notifyListeners();
    final opened = await _showWindow(controls, title(app.name));
    if (!opened) {
      // No window, so no area: nothing is asked of the other computer.
      _launch = null;
      _phase = AppViewPhase.idle;
      _windowOpen = false;
      notifyListeners();
      return;
    }
    // A window that was open already knows its area.
    _maybeStart();
  }

  /// Brings the window of the app forward.
  Future<void> showWindow(WindowControls controls, String Function(String name) title) async {
    if (_launch == null) return;
    if (seamless) {
      windows?.bringForward();
      return;
    }
    await _showWindow(controls, title(appName ?? _launch!.name));
  }

  /// "End remote app": the other computer puts the windows back, and the window of
  /// the app goes. Where ending did not work the window stays, and the event
  /// says why.
  Future<void> endAndClose(WindowControls controls) async {
    if (await endNow() && !seamless) {
      controls.closeTab(Workspace.appViewTabId(session, catalogId: catalogId));
    }
  }

  Future<bool> _showWindow(WindowControls controls, String title) async {
    final launch = _launch;
    final opened = await controls.openAppViewWindow(
      session,
      title: title,
      catalogId: catalogId,
      icon: launch?.icon,
      onClose: _windowClosed,
    );
    if (opened) _windowOpen = true;
    return opened;
  }

  void _begin() {
    _phase = AppViewPhase.opening;
    _failureCode = null;
    _end = null;
    _requested = null;
    _startAsked = false;
    _closedWhileStarting = false;
    _userEnding = false;
    _mappingChecked = false;
    _viewId = null;
    _pendingDisplay = null;
    _seamless = false;
    _clearNotice();
  }

  /// Opens [app] as a window for each window of its own: there is no window of this
  /// app to open first, so the size asked for is a common one for the screen of
  /// [view]. The windows come as the other computer lists them.
  Future<void> _openAsWindows(
    AppViewLaunch launch, {
    required FlutterView? view,
  }) async {
    _launch = launch;
    final app = launch.app;
    _begin();
    _windowOpen = true;
    _emit(AppViewEvent(AppViewEventKind.opening, name: app.name));
    notifyListeners();
    final ratio = view?.devicePixelRatio ?? 1;
    final area = MatchArea(
      size: kAppViewFirstSize / ratio,
      pixelRatio: ratio,
      screen: view == null ? Size.zero : screenSizeOf(view),
    );
    final size = matchWindowSizeFor(area, MatchHiDpi.auto);
    if (size == null) {
      _windowOpen = false;
      _launch = null;
      _phase = AppViewPhase.idle;
      notifyListeners();
      return;
    }
    _startAsked = true;
    _busy = true;
    try {
      final shown = await _requestStart(launch, size, seamless: true);
      _requested = size;
      _phase = AppViewPhase.active;
      _seamless = shown.seamless;
      _bind(shown);
      if (_phase == AppViewPhase.ended) return;
      if (!shown.seamless) {
        // The other computer had only the one screen after all: the app is in one
        // window, which then follows its size.
        _windowOpen = false;
        final controls = _controls;
        if (controls != null) {
          await _showWindow(controls, _titleOf?.call(shown.appName) ?? shown.appName);
        }
      }
      _applyRememberedMapping();
    } on Object catch (error) {
      _phase = AppViewPhase.failed;
      _failureCode = _codeOf(error);
      _windowOpen = false;
      _emit(AppViewEvent(AppViewEventKind.openFailed, code: _failureCode, name: app.name));
      _launch = null;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// The other computer did not show a window of the app in time, or the app has
  /// none: it is ended, and said so.
  void failOpening(String code) {
    final launch = _launch;
    if (launch == null || !active) return;
    _userEnding = true;
    _failureCode = code;
    _phase = AppViewPhase.failed;
    _emit(AppViewEvent(AppViewEventKind.openFailed, code: code, name: launch.name));
    unawaited(_endQuietly());
    notifyListeners();
  }

  /// Something about a window that was asked for did not work.
  void reportWindowFailure(String code) =>
      _emit(AppViewEvent(AppViewEventKind.resizeFailed, code: code));

  /// Opens the app again after it ended or did not open.
  void retry() {
    if (_launch == null || _busy || _phase == AppViewPhase.opening || active) return;
    _begin();
    notifyListeners();
    _maybeStart();
  }

  /// The window tells where its picture is drawn, each time that changes: the
  /// size of the screen is the size of this area in physical pixels.
  void updateArea(MatchArea area) {
    if (_area == area) return;
    _area = area;
    if (_phase == AppViewPhase.opening) {
      _maybeStart();
    } else if (active) {
      _wait();
    }
  }

  void _maybeStart() {
    if (_startAsked || _busy || _area == null || _launch == null || !_windowOpen) return;
    unawaited(_start());
  }

  Future<void> _start() async {
    final launch = _launch;
    final area = _area;
    final size = area == null ? null : matchWindowSizeFor(area, MatchHiDpi.auto);
    if (launch == null || size == null || session.currentState.isClosed) return;
    _startAsked = true;
    _busy = true;
    notifyListeners();
    try {
      final shown = await _requestStart(launch, size, seamless: false);
      _requested = size;
      _bind(shown);
      if (_closedWhileStarting) {
        // The window went away while the app was being opened.
        _userEnding = true;
        unawaited(_endQuietly());
      } else if (_phase != AppViewPhase.ended) {
        _phase = AppViewPhase.active;
        _applyRememberedMapping();
      }
    } on Object catch (error) {
      if (_closedWhileStarting) {
        _launch = null;
        _phase = AppViewPhase.idle;
      } else {
        _phase = AppViewPhase.failed;
        _failureCode = _codeOf(error);
      }
    } finally {
      _busy = false;
      notifyListeners();
    }
    if (_again) _afterRequest();
  }

  Future<AppViewDisplay> _requestStart(
    AppViewLaunch launch,
    MatchWindowSize size, {
    required bool seamless,
  }) async {
    final scope = 'session_id=${session.sessionId} catalog_id=${launch.appId}';
    NativeKubeDeskClient.logAppView(
      'event=app_view_start $scope seamless=$seamless '
      'app_view_id=unassigned take_over=${launch.takeOver}',
    );
    try {
      final choice = state.windowChoiceSupported ? launch.windowChoice : null;
      final shown = switch (choice) {
        final choice? => await access.startAppViewSelected(
          launch.appId,
          size,
          choice.newWindow
              ? const AppViewWindowSelection.newWindow()
              : AppViewWindowSelection.windows(choice.windowIds),
          seamless: seamless,
          takeOver: launch.takeOver,
        ),
        null when launch.takeOver => await access.takeOverAppView(
          launch.appId,
          size,
          seamless: seamless,
        ),
        null => await access.startAppView(launch.appId, size, seamless: seamless),
      };
      if (choice?.remember ?? false) {
        AppViewMemory.instance?.rememberOpenChoice(
          session.peerId,
          launch.memoryKey,
          choice!.newWindow ? RememberedAppOpen.newWindow : RememberedAppOpen.frontmost,
        );
      }
      NativeKubeDeskClient.logAppView(
        'event=app_view_result $scope status=ok app_view_id=${shown.appViewId} '
        'display_id=${shown.id} seamless=${shown.seamless}',
      );
      return shown;
    } on Object catch (error) {
      NativeKubeDeskClient.logAppView(
        'event=app_view_result $scope status=failed error_code=${_codeOf(error) ?? 'unknown'}',
      );
      rethrow;
    }
  }

  /// The tab of the window went away: the app ends with it, and the user knows,
  /// so nothing is said.
  void _windowClosed() {
    _windowOpen = false;
    _area = null;
    _timer?.cancel();
    _settleTimer?.cancel();
    _hold = null;
    _resizing = false;
    _clearNotice();
    if (_busy) _closedWhileStarting = true;
    final wasUp = active;
    if (wasUp) {
      _userEnding = true;
      unawaited(_endQuietly());
    }
    if (!_busy) {
      _launch = null;
      _phase = AppViewPhase.idle;
      _end = null;
    }
    notifyListeners();
  }

  Future<void> _endQuietly() async {
    try {
      await access.endAppView(appViewId: appViewId);
    } on Object {
      // The session is over, or the app is gone already: that is the end wanted.
    }
  }

  /// "End remote app": the other computer puts the windows back. Returns whether
  /// it ended, so that the window can go.
  Future<bool> endNow() async {
    if (!active) return true;
    _userEnding = true;
    try {
      await access.endAppView(appViewId: appViewId);
      return true;
    } on Object catch (error) {
      _userEnding = false;
      _emit(AppViewEvent(AppViewEventKind.endFailed, code: _codeOf(error)));
      return false;
    }
  }

  // Following the window ---------------------------------------------------------

  /// Starts the pause again; the other computer is asked when it is over.
  void _wait() {
    _timer?.cancel();
    _timer = Timer(kMatchWindowDebounce, () => unawaited(_resize()));
  }

  /// Asks for the size the area has now, unless that is what was asked for. The
  /// size the other computer made of it can differ; that is shown as it is and
  /// not asked for again. The picture keeps its old shape meanwhile.
  Future<void> _resize() async {
    if (!active || !_windowOpen || session.currentState.isClosed) return;
    if (_busy) {
      _again = true;
      return;
    }
    final area = _area;
    final size = area == null ? null : matchWindowSizeFor(area, MatchHiDpi.auto);
    final requested = _requested;
    final shown = display;
    if (size == null || shown == null) return;
    if (requested != null && _sameMode(size, requested)) return;
    _busy = true;
    _resizing = true;
    _settleTimer?.cancel();
    _hold = Size(shown.width.toDouble(), shown.height.toDouble());
    notifyListeners();
    try {
      final next = await access.resizeAppView(size, appViewId: appViewId);
      _requested = size;
      _setAppDisplay(next);
      // The first picture of the new size follows in a moment.
      _settleTimer = Timer(kAppViewSettleTime, () {
        _hold = null;
        notifyListeners();
      });
    } on Object catch (error) {
      _hold = null;
      if (active) _events.add(AppViewEvent(AppViewEventKind.resizeFailed, code: _codeOf(error)));
    } finally {
      _busy = false;
      _resizing = false;
      notifyListeners();
    }
    if (_again) _afterRequest();
  }

  void _afterRequest() {
    _again = false;
    if (_phase == AppViewPhase.opening && !_startAsked) {
      _maybeStart();
    } else {
      unawaited(_resize());
    }
  }

  static bool _sameMode(MatchWindowSize a, MatchWindowSize b) =>
      a.width == b.width &&
      a.height == b.height &&
      a.hiDpi == b.hiDpi &&
      a.maxWidth == b.maxWidth &&
      a.maxHeight == b.maxHeight;

  // Keys --------------------------------------------------------------------------

  /// The switch of the toolbar. The choice is kept for this device and app.
  Future<void> setKeyMapping(bool on) async {
    final launch = _launch;
    try {
      final reply = await access.setAppViewKeyMapping(on, appViewId: appViewId);
      if (launch != null) {
        AppViewMemory.instance?.rememberKeyMapping(
          session.peerId,
          launch.memoryKey,
          reply?.enabled ?? on,
        );
      }
    } on Object catch (error) {
      _emit(AppViewEvent(AppViewEventKind.keyMappingFailed, code: _codeOf(error)));
    }
  }

  /// The first time the other computer reports the mapping of the app: what was
  /// chosen for this app on this device before is put back where it is not what
  /// the other computer picked. A host that cannot do it is not bothered again.
  void _applyRememberedMapping() {
    final launch = _launch;
    final mapping = state.keyMapping;
    if (_mappingChecked || launch == null || mapping == null || !active) return;
    _mappingChecked = true;
    if (!mapping.applies) return;
    final remembered = AppViewMemory.instance?.keyMapping(session.peerId, launch.memoryKey);
    if (remembered == null || remembered == mapping.enabled) return;
    unawaited(
      access
          .setAppViewKeyMapping(remembered, appViewId: appViewId)
          .then<void>((_) {}, onError: (Object _) {}),
    );
  }

  // Reminders and the end -------------------------------------------------------

  void _onState(AppViewState snapshot) {
    final next = _stateFor(snapshot);
    final pending = _pendingDisplay;
    if (snapshot.views.containsKey(_viewId) || !snapshot.supported) _pendingDisplay = null;
    final shown = next.display ?? _pendingDisplay;
    final isActive = shown != null;
    final ended = (_wasActive || (pending != null && next.endReason != null)) && !isActive;
    final began = !_wasActive && isActive;
    _wasActive = isActive;
    if (began) {
      SessionClipboard.of(session);
      _lastSeq = null;
      // The other computer knows nothing of where the keyboard is yet.
      if (!snapshot.multiSupported) {
        _focusSent = false;
        _sentFocus = null;
      }
      (_root ?? this)._scheduleFocus();
    }
    if (isActive) {
      _setAppDisplay(shown);
      _applyRememberedMapping();
      // The desktop of this computer follows the app from now on: its notifications,
      // its number, its place in the tray.
      if (began) RemoteAppShell.instance?.attach(this);
    }
    final reminder = next.notice;
    if (reminder != null && isActive && _windowOpen && reminder.seq != _lastSeq) {
      _lastSeq = reminder.seq;
      _showNotice(reminder);
    }
    if (ended) {
      _onEnded(next);
      _viewId = null;
    }
    notifyListeners();
  }

  void _showNotice(AppViewNotice reminder) {
    _noticeTimer?.cancel();
    _notice = reminder;
    _noticeTimer = Timer(
      reminder.kind == AppViewNoticeKind.inputBlocked
          ? kAppViewLightNoticeTime
          : kAppViewLoudNoticeTime,
      dismissNotice,
    );
  }

  /// Puts the reminder away.
  void dismissNotice() {
    if (_notice == null) return;
    _clearNotice();
    notifyListeners();
  }

  void _clearNotice() {
    _noticeTimer?.cancel();
    _notice = null;
  }

  void _onEnded(AppViewState next) {
    _timer?.cancel();
    _settleTimer?.cancel();
    _hold = null;
    _resizing = false;
    _requested = null;
    _clearNotice();
    _setAppDisplay(null);
    if (_seamless) {
      // The windows went with it; there is no window of its own that stays.
      _seamless = false;
      _windowOpen = false;
    }
    final launch = _launch;
    final by = next.takenOverByParticipantId;
    final reason =
        next.endReason ??
        (session.currentState.isClosed
            ? AppViewEndReason.disconnected
            : AppViewEndReason.hostEnded);
    // Ended by the user's own button or window, or the session is over: that is
    // not news.
    if (_userEnding || launch == null) {
      _userEnding = false;
      _phase = AppViewPhase.idle;
      if (!_windowOpen) _launch = null;
      return;
    }
    // The end of the connection is the session's to tell, over the whole window.
    if (reason == AppViewEndReason.disconnected) {
      _phase = AppViewPhase.idle;
      return;
    }
    final end = AppViewEnd(
      reason: reason,
      appName: launch.name,
      failureCode: next.failureCode,
      byId: by,
    );
    _end = end;
    _phase = AppViewPhase.ended;
    if (reason != AppViewEndReason.requested) {
      _emit(AppViewEvent(AppViewEventKind.ended, end: end));
    }
  }

  // The keyboard ------------------------------------------------------------------

  final Map<Object, (bool, int?)> _focus = {};
  Timer? _focusTimer;
  int? _sentFocus;
  bool _focusSent = false;
  bool _focusRefused = false;

  /// A window of the session tells whether it has the keyboard, and which display
  /// of the other computer it shows: [source] is whatever stands for the window,
  /// the same each time. While a remote app is up, the other computer is told
  /// where the keyboard is: the display of the window that has it, or nothing
  /// when no window of the session is in front. (Without a remote app there is
  /// one application in front at a time, and nothing to tell.)
  void reportFocus(Object source, {required bool focused, required int? displayId}) {
    final root = _root ?? this;
    final before = root._focus[source];
    if (before == (focused, displayId)) return;
    root._focus.remove(source);
    root._focus[source] = (focused, displayId);
    if (focused && displayId != null && root.state.multiSupported) {
      root._focusTimer?.cancel();
      unawaited(root._sendFocus());
    } else {
      root._scheduleFocus();
    }
  }

  /// The window of [source] is gone.
  void forgetFocus(Object source) {
    final root = _root ?? this;
    if (root._focus.remove(source) != null) root._scheduleFocus();
  }

  Future<void> _focusWork = Future.value();

  /// Input following native activation waits for the focus request to be sent.
  Future<void> get focusSettled => (_root ?? this)._focusWork;

  void _scheduleFocus() {
    if (_focusRefused || !hasOpenApps || session.currentState.isClosed) return;
    _focusTimer ??= Timer(kAppViewFocusDelay, () => unawaited(_sendFocus()));
  }

  Future<void> _sendFocus() {
    _focusTimer = null;
    if (_focusRefused || !hasOpenApps || session.currentState.isClosed) return _focusWork;
    int? target;
    for (final (focused, displayId) in _focus.values.toList().reversed) {
      if (focused) {
        target = displayId;
        break;
      }
    }
    if (_focusSent ? target == _sentFocus : target == null) return _focusWork;
    _sentFocus = target;
    _focusSent = true;
    return _focusWork = access
        .focusAppViewDisplay(target)
        .then<void>(
          (_) {},
          onError: (Object error) {
            if (error is KdError &&
                const {
                  'invalid_argument',
                  'unsupported',
                  'unknown_request',
                  'app_view_invalid_request',
                }.contains(error.code)) {
              _focusRefused = true;
            }
          },
        );
  }

  @visibleForTesting
  int? get lastFocusSent => (_root ?? this)._sentFocus;

  // Back to the normal picture ---------------------------------------------------

  /// Shows the whole screen of the other computer, in the window of the session
  /// tab (which is brought forward, or opened again where the user closed it).
  /// The remote app goes on in its window.
  Future<void> showFullDesktop(WindowControls controls) async {
    final displays = SessionDisplayViews.normalDisplays(session.currentDisplays);
    final main = displays.where((d) => d.primary).firstOrNull ?? displays.firstOrNull;
    if (main != null) {
      try {
        await _views.selectMain(main.id);
      } on Object {
        // The tab shows what it showed; it is brought forward all the same.
      }
    }
    controls.showSessionTab(session);
  }

  static String? _codeOf(Object error) => error is KdError ? error.code : null;

  @override
  void dispose() {
    _timer?.cancel();
    _settleTimer?.cancel();
    _noticeTimer?.cancel();
    _focusTimer?.cancel();
    windows?.dispose();
    for (final app in _apps.values) {
      app.dispose();
    }
    unawaited(_stateSub.cancel());
    unawaited(_connectionSub.cancel());
    unawaited(_events.close());
    super.dispose();
  }
}

/// What the other computer says while somebody else has the remote app.
const String kAppViewOccupied = 'app_view_occupied';

/// The size a remote app's windows are first made room for, in physical pixels. The
/// windows keep the sizes they have; this is the stage they stand on before any is
/// known.
const Size kAppViewFirstSize = Size(1280, 800);
