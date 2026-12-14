import 'dart:async';
import 'dart:ui' show FlutterView;

import 'package:flutter/widgets.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart';

import '../../../l10n/l10n.dart';
import '../../../shell/current_l10n.dart';
import '../../../util/labels.dart' show nameOrId;
import '../../../windowing/desktop_integration.dart' show parseAppLink;
import '../../../windowing/workspace.dart';
import '../../connect/connect_errors.dart';
import '../../connect/connect_flow.dart';
import '../app_view_text.dart';
import '../app_windows/app_window_choice.dart' show RemoteAppOpenChoice;
import '../app_windows/app_window_open.dart';
import '../session_app_view.dart';
import 'app_opening.dart';
import 'app_target.dart';
import 'remote_app_shell.dart';

/// How long a connection that was just made is given to say whether the other computer can
/// show remote apps.
const Duration kAppLinkSupportWait = Duration(seconds: 4);

/// What came of a link.
enum AppLinkResult {
  /// The app was open already; its windows came forward.
  activated,

  /// The app was opened.
  opened,

  /// It could not be opened; [AppLinkLauncher.failure] says why.
  failed,

  /// The person stopped it, or gave up at a question.
  cancelled,

  /// The link was not one to open an app.
  ignored,
}

/// An app that could not be opened from a link, and why.
@immutable
class AppLinkFailure {
  const AppLinkFailure({
    required this.link,
    required this.appName,
    required this.deviceName,
    required this.code,
    this.error,
  });

  final Uri link;
  final String appName;
  final String deviceName;

  /// An `app_view_*` code, `disconnected`, or whatever error the connection ended with.
  final String? code;

  /// The error behind it, where there was one.
  final KdError? error;
}

/// Connects to the computer of [peerId] and returns the session, or null where the
/// person gave up. Where a person has to answer (a password, a key that changed) the
/// answer is asked for in the main window.
typedef AppLinkConnect =
    Future<RemoteSession?> Function(
      String peerId,
      AppOpeningProgress progress,
      AppOpeningPresenter presenter,
    );

/// Opens a remote app from a link such as `kubedesk://app/<computer>/<app>`: the
/// way a shortcut, a pinned task bar button, a notification or the tray gets to an
/// app without the person going through KubeDesk's main window.
///
/// An app that is up already comes forward. Otherwise the computer is connected to
/// (with what is saved for it; the main window comes up only for a question or a
/// failure), the app is opened as windows of its own, and a small card says how it
/// goes until the first window is there.
class AppLinkLauncher extends ChangeNotifier {
  AppLinkLauncher({
    required this.shell,
    required this.workspace,
    required this.client,
    AppOpeningPresenter? presenter,
    AppLinkConnect? connect,
    AppLocalizations Function()? l10n,
    this._view,
  }) : presenter = presenter ?? WindowOpeningPresenter(workspace),
       _l10n = l10n ?? currentL10n {
    this.connect = connect ?? _connect;
    shell.onOpenLink = (link) => unawaited(open(link));
  }

  /// The one of the process.
  static AppLinkLauncher? instance;

  final RemoteAppShell shell;
  final Workspace workspace;
  final KubeDeskClient client;
  final AppOpeningPresenter presenter;
  final AppLocalizations Function() _l10n;
  final FlutterView? Function()? _view;
  late final AppLinkConnect connect;

  /// The context of the main window, where the questions of a connection are asked.
  /// Set by whoever builds it.
  BuildContext? Function()? mainContext;

  StreamSubscription<Uri>? _subscription;
  Future<void> _queue = Future.value();
  final Map<String, Future<AppLinkResult>> _running = {};
  AppLinkFailure? _failure;
  bool _disposed = false;

  /// The app that could not be opened last, until the person has seen it.
  AppLinkFailure? get failure => _failure;

