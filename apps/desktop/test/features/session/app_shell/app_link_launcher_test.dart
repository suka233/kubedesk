import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/session/app_shell/app_link_banner.dart';
import 'package:kubedesk_desktop/features/session/app_shell/app_link_launcher.dart';
import 'package:kubedesk_desktop/features/session/app_shell/app_opening.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_registry.dart';
import 'package:kubedesk_desktop/features/session/app_windows/session_app_windows.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/util/labels.dart' show nameOrId;
import 'package:kubedesk_desktop/windowing/desktop_integration.dart';
import 'package:kubedesk_desktop/windowing/fake_desktop_integration.dart';
import 'package:kubedesk_desktop/windowing/remote_app_windows.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../../windowing/fake_window_host.dart';
import '../../install/_fake_installer_offers.dart';
import '../_harness.dart' show SessionHarness;
import '../app_windows/_late_pictures.dart';
import '../app_windows/_seamless_harness.dart';
import '_shell_harness.dart';

/// Records what the card was asked to do.
class FakePresenter implements AppOpeningPresenter {
  final progresses = <AppOpeningProgress>[];
  final steps = <AppOpeningStep>[];
  final windowCalls = <String>[];
  int shown = 0;
  int hidden = 0;
  int mainShown = 0;

  @override
  Future<void> show(AppOpeningProgress progress) async {
    shown++;
    progresses.add(progress);
    if (steps.isEmpty || steps.last != progress.step) steps.add(progress.step);
    progress.addListener(() {
      if (steps.last != progress.step) steps.add(progress.step);
    });
  }

  @override
  Future<void> hide() async {
    hidden++;
    windowCalls.add('hide');
  }

  @override
  Future<void> showMain() async {
    mainShown++;
    windowCalls.add('showMain');
  }
}

final _chrome = buildAppLink('office-mac', 'com.google.Chrome');

/// A Mac that says it can show remote apps a moment after the connection is made, as a real
/// one does.
class _SlowToSay extends SeamlessMac {
  _SlowToSay() {
    super.appViewChanges.listen((state) {
      if (said) _says.add(state);
    });
  }

  final _says = StreamController<AppViewState>.broadcast();
  bool said = false;

  @override
  AppViewState get appViewState => said ? super.appViewState : const AppViewState();

  @override
  Stream<AppViewState> get appViewChanges => _says.stream;

  void say() {
    said = true;
    _says.add(appViewState);
  }
}

/// The subscription and window list arrive before the display inventory.
class _LateDisplayInventory extends SeamlessMac {
  _LateDisplayInventory()
    : super(
        appView: MockAppViewOptions(
          multiSupported: true,
          initialWindows: [window(1, active: true), window(2, x: 300)],
        ),
      );

  final changedWindowSubscriptions = <List<int>>[];

  @override
  List<RemoteDisplay> get currentDisplays => [
    for (final display in super.currentDisplays)
      if (display.kind != RemoteDisplayKind.appViewWindow) display,
  ];

  @override
  Future<void> subscribeDisplays(List<int> ids) {
    if (super.currentDisplays.any(
      (d) =>
          d.kind == RemoteDisplayKind.appViewWindow &&
          subscribedDisplayIds.contains(d.id) &&
          !ids.contains(d.id),
    )) {
      changedWindowSubscriptions.add(List.of(ids));
    }
    return super.subscribeDisplays(ids);
  }
}

class _ClosingMac extends SeamlessMac {
  final closeGate = Completer<void>();
  Future<void>? _closing;

  @override
  Future<void> close() async {
    if (currentState.isClosed) return;
    await (_closing ??= closeGate.future.then((_) => super.close()));
  }
}

class _HiddenMainWindowHost extends FakeWindowHost {
  _HiddenMainWindowHost(this.session);

  final RemoteSession session;
  SessionState? stateAtQuit;

  @override
  Future<void> quitIfNoWindows() async {
    await super.quitIfNoWindows();
    if (windows.isEmpty) emit(const QuitRequested());
  }

  @override
  Future<void> quit() async {
    stateAtQuit = session.currentState;
    await super.quit();
  }
}

/// The launcher on the rig, with a connection that is the rig's mock Mac.
class LauncherRig {
  LauncherRig(this.shell, this.launcher, this.presenter, this.connects);

  final ShellRig shell;
  final AppLinkLauncher launcher;
  final FakePresenter presenter;
  final List<String> connects;

