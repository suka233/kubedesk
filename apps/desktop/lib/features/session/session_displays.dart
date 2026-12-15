import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../windowing/window_controls.dart';
import '../../windowing/workspace.dart' show Workspace;
import 'session_streams.dart' show pickCurrentDisplay;

/// More displays are wanted at once than the session carries.
class DisplayLimitReached implements Exception {
  const DisplayLimitReached();
}

/// Which displays of one session are on screen, and where.
///
/// A session has one set of subscribed displays, shared by every view of it:
/// the tab that opened it (one display, or all displays tiled) and each view
/// opened for one display. This object keeps what each of them wants and
/// subscribes the union when tabs and windows open or close.
/// Like [SessionViewState], one is kept per session, so it
/// survives moving the tab to another window.
///
/// The screen that shows one application (a remote app) is not one of the
/// displays the tab can show: it has a window of its own, and it stays subscribed
/// for as long as the other computer has it, whatever the tab shows. The same goes for
/// the pictures of the windows of an app that is shown as windows of its own: the other
/// computer subscribes them as the windows come and go, and they are left as they are.
///
/// The screen that matches the window of the session is one display like the
/// others. It takes the picture of the tab when it comes up, and gives it back
/// to the display it replaced when it goes; until then the tab can show
/// another display, or all of them, and the screen stays where it is.
class SessionDisplayViews extends ChangeNotifier {
  SessionDisplayViews._(this.session, this.access) {
    // The session can be set back to one display from outside (it reconnected):
    // what the views want is then subscribed again.
    access.displaySubscriptionChanges.listen(_onSubscribed);
    if (access is SessionDisplayTextureRetention) {
      session.state.listen((state) {
        if (state.kind == SessionStateKind.connected && _desktopTracked) {
          _retainedTextures = null;
          _scheduleSync();
        }
      });
    }
    _seenMatch = _matchedId;
    _matchOnMain = _seenMatch != null && access.subscribedDisplayIds.firstOrNull == _seenMatch;
    access.matchWindow?.matchWindowChanges.listen((_) => _onMatchChanged());
    session.displays.listen((_) => _scheduleSync());
    session.appViewWindowsAccess?.appViewWindowListChanges.listen((_) => _scheduleSync());
    final appView = session.appViewAccess;
    if (appView != null) {
      _onAppViewChanged(appView.appViewState);
      appView.appViewChanges.listen(_onAppViewChanged);
    }
  }

  static final Expando<SessionDisplayViews> _all = Expando('SessionDisplayViews');

  /// The displays of [session], or null when it cannot report them.
  static SessionDisplayViews? of(RemoteSession session) {
    final access = session.displayAccess;
    if (access == null) return null;
    return _all[session] ??= SessionDisplayViews._(session, access);
  }

  /// Most desktop and full-application displays subscribed at once.
  static const int maxDisplays = 4;

  final RemoteSession session;
  final SessionDisplayAccess access;

  bool _tiled = false;
  int? _mainId;

  /// The screen that shows an application, as the one who asked for it knows it
  /// (the other computer's news of it can come later than its answer).
  final _appDisplays = <Object, int>{};
  Set<int> _seamlessStages = {};

  /// The screen that matches the window is what the tab shows, whatever
  /// [_mainId] is: that is the display the tab goes back to when it ends.
  bool _matchOnMain = false;
  bool _matching = false;
  List<RemoteDisplay>? _heldTiles;

  /// The screen that matched the window the last time it was looked at.
  int? _seenMatch;
  int _mainViews = 0;
  bool _desktopTracked = false;
  final _mainTabs = <Object, ({bool visible, bool active})>{};
  final Set<int> _displayViews = {};
  final Set<int> _hiddenDisplays = {};
  Set<int>? _retainedTextures;
  Future<void> _queue = Future.value();
  Future<void> _opening = Future.value();
  bool _applying = false;
  final StreamController<void> _manual = StreamController<void>.broadcast(sync: true);

  /// The other computer can send several displays at once. Without it the
  /// session only switches between them.
  bool get multi => access.supportsMultipleDisplays;

