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
/// the tab that opened it (one display, or all displays tiled) and each window
/// opened for one display. This object keeps what each of them wants and
/// subscribes the union, so that closing one window lets go of its display and
/// nothing else. Like [SessionViewState], one is kept per session, so it
/// survives moving the tab to another window.
class SessionDisplayViews extends ChangeNotifier {
  SessionDisplayViews._(this.session, this.access) {
    // The session can be set back to one display from outside (it reconnected):
    // what the views want is then subscribed again.
    access.displaySubscriptionChanges.listen(_onSubscribed);
  }

  static final Expando<SessionDisplayViews> _all = Expando('SessionDisplayViews');

  /// The displays of [session], or null when it cannot report them.
  static SessionDisplayViews? of(RemoteSession session) {
    final access = session.displayAccess;
    if (access == null) return null;
    return _all[session] ??= SessionDisplayViews._(session, access);
  }

  /// Most displays that are subscribed at once.
  static const int maxDisplays = 4;

  final RemoteSession session;
  final SessionDisplayAccess access;

  bool _tiled = false;
  int? _mainId;
  int _mainViews = 0;
  final Set<int> _windows = {};
  Future<void> _queue = Future.value();
  bool _applying = false;
  final StreamController<void> _manual = StreamController<void>.broadcast(sync: true);

  /// The other computer can send several displays at once. Without it the
  /// session only switches between them.
  bool get multi => access.supportsMultipleDisplays;

  /// The tab shows all displays in one picture.
  bool get tiled => _tiled && multi;

  /// Displays that have a window of their own.
  Set<int> get windowDisplays => Set.unmodifiable(_windows);

  /// One event, before it is applied, each time the viewer chooses another
  /// display for the tab, as opposed to the picture following somebody
  /// ([followMain]).
  Stream<void> get manualSwitches => _manual.stream;

  /// The tab shows one display by itself and nothing has taken the picture
  /// over (all displays side by side, a screen that matches the window): it
  /// can be sent to another display.
  bool get followable =>
      _mainViews > 0 && !tiled && access.matchWindow?.matchWindowState.display == null;

  /// Displays the tiled picture is made of, and so subscribes.
  List<RemoteDisplay> tileDisplays(List<RemoteDisplay> displays) =>
      displays.take(maxDisplays).toList();

  /// Told by the tab of the session when it is built and when it is gone.
  void attachMain() {
    _mainViews++;
    _mainId ??= session.activeDisplayId;
    _scheduleSync();
  }

  void detachMain() {
    _mainViews--;
    _scheduleSync();
  }

  /// The IDs the views want, the one of the main picture first.
  List<int> _wanted() {
    // While the screen matches the window, the session looks at that screen
    // alone; what the views want comes back once it ended.
    if (access.matchWindow?.matchWindowState.display case final matched?) return [matched.id];
    final ids = <int>[];
    if (_mainViews > 0) {
      if (tiled) {
        ids.addAll(tileDisplays(session.currentDisplays).map((d) => d.id));
      } else {
        final shown = session.currentDisplays.any((d) => d.id == _mainId)
            ? _mainId
            : session.activeDisplayId;
        if (shown != null) ids.add(shown);
      }
    }
    final known = session.currentDisplays;
    for (final id in _windows) {
      // A display that is gone cannot be subscribed any more.
      if (!ids.contains(id) && (known.isEmpty || known.any((d) => d.id == id))) ids.add(id);
    }
    return ids;
  }

  Future<void> _apply() {
    final run = _queue.then((_) => _applyNow());
    _queue = run.catchError((Object _) {});
    return run;
  }

  Future<void> _applyNow() async {
    if (session.currentState.isClosed) return;
    final ids = _wanted();
    // Nobody looks: the session is about to end, which stops the video.
    if (ids.isEmpty || listEquals(ids, access.subscribedDisplayIds)) return;
    _applying = true;
    try {
      if (!multi) {
        if (ids.length == 1) await session.selectDisplay(ids.single);
        return;
      }
      await access.subscribeDisplays(ids);
    } finally {
      _applying = false;
    }
  }

  /// The subscription changed without us (the session was switched to another
  /// display, or set back to its main one when it reconnected). The tab follows
  /// where the session went, and the displays of the windows are subscribed
  /// again if they were lost.
  void _onSubscribed(List<int> ids) {
    if (_applying) return;
    if (_mainViews > 0 && !tiled && ids.isNotEmpty) _mainId = ids.first;
    final wanted = _wanted();
    if (wanted.isNotEmpty && !listEquals(wanted, ids)) _scheduleSync();
  }

  void _scheduleSync() => scheduleMicrotask(() => unawaited(_apply().catchError((Object _) {})));

  /// Makes the tab show display [id] alone, because the viewer chose it.
  Future<void> selectMain(int id) async {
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
    _mainId = id;
    notifyListeners();
    await _apply();
  }

  /// Makes the tab show all displays in one picture, or one again.
  Future<void> setTiled(bool on) async {
    if (on == _tiled) return;
    if (on && !multi) return;
    _tiled = on;
    if (_wanted().length > maxDisplays) {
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
  }) async {
    if (!multi) return false;
    final added = _windows.add(displayId);
    if (added) {
      if (_wanted().length > maxDisplays) {
        _windows.remove(displayId);
        throw const DisplayLimitReached();
      }
      try {
        await _apply();
      } on Object {
        _windows.remove(displayId);
        rethrow;
      }
    }
    final opened = await controls.openDisplayWindow(
      session,
      displayId: displayId,
      title: title,
      onClose: () => _windowClosed(displayId),
    );
    if (!opened && added) _windowClosed(displayId);
    notifyListeners();
    return opened;
  }

  void _windowClosed(int displayId) {
    if (!_windows.remove(displayId)) return;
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
    if (_windows.contains(displayId)) {
      controls.closeTab(Workspace.displayTabId(session, displayId));
      _windowClosed(displayId);
    }
    notifyListeners();
  }
}