  static Future<LauncherRig> create({
    AppLinkConnect? connect,
    SeamlessMac? session,
    MockKubeDeskClient? client,
    FakeWindowHost? windowHost,
    Future<void> Function()? stopSessions,
  }) async {
    final shell = await ShellRig.create(
      session: session,
      windowHost: windowHost,
      stopSessions: stopSessions,
    );
    final presenter = FakePresenter();
    final connects = <String>[];
    final kept = client ?? MockKubeDeskClient(options: const MockOptions.test());
    final launcher = AppLinkLauncher(
      shell: shell.shell,
      workspace: shell.workspace,
      client: kept,
      presenter: presenter,
      l10n: english,
      connect:
          connect ??
          (peerId, progress, presenter) async {
            connects.add(peerId);
            progress.connectStage(SessionStateKind.connecting);
            progress.connectStage(SessionStateKind.waitingApproval);
            progress.connectStage(SessionStateKind.connected);
            return shell.session;
          },
    );
    addTearDown(launcher.dispose);
    return LauncherRig(shell, launcher, presenter, connects);
  }

  /// The windows of the app the other computer lists, once the app is started.
  Future<void> listWindows(WidgetTester tester, [List<AppViewWindow>? windows]) async {
    shell.session.simulateAppViewWindows(windows ?? [window(1, active: true)]);
    await settle(tester);
  }
}