  /// Opens what [links] bring, including the one that started this program.
  void listen(Stream<Uri> links, {bool quitOnInitialCancellation = false}) {
    var initial = quitOnInitialCancellation;
    _subscription ??= links.listen(
      (link) {
        final quitOnCancel = initial;
        initial = false;
        unawaited(open(link, quitOnCancel: quitOnCancel));
      },
      // A link the native layer could not give is no reason to stop listening.
      onError: (Object _) {},
    );
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_subscription?.cancel());
    if (identical(instance, this)) instance = null;
    if (shell.onOpenLink != null) shell.onOpenLink = null;
    for (final entry in _ownedChecks.entries) {
      SessionAppView.of(entry.key)?.removeListener(entry.value);
    }
    _ownedChecks.clear();
    super.dispose();
  }

  // The failure the main window shows -------------------------------------------

  /// The person has seen the failure.
  void dismissFailure() {
    if (_failure == null) return;
    _failure = null;
    notifyListeners();
  }

  /// Tries the app of the failure again.
  void retryFailure() {
    final failed = _failure;
    if (failed == null) return;
    dismissFailure();
    unawaited(open(failed.link));
  }

  /// Why [failure] happened, in words.
  String failureText(AppLocalizations l, AppLinkFailure failure) {
    final code = failure.code;
    if (code == 'disconnected') return l.appViewEndedDisconnected;
    final error = failure.error;
    if (error != null && !error.code.startsWith('app_view_')) {
      return describeConnectError(l, error, peerId: failure.deviceName).title;
    }
    return appViewReasonText(l, code);
  }

  // Opening ------------------------------------------------------------------------

  /// Opens the app that [link] names, or brings it forward.
  Future<AppLinkResult> open(Uri link, {bool quitOnCancel = false}) {
    final parsed = parseAppLink(link.toString());
    if (parsed == null || parsed.pathSegments.length != 2 || _disposed) {
      if (!_disposed) NativeKubeDeskClient.logAppView('event=link_parse status=invalid');
      return Future.value(AppLinkResult.ignored);
    }
    NativeKubeDeskClient.logAppView('event=link_parse status=accepted');
    final peerId = parsed.pathSegments[0];
    final appKey = parsed.pathSegments[1];
    final key = '${peerId.toLowerCase()}|${appKey.toLowerCase()}';
    // A second click while the first is still opening is not another opening.
    final running = _running[key];
    if (running != null) return running;
    final work = _queue.then((_) async {
      final result = await _open(parsed, peerId, appKey);
      if (quitOnCancel && result == AppLinkResult.cancelled) await _quitIfEmpty();
      return result;
    });
    _queue = work.then<void>((_) {}, onError: (Object _) {});
    _running[key] = work;
    unawaited(
      work.then<void>((_) {}, onError: (Object _) {}).whenComplete(() => _running.remove(key)),
    );
    return work;
  }

  final _openingSessions = <RemoteSession>{};

  Future<AppLinkResult> _open(Uri link, String peerId, String appKey) async {
    if (_disposed) return AppLinkResult.cancelled;
    final existing = shell.entryFor(peerId, appKey)?.appView.session;
    if (existing != null && _connected(existing) && shell.activate(peerId, appKey)) {
      return AppLinkResult.activated;
    }
    final l = _l10n();
    final known = shell.memory.record(peerId, appKey);
    final progress = AppOpeningProgress(
      appName: known?.appName ?? appKey,
      deviceName: known?.deviceName ?? _deviceNameOf(peerId),
      icon: known?.iconPng,
    );
    _failure = null;
    unawaited(presenter.show(progress));
    RemoteSession? session;
    var owned = false;
    try {
      session = existing != null && !existing.currentState.isClosed
          ? existing
          : _liveSession(peerId);
      if (session != null && !await _waitForConnection(session, progress)) session = null;
      if (_disposed || progress.cancelled) {
        await _abandon(session, owned, progress);
        return AppLinkResult.cancelled;
      }
      if (session != null &&
          identical(shell.entryFor(peerId, appKey)?.appView.session, session) &&
          shell.activate(peerId, appKey)) {
        progress.finish();
        await presenter.hide();
        return AppLinkResult.activated;
      }
      if (session == null) {
        owned = true;
        NativeKubeDeskClient.logAppView('event=link_connect status=starting');
        session = await connect(peerId, progress, presenter);
        if (progress.cancelled || session == null) {
          NativeKubeDeskClient.logAppView('event=link_connect status=cancelled');
          await _abandon(session, owned, progress);
          return AppLinkResult.cancelled;
        }
      }
      NativeKubeDeskClient.logAppView(
        'event=link_connect status=${owned ? 'connected' : 'reused'} session_id=${session.sessionId}',
      );
      _openingSessions.add(session);
      final root = SessionAppView.of(session);
      if (root == null || !await _supports(root) || progress.cancelled) {
        if (progress.cancelled) {
          await _abandon(session, owned, progress);
          return AppLinkResult.cancelled;
        }
        return await _fail(link, progress, session, owned, 'app_view_unsupported');
      }
      progress.setStep(AppOpeningStep.starting);
      final List<WorkspaceApp> apps;
      try {
        apps = await root.loadApps();
      } on Object catch (error) {
        return await _fail(
          link,
          progress,
          session,
          owned,
          _codeOf(error),
          error: error is KdError ? error : null,
        );
      }
      if (progress.cancelled) {
        await _abandon(session, owned, progress);
        return AppLinkResult.cancelled;
      }
      final app = _findApp(apps, appKey);
      if (app == null) {
        return await _fail(link, progress, session, owned, 'app_view_app_not_found');
      }
      progress.setApp(app.name, app.iconPng);
      final appView = root.forApp(app);
      var declined = false;
      await appView.open(
        app,
        controls: workspace.mainWindow.controls,
        title: l.appViewWindowTitle,
        view: _view?.call(),
        chooseWindows: (plan) async {
          final choice = await _askWindows(app, plan, progress);
          declined = choice == null;
          return choice;
        },
      );
      if (declined || progress.cancelled) {
        await _abandon(session, owned, progress);
        return AppLinkResult.cancelled;
      }
      if (appView.phase == AppViewPhase.failed) {
        return await _fail(link, progress, session, owned, appView.failureCode);
      }
      progress.setStep(AppOpeningStep.windows);
      final shown = await _waitForWindow(appView, progress);
      if (progress.cancelled) {
        await appView.endNow();
        await _abandon(session, owned, progress);
        return AppLinkResult.cancelled;
      }
      if (!shown) {
        return await _fail(link, progress, session, owned, appView.failureCode ?? 'disconnected');
      }
      if (owned) _keepWhileUp(session, root);
      progress.finish();
      await presenter.hide();
      return AppLinkResult.opened;
    } on Object catch (error) {
      if (session == null && owned) {
        NativeKubeDeskClient.logAppView(
          'event=link_connect status=failed error_code=${_codeOf(error) ?? 'unknown'}',
        );
      }
      return _fail(
        link,
        progress,
        session,
        owned,
        _codeOf(error),
        error: error is KdError ? error : null,
      );
    } finally {
      if (session != null) {
        _openingSessions.remove(session);
        _ownedChecks[session]?.call();
      }
    }
  }

  static String? _codeOf(Object error) => error is KdError ? error.code : null;

  static bool _connected(RemoteSession session) =>
      session.currentState.kind == SessionStateKind.connected &&
      (session.health?.linkStatus.health ?? LinkHealth.good) == LinkHealth.good;

  Future<bool> _waitForConnection(RemoteSession session, AppOpeningProgress progress) async {
    if (_connected(session)) return true;
    final done = Completer<bool>();
    void check() {
      if (done.isCompleted) return;
      if (progress.cancelled || session.currentState.isClosed) {
        done.complete(false);
      } else if (_connected(session)) {
        done.complete(true);
      }
    }

    final state = session.state.listen((_) => check());
    final health = session.health?.linkStatusChanges.listen((_) => check());
    progress.addListener(check);
    check();
    try {
      return await done.future;
    } finally {
      progress.removeListener(check);
      unawaited(state.cancel());
      unawaited(health?.cancel());
    }
  }

  /// The app of [apps] that [appKey] names: by identifier (exactly, and else with no
  /// regard to case), and by name where an app has no identifier.
  static WorkspaceApp? _findApp(List<WorkspaceApp> apps, String appKey) {
    for (final app in apps) {
      if (appKeyOf(app) == appKey) return app;
    }
    final wanted = appKey.toLowerCase();
    for (final app in apps) {
      if (appKeyOf(app).toLowerCase() == wanted) return app;
    }
    return null;
  }

  String _deviceNameOf(String peerId) {
    for (final recent in client.currentRecentConnections) {
      if (samePeer(recent.peerId, peerId)) {
        return recent.alias.isNotEmpty ? recent.alias : nameOrId(recent.name, recent.peerId);
      }
    }
    return peerId;
  }

  /// Prefer the live connection that already carries apps for this device.
  RemoteSession? _liveSession(String peerId) {
    final sessions = <RemoteSession>{
      ..._ownedChecks.keys,
      ...shell.entries.map((entry) => entry.appView.session),
      for (final window in workspace.windows)
        for (final tab in window.tabs)
          if (tab.kind == TabKind.session || tab.appView) ?tab.session,
    };
    RemoteSession? free;
    for (final session in sessions) {
      if (session.currentState.isClosed || !samePeer(session.peerId, peerId)) continue;
      final appView = SessionAppView.of(session);
      if (appView == null || !appView.supported) continue;
      if (appView.state.multiSupported && appView.hasOpenApps) return session;
      if (!appView.hasOpenApps && appView.launch == null) free ??= session;
    }
    return free;
  }

  /// Whether the other computer can show remote apps. A connection that was just made
  /// may not have said so yet, so it is given a moment to.
  Future<bool> _supports(SessionAppView appView) {
    if (appView.supported) return Future.value(true);
    final done = Completer<bool>();
    void check() {
      if (appView.supported && !done.isCompleted) done.complete(true);
    }

    appView.addListener(check);
    final timer = Timer(kAppLinkSupportWait, () {
      if (!done.isCompleted) done.complete(false);
    });
    return done.future.whenComplete(() {
      timer.cancel();
      appView.removeListener(check);
    });
  }

  /// Waits until the app has a window to show (or until it cannot have one).
  Future<bool> _waitForWindow(SessionAppView appView, AppOpeningProgress progress) {
    final done = Completer<bool>();
    late final StreamSubscription<SessionState> closed;
    void check() {
      if (done.isCompleted) return;
      if (progress.cancelled) {
        done.complete(false);
      } else if (const {
        AppViewPhase.failed,
        AppViewPhase.ended,
        AppViewPhase.idle,
      }.contains(appView.phase)) {
        done.complete(false);
      } else if (appView.seamless
          ? (appView.windows?.windows.any((window) => window.viewId != null) ?? false)
          : (appView.phase == AppViewPhase.active && appView.windowOpen)) {
        done.complete(true);
      }
    }

    appView.addListener(check);
    appView.windows?.addListener(check);
    closed = appView.session.state.listen((state) {
      if (state.isClosed && !done.isCompleted) done.complete(false);
    });
    progress.addListener(check);
    check();
    return done.future.whenComplete(() {
      appView.removeListener(check);
      appView.windows?.removeListener(check);
      progress.removeListener(check);
      unawaited(closed.cancel());
    });
  }

  final _ownedChecks = <RemoteSession, VoidCallback>{};

  /// A launcher connection stays open while any of its applications or desktop views need it.
  void _keepWhileUp(RemoteSession session, SessionAppView root) {
    void check() {
      if (root.hasOpenApps || _openingSessions.contains(session)) return;
      root.removeListener(check);
      _ownedChecks.remove(session);
      if (workspace.windowOfTab(Workspace.sessionTabId(session)) == null) {
        unawaited(session.close().then<void>((_) {}, onError: (Object _) {}));
      }
    }

    _ownedChecks[session] = check;
    root.addListener(check);
  }

  /// Asks which windows of [app] to open, where it has more than one and nothing was chosen
  /// before. It is a question for a person, so it is asked in the main window like those of
  /// a connection; the card stands aside until it is answered. Null where the person gave
  /// up. Where there is no main window to ask in, the window that is in front is opened.
  Future<RemoteAppOpenChoice?> _askWindows(
    WorkspaceApp app,
    RemoteAppOpenPlan plan,
    AppOpeningProgress progress,
  ) async {
    await presenter.showMain().then<void>((_) {}, onError: (Object _) {});
    var context = mainContext?.call();
    if (context == null) {
      await WidgetsBinding.instance.endOfFrame;
      context = mainContext?.call();
    }
    if (context == null || !context.mounted) return frontWindowChoice(plan);
    await presenter.hide();
    if (progress.cancelled) return null;
    if (!context.mounted) return frontWindowChoice(plan);
    final choice = await askWhichWindows(context, app, plan);
    if (choice != null && !progress.cancelled) unawaited(presenter.show(progress));
    return choice;
  }

  /// Puts away what an opening that stopped left: the card, and a connection that this
  /// opened and nothing else shows.
  Future<void> _abandon(RemoteSession? session, bool owned, AppOpeningProgress progress) async {
    progress.finish();
    await presenter.hide();
    if (owned && session != null) {
      await session.close().then<void>((_) {}, onError: (Object _) {});
    }
  }

  Future<void> _quitIfEmpty() async {
    if (_disposed ||
        _running.length > 1 ||
        workspace.windows.length != 1 ||
        workspace.auxWindows.isNotEmpty ||
        client.desktopMaintenance?.installerOffers?.currentInstallerOffer != null ||
        shell.entries.any((entry) => entry.hasWindows)) {
      return;
    }
    final main = workspace.mainWindow;
    if (main.tabs.every((tab) => tab.isHome) &&
        workspace.hostSessionsAffectedByClosing(main) == 0) {
      await workspace.closeWindowNow(main.viewId);
    }
  }

  /// The app could not be opened: the card goes, the main window comes with the reason.
  Future<AppLinkResult> _fail(
    Uri link,
    AppOpeningProgress progress,
    RemoteSession? session,
    bool owned,
    String? code, {
    KdError? error,
  }) async {
    if (!progress.cancelled) {
      await presenter.showMain().then<void>((_) {}, onError: (Object _) {});
    }
    await _abandon(session, owned, progress);
    if (progress.cancelled) return AppLinkResult.cancelled;
    _failure = AppLinkFailure(
      link: link,
      appName: progress.appName,
      deviceName: progress.deviceName,
      code: code,
      error: error,
    );
    notifyListeners();
    return AppLinkResult.failed;
  }

  // The connection -------------------------------------------------------------------

  /// Connects with what is saved for the computer. A failure that a person can mend (a
  /// password, a key that changed) or has to read is handed to the dialogs the main
  /// window has for connecting, which then carry on.
  Future<RemoteSession?> _connect(
    String peerId,
    AppOpeningProgress progress,
    AppOpeningPresenter presenter,
  ) async {
    final request = ConnectFlow.withSavedCodec(
      ConnectRequest(
        peerId: peerId,
        deferDisplaySelection: true,
        onStage: progress.connectStage,
      ),
    );
    final attempt = client.beginConnect(request);
    progress.onCancel = () => unawaited(attempt.cancel());
    try {
      return await attempt.result;
    } on KdError catch (error) {
      progress.onCancel = null;
      if (progress.cancelled) return null;
      if (ConnectFlow.running.value) rethrow;
      // A direct launch can have the card as its only visible window. Show
      // the main window before closing the card so the runner stays alive.
      await presenter.showMain();
      var context = mainContext?.call();
      if (context == null) {
        await WidgetsBinding.instance.endOfFrame;
        context = mainContext?.call();
      }
      if (context == null || !context.mounted || ConnectFlow.running.value) rethrow;
      await presenter.hide();
      if (progress.cancelled) return null;
      if (!context.mounted) rethrow;
      final session = await ConnectFlow.run(
        context,
        ConnectRequest(peerId: peerId, deferDisplaySelection: true),
        openTab: false,
        afterError: error,
      );
      if (session != null) unawaited(presenter.show(progress));
      return session;
    }
  }
}