  /// The screen that matches the window is up on a computer that then sends
  /// nothing but that screen: it cannot send several displays at once, or did
  /// not agree to it for a match (an older app). Until the screen goes, there is
  /// nothing to tile and no display to open in a window of its own; what was
  /// chosen before comes back with it.
  bool get matchOnly {
    final state = access.matchWindow?.matchWindowState;
    return state != null && state.enabled && !state.multiDisplay;
  }

  /// The tab shows all displays in one picture.
  bool get tiled => _tiled && multi && !matchOnly;

  /// Displays that have a tab or window of their own.
  Set<int> get windowDisplays => Set.unmodifiable(_displayViews);

  /// One event, before it is applied, each time the viewer chooses another
  /// display for the tab, as opposed to the picture following somebody
  /// ([followMain]).
  Stream<void> get manualSwitches => _manual.stream;

  /// The tab shows the screen that matches its window, by itself: the one case
  /// in which that screen follows the size of the window.
  bool get showsMatch => _mainActive && !tiled && _matchOnMain && _matchedId != null;

  /// The tab shows one display by itself and nothing has taken the picture
  /// over (all displays side by side, the screen that matches the window): it
  /// can be sent to another display.
  bool get followable => !_matching && _mainActive && !tiled && !showsMatch;

  bool get _mainActive => _mainViews > 0 || _mainTabs.values.any((tab) => tab.active);
  bool get _mainVisible => _mainViews > 0 || _mainTabs.values.any((tab) => tab.visible);

  /// The screen of this session that matches its window, while there is one.
  int? get _matchedId => access.matchWindow?.matchWindowState.display?.id;

  /// Displays the tiled picture is made of, and so subscribes. The screen of an
  /// application is not one of them.
  List<RemoteDisplay> tileDisplays(List<RemoteDisplay> displays) =>
      _heldTiles ?? normalDisplays(displays).take(maxDisplays).toList();

  /// [displays] without the screen that shows an application: what the tab, its
  /// menu and the tiled picture are about.
  static List<RemoteDisplay> normalDisplays(List<RemoteDisplay> displays) => [
    for (final d in displays)
      if (!_isAppKind(d.kind)) d,
  ];

  /// The screen of an application, or the picture of one of its windows.
  static bool _isAppKind(RemoteDisplayKind? kind) =>
      kind == RemoteDisplayKind.appView || kind == RemoteDisplayKind.appViewWindow;

  /// The screen of the application of this session, as the window that shows
  /// it knows it; null once there is none. It stays subscribed while it is set.
  void setAppDisplay(int? id, {Object? owner}) {
    final key = owner ?? this;
    if (_appDisplays[key] == id) return;
    if (id == null) {
      _appDisplays.remove(key);
    } else {
      _appDisplays[key] = id;
    }
    notifyListeners();
    _scheduleSync();
  }

  bool _isAppScreen(int? id) =>
      id != null &&
      (_appDisplays.containsValue(id) ||
          session.currentDisplays.any((d) => d.id == id && _isAppKind(d.kind)));

  Set<int> get _appWindowStreams => {
    for (final list
        in session.appViewWindowsAccess?.appViewWindowLists.values ?? const <AppViewWindows>[])
      for (final window in list.windows)
        if (window.isTopLevel && window.streamId != null) window.streamId!,
  };

  bool get _appsActive =>
      _appDisplays.isNotEmpty || (session.appViewAccess?.appViewState.active ?? false);

  /// The desktop display the tab is set to show.
  int? get mainDisplayId => _mainShown();

  /// The main tab can show its display's own texture across subscription changes.
  bool get usesDesktopDisplayTexture =>
      multi &&
      session.textureId != null &&
      (defaultTargetPlatform == TargetPlatform.windows || access is SessionDisplayTextureRetention);

  void _onAppViewChanged(AppViewState state) {
    final active = state.multiSupported
        ? state.views.values.map((v) => v.display).nonNulls.toList()
        : [state.display].nonNulls.toList();
    _seamlessStages = {
      for (final display in active)
        if (display.seamless) display.id,
    };
    _scheduleSync();
  }

