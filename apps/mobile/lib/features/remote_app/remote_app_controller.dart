import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../shell/mobile_prefs.dart';
import '../collab/session_collab.dart';

/// An application that went away without the user asking for it, or that did not open. [error]
/// is why, where that is known; [takenOverBy] is the participant that has it now.
typedef RemoteAppEnd = ({String app, AppViewEndReason? reason, int? takenOverBy, Object? error});

/// An application of the other computer that fills the phone in place of the desktop: whether
/// there is one, and everything that can be asked for it. The requests throw what the other
/// computer refused them with.
class RemoteAppController extends ChangeNotifier {
  RemoteAppController(this._access, {required this.peerId}) : _state = _access.appViewState {
    _sub = _access.appViewChanges.listen(_onState);
  }

  /// How long the picture area has to stay the same before the other computer is asked for
  /// another size: a phone that turns goes through several.
  static const settle = Duration(milliseconds: 350);

  final AppViewAccess _access;

  /// The device whose recently used applications are remembered.
  final String peerId;

  /// The other computer has a reminder for the person. It is for the page on screen; nobody is
  /// told without one.
  ValueChanged<AppViewNotice>? onNotice;

  late final StreamSubscription<AppViewState> _sub;
  AppViewState _state;
  WorkspaceApp? _app;
  WorkspaceApp? _opening;

  /// What a lost connection took from the phone, until it is opened again.
  WorkspaceApp? _lost;
  RemoteAppEnd? _end;
  MatchWindowSize? _wanted;
  MatchWindowSize? _sent;
  Timer? _resizeTimer;
  bool _resizing = false;
  bool _disposed = false;

  AppViewState get state => _state;

  /// The other computer can show a single application to this phone.
  bool get supported => _state.supported;

  /// An application is on the phone.
  bool get active => _state.active;

  /// The application on its way to the phone, if any.
  WorkspaceApp? get opening => _opening;

  /// The page is laid out for an application, not for the desktop.
  bool get shown => active || _opening != null;

  /// Somebody else has the one screen for applications.
  bool get occupied => !active && _state.unavailableCode == 'app_view_occupied';

  /// How the application went away, for the page to say. It is kept until a page takes it, so
  /// that what happens in the background is told later.
  RemoteAppEnd? takeEnd() {
    final end = _end;
    _end = null;
    return end;
  }

  /// Waits until nobody else has the screen for applications: the other computer first puts
  /// their windows back.
  Future<void> released() async {
    if (!occupied) return;
    await _access.appViewChanges
        .firstWhere((state) => state.unavailableCode != 'app_view_occupied')
        .timeout(const Duration(seconds: 10));
  }

  /// Whether the other computer can show single applications. It says so right after the
  /// connection is up.
  Future<bool> knowSupported() => _until(() => supported, const Duration(seconds: 3));

  /// Waits until [done]; false if that takes longer than [limit]. Listening to the changes of
  /// the state again would miss one that is on its way already. [other] can matter as well.
  Future<bool> _until(bool Function() done, Duration limit, {Listenable? other}) async {
    final reached = Completer<bool>();
    void check() {
      if (!reached.isCompleted && done()) reached.complete(true);
    }

    final changes = Listenable.merge([this, other])..addListener(check);
    try {
      check();
      return await reached.future.timeout(limit, onTimeout: () => false);
    } finally {
      changes.removeListener(check);
    }
  }

  /// The application on the phone among [apps]; null when there is none.
  WorkspaceApp? currentIn(List<WorkspaceApp> apps) {
    final display = _state.display;
    if (display == null) return null;
    final id = _app?.id;
    for (final app in apps) {
      if (id == null ? app.name == display.appName : app.id == id) return app;
    }
    return null;
  }

  Future<List<WorkspaceApp>> apps() => _access.listAppViewApps();

  /// The windows of [app], the one in front marked.
  Future<AppViewWindowCatalog> windows(WorkspaceApp app) => _access.listAppViewChoices(app.id);

  /// Shows [app] in place of what is on the phone. A failure is told with [takeEnd].
  Future<void> open(WorkspaceApp app) => _open(app, () async => app);

  /// Opens the application again that a lost connection took from the phone, if there is one.
  /// This is tried once, and whoever has the screen for applications by now keeps it. [collab]
  /// knows who is there.
  Future<void> reopen(SessionCollab? collab) async {
    final lost = _lost;
    if (lost == null) return;
    await _open(lost, () async {
      if (!await knowSupported()) throw const KdError('app_view_unsupported');
      await _unlessTaken(collab);
      // The IDs only hold for one connection.
      return (await apps()).firstWhere(
        (app) => appKey(app) == appKey(lost),
        orElse: () => throw const KdError('app_view_app_not_found'),
      );
    });
  }