void main() {
  seamlessTest('a link from a cold start opens the app and shows only a card meanwhile', (
    tester,
  ) async {
    final r = await LauncherRig.create();
    // The link that started the program is there before anything listens.
    final desktop = FakeDesktopIntegration(initialLink: _chrome.toString());
    addTearDown(desktop.dispose);
    r.launcher.listen(desktop.openLinks);
    await settle(tester);
    expect(r.connects, ['office-mac']);
    expect(r.presenter.shown, 1);
    expect(r.presenter.hidden, 0);

    await r.listWindows(tester);
    expect(r.presenter.hidden, 1);
    expect(r.presenter.mainShown, 0);
    // The card went from connecting through the answer to starting, to waiting for a window.
    expect(r.presenter.steps, [
      AppOpeningStep.connecting,
      AppOpeningStep.waitingApproval,
      AppOpeningStep.starting,
      AppOpeningStep.windows,
    ]);
    // Only the app's window is up: no tab was opened, and the main window was not asked for.
    expect(r.shell.rig.windows.windows.single.viewId, isNotNull);
    expect(r.shell.workspace.mainWindow.tabs.map((t) => t.kind), [TabKind.home]);
    expect(r.shell.host.calls, isNot(contains('focus:${r.shell.workspace.mainWindow.viewId}')));
    expect(r.shell.desktop.windowGroups, hasLength(1));
    expect(r.launcher.failure, isNull);
    expect(r.shell.shell.entryFor('office-mac', 'com.google.Chrome'), isNotNull);
  });

  seamlessTest('the card knows the app by what was remembered of it', (tester) async {
    final r = await LauncherRig.create();
    r.shell.memory.noteUsed(
      'office-mac',
      'com.google.Chrome',
      appName: 'Chrome',
      deviceName: 'Office Mac',
    );
    unawaited(r.launcher.open(_chrome));
    await settle(tester);
    final progress = r.presenter.progresses.single;
    expect(progress.deviceName, 'Office Mac');
    // Then the other computer's own list gives the app its name.
    expect(progress.appName, 'Google Chrome');
  });

  seamlessTest('the card tells the computer by its name where it is among the recent ones', (
    tester,
  ) async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    final connected = await client.connect(
      const ConnectRequest(peerId: 'hq-laptop', password: 'x'),
    );
    addTearDown(connected.close);
    final r = await LauncherRig.create(
      client: client,
      connect: (peerId, progress, presenter) async => null,
    );
    unawaited(r.launcher.open(buildAppLink('hq-laptop', 'com.example.App')));
    await settle(tester);
    final recent = client.currentRecentConnections.firstWhere((r) => r.peerId == 'hq-laptop');
    expect(recent.peerId, 'hq-laptop');
    expect(r.presenter.progresses.single.deviceName, nameOrId(recent.name, recent.peerId));
  });

  seamlessTest('an app that is up already comes forward and nothing is connected again', (
    tester,
  ) async {
    final r = await LauncherRig.create();
    unawaited(r.launcher.open(_chrome));
    await settle(tester);
    await r.listWindows(tester, [window(1, active: true), window(2, x: 300)]);
    expect(r.connects, hasLength(1));
    final calls = r.shell.host.calls.length;

    final result = await r.launcher.open(_chrome);
    await settle(tester);
    expect(result, AppLinkResult.activated);
    expect(r.connects, hasLength(1));
    expect(r.presenter.shown, 1);
    final fronted = r.shell.host.calls.skip(calls).where((c) => c.startsWith('focus:')).toList();
    expect(fronted, containsAll(['focus:${r.shell.rig.view(1)}', 'focus:${r.shell.rig.view(2)}']));

    final windows = r.shell.rig.windows;
    final closed = windows.windowById(2)!;
    final stream = closed.info.streamId!;
    await windows.closeLocal(closed);
    await settle(tester);
    expect(windows.windowById(2), isNull);
    expect(r.shell.rig.session.subscribedDisplayIds, isNot(contains(stream)));

    expect(await r.launcher.open(_chrome), AppLinkResult.activated);
    await settle(tester);
    expect(r.connects, hasLength(1));
    expect(windows.windowById(2)!.viewId, isNot(closed.viewId));
    expect(r.shell.rig.session.subscribedDisplayIds, contains(stream));
  });

  seamlessTest('two app links use one connection and keep windows and activity scoped', (
    tester,
  ) async {
    final session = SeamlessMac(appView: const MockAppViewOptions(multiSupported: true));
    final r = await LauncherRig.create(session: session);
    final safariLink = buildAppLink('office-mac', 'com.apple.Safari');
    expect(await r.launcher.open(_chrome), AppLinkResult.opened);
    expect(await r.launcher.open(safariLink), AppLinkResult.opened);
    await settle(tester);

    expect(r.connects, ['office-mac']);
    expect(session.started, hasLength(2));
    final chrome = r.shell.shell.entryFor('office-mac', 'com.google.Chrome')!.appView;
    final safari = r.shell.shell.entryFor('office-mac', 'com.apple.Safari')!.appView;
    expect(chrome.appViewId, isNotNull);
    expect(chrome.appViewId, isNot(safari.appViewId));
    final chromeWindow = chrome.windows!.windows.single;
    final safariWindow = safari.windows!.windows.single;
    expect(chromeWindow.id, safariWindow.id);
    expect(chromeWindow.info.streamId, isNot(safariWindow.info.streamId));
    expect(r.shell.desktop.windowGroups, hasLength(2));

    session
      ..simulateAppViewBadge('2', appViewId: chrome.appViewId)
      ..simulateAppViewBadge('7', appViewId: safari.appViewId)
      ..simulateAppViewNotification(title: 'Browser notice', appViewId: chrome.appViewId)
      ..simulateAppViewNotification(title: 'Safari notice', appViewId: safari.appViewId);
    await settle(tester);
    expect(r.shell.desktop.badges, {chromeWindow.viewId: '2', safariWindow.viewId: '7'});
    expect(r.shell.desktop.notifications.map((event) => event.title), [
      'Browser notice',
      'Safari notice',
    ]);
    expect(await r.launcher.open(safariLink), AppLinkResult.activated);
    expect(session.started, hasLength(2));

    await chrome.windows!.closeLocal(chromeWindow);
    await settle(tester);
    await tester.pump(kAppWindowsEmptyEnd);
    await settle(tester);
    expect(chrome.active, isFalse);
    expect(safari.active, isTrue);
    expect(safari.windows!.windows.single.viewId, safariWindow.viewId);
    expect(session.isClosed, isFalse);
    expect(r.shell.desktop.badges, {safariWindow.viewId: '7'});

    await safari.windows!.closeLocal(safariWindow);
    await settle(tester);
    await tester.pump(kAppWindowsEmptyEnd);
    await settle(tester);
    expect(session.isClosed, isTrue);
  });

  seamlessTest('a link for an app that is opening is not another opening', (tester) async {
    final gate = Completer<RemoteSession?>();
    final r = await LauncherRig.create(connect: (peerId, progress, presenter) => gate.future);
    final first = r.launcher.open(_chrome);
    final second = r.launcher.open(_chrome);
    await settle(tester);
    expect(r.presenter.shown, 1);
    gate.complete(null);
    expect(await first, AppLinkResult.cancelled);
    expect(await second, AppLinkResult.cancelled);
  });

  seamlessTest('the case of the link does not make another app', (tester) async {
    final r = await LauncherRig.create();
    unawaited(r.launcher.open(_chrome));
    await settle(tester);
    await r.listWindows(tester);
    final result = await r.launcher.open(
      parseAppLink('kubedesk://app/OFFICE-MAC/com.google.chrome')!,
    );
    expect(result, AppLinkResult.activated);
  });

  seamlessTest('a connection that has not yet said it can show apps is waited for', (tester) async {
    final session = _SlowToSay();
    final r = await LauncherRig.create(session: session);
    final result = r.launcher.open(_chrome);
    await settle(tester);
    await tester.pump(const Duration(seconds: 2));
    expect(r.launcher.failure, isNull);
    session.say();
    await settle(tester);
    await r.listWindows(tester);
    expect(await result, AppLinkResult.opened);
    expect(r.launcher.failure, isNull);
  });

  seamlessTest('a link that is not an app link is left alone', (tester) async {
    final r = await LauncherRig.create();
    expect(await r.launcher.open(Uri.parse('https://example.com/app/a/b')), AppLinkResult.ignored);
    expect(await r.launcher.open(Uri.parse('kubedesk://app/only-one')), AppLinkResult.ignored);
    expect(r.presenter.shown, 0);
  });

  group('when it cannot be opened', () {
    seamlessTest('the card goes, the main window comes, and says why', (tester) async {
      final r = await LauncherRig.create(
        connect: (peerId, progress, presenter) =>
            Future.error(const KdError(KdErrorCode.offline, 'device is offline')),
      );
      final result = await r.launcher.open(_chrome);
      expect(result, AppLinkResult.failed);
      expect(r.presenter.hidden, 1);
      expect(r.presenter.mainShown, 1);
      final failure = r.launcher.failure!;
      expect(failure.link, _chrome);
      expect(failure.code, KdErrorCode.offline);
      expect(r.launcher.failureText(english(), failure), 'Device is offline');
      expect(r.launcher.failureText(chinese(), failure), '对方设备不在线');
    });

    seamlessTest('an app that is not on the other computer\'s list', (tester) async {
      final r = await LauncherRig.create();
      final result = r.launcher.open(buildAppLink('office-mac', 'com.example.Gone'));
      await settle(tester);
      expect(await result, AppLinkResult.failed);
      expect(r.launcher.failure!.code, 'app_view_app_not_found');
      expect(
        r.launcher.failureText(english(), r.launcher.failure!),
        'the app is no longer on the other computer\'s list',
      );
      // The connection it made for the app is not left up with nothing to show.
      expect(r.shell.session.currentState.isClosed, isTrue);
      expect(r.presenter.mainShown, 1);
    });

    seamlessTest('a host that cannot show remote apps', (tester) async {
      final r = await LauncherRig.create(
        session: SeamlessMac(appView: const MockAppViewOptions(supported: false)),
      );
      final result = r.launcher.open(_chrome);
      await settle(tester);
      // A connection that was just made is given a moment to say what it can.
      await tester.pump(kAppLinkSupportWait + const Duration(milliseconds: 100));
      await settle(tester);
      expect(await result, AppLinkResult.failed);
      expect(r.launcher.failure!.code, 'app_view_unsupported');
    });

    seamlessTest('a host that refuses to start the app says why', (tester) async {
      final session = SeamlessMac()..startError = const KdError('app_view_screen_recording_denied');
      final r = await LauncherRig.create(session: session);
      final result = r.launcher.open(_chrome);
      await settle(tester);
      expect(await result, AppLinkResult.failed);
      expect(r.launcher.failure!.code, 'app_view_screen_recording_denied');
      expect(r.shell.session.currentState.isClosed, isTrue);
    });

    seamlessTest('an app that shows no window in time', (tester) async {
      final r = await LauncherRig.create();
      final result = r.launcher.open(_chrome);
      await settle(tester);
      await tester.pump(kAppWindowsFirstWait + const Duration(seconds: 1));
      await settle(tester);
      expect(await result, AppLinkResult.failed);
      expect(r.launcher.failure!.code, 'app_view_no_window');
    });

    seamlessTest('the connection going away while the app opens', (tester) async {
      final r = await LauncherRig.create();
      final result = r.launcher.open(_chrome);
      await settle(tester);
      await r.shell.session.close();
      await settle(tester);
      expect(await result, AppLinkResult.failed);
      expect(r.launcher.failure, isNotNull);
    });

    seamlessTest('the failure can be put away, or tried again', (tester) async {
      var attempts = 0;
      final r = await LauncherRig.create(
        connect: (peerId, progress, presenter) {
          attempts++;
          return Future.error(const KdError(KdErrorCode.offline));
        },
      );
      expect(await r.launcher.open(_chrome), AppLinkResult.failed);
      var heard = 0;
      r.launcher.addListener(() => heard++);
      r.launcher.dismissFailure();
      expect(r.launcher.failure, isNull);
      expect(heard, 1);

      expect(await r.launcher.open(_chrome), AppLinkResult.failed);
      r.launcher.retryFailure();
      await settle(tester);
      expect(attempts, 3);
      expect(r.launcher.failure, isNotNull);
    });
  });

  group('when the person stops it', () {
    seamlessTest('at the card while it connects', (tester) async {
      var stopped = 0;
      final gate = Completer<RemoteSession?>();
      final r = await LauncherRig.create(
        connect: (peerId, progress, presenter) {
          progress.onCancel = () {
            stopped++;
            gate.complete(null);
          };
          return gate.future;
        },
      );
      final result = r.launcher.open(_chrome);
      await settle(tester);
      r.presenter.progresses.single.cancel();
      expect(await result, AppLinkResult.cancelled);
      expect(stopped, 1);
      expect(r.launcher.failure, isNull);
      expect(r.presenter.hidden, 1);
      expect(r.presenter.mainShown, 0);
    });

    seamlessTest('at the card once the app is starting: it is ended and the connection closed', (
      tester,
    ) async {
      final r = await LauncherRig.create();
      final result = r.launcher.open(_chrome);
      await settle(tester);
      r.presenter.progresses.single.cancel();
      await settle(tester);
      expect(await result, AppLinkResult.cancelled);
      expect(r.shell.session.ended, 1);
      expect(r.shell.session.currentState.isClosed, isTrue);
      expect(r.launcher.failure, isNull);
    });

    seamlessTest('a connection that the person gave up on (a question left unanswered)', (
      tester,
    ) async {
      final r = await LauncherRig.create(connect: (peerId, progress, presenter) async => null);
      expect(await r.launcher.open(_chrome), AppLinkResult.cancelled);
      expect(r.launcher.failure, isNull);
      expect(r.presenter.hidden, 1);
    });
  });

  group('the connection of the app', () {
    seamlessTest('a new link keeps both window streams after an earlier session closes', (
      tester,
    ) async {
      final old = SeamlessMac(sessionId: 'previous', appView: const MockAppViewOptions());
      addTearDown(old.close);
      final fresh = _LateDisplayInventory();
      var connects = 0;
      final r = await LauncherRig.create(
        session: fresh,
        connect: (peerId, progress, presenter) async => connects++ == 0 ? old : fresh,
      );
      expect(await r.launcher.open(_chrome), AppLinkResult.opened);
      old.simulateLinkReconnecting();
      await old.close();
      await settle(tester);

      expect(await r.launcher.open(_chrome), AppLinkResult.opened);
      await settle(tester);
      final app = r.shell.shell.entryFor('office-mac', 'com.google.Chrome')!.appView;
      final windows = app.windows!.windows;
      expect(windows, hasLength(2));
      expect(windows.map((w) => w.viewId), everyElement(isNotNull));
      expect(fresh.subscribedDisplayIds, unorderedEquals(windows.map((w) => w.info.streamId)));
      expect(fresh.changedWindowSubscriptions, isEmpty);
      expect(connects, 2);
    });

    seamlessTest('a link waits for the open app to recover before activating it', (tester) async {
      final old = SeamlessMac(appView: const MockAppViewOptions());
      final r = await LauncherRig.create(session: old);
      expect(await r.launcher.open(_chrome), AppLinkResult.opened);
      old.simulateLinkReconnecting();
      final calls = r.shell.host.calls.length;
      AppLinkResult? outcome;
      final result = r.launcher.open(_chrome).then((value) => outcome = value);
      await settle(tester);
      expect(outcome, isNull);
      expect(r.shell.host.calls.skip(calls), isNot(contains('focus:${r.shell.rig.view(1)}')));

      old.simulateLinkRecovered();
      expect(await result, AppLinkResult.activated);
      expect(r.connects, hasLength(1));
      expect(r.shell.host.calls.skip(calls), contains('focus:${r.shell.rig.view(1)}'));
    });

    seamlessTest('a link opens on a new connection after recovery expires', (tester) async {
      final old = SeamlessMac(sessionId: 'previous', appView: const MockAppViewOptions());
      addTearDown(old.close);
      final fresh = SeamlessMac(appView: const MockAppViewOptions());
      var connects = 0;
      final r = await LauncherRig.create(
        session: fresh,
        connect: (peerId, progress, presenter) async => connects++ == 0 ? old : fresh,
      );
      expect(await r.launcher.open(_chrome), AppLinkResult.opened);
      old.simulateLinkReconnecting();
      final result = r.launcher.open(_chrome);
      await settle(tester);
      expect(connects, 1);

      await old.close();
      expect(await result, AppLinkResult.opened);
      expect(connects, 2);
      expect(r.shell.shell.entryFor('office-mac', 'com.google.Chrome')!.appView.session, fresh);
    });

    seamlessTest('an app that was opened with its own connection closes it when it ends', (
      tester,
    ) async {
      final r = await LauncherRig.create();
      unawaited(r.launcher.open(_chrome));
      await settle(tester);
      await r.listWindows(tester);
      expect(r.shell.session.currentState.isClosed, isFalse);
      r.shell.session.simulateAppViewEnd(AppViewEndReason.appExited);
      await settle(tester);
      expect(r.shell.session.currentState.isClosed, isTrue);
    });

    for (final timesOut in [false, true]) {
      seamlessTest(
        timesOut
            ? 'closing the last app window still quits when session shutdown times out'
            : 'closing the last app window quits after the session closes normally',
        (tester) async {
          final session = _ClosingMac();
          final host = _HiddenMainWindowHost(session);
          var shutdowns = 0;
          final r = await LauncherRig.create(
            session: session,
            windowHost: host,
            stopSessions: () {
              shutdowns++;
              return session.close();
            },
          );
          try {
            final launch = r.launcher.open(_chrome);
            await settle(tester);
            await r.listWindows(tester);
            expect(await launch, AppLinkResult.opened);
            expect(r.shell.workspace.mainWindow.tabs.single.isHome, isTrue);

            final windows = r.shell.rig.windows;
            await windows.closeLocal(windows.windows.single);
            await tester.pump(kAppWindowsEmptyEnd);
            await tester.pump();
            expect(session.ended, 1);
            expect(host.emptyQuitChecks, 1);
            expect(shutdowns, 1);
            expect(host.stateAtQuit, isNull);

            host.emit(const QuitRequested());
            await tester.pump();
            expect(shutdowns, 1);

            if (timesOut) {
              const step = Duration(milliseconds: 1);
              await tester.pump(Workspace.quitSessionTimeout - step);
              expect(host.stateAtQuit, isNull);
              await tester.pump(step);
              expect(host.stateAtQuit?.isClosed, isFalse);
            } else {
              session.closeGate.complete();
              await tester.pump();
              expect(host.stateAtQuit?.isClosed, isTrue);
              expect(host.stateAtQuit?.closeReason, 'local');
            }
            expect(host.calls.where((call) => call == 'quit'), hasLength(1));
          } finally {
            if (!session.closeGate.isCompleted) {
              session.closeGate.complete();
              await session.close();
            }
          }
        },
      );
    }

    seamlessTest('one that has its own tab since stays up when the app ends', (tester) async {
      final r = await LauncherRig.create();
      unawaited(r.launcher.open(_chrome));
      await settle(tester);
      await r.listWindows(tester);
      r.shell.workspace.showSessionTab(r.shell.session);
      r.shell.session.simulateAppViewEnd(AppViewEndReason.appExited);
      await settle(tester);
      expect(r.shell.session.currentState.isClosed, isFalse);
    });

    seamlessTest('a connection that is up and has no app is the one the app opens in', (
      tester,
    ) async {
      final r = await LauncherRig.create();
      r.shell.workspace.openSession(r.shell.session);
      final result = r.launcher.open(_chrome);
      await settle(tester);
      await r.listWindows(tester);
      expect(await result, AppLinkResult.opened);
      expect(r.connects, isEmpty);
      // It was the person's: it stays when the app goes.
      r.shell.session.simulateAppViewEnd(AppViewEndReason.hostEnded);
      await settle(tester);
      expect(r.shell.session.currentState.isClosed, isFalse);
    });

    seamlessTest('the app of another link opens in a connection of its own', (tester) async {
      final r = await LauncherRig.create();
      unawaited(r.launcher.open(_chrome));
      await settle(tester);
      await r.listWindows(tester);
      unawaited(r.launcher.open(buildAppLink('office-mac', 'com.apple.Notes')));
      await settle(tester);
      // The first one has the app screen; the second asks for another connection.
      expect(r.connects, hasLength(2));
    });
  });

  group('the questions of the connection', () {
    seamlessTest('cancelling a cold app launch leaves an installer offer open', (tester) async {
      final offers = FakeInstallerOffers();
      addTearDown(offers.dispose);
      final connection = Completer<RemoteSession?>();
      final r = await LauncherRig.create(
        client: MockKubeDeskClient(options: const MockOptions.test(), maintenance: offers),
        connect: (_, _, _) => connection.future,
      );
      final launch = r.launcher.open(_chrome, quitOnCancel: true);
      await settle(tester);
      expect(r.presenter.shown, 1);
      const offer = InstallerOffer(
        kind: InstallerOfferKind.newer,
        version: '0.1.5',
        installedVersion: '0.1.4',
        fileName: 'setup.exe',
      );
      offers.open(offer);
      connection.complete(null);
      expect(await launch, AppLinkResult.cancelled);
      expect(r.shell.host.calls, isNot(contains('quit')));
      expect(offers.currentInstallerOffer, same(offer));
    });

    testWidgets('are asked in the main window, and the card steps aside while they are', (
      tester,
    ) async {
      final client = MockKubeDeskClient(options: const MockOptions.test());
      KubeDeskClient.instance = client;
      final host = FakeWindowHost(firstViewId: 40);
      final workspace = Workspace(host: host);
      await workspace.init();
      addTearDown(workspace.dispose);
      final presenter = FakePresenter();
      final launcher = AppLinkLauncher(
        shell: liteShell(workspace),
        workspace: workspace,
        client: client,
        presenter: presenter,
        l10n: english,
      );
      addTearDown(launcher.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: KdTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: AppLinkBanner(launcher: launcher, isMain: true)),
        ),
      );
      // A computer that asks for a password: the first try fails with that.
      final result = launcher.open(buildAppLink('pw-mac', 'com.google.Chrome'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 300));
      expect(presenter.hidden, 1);
      expect(presenter.mainShown, 1);
      // Closing the only visible window of a cold launch requests process exit.
      expect(presenter.windowCalls, ['showMain', 'hide']);
      // The password dialog of the main window, not a second try of the connection first.
      expect(find.text('Password required'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(await result, AppLinkResult.cancelled);
      expect(launcher.failure, isNull);
      expect(workspace.mainWindow.tabs.map((t) => t.kind), [TabKind.home]);
    });

    for (final cancel in [true, false]) {
      seamlessTest('a cold password prompt ${cancel ? 'can quit' : 'can open the app'}', (
        tester,
      ) async {
        final client = MockKubeDeskClient(
          options: const MockOptions.test(remoteVirtualDisplays: true),
        );
        KubeDeskClient.instance = client;
        final host = FakeWindowHost(firstViewId: 40);
        final registry = RemoteAppViewRegistry()..windows = RemoteAppWindows(host);
        final before = RemoteAppViewRegistry.instance;
        RemoteAppViewRegistry.instance = registry;
        addTearDown(() => RemoteAppViewRegistry.instance = before);
        final workspace = Workspace(host: host);
        await workspace.init();
        addTearDown(workspace.dispose);
        final link = buildAppLink('pw-mac', 'com.apple.Notes');
        final desktop = FakeDesktopIntegration(initialLink: link.toString());
        addTearDown(desktop.dispose);
        final launcher = AppLinkLauncher(
          shell: liteShell(workspace),
          workspace: workspace,
          client: client,
          l10n: english,
        );
        addTearDown(launcher.dispose);
        launcher.listen(desktop.openLinks, quitOnInitialCancellation: true);
        await tester.pumpWidget(
          MaterialApp(
            theme: KdTheme.light(),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(body: AppLinkBanner(launcher: launcher, isMain: true)),
          ),
        );
        await settle(tester, by: const Duration(milliseconds: 100));
        expect(find.text('Password required'), findsOneWidget);
        expect(
          host.calls,
          containsAllInOrder(['focus:${workspace.mainWindow.viewId}', 'close:40']),
        );
        expect(host.calls, isNot(contains('quit')));
        final result = launcher.open(link);

        if (cancel) {
          await tester.tap(find.text('Cancel'));
        } else {
          await tester.enterText(find.byType(TextField), 'demo123');
          await tester.pump();
          await tester.tap(find.text('Connect'));
        }
        await settle(tester, by: const Duration(milliseconds: 300));

        expect(launcher.failure, isNull);
        if (cancel) {
          expect(await result, AppLinkResult.cancelled);
          expect(host.calls, contains('quit'));
          expect(host.remoteAppSpecs, isEmpty);
        } else {
          expect(await result, AppLinkResult.opened);
          expect(host.calls, isNot(contains('quit')));
          expect(host.remoteAppSpecs, hasLength(1));
        }
      });
    }
  });

  testWidgets('a password given in the main window carries the opening on, with no tab', (
    tester,
  ) async {
    final client = MockKubeDeskClient(
      options: const MockOptions.test(
        remoteVirtualDisplays: true,
        appView: MockAppViewOptions(initialWindows: []),
      ),
    );
    KubeDeskClient.instance = client;
    final host = FakeWindowHost(firstViewId: 40);
    final registry = RemoteAppViewRegistry()..windows = RemoteAppWindows(host);
    final before = RemoteAppViewRegistry.instance;
    RemoteAppViewRegistry.instance = registry;
    addTearDown(() => RemoteAppViewRegistry.instance = before);
    final workspace = Workspace(host: host);
    await workspace.init();
    addTearDown(workspace.dispose);
    final presenter = FakePresenter();
    final launcher = AppLinkLauncher(
      shell: liteShell(workspace),
      workspace: workspace,
      client: client,
      presenter: presenter,
      l10n: english,
    );
    addTearDown(launcher.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: KdTheme.light(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: AppLinkBanner(launcher: launcher, isMain: true)),
      ),
    );
    final result = launcher.open(buildAppLink('pw-mac', 'com.apple.Notes'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.enterText(find.byType(TextField), 'demo123');
    await tester.pump();
    await tester.tap(find.text('Connect'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // The card is up again for the rest of the opening, and the connection is the app's.
    expect(presenter.shown, 2);
    expect(presenter.hidden, greaterThanOrEqualTo(1));
    expect(workspace.mainWindow.tabs.map((t) => t.kind), [TabKind.home]);
    // The host lists no window, so the opening waits for one; the person gives up.
    presenter.progresses.first.cancel();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(launcher.failure, isNull);
    expect(await result, AppLinkResult.cancelled);
  });

  testWidgets('the main window says why an app did not open, and offers a retry', (tester) async {
    final host = FakeWindowHost(firstViewId: 40);
    final workspace = Workspace(host: host);
    await workspace.init();
    addTearDown(workspace.dispose);
    final launcher = AppLinkLauncher(
      shell: liteShell(workspace),
      workspace: workspace,
      client: MockKubeDeskClient(options: const MockOptions.test()),
      presenter: FakePresenter(),
      l10n: english,
      connect: (peerId, progress, presenter) =>
          Future.error(const KdError(KdErrorCode.offline, 'device is offline')),
    );
    addTearDown(launcher.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: KdTheme.light(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: AppLinkBanner(launcher: launcher, isMain: true)),
      ),
    );
    expect(find.byKey(const ValueKey('app-link-failed')), findsNothing);
    await tester.runAsync(() => launcher.open(_chrome));
    await tester.pump();
    expect(find.byKey(const ValueKey('app-link-failed')), findsOneWidget);
    expect(find.textContaining('Device is offline'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('app-link-dismiss')));
    await tester.pump();
    expect(find.byKey(const ValueKey('app-link-failed')), findsNothing);
  });

  testWidgets('only the main window has the banner', (tester) async {
    final host = FakeWindowHost(firstViewId: 40);
    final workspace = Workspace(host: host);
    await workspace.init();
    addTearDown(workspace.dispose);
    final launcher = AppLinkLauncher(
      shell: liteShell(workspace),
      workspace: workspace,
      client: MockKubeDeskClient(options: const MockOptions.test()),
      presenter: FakePresenter(),
      l10n: english,
      connect: (peerId, progress, presenter) => Future.error(const KdError(KdErrorCode.offline)),
    );
    addTearDown(launcher.dispose);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: AppLinkBanner(launcher: launcher, isMain: false)),
      ),
    );
    await tester.runAsync(() => launcher.open(_chrome));
    await tester.pump();
    expect(find.byKey(const ValueKey('app-link-failed')), findsNothing);
    expect(launcher.mainContext, isNull);
  });

  group('an app with several windows', () {
    const catalog = AppViewWindowCatalog(
      canOpenNewWindow: true,
      windows: [
        AppViewWindowChoice(windowId: 71, title: 'Meeting notes', frontmost: true),
        AppViewWindowChoice(windowId: 72, title: 'Shopping list'),
      ],
    );
    const open = ValueKey('window-picker-open');

    /// The main window of the program, which the launcher asks its questions in.
    Future<void> mainWindow(WidgetTester tester, LauncherRig r) => tester.pumpWidget(
      SessionHarness(
        child: Builder(
          builder: (context) {
            r.launcher.mainContext = () => context;
            return const SizedBox.expand();
          },
        ),
      ),
    );

    seamlessTest('asks which to open in the main window, and the card stands aside meanwhile', (
      tester,
    ) async {
      final session = LateMac(pictures: true, catalog: catalog);
      final r = await LauncherRig.create(session: session);
      await mainWindow(tester, r);
      AppLinkResult? result;
      unawaited(r.launcher.open(_chrome).then((value) => result = value));
      await settle(tester);
      await tester.pumpAndSettle();
      expect(find.byKey(open), findsOneWidget);
      expect(find.text('Choose windows to open'), findsOneWidget);
      expect(r.presenter.mainShown, 1, reason: 'the main window comes up for the question');
      expect(r.presenter.hidden, 1);
      expect(r.presenter.shown, 1, reason: 'the card does not come back before it is answered');
      expect(result, isNull);

      // The window in front is chosen; one more is added, and the app opens with both.
      await tester.tap(find.byKey(const ValueKey('window-picker-row-72')));
      await tester.tap(find.byKey(open));
      await tester.pumpAndSettle();
      expect(r.presenter.shown, 2, reason: 'the card is back while the app opens');
      await r.listWindows(tester);
      expect(result, AppLinkResult.opened);
      expect(session.selections.single.windowIds, [71, 72]);
      expect(r.launcher.failure, isNull);
    });

    seamlessTest('giving up at the question opens nothing, and is not a failure', (tester) async {
      final session = LateMac(pictures: true, catalog: catalog);
      final r = await LauncherRig.create(session: session);
      await mainWindow(tester, r);
      AppLinkResult? result;
      unawaited(r.launcher.open(_chrome).then((value) => result = value));
      await settle(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('window-picker-cancel')));
      await tester.pumpAndSettle();
      await settle(tester);
      expect(result, AppLinkResult.cancelled);
      expect(r.launcher.failure, isNull);
      expect(session.selections, isEmpty);
      expect(session.started, isEmpty);
      expect(r.presenter.shown, 1);
      expect(session.currentState.isClosed, isTrue, reason: 'the connection this made is put away');
    });

    seamlessTest('opens the window in front where there is no main window to ask in', (
      tester,
    ) async {
      final session = LateMac(pictures: true, catalog: catalog);
      final r = await LauncherRig.create(session: session);
      AppLinkResult? result;
      unawaited(r.launcher.open(_chrome).then((value) => result = value));
      await settle(tester);
      await r.listWindows(tester);
      expect(result, AppLinkResult.opened);
      expect(find.byKey(open), findsNothing);
      expect(session.selections.single.windowIds, [71]);
    });

    seamlessTest('does not ask for an app with one window', (tester) async {
      final session = LateMac(
        pictures: true,
        catalog: const AppViewWindowCatalog(
          canOpenNewWindow: true,
          windows: [AppViewWindowChoice(windowId: 71, title: 'Only', frontmost: true)],
        ),
      );
      final r = await LauncherRig.create(session: session);
      await mainWindow(tester, r);
      AppLinkResult? result;
      unawaited(r.launcher.open(_chrome).then((value) => result = value));
      await settle(tester);
      await r.listWindows(tester);
      expect(find.byKey(open), findsNothing);
      expect(result, AppLinkResult.opened);
      expect(r.presenter.mainShown, 0);
    });
  });
}