  /// Starts tracking desktop visibility, including tabs that open in the background.
  void trackDesktop() {
    if (_desktopTracked) return;
    _desktopTracked = true;
    final shown = session.activeDisplayId;
    if (shown != _matchedId && !_isAppScreen(shown)) _mainId ??= shown;
    _scheduleSync();
  }

  /// Adds a visible main desktop view of the session.
  void attachMain() {
    trackDesktop();
    _mainViews++;
    _scheduleSync();
  }

  void detachMain() {
    _mainViews--;
    _scheduleSync();
  }

  /// Reports the main tab's window visibility and whether it takes input.
  void setMainTabVisibility(Object tab, {required bool visible, required bool active}) {
    final previous = _mainTabs[tab];
    _mainTabs[tab] = (visible: visible, active: active);
    if (previous?.visible != visible) _scheduleSync();
  }

  /// Releases a main tab's demand for video and its last picture.
  void removeMainTab(Object tab) {
    if (_mainTabs.remove(tab) != null) _scheduleSync();
  }

  /// Updates the window visibility of a tab that shows a single display.
  void setDisplayVisible(int id, bool visible) {
    if (!_displayViews.contains(id)) return;
    final changed = visible ? _hiddenDisplays.remove(id) : _hiddenDisplays.add(id);
    if (changed) _scheduleSync();
  }

  List<int> _desktopDisplays({required bool includeHidden}) {
    final ids = <int>[];
    if (_mainVisible || (includeHidden && _mainTabs.isNotEmpty)) {
      if (tiled) {
        ids.addAll(tileDisplays(session.currentDisplays).map((d) => d.id));
      } else if (_mainShown() case final shown?) {
        ids.add(shown);
      }
    }
    final known = session.currentDisplays;
    for (final id in _displayViews) {
      if ((includeHidden || !_hiddenDisplays.contains(id)) &&
          !ids.contains(id) &&
          (known.isEmpty || known.any((d) => d.id == id))) {
        ids.add(id);
      }
    }
    return ids;
  }

  /// The IDs the views want, the one of the main picture first.
  List<int> _wanted({bool includeHidden = false}) {
    final ids = _desktopDisplays(includeHidden: includeHidden);
    final known = session.currentDisplays;
    final windowStreams = _appWindowStreams;
    final hostAppIds = {
      for (final id in access.subscribedDisplayIds)
        if (_isAppScreen(id) || windowStreams.contains(id)) id,
    };
    bool isApp(int id) => hostAppIds.contains(id) || _isAppScreen(id);

    // The screen of an application is the other computer's to add and to take
    // away: what it has subscribed stays, and what the window asked for is kept.
    for (final id in hostAppIds) {
      if (!ids.contains(id)) ids.add(id);
    }
    for (final id in _appDisplays.values) {
      if (!ids.contains(id) && (known.isEmpty || known.any((d) => d.id == id))) ids.add(id);
    }
    ids.removeWhere(_seamlessStages.contains);
    if (session.appViewAccess?.appViewState.multiSupported ?? false) {
      final merged = ids
          .where((id) => known.any((d) => d.id == id && d.kind == RemoteDisplayKind.appView))
          .length;
      var desktopSlots = maxDisplays - merged;
      ids.removeWhere((id) => !isApp(id) && desktopSlots-- <= 0);
    }
    return ids;
  }

  /// The display the tab shows by itself: the screen of the match while it has
  /// the picture, else the one chosen, else wherever the session is.
  int? _mainShown() {
    final displays = normalDisplays(session.currentDisplays);
    final matched = _matchedId;
    if (_matchOnMain && displays.any((d) => d.id == matched)) return matched;
    if (displays.any((d) => d.id == _mainId)) return _mainId;
    return pickCurrentDisplay(displays, session.activeDisplayId)?.id;
  }

  /// Takes note of the screen that matches the window coming and going. The
  /// match is looked at where something changed, as the news of it and the news
  /// of the subscription it comes with arrive in no fixed order. Returns
  /// whether the screen went.
  bool _watchMatch() {
    final now = _matchedId;
    final before = _seenMatch;
    _seenMatch = now;
    if (before == null && now != null) _matchOnMain = true;
    final ended = before != null && now == null;
    if (ended) _matchOnMain = false;
    return ended;
  }