  Future<void> _open(WorkspaceApp app, Future<WorkspaceApp> Function() find) async {
    if (_wanted == null || _opening != null) return;
    _opening = app;
    _lost = null;
    _end = null;
    notifyListeners();
    try {
      if (active) await _access.endAppView();
      final found = _app = await find();
      final size = _sent = _wanted!;
      await _access.startAppView(found.id, size);
      unawaited(MobilePrefs.instance.rememberApp(peerId, appKey(app)));
    } on Object catch (e) {
      _end = (
        app: app.name,
        reason: null,
        takenOverBy: occupied ? _state.occupantParticipantId : null,
        error: e,
      );
    } finally {
      _opening = null;
      if (!_disposed) {
        _followSize();
        notifyListeners();
      }
    }
  }

  /// Waits while only the lost connection has the screen for applications: the other computer
  /// is still putting its windows back. Fails if it is somebody who is there.
  Future<void> _unlessTaken(SessionCollab? collab) async {
    bool taken() {
      final occupant = collab?.person(_state.occupantParticipantId);
      return occupant != null && occupant.id != collab!.selfId;
    }

    await _until(() => !occupied || taken(), const Duration(seconds: 10), other: collab);
    if (occupied) throw const KdError('app_view_occupied');
  }

  /// What a recently used application is remembered by. The IDs only hold for one connection.
  static String appKey(WorkspaceApp app) => app.identifier ?? app.name;

  /// Brings a window of the application to the front.
  Future<void> showWindow(int windowId) =>
      _access.openAppViewWindows(_viewId, AppViewWindowSelection.windows([windowId]));

  Future<void> newWindow() =>
      _access.openAppViewWindows(_viewId, const AppViewWindowSelection.newWindow());

  int get _viewId => _state.display?.appViewId ?? 0;

  /// Back to the desktop; the application goes on over there.
  Future<void> leave() => _access.endAppView();

  /// Asks the application to quit. It may ask about unsaved work first.
  Future<void> quit() async {
    if (_access case final AppViewWindowsAccess windows) {
      await windows.operateAppViewWindow(
        0,
        AppViewWindowAction.quitApplication,
        appViewId: _state.display?.appViewId,
      );
    }
  }

  /// Takes the size of screen that fits the picture area now.
  void viewportChanged(MatchWindowSize size) {
    _wanted = size;
    if (_opening == null) _followSize();
  }

  void _followSize() {
    _resizeTimer?.cancel();
    final (wanted, sent) = (_wanted, _sent);
    if (!active || wanted == null) return;
    if (wanted.width == sent?.width && wanted.height == sent?.height) return;
    _resizeTimer = Timer(settle, () => unawaited(_resize(wanted)));
  }

  Future<void> _resize(MatchWindowSize size) async {
    if (_resizing || !active) return;
    _resizing = true;
    _sent = size;
    try {
      await _access.resizeAppView(size);
    } on KdError catch (e) {
      // The picture keeps its old shape, with bars beside it.
      debugPrint('The application did not follow the size of the phone: $e');
    } finally {
      _resizing = false;
      if (!_disposed) _followSize();
    }
  }

  void _onState(AppViewState next) {
    final before = _state;
    _state = next;
    final display = next.display;
    if (display?.id != before.display?.id) {
      // Keys go to the application only while the phone says it is at its screen.
      unawaited(
        _access.focusAppViewDisplay(display?.id).catchError((Object e) {
          debugPrint('Could not report the application the phone is at: $e');
        }),
      );
    }
    if (before.display case final gone? when display == null) {
      _resizeTimer?.cancel();
      final reason = next.endReason ?? AppViewEndReason.disconnected;
      if (_opening == null) {
        final app = _app;
        _app = null;
        if (reason == AppViewEndReason.disconnected && app != null) {
          _lost = app;
        } else if (reason != AppViewEndReason.requested) {
          _end = (
            app: gone.appName,
            reason: reason,
            takenOverBy: next.takenOverByParticipantId,
            error: next.failureCode,
          );
        }
      }
    }
    if (next.notice case final notice? when notice != before.notice) onNotice?.call(notice);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _resizeTimer?.cancel();
    unawaited(_sub.cancel());
    super.dispose();
  }
}