  bool _isMatchScreen(int id) =>
      session.currentDisplays.any((d) => d.id == id && d.kind == RemoteDisplayKind.windowMatch);

  void _onMatchChanged() {
    _watchMatch();
    notifyListeners();
    _scheduleSync();
  }

  /// Discards desktop selection changes during the handoff. Subscriptions are
  /// recomputed from the surviving views once the new main picture is ready.
  void setMatchTransition(bool matching) {
    if (_matching == matching) return;
    _heldTiles = matching && tiled ? tileDisplays(session.currentDisplays) : null;
    _matching = matching;
    _watchMatch();
    if (!matching) {
      _retainedTextures = null;
      _scheduleSync();
    }
    notifyListeners();
  }

  /// Starts physical video when a host restored without a desktop subscription.
  Future<void> restoreMainSubscription() => _apply(restoring: true).catchError((Object _) {});

  Future<void> _apply({bool restoring = false}) {
    final run = _queue.then((_) => _applyNow(restoring: restoring));
    _queue = run.catchError((Object _) {});
    return run;
  }

  Future<void> _applyNow({required bool restoring}) async {
    if (_matching && !restoring || session.currentState.isClosed) return;
    final subscribed = access.subscribedDisplayIds;
    final known = session.currentDisplays;
    final windowStreams = _appWindowStreams;
    // A complete subscription can arrive before its display inventory or app state.
    // Wait until either inventory identifies every stream before replacing it.
    if (subscribed.any(
      (id) => !windowStreams.contains(id) && !known.any((display) => display.id == id),
    )) {
      return;
    }
    final ids = _wanted();
    if (ids.isEmpty && !_desktopTracked && !_appsActive) return;
    final displayAccess = access;
    final retention = multi && _desktopTracked && displayAccess is SessionDisplayTextureRetention
        ? displayAccess
        : null;
    final retain = retention == null
        ? null
        : {
            for (final id in _desktopDisplays(includeHidden: true))
              if (!ids.contains(id)) id,
          };
    if (listEquals(ids, subscribed) &&
        (retention == null || setEquals(retain, _retainedTextures))) {
      return;
    }
    _applying = true;
    try {
      if (!multi) {
        if (ids.length == 1) await session.selectDisplay(ids.single);
        return;
      }
      if (retention == null) {
        await access.subscribeDisplays(ids);
      } else {
        await retention.subscribeDisplays(ids, retainTextures: retain);
        _retainedTextures = retain;
      }
    } finally {
      _applying = false;
    }
  }

  /// The subscription changed without us (the session was switched to another
  /// display, or set back to its main one when it reconnected). The tab follows
  /// where the session went, and the displays of the windows are subscribed
  /// again if they were lost.
  void _onSubscribed(List<int> _) {
    if (_applying) return;
    // What is subscribed now, not what this event said: news of the
    // subscription and of the match come in a row, each with the state of the
    // moment it was made.
    final ids = access.subscribedDisplayIds;
    // When the screen of the match goes, what is left subscribed is not where
    // the tab goes: it goes back to the display it was on.
    final ended = _watchMatch();
    if (_matching) return;
    if (_mainVisible && !tiled && ids.isNotEmpty && !ended && !_matchOnMain) {
      final first = ids.first;
      if (_matchedId == null && _isMatchScreen(first)) {
        // The screen of the match has the picture, and the news that it is up is
        // still on its way: it settles then.
        return;
      }
      // A display with its own view keeps that view when the main one changes.
      if (first != _matchedId &&
          !_displayViews.contains(first) &&
          !_isAppScreen(first) &&
          session.currentDisplays.any((d) => d.id == first)) {
        _mainId = first;
      }
    }
    _scheduleSync();
    notifyListeners();
  }

  void _scheduleSync() => scheduleMicrotask(() => unawaited(_apply().catchError((Object _) {})));

  // Window streams have their own negotiated limit and take no desktop slots.
  int _displaySlots(List<int> ids) {
    final windows = _appWindowStreams;
    for (final display in session.currentDisplays) {
      if (display.kind == RemoteDisplayKind.appViewWindow) windows.add(display.id);
    }
    return ids.where((id) => !windows.contains(id)).length;
  }

  /// Makes the tab show display [id] alone, because the viewer chose it.
  Future<void> selectMain(int id) async {
    if (_matching) return;
    final shown = pickCurrentDisplay(session.currentDisplays, session.activeDisplayId)?.id;
    if (id != shown || _tiled) _manual.add(null);
    await _show(id);
  }

  /// Makes the tab show display [id] because the operator went there. The
  /// viewer did not choose it, so it is not told as such.
  Future<void> followMain(int id) async {
    if (!followable) return;
    await _show(id);
  }

  Future<void> _show(int id) async {
    _tiled = false;
    // The screen of the match is chosen like any display; it is not what the
    // tab goes back to.
    _matchOnMain = id == _matchedId;
    if (!_matchOnMain) _mainId = id;
    notifyListeners();
    await _apply();
  }

  /// Makes the tab show all displays in one picture, or one again.
  Future<void> setTiled(bool on) async {
    if (_matching || on == _tiled) return;
    if (on && (!multi || matchOnly)) return;
    _tiled = on;
    if (_displaySlots(_wanted(includeHidden: true)) > maxDisplays) {
      _tiled = false;
      throw const DisplayLimitReached();
    }
    notifyListeners();
    try {
      await _apply();
    } on Object {
      _tiled = !on;
      notifyListeners();
      rethrow;
    }
  }

  /// Opens a window for display [displayId] (or brings the one that is open
  /// forward) and subscribes it. Returns whether there is a window.
  Future<bool> openWindow(
    int displayId, {
    required WindowControls controls,
    required String title,
  }) => _openDisplay(
    displayId,
    (onClose) =>
        controls.openDisplayWindow(session, displayId: displayId, title: title, onClose: onClose),
  );

  /// Opens a tab for [displayId] in the caller's window and subscribes it.
  Future<bool> openTab(
    int displayId, {
    required WindowControls controls,
    required String title,
    bool activate = true,
  }) => _openDisplay(
    displayId,
    (onClose) => controls.openDisplayTab(
      session,
      displayId: displayId,
      title: title,
      onClose: onClose,
      activate: activate,
    ),
  );

  Future<bool> _openDisplay(
    int displayId,
    Future<bool> Function(VoidCallback onClose) open,
  ) {
    if (_matching) return Future.value(false);
    final opening = _opening.then((_) async {
      if (_matching || !multi || matchOnly || session.currentState.isClosed) return false;
      if (!_displayViews.add(displayId)) return open(() => _displayClosed(displayId));
      var opened = false;
      try {
        final wanted = _wanted(includeHidden: true);
        if (_displaySlots(wanted) > maxDisplays || !wanted.contains(displayId)) {
          throw const DisplayLimitReached();
        }
        await _apply();
        opened = await open(() => _displayClosed(displayId));
        return opened;
      } finally {
        if (opened) {
          notifyListeners();
        } else {
          _displayClosed(displayId);
        }
      }
    });
    _opening = opening.then<void>((_) {}, onError: (Object _) {});
    return opening;
  }

  void _displayClosed(int displayId) {
    if (!_displayViews.remove(displayId)) return;
    _hiddenDisplays.remove(displayId);
    notifyListeners();
    _scheduleSync();
  }

  /// Asks the other computer for a virtual display of this size and returns its
  /// ID.
  Future<int> addVirtualDisplay(int width, int height) =>
      access.addVirtualDisplay(width: width, height: height);

  /// Removes a virtual display. The windows that showed it go away with it, and
  /// the tab shows another display if it was the one on it.
  Future<void> removeVirtualDisplay(int displayId, {required WindowControls controls}) async {
    await access.removeVirtualDisplay(displayId);
    if (_mainId == displayId) _mainId = null;
    if (_displayViews.contains(displayId)) {
      controls.closeTab(Workspace.displayTabId(session, displayId));
      _displayClosed(displayId);
    }
    notifyListeners();
  }
}
