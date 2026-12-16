import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/app_view_picker.dart';
import 'package:kubedesk_desktop/features/session/app_view_toolbar.dart' show kAppViewIntroTime;
import 'package:kubedesk_desktop/features/session/app_windows/app_window_choice.dart';
import 'package:kubedesk_desktop/features/session/remote_video_view.dart';
import 'package:kubedesk_desktop/features/session/session_app_view.dart';
import 'package:kubedesk_desktop/features/session/session_displays.dart';
import 'package:kubedesk_desktop/features/session/session_match_window.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_status.dart' show SessionStatChip;
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/shell/app_view_memory.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '_harness.dart';

/// A mock Mac that records what the controller asked for.
class _AppMac extends MockRemoteSession {
  _AppMac({
    super.options = const MockOptions.test(remoteVirtualDisplays: true),
    super.peerId = 'office-mac',
  }) : super(
         sessionId: 'app-1',
         peerName: 'Office Mac',
         peerPlatform: DevicePlatform.macos,
       );

  final started = <(int, MatchWindowSize)>[];
  final startedSeamless = <bool>[];
  final tookOver = <(int, MatchWindowSize)>[];
  final resized = <MatchWindowSize>[];
  final focus = <int?>[];
  final mapping = <bool>[];
  int ended = 0;
  KdError? listError;
  KdError? startError;

  @override
  Future<List<WorkspaceApp>> listAppViewApps() {
    final error = listError;
    if (error != null) return Future.error(error);
    return super.listAppViewApps();
  }

  @override
  Future<AppViewDisplay> startAppView(int appId, MatchWindowSize size, {bool seamless = false}) {
    started.add((appId, size));
    startedSeamless.add(seamless);
    final error = startError;
    if (error != null) return Future.error(error);
    return super.startAppView(appId, size, seamless: seamless);
  }

  @override
  Future<AppViewDisplay> takeOverAppView(
    int appId,
    MatchWindowSize size, {
    bool seamless = false,
  }) {
    tookOver.add((appId, size));
    return super.takeOverAppView(appId, size, seamless: seamless);
  }

  @override
  Future<AppViewDisplay> resizeAppView(MatchWindowSize size, {int? appViewId}) {
    resized.add(size);
    return super.resizeAppView(size, appViewId: appViewId);
  }

  @override
  Future<void> endAppView({int? appViewId}) {
    ended++;
    return super.endAppView(appViewId: appViewId);
  }

  @override
  Future<void> focusAppViewDisplay(int? displayId) {
    focus.add(displayId);
    return super.focusAppViewDisplay(displayId);
  }

  @override
  Future<AppViewKeyMapping?> setAppViewKeyMapping(bool enabled, {int? appViewId}) {
    mapping.add(enabled);
    return super.setAppViewKeyMapping(enabled, appViewId: appViewId);
  }
}

class _ChoiceMac extends _AppMac {
  bool supportsChoice = true;
  int catalogReads = 0;
  AppViewWindowCatalog catalog = const AppViewWindowCatalog(
    canOpenNewWindow: true,
    windows: [
      AppViewWindowChoice(windowId: 41, title: 'Front', frontmost: true),
      AppViewWindowChoice(windowId: 42, title: 'Second'),
    ],
  );
  final selections = <AppViewWindowSelection>[];
  final additions = <(int, AppViewWindowSelection)>[];

  @override
  AppViewState get appViewState {
    final state = super.appViewState;
    return AppViewState(
      supported: state.supported,
      available: state.available,
      display: state.display,
      windowChoiceSupported: supportsChoice,
      windowCatalogs: {if (state.display case final display?) display.appViewId: catalog},
    );
  }

  @override
  Future<AppViewWindowCatalog> listAppViewChoices(int appId) async {
    catalogReads++;
    return catalog;
  }

  @override
  Future<AppViewDisplay> startAppViewSelected(
    int appId,
    MatchWindowSize size,
    AppViewWindowSelection selection, {
    bool seamless = false,
    bool takeOver = false,
  }) {
    selections.add(selection);
    return startAppView(appId, size, seamless: seamless);
  }

  @override
  Future<void> openAppViewWindows(int appViewId, AppViewWindowSelection selection) async {
    additions.add((appViewId, selection));
  }
}

/// A mock Mac whose answer to a new size waits for the test, once [resizeGate] is set.
class _GatedMac extends _AppMac {
  Completer<void>? resizeGate;

  @override
  Future<AppViewDisplay> resizeAppView(MatchWindowSize size, {int? appViewId}) async {
    await resizeGate?.future;
    return super.resizeAppView(size, appViewId: appViewId);
  }
}

/// A mock Mac whose answer to the start of matching the window waits for the test.
class _SlowStartMac extends _AppMac {
  final gate = Completer<void>();

  @override
  Future<MatchedDisplay> startMatchWindow(MatchWindowSize size) async {
    await gate.future;
    return super.startMatchWindow(size);
  }
}

String _title(String name) => '$name (remote app)';

/// A test of a widget, which lets the timers of the remote app run out at its end:
/// the app belongs to the session and goes on after the widgets that showed it.
void appTest(String description, Future<void> Function(WidgetTester tester) body) {
  testWidgets(description, (tester) async {
    await body(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 30));
  });
}

const _browser = WorkspaceApp(
  id: 2,
  name: 'Google Chrome',
  running: true,
  launchable: true,
  identifier: 'com.google.Chrome',
);

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

/// The tab of the session, with its toolbar kept out.
Future<(_AppMac, FakeWindowControls)> _pumpMain(
  WidgetTester tester, {
  _AppMac? session,
  Size size = const Size(1000, 600),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  final s = session ?? _AppMac();
  addTearDown(s.close);
  final controls = FakeWindowControls();
  tester.view.display.size = const Size(1920, 1080);
  await pumpSession(
    tester,
    SessionPage(session: s),
    controls: controls,
    size: size,
    brightness: brightness,
    locale: locale,
  );
  SessionViewState.of(s).toolbarPinned = true;
  await _settle(tester);
  return (s, controls);
}

/// The window of the remote app of [s], as it opens after the user chose [app].
Future<SessionAppView> _openWindow(
  WidgetTester tester,
  _AppMac s,
  FakeWindowControls controls, {
  WorkspaceApp app = _browser,
  Size size = const Size(1000, 600),
  double ratio = 1,
  bool takeOver = false,
  Size screen = const Size(1920, 1080),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  Future<RemoteAppOpenChoice?> Function(RemoteAppOpenPlan)? chooseWindows,
}) async {
  final appView = SessionAppView.of(s)!;
  await pumpSession(
    tester,
    SessionPage(session: s, appView: true),
    controls: controls,
    tab: TabState(id: Workspace.appViewTabId(s), kind: TabKind.display, session: s, appView: true),
    size: size,
    brightness: brightness,
    locale: locale,
  );
  tester.view.display.size = screen;
  tester.view.devicePixelRatio = ratio;
  SessionViewState.of(s).toolbarPinned = true;
  // The window has the shape it has before the other computer is asked.
  await _settle(tester);
  unawaited(
    appView.open(
      app,
      controls: controls,
      title: _title,
      takeOver: takeOver,
      chooseWindows: chooseWindows,
    ),
  );
  await _settle(tester);
  await tester.pump(const Duration(milliseconds: 50));
  await _settle(tester);
  return appView;
}

const _size = MatchWindowSize(
  width: 1000,
  height: 600,
  hiDpi: false,
  maxWidth: 1920,
  maxHeight: 1080,
);

/// The tab of the session and the window of its remote app side by side, each in a
/// window of its own as far as the keyboard goes.
Future<void> _pumpBoth(
  WidgetTester tester,
  _AppMac s,
  FakeWindowControls tab,
  FakeWindowControls window,
) async {
  tester.view.display.size = const Size(1920, 1080);
  await pumpSession(
    tester,
    Row(
      children: [
        Expanded(
          child: WindowScope(
            controls: tab,
            child: SessionPage(session: s),
          ),
        ),
        Expanded(
          child: WindowScope(
            controls: window,
            child: SessionPage(session: s, appView: true),
          ),
        ),
      ],
    ),
    size: const Size(2000, 600),
  );
  await _settle(tester);
}

/// The tab and the window of the remote app side by side, the app opened from the
/// tab: the way the user has them.
Future<(SessionAppView, FakeWindowControls, FakeWindowControls)> _openBoth(
  WidgetTester tester,
  _AppMac s,
) async {
  final tab = FakeWindowControls();
  final window = FakeWindowControls()..focusedValue.value = false;
  await _pumpBoth(tester, s, tab, window);
  SessionViewState.of(s).toolbarPinned = true;
  final appView = SessionAppView.of(s)!;
  unawaited(appView.open(_browser, controls: tab, title: _title));
  await _settle(tester);
  await tester.pump(const Duration(milliseconds: 50));
  await _settle(tester);
  return (appView, tab, window);
}

/// The pointer rests in the middle of the top edge of the window: the toolbar of
/// the remote app comes out, and stays out while the pointer is there.
Future<TestGesture> _revealToolbar(WidgetTester tester) async {
  final zone = tester.getCenter(find.byKey(const ValueKey('app-view-reveal-zone')));
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: const Offset(400, 300));
  addTearDown(mouse.removePointer);
  await mouse.moveTo(zone);
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
  return mouse;
}

/// A reminder has come in and settled (it slides in first).
Future<void> _settleNotice(WidgetTester tester) async {
  await _settle(tester);
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _openDisplayMenu(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(SessionToolbar),
      matching: find.byIcon(Icons.desktop_windows_outlined),
    ),
  );
  await tester.pumpAndSettle();
}

const _entry = ValueKey('app-view-entry');

String _subtitle(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('app-view-subtitle'))).data!;

bool _enabled(WidgetTester tester, Finder finder) =>
    tester.widget<MenuItemButton>(finder).onPressed != null;

void main() {
  tearDown(() => AppViewMemory.instance = null);

  group('the decision to choose a window', () {
    appTest('multiple windows offer a choice and cancellation starts nothing', (tester) async {
      final s = _ChoiceMac();
      final (_, controls) = await _pumpMain(tester, session: s);
      final app = SessionAppView.of(s)!;
      RemoteAppOpenPlan? offered;
      await app.open(
        _browser,
        controls: controls,
        title: _title,
        chooseWindows: (plan) async {
          offered = plan;
          return null;
        },
      );
      expect(offered?.windows.map((window) => window.windowId), [41, 42]);
      expect(offered?.windows.first.frontmost, isTrue);
      expect(offered?.canOpenNewWindow, isTrue);
      expect(controls.appViewWindows, isEmpty);
      expect(s.started, isEmpty);
    });

    appTest('starts the selected window and addresses additions to the active view', (
      tester,
    ) async {
      final s = _ChoiceMac();
      final memory = AppViewMemory.instance = AppViewMemory();
      final (_, controls) = await _pumpMain(tester, session: s);
      final app = await _openWindow(
        tester,
        s,
        controls,
        chooseWindows: (_) async => const RemoteAppOpenChoice.windows([42], remember: true),
      );
      expect(s.selections.single.windowIds, [42]);
      expect(memory.openChoice(s.peerId, _browser.identifier!), RememberedAppOpen.frontmost);
      s.catalog = const AppViewWindowCatalog(
        canOpenNewWindow: true,
        windows: [AppViewWindowChoice(windowId: 41, title: 'Renamed')],
      );
      expect(app.otherWindows.single.title, 'Renamed');
      expect(app.canOpenNewWindow, isTrue);
      await app.openWindow(41);
      await app.openNewWindow();
      expect(s.additions.map((request) => request.$1), [
        app.display!.appViewId,
        app.display!.appViewId,
      ]);
      expect(s.additions.first.$2.windowIds, [41]);
      expect(s.additions.last.$2.newWindow, isTrue);
    });

    for (final mode in ['single', 'remembered', 'old host']) {
      appTest('$mode starts directly', (tester) async {
        final s = _ChoiceMac();
        if (mode == 'single') {
          s.catalog = const AppViewWindowCatalog(
            canOpenNewWindow: true,
            windows: [AppViewWindowChoice(windowId: 41, title: 'Only window', frontmost: true)],
          );
        }
        if (mode == 'old host') s.supportsChoice = false;
        if (mode == 'remembered') {
          AppViewMemory.instance = AppViewMemory()
            ..rememberOpenChoice(s.peerId, _browser.identifier!, RememberedAppOpen.newWindow);
        }
        final (_, controls) = await _pumpMain(tester, session: s);
        await _openWindow(
          tester,
          s,
          controls,
          chooseWindows: (_) async {
            fail('a window picker was requested');
          },
        );
        expect(s.started, hasLength(1));
        expect(s.catalogReads, mode == 'old host' ? 0 : 1);
        if (mode == 'remembered') {
          expect(s.selections.single.newWindow, isTrue);
        } else {
          expect(s.selections, isEmpty);
        }
      });
    }
  });

  group('asking which windows to open, from the display menu', () {
    const pickerOpen = ValueKey('window-picker-open');

    Future<void> chooseChrome(WidgetTester tester) async {
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(_entry));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('app-picker-row-2')));
      await tester.pumpAndSettle();
    }

    appTest('an app with several windows asks, with the window in front chosen', (tester) async {
      final s = _ChoiceMac();
      final (_, controls) = await _pumpMain(tester, session: s);
      await chooseChrome(tester);
      expect(find.text('Choose windows to open'), findsOneWidget);
      expect(find.byKey(pickerOpen), findsOneWidget);
      expect(controls.appViewWindows, isEmpty, reason: 'nothing opens before it is answered');
      Checkbox box(String row) => tester.widget<Checkbox>(
        find.descendant(of: find.byKey(ValueKey(row)), matching: find.byType(Checkbox)),
      );
      expect(box('window-picker-new').value, isFalse);
      expect(box('window-picker-row-41').value, isTrue);
      expect(box('window-picker-row-42').value, isFalse);

      await tester.tap(find.byKey(const ValueKey('window-picker-row-42')));
      await tester.tap(find.byKey(pickerOpen));
      await tester.pumpAndSettle();
      expect(controls.appViewWindows.single.$2, 'Google Chrome · Remote');
      await _openWindow(tester, s, controls);
      expect(s.selections.single.windowIds, [41, 42]);
      expect(s.selections.single.newWindow, isFalse);
    });

    appTest('a new window can be asked for instead, and the choice is remembered if asked', (
      tester,
    ) async {
      final s = _ChoiceMac();
      final memory = AppViewMemory.instance = AppViewMemory();
      final (_, controls) = await _pumpMain(tester, session: s);
      await chooseChrome(tester);
      await tester.tap(find.byKey(const ValueKey('window-picker-new')));
      await tester.tap(find.byKey(const ValueKey('window-picker-remember')));
      await tester.tap(find.byKey(pickerOpen));
      await tester.pumpAndSettle();
      await _openWindow(tester, s, controls);
      expect(s.selections.single.newWindow, isTrue);
      expect(memory.openChoice(s.peerId, _browser.identifier!), RememberedAppOpen.newWindow);
    });

    appTest('what was remembered is not asked again', (tester) async {
      final s = _ChoiceMac();
      AppViewMemory.instance = AppViewMemory()
        ..rememberOpenChoice(s.peerId, _browser.identifier!, RememberedAppOpen.frontmost);
      final (_, controls) = await _pumpMain(tester, session: s);
      await chooseChrome(tester);
      expect(find.byKey(pickerOpen), findsNothing);
      expect(controls.appViewWindows.single.$2, 'Google Chrome · Remote');
    });

    appTest('giving up at the question opens nothing', (tester) async {
      final s = _ChoiceMac();
      final (_, controls) = await _pumpMain(tester, session: s);
      await chooseChrome(tester);
      await tester.tap(find.byKey(const ValueKey('window-picker-cancel')));
      await tester.pumpAndSettle();
      expect(find.byKey(pickerOpen), findsNothing);
      expect(controls.appViewWindows, isEmpty);
      expect(s.selections, isEmpty);
      expect(s.started, isEmpty);
    });

    appTest('an app with one window is not asked about', (tester) async {
      final s = _ChoiceMac()
        ..catalog = const AppViewWindowCatalog(
          canOpenNewWindow: true,
          windows: [AppViewWindowChoice(windowId: 41, title: 'Only window', frontmost: true)],
        );
      final (_, controls) = await _pumpMain(tester, session: s);
      await chooseChrome(tester);
      expect(find.byKey(pickerOpen), findsNothing);
      expect(controls.appViewWindows.single.$2, 'Google Chrome · Remote');
    });
  });

  group('the entry in the display menu', () {
    appTest('is there next to matching the window, and says what it does', (tester) async {
      await _pumpMain(tester);
      await _openDisplayMenu(tester);
      expect(find.byKey(const ValueKey('match-window-switch')), findsOneWidget);
      expect(find.text('Remote app…'), findsOneWidget);
      expect(
        _subtitle(tester),
        'Use one app of the other computer in a window of its own, like a local app',
      );
      expect(_enabled(tester, find.byKey(_entry)), isTrue);
    });

    appTest('waits while the screen that matches the window is made, with the reason', (
      tester,
    ) async {
      final s = _SlowStartMac();
      await _pumpMain(tester, session: s);
      // The other computer has not answered yet, so the matching is still at it.
      unawaited(SessionMatchWindow.of(s)!.setOn(true));
      await _settle(tester);
      expect(SessionMatchWindow.of(s)!.blocksInput, isTrue);
      await tester.tap(
        find.descendant(
          of: find.byType(SessionToolbar),
          matching: find.byIcon(Icons.desktop_windows_outlined),
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(_enabled(tester, find.byKey(_entry)), isFalse);
      expect(_subtitle(tester), 'Window matching is switching. Try again once it is done.');
      await tester.tap(find.byKey(_entry), warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Choose an app'), findsNothing);
      expect(s.started, isEmpty);
      s.gate.complete();
      await tester.pump(const Duration(seconds: 35));
    });

    appTest('is not there when the other computer cannot do it', (tester) async {
      await _pumpMain(
        tester,
        session: _AppMac(
          options: const MockOptions.test(
            remoteVirtualDisplays: true,
            appView: MockAppViewOptions(supported: false),
          ),
        ),
      );
      await _openDisplayMenu(tester);
      expect(find.byKey(_entry), findsNothing);
      expect(find.byKey(const ValueKey('match-window-switch')), findsOneWidget);
    });

    testWidgets(
      'is hidden on Linux even when the Mac offers it',
      (tester) async {
        final (session, _) = await _pumpMain(tester);
        expect(session.appViewState.supported, isTrue);
        await _openDisplayMenu(tester);
        expect(find.byKey(_entry), findsNothing);
        expect(find.byKey(const ValueKey('match-window-switch')), findsOneWidget);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    appTest('is greyed out where the other computer has not allowed it, with the reason', (
      tester,
    ) async {
      final (s, _) = await _pumpMain(tester, session: _AppMac(options: const MockOptions.test()));
      await _openDisplayMenu(tester);
      expect(_enabled(tester, find.byKey(_entry)), isFalse);
      expect(
        _subtitle(tester),
        'Unavailable: the other computer has not allowed virtual displays (turn on “Allow '
        'controllers to use virtual displays” in its Settings › Host security)',
      );
      await tester.tap(find.byKey(_entry), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.text('Choose an app'), findsNothing);
      expect(s.started, isEmpty);
    });

    for (final (permissions, text) in [
      ({SessionPermission.view}, 'this connection may not control the other computer'),
      ({SessionPermission.input}, "this connection may not view the other computer's screen"),
    ]) {
      appTest('says why when a permission is missing: $text', (tester) async {
        final (s, _) = await _pumpMain(tester);
        s.simulatePermissions(permissions);
        await _settle(tester);
        await _openDisplayMenu(tester);
        expect(_enabled(tester, find.byKey(_entry)), isFalse);
        expect(_subtitle(tester), 'Unavailable: $text');
      });
    }

    for (final (code, text) in [
      (
        'app_view_screen_recording_denied',
        'the other computer has not given KubeDesk the Screen Recording permission '
            '(System Settings › Privacy & Security)',
      ),
      (
        'app_view_accessibility_denied',
        'the other computer has not given KubeDesk the Accessibility permission, so it cannot '
            "move the app's windows",
      ),
    ]) {
      appTest('says why when a system permission is missing: $code', (tester) async {
        await _pumpMain(
          tester,
          session: _AppMac(
            options: MockOptions.test(
              remoteVirtualDisplays: true,
              appView: MockAppViewOptions(failureCode: code),
            ),
          ),
        );
        await _openDisplayMenu(tester);
        expect(_enabled(tester, find.byKey(_entry)), isFalse);
        expect(_subtitle(tester), 'Unavailable: $text');
      });
    }

    appTest('is greyed out for a host that sends one display at a time', (tester) async {
      await _pumpMain(
        tester,
        session: _AppMac(
          options: const MockOptions.test(remoteVirtualDisplays: true, multiDisplay: false),
        ),
      );
      await _openDisplayMenu(tester);
      expect(_enabled(tester, find.byKey(_entry)), isFalse);
      expect(find.textContaining('one screen at a time'), findsOneWidget);
    });

    appTest('reads in Chinese, and in the dark', (tester) async {
      await _pumpMain(
        tester,
        session: _AppMac(options: const MockOptions.test()),
        brightness: Brightness.dark,
        locale: const Locale('zh'),
      );
      await _openDisplayMenu(tester);
      expect(find.text('远程应用…'), findsOneWidget);
      expect(
        find.textContaining('请在对方的「设置 › 被控端安全」里打开「允许控制端使用虚拟显示器」'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('the list of apps', () {
    test('shows the running ones first, each group by name, and searches name and identifier', () {
      const apps = [
        WorkspaceApp(id: 1, name: 'Notes', running: false, launchable: true),
        WorkspaceApp(id: 2, name: 'safari', running: true, launchable: true),
        WorkspaceApp(
          id: 3,
          name: 'Browser',
          running: true,
          launchable: true,
          identifier: 'org.example.web',
        ),
        WorkspaceApp(id: 4, name: 'Calculator', running: false, launchable: true),
      ];
      expect(sortedApps(apps).map((a) => a.name), ['Browser', 'safari', 'Calculator', 'Notes']);
      expect(sortedApps(apps, query: ' NO ').map((a) => a.name), ['Notes']);
      expect(sortedApps(apps, query: 'example').map((a) => a.name), ['Browser']);
      expect(sortedApps(apps, query: 'zzz'), isEmpty);
    });

    appTest('is read from the other computer, running apps first, and can be searched', (
      tester,
    ) async {
      final (s, _) = await _pumpMain(tester);
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(_entry));
      await tester.pumpAndSettle();
      expect(find.text('Choose an app'), findsOneWidget);
      expect(find.text('Running'), findsOneWidget);
      expect(find.text('Other apps'), findsOneWidget);
      final order = [
        for (final name in ['Google Chrome', 'Safari', 'Notes', 'Terminal'])
          tester.getTopLeft(find.text(name)).dy,
      ];
      expect(order, orderedEquals([...order]..sort()));
      // Searching leaves what matches, and the headers that are still needed.
      await tester.enterText(find.byKey(const ValueKey('app-picker-search')), 'note');
      await tester.pump();
      expect(find.text('Notes'), findsOneWidget);
      expect(find.text('Safari'), findsNothing);
      expect(find.text('Running'), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('app-picker-search')), 'nothing');
      await tester.pump();
      expect(find.text('No app is called “nothing”'), findsOneWidget);
      expect(s.started, isEmpty);
    });

    appTest('can be chosen from with the keyboard', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(_entry));
      await tester.pumpAndSettle();
      // The first running app is highlighted; one step down is the second.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(controls.appViewWindows.single.$2, 'Safari · Remote');
      expect(s.started, isEmpty, reason: 'nothing is asked before the window has an area');
    });

    appTest('an app that is not running and cannot be started cannot be chosen', (
      tester,
    ) async {
      final (_, controls) = await _pumpMain(
        tester,
        session: _AppMac(
          options: const MockOptions.test(
            remoteVirtualDisplays: true,
            appView: MockAppViewOptions(
              apps: [
                WorkspaceApp(id: 1, name: 'Gone', running: false, launchable: false),
                WorkspaceApp(id: 2, name: 'Here', running: true, launchable: true),
              ],
            ),
          ),
        ),
      );
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(_entry));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('app-picker-row-1')));
      await tester.pumpAndSettle();
      expect(find.text('Choose an app'), findsOneWidget, reason: 'the dialog is still open');
      expect(controls.appViewWindows, isEmpty);
    });

    appTest('says why it could not be read, and reads again', (tester) async {
      final session = _AppMac()..listError = const KdError('app_view_screen_recording_denied');
      await _pumpMain(tester, session: session);
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(_entry));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('app-picker-error')), findsOneWidget);
      expect(find.textContaining('Screen Recording permission'), findsOneWidget);
      session.listError = null;
      await tester.tap(find.byKey(const ValueKey('app-picker-retry')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('app-picker-list')), findsOneWidget);
    });

    appTest('closing it with Cancel opens nothing', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(_entry));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('app-picker-cancel')));
      await tester.pumpAndSettle();
      expect(controls.appViewWindows, isEmpty);
      expect(s.started, isEmpty);
    });
  });

  group('the window of the remote app', () {
    appTest('retains its displayed picture when the video stream fails', (tester) async {
      final (session, controls) = await _pumpMain(tester);
      final app = await _openWindow(tester, session, controls);
      final display = app.display!.id;
      expect(session.latestFrameForDisplay(display), isNotNull);
      session.simulateDisplayFailure(display, 'encode_failed');
      await _settle(tester);
      expect(find.byKey(ValueKey('display-failure-$display')), findsNothing);
    });
    appTest('opens named after the app, and is asked for in the size of its area', (
      tester,
    ) async {
      final (s, controls) = await _pumpMain(tester);
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(_entry));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('app-picker-row-2')));
      await tester.pumpAndSettle();
      expect(controls.appViewWindows.single.$2, 'Google Chrome · Remote');
      expect(controls.displayWindows, isEmpty);
      expect(s.started, isEmpty);

      // The window is there: its area is what the other computer is asked for.
      await _openWindow(tester, s, controls, size: const Size(1500, 900), ratio: 1.5);
      final (appId, size) = s.started.single;
      expect(appId, 2);
      expect((size.width, size.height), (1500, 900));
      expect((size.maxWidth, size.maxHeight), (1920, 1080));
      expect(size.hiDpi, isFalse);
      expect(find.byType(RemoteVideoView), findsOneWidget);
    });

    appTest('on a sharp screen asks for HiDPI', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(
        tester,
        s,
        controls,
        size: const Size(2000, 1200),
        ratio: 2,
        screen: const Size(3840, 2160),
      );
      final size = s.started.single.$2;
      expect((size.width, size.height, size.hiDpi), (2000, 1200, true));
    });

    appTest('says that it is opening, with the app and the computer, until it is there', (
      tester,
    ) async {
      final (s, controls) = await _pumpMain(tester);
      final started = Completer<void>();
      final session = _SlowMac(started);
      addTearDown(session.close);
      await pumpSession(tester, SessionPage(session: session, appView: true), controls: controls);
      final appView = SessionAppView.of(session)!;
      unawaited(appView.open(_browser, controls: controls, title: _title));
      await _settle(tester);
      expect(find.byKey(const ValueKey('app-view-opening')), findsOneWidget);
      expect(find.text('Opening Google Chrome on Office Mac…'), findsOneWidget);
      expect(find.byType(RemoteVideoView), findsNothing);
      // While it opens, the card says where the controls of the window will be.
      expect(
        find.text(
          'Once it is open, rest the pointer at the top middle of its window, or press '
          'Ctrl+Alt+Shift+T, for its controls.',
        ),
        findsOneWidget,
      );
      started.complete();
      await _settle(tester);
      expect(s.started, isEmpty);
    });

    appTest(
      'follows the window, after a pause, and keeps the old picture its shape meanwhile',
      (
        tester,
      ) async {
        final (s, controls) = await _pumpMain(tester);
        final appView = await _openWindow(tester, s, controls);
        expect(s.started, hasLength(1));
        tester.view.physicalSize = const Size(1200, 700);
        await _settle(tester);
        await tester.pump(const Duration(milliseconds: 390));
        expect(s.resized, isEmpty, reason: 'the pause is not over');
        // Another change starts the pause again.
        tester.view.physicalSize = const Size(1210, 700);
        await _settle(tester);
        await tester.pump(const Duration(milliseconds: 390));
        expect(s.resized, isEmpty);
        await tester.pump(const Duration(milliseconds: 20));
        await tester.pump();
        expect((s.resized.single.width, s.resized.single.height), (1210, 700));
        // The other computer has answered: the picture keeps the shape of the old one
        // for a moment, and is scaled, not stretched.
        expect(appView.pictureHold, const Size(1000, 600));
        expect(
          tester.widget<RemoteVideoView>(find.byType(RemoteVideoView)).holdSize,
          const Size(1000, 600),
        );
        await tester.pump(kAppViewSettleTime + const Duration(milliseconds: 20));
        expect(appView.pictureHold, isNull);
        expect(tester.widget<RemoteVideoView>(find.byType(RemoteVideoView)).holdSize, isNull);
      },
    );

    appTest('while the other computer follows a new size the old picture stays, and says so', (
      tester,
    ) async {
      final s = _GatedMac();
      addTearDown(s.close);
      final (_, controls) = await _pumpMain(tester, session: s);
      final appView = await _openWindow(tester, s, controls);
      s.resizeGate = Completer<void>();
      tester.view.physicalSize = const Size(900, 600);
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
      // The request is out, and not answered: the picture is the old one, in its shape.
      expect(appView.resizing, isTrue);
      expect(find.byType(RemoteVideoView), findsOneWidget);
      expect(
        tester.widget<RemoteVideoView>(find.byType(RemoteVideoView)).holdSize,
        const Size(1000, 600),
      );
      final note = find.byKey(const ValueKey('app-view-resizing'));
      expect(note, findsOneWidget);
      final rect = tester.getRect(note);
      expect(rect.bottom, lessThanOrEqualTo(600));
      expect(rect.right, lessThanOrEqualTo(900));
      expect(rect.left, greaterThan(450), reason: 'in the corner, not over the app');
      // A reminder at the same time sits above it, and covers nothing of it.
      s.simulateAppViewNotice(AppViewNoticeKind.foregroundChanged, owner: 'Finder');
      await _settleNotice(tester);
      final card = tester.getRect(find.byKey(const ValueKey('app-view-notice-medium')));
      expect(card.overlaps(tester.getRect(note)), isFalse);
      expect(card.bottom, lessThanOrEqualTo(tester.getRect(note).top));
      s.resizeGate!.complete();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(kAppViewSettleTime + const Duration(milliseconds: 20));
      expect(find.byKey(const ValueKey('app-view-resizing')), findsNothing);
    });

    appTest('goes by the ID the other computer gave the screen after it rebuilt it', (
      tester,
    ) async {
      final (s, controls) = await _pumpMain(tester);
      final appView = await _openWindow(tester, s, controls);
      final before = appView.display!.id;
      // The window moved to a larger screen and grew past what the other computer
      // made the screen for: it rebuilds it.
      tester.view.display.size = const Size(3840, 2160);
      tester.view.physicalSize = const Size(3000, 1500);
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 420));
      await tester.pump();
      final after = appView.display!.id;
      expect(after, isNot(before));
      expect(tester.widget<RemoteVideoView>(find.byType(RemoteVideoView)).displayId, after);
      expect(s.subscribedDisplayIds, contains(after));
      expect(s.subscribedDisplayIds, isNot(contains(before)));
    });

    appTest('closing it ends the remote app and says nothing', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      final appView = await _openWindow(tester, s, controls);
      final events = <AppViewEvent>[];
      appView.events.listen(events.add);
      expect(appView.active, isTrue);
      await controls.appViewWindowClosers.single();
      await _settle(tester);
      expect(s.ended, 1);
      expect(appView.active, isFalse);
      expect(appView.phase, AppViewPhase.idle);
      expect(events, isEmpty);
    });

    appTest('closing it while the app is still opening ends it as soon as it is there', (
      tester,
    ) async {
      final controls = FakeWindowControls();
      final started = Completer<void>();
      final session = _SlowMac(started);
      addTearDown(session.close);
      await pumpSession(tester, SessionPage(session: session, appView: true), controls: controls);
      final appView = SessionAppView.of(session)!;
      unawaited(appView.open(_browser, controls: controls, title: _title));
      await _settle(tester);
      await controls.appViewWindowClosers.single();
      started.complete();
      await _settle(tester);
      expect(session.endedCount, 1);
    });

    appTest('a window that cannot be opened asks nothing of the other computer', (
      tester,
    ) async {
      final (s, controls) = await _pumpMain(tester);
      controls.canOpenWindows = false;
      final appView = SessionAppView.of(s)!;
      await appView.open(_browser, controls: controls, title: _title);
      expect(controls.appViewWindows, isEmpty);
      expect(appView.phase, AppViewPhase.idle);
      expect(s.started, isEmpty);
    });

    appTest('says why it could not open the app, and tries again', (tester) async {
      final session = _AppMac()..startError = const KdError('app_view_no_window');
      final controls = FakeWindowControls();
      addTearDown(session.close);
      await pumpSession(tester, SessionPage(session: session, appView: true), controls: controls);
      final appView = SessionAppView.of(session)!;
      unawaited(appView.open(_browser, controls: controls, title: _title));
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(const ValueKey('app-view-failed')), findsOneWidget);
      expect(find.text('Google Chrome could not be opened'), findsOneWidget);
      expect(find.text('the app did not open a window in time'), findsOneWidget);
      session.startError = null;
      await tester.tap(find.byKey(const ValueKey('app-view-retry')));
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 50));
      expect(appView.active, isTrue);
      expect(find.byType(RemoteVideoView), findsOneWidget);
    });

    appTest('the screen of the app is not among the displays of the menu', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      final appView = SessionAppView.of(s)!;
      unawaited(appView.open(_browser, controls: controls, title: _title));
      await _settle(tester);
      // The window comes up and asks for the app.
      await pumpSession(
        tester,
        SessionPage(session: s, appView: true),
        controls: controls,
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(appView.active, isTrue);
      expect(s.currentDisplays.any((d) => d.kind == RemoteDisplayKind.appView), isTrue);
      await pumpSession(tester, SessionPage(session: s), controls: controls);
      SessionViewState.of(s).toolbarPinned = true;
      await _settle(tester);
      await _openDisplayMenu(tester);
      expect(find.byKey(const ValueKey('display-item-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('display-item-2')), findsOneWidget);
      expect(find.byKey(ValueKey('display-item-${appView.display!.id}')), findsNothing);
      expect(
        SessionDisplayViews.of(s)!.tileDisplays(s.currentDisplays).map((d) => d.kind),
        isNot(contains(RemoteDisplayKind.appView)),
      );
      // The entry says that the app is up, and offers its window.
      expect(find.text('Google Chrome is open in its own window'), findsOneWidget);
      expect(find.byKey(const ValueKey('app-view-show-window')), findsOneWidget);
      expect(find.byKey(const ValueKey('app-view-end-entry')), findsOneWidget);
    });

    appTest('opening an app keeps the visible desktop subscribed', (tester) async {
      final s = _AppMac();
      addTearDown(s.close);
      final (appView, _, _) = await _openBoth(tester, s);
      final id = appView.display!.id;
      final views = SessionDisplayViews.of(s)!;
      expect(s.subscribedDisplayIds, [1, id]);
      expect(find.byKey(const ValueKey('app-view-resume-desktop')), findsNothing);
      await views.followMain(2);
      await _settle(tester);
      expect(s.subscribedDisplayIds, [2, id]);
      await appView.endNow();
      await _settle(tester);
      expect(s.subscribedDisplayIds, [2]);
    });

    appTest('a matched display stays subscribed beside an app', (tester) async {
      final s = _AppMac();
      addTearDown(s.close);
      final matched = await s.startMatchWindow(_size);
      final (appView, _, _) = await _openBoth(tester, s);
      await _settle(tester);
      expect(s.subscribedDisplayIds, unorderedEquals([matched.id, appView.display!.id]));
      await s.endMatchWindow();
      await _settle(tester);
      expect(s.subscribedDisplayIds, [1, appView.display!.id]);
    });
  });

  group('the toolbar of the window', () {
    final toolbar = find.byKey(const ValueKey('app-view-toolbar'));

    /// Whether the toolbar is in the window (it slides out above the top edge).
    bool shown(WidgetTester tester) => tester.getRect(toolbar).top >= 0;

    appTest('is away until the pointer rests in the middle of the top edge', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      await tester.pump(const Duration(milliseconds: 400));
      expect(shown(tester), isFalse);
      // Nothing of it is in the way of the app: no handle, no bar, no pin.
      expect(find.byKey(const ValueKey('session-toolbar-handle')), findsNothing);
      expect(find.byKey(const ValueKey('session-toolbar-pin')), findsNothing);
      expect(find.byKey(const ValueKey('session-toolbar-grip')), findsNothing);
      expect(find.byType(SessionStatChip), findsNothing);

      // Passing by does nothing.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(100, 300));
      addTearDown(mouse.removePointer);
      final zone = tester.getCenter(find.byKey(const ValueKey('app-view-reveal-zone')));
      await mouse.moveTo(zone);
      await tester.pump(const Duration(milliseconds: 100));
      await mouse.moveTo(const Offset(100, 300));
      await tester.pump(const Duration(milliseconds: 600));
      expect(shown(tester), isFalse);

      // Resting there brings it out, and it stays while the pointer is on it.
      await mouse.moveTo(zone);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(shown(tester), isTrue);
      await mouse.moveTo(tester.getCenter(toolbar));
      await tester.pump(const Duration(seconds: 2));
      expect(shown(tester), isTrue);

      // And it goes back a moment after the pointer left it.
      await mouse.moveTo(const Offset(100, 300));
      await tester.pump(const Duration(milliseconds: 500));
      expect(shown(tester), isTrue, reason: 'it is not snatched away at once');
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 400));
      expect(shown(tester), isFalse);
    });

    appTest('is not where the pointer cannot reach while it is away', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      await tester.pump(const Duration(milliseconds: 400));
      // The buttons of a toolbar that is away take no tap, and no keyboard.
      await tester.tap(find.byKey(const ValueKey('app-view-end')), warnIfMissed: false);
      await _settle(tester);
      expect(s.ended, 0);
    });

    appTest('has the link, the full desktop, the key mapping, full screen and the end', (
      tester,
    ) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      await _revealToolbar(tester);
      expect(shown(tester), isTrue);
      expect(find.byKey(const ValueKey('app-view-link')), findsOneWidget);
      expect(find.byKey(const ValueKey('app-view-key-mapping')), findsOneWidget);
      expect(find.byKey(const ValueKey('app-view-full-desktop')), findsOneWidget);
      expect(find.byKey(const ValueKey('app-view-fullscreen')), findsOneWidget);
      expect(find.byKey(const ValueKey('app-view-end')), findsOneWidget);
      // None of the rest of the session's toolbar, and nothing that moves or pins it.
      expect(find.byIcon(Icons.folder_open_rounded), findsNothing);
      expect(find.byIcon(Icons.drag_indicator_rounded), findsNothing);
      expect(find.byIcon(Icons.push_pin_outlined), findsNothing);
      // The delay and the rate of pictures are in it, not on the picture.
      expect(find.textContaining(' ms'), findsOneWidget);
      expect(find.textContaining('fps'), findsOneWidget);
    });

    appTest('says how to bring it out, in the tooltip of the link', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      await _revealToolbar(tester);
      final tip = tester
          .widget<Tooltip>(
            find
                .ancestor(
                  of: find.byKey(const ValueKey('app-view-link')),
                  matching: find.byType(Tooltip),
                )
                .first,
          )
          .message!;
      expect(tip, contains('Google Chrome, from Office Mac'));
      expect(tip, contains('Ctrl+Alt+Shift+T'));
      expect(tip, contains('top middle of the window'));
      expect(tip, contains('Esc'));
    });

    appTest('comes out at the shortcut, takes the keyboard, and Esc puts it away', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      await tester.pump(const Duration(milliseconds: 400));
      expect(shown(tester), isFalse);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyT, physicalKey: PhysicalKeyboardKey.keyT);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyT, physicalKey: PhysicalKeyboardKey.keyT);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(shown(tester), isTrue);
      // The keyboard is in the toolbar: Esc puts it away again, at once.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(shown(tester), isFalse);
    });

    appTest('goes when the window is not the one the person is in', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      await _revealToolbar(tester);
      expect(shown(tester), isTrue);
      controls.focusedValue.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(shown(tester), isFalse);
    });

    appTest('the full desktop shows the main display and brings the session tab forward', (
      tester,
    ) async {
      final s = _AppMac();
      addTearDown(s.close);
      final (_, tab, window) = await _openBoth(tester, s);
      // The tab was showing the second display.
      await SessionDisplayViews.of(s)!.selectMain(2);
      await _settle(tester);
      expect(s.activeDisplayId, 2);
      await _revealToolbar(tester);
      await tester.tap(find.byKey(const ValueKey('app-view-full-desktop')));
      await _settle(tester);
      // The window asks its own controls to bring the session's tab forward.
      expect(window.shownSessionTabs, [s]);
      expect(tab.shownSessionTabs, isEmpty);
      expect(s.activeDisplayId, 1);
      expect(window.appViewWindows, isEmpty);
      expect(tab.appViewWindows, hasLength(1), reason: 'the app window stays');
    });

    appTest('ending the remote app puts the windows back and closes the window', (
      tester,
    ) async {
      final (s, controls) = await _pumpMain(tester);
      final appView = await _openWindow(tester, s, controls);
      await _revealToolbar(tester);
      await tester.tap(find.byKey(const ValueKey('app-view-end')));
      await _settle(tester);
      expect(s.ended, 1);
      expect(appView.active, isFalse);
      expect(controls.closedTabs, [Workspace.appViewTabId(s)]);
    });

    appTest('is not there before the app is, nor after it is gone', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await pumpSession(tester, SessionPage(session: s, appView: true), controls: controls);
      expect(toolbar, findsNothing);
      expect(find.byKey(const ValueKey('app-view-reveal-zone')), findsNothing);
      await _openWindow(tester, s, controls);
      expect(toolbar, findsOneWidget);
      s.simulateAppViewEnd(AppViewEndReason.appExited);
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 400));
      expect(toolbar, findsNothing);
    });

    appTest('shows the key mapping switch only where it applies', (tester) async {
      for (final applies in [true, false]) {
        final (s, controls) = await _pumpMain(
          tester,
          session: _AppMac(
            options: MockOptions.test(
              remoteVirtualDisplays: true,
              appView: MockAppViewOptions(keyMappingApplies: applies),
            ),
          ),
        );
        await _openWindow(tester, s, controls);
        expect(
          find.byKey(const ValueKey('app-view-key-mapping')),
          applies ? findsOneWidget : findsNothing,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });

    appTest('explains the key mapping, and turns it off and on', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      await _revealToolbar(tester);
      final switchFinder = find.byKey(const ValueKey('app-view-key-mapping'));
      expect(find.text('Ctrl → ⌘'), findsOneWidget);
      String tip() => tester
          .widget<Tooltip>(find.descendant(of: switchFinder, matching: find.byType(Tooltip)).first)
          .message!;
      expect(tip(), contains('Ctrl is sent as ⌘'));
      expect(tip(), contains('key as Ctrl'));
      await tester.tap(switchFinder);
      await _settle(tester);
      expect(s.mapping, [false]);
      expect(tip(), contains('Key mapping is off'));
      await tester.tap(switchFinder);
      await _settle(tester);
      expect(s.mapping, [false, true]);
    });

    appTest('reads in Chinese', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls, locale: const Locale('zh'));
      expect(find.text('切到完整桌面'), findsOneWidget);
      expect(find.text('结束'), findsOneWidget);
      expect(find.text('Ctrl → ⌘'), findsOneWidget);
      final tip = tester
          .widget<Tooltip>(
            find
                .descendant(
                  of: find.byKey(const ValueKey('app-view-key-mapping')),
                  matching: find.byType(Tooltip),
                )
                .first,
          )
          .message!;
      expect(tip, contains('把 Ctrl 当作 ⌘ 发送'));
      expect(tester.takeException(), isNull);
    });

    appTest('fits a narrow window, in the dark', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(
        tester,
        s,
        controls,
        size: const Size(640, 420),
        locale: const Locale('zh'),
        brightness: Brightness.dark,
      );
      await _revealToolbar(tester);
      expect(tester.getRect(toolbar).right, lessThanOrEqualTo(640));
      expect(tester.getRect(toolbar).left, greaterThanOrEqualTo(0));
      expect(tester.takeException(), isNull);
    });

    group('the first time', () {
      appTest('comes out for a moment, and the person is not shown it again', (tester) async {
        final memory = AppViewMemory();
        AppViewMemory.instance = memory;
        final (s, controls) = await _pumpMain(tester);
        await _openWindow(tester, s, controls);
        await tester.pump(const Duration(milliseconds: 400));
        expect(shown(tester), isTrue);
        expect(memory.toolbarIntroduced, isTrue);
        await tester.pump(kAppViewIntroTime);
        await tester.pump(const Duration(milliseconds: 400));
        expect(shown(tester), isFalse);

        // The next window of the same person has it away from the start.
        final next = _AppMac(peerId: 'other-mac');
        final controls2 = FakeWindowControls();
        await _openWindow(tester, next, controls2);
        await tester.pump(const Duration(milliseconds: 400));
        expect(shown(tester), isFalse);
      });

      appTest('is not shown where there is no way to remember it was', (tester) async {
        final (s, controls) = await _pumpMain(tester);
        await _openWindow(tester, s, controls);
        await tester.pump(const Duration(milliseconds: 400));
        expect(shown(tester), isFalse);
      });
    });
  });

  group('what is remembered for the device and the app', () {
    appTest('the choice of the switch is kept, and put back the next time', (tester) async {
      final memory = AppViewMemory();
      AppViewMemory.instance = memory;
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      await tester.tap(find.byKey(const ValueKey('app-view-key-mapping')));
      await _settle(tester);
      expect(memory.keyMapping('office-mac', 'com.google.Chrome'), isFalse);

      // The next session: the host picks its default (on), and the choice is put back.
      final next = _AppMac(peerId: 'Office-Mac');
      final controls2 = FakeWindowControls();
      await _openWindow(tester, next, controls2);
      expect(next.mapping, [false]);
      expect(next.appViewState.keyMapping?.enabled, isFalse);
    });

    appTest('nothing is asked where the choice is what the host picks', (tester) async {
      final memory = AppViewMemory()..rememberKeyMapping('office-mac', 'com.google.Chrome', true);
      AppViewMemory.instance = memory;
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      expect(s.mapping, isEmpty);
    });

    appTest('another app, or another device, is not touched', (tester) async {
      final memory = AppViewMemory()..rememberKeyMapping('other-mac', 'com.google.Chrome', false);
      memory.rememberKeyMapping('office-mac', 'com.apple.Safari', false);
      AppViewMemory.instance = memory;
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      expect(s.mapping, isEmpty);
    });

    appTest('a host that does not take the request is left alone, quietly', (tester) async {
      final memory = AppViewMemory()..rememberKeyMapping('office-mac', 'com.google.Chrome', false);
      AppViewMemory.instance = memory;
      final (s, controls) = await _pumpMain(
        tester,
        session: _AppMac(
          options: const MockOptions.test(
            remoteVirtualDisplays: true,
            appView: MockAppViewOptions(focusSupported: false),
          ),
        ),
      );
      await _openWindow(tester, s, controls);
      expect(s.mapping, [false]);
      expect(tester.takeException(), isNull);
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('reminders of the other computer', () {
    const window = Size(1000, 600);

    /// Where a reminder is: in the lower half of the window, at the right, so that
    /// the top of the picture (the app's own title and address bars) is left alone.
    void expectInTheCorner(WidgetTester tester, Finder reminder) {
      final rect = tester.getRect(reminder);
      expect(rect.top, greaterThan(window.height / 2), reason: '$rect');
      expect(rect.right, greaterThan(window.width * 0.6), reason: '$rect');
      expect(rect.right, lessThanOrEqualTo(window.width), reason: '$rect');
      expect(rect.bottom, lessThanOrEqualTo(window.height), reason: '$rect');
    }

    appTest('a click that went outside the app is a light note that goes by itself', (
      tester,
    ) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      s.simulateAppViewNotice(AppViewNoticeKind.inputBlocked, appName: 'Finder');
      await _settleNotice(tester);
      final note = find.text('That click was not on this app, so it was not sent');
      expect(note, findsOneWidget);
      expectInTheCorner(tester, note);
      expect(find.byKey(const ValueKey('app-view-notice-full-desktop')), findsNothing);
      expect(find.byKey(const ValueKey('app-view-notice-dismiss')), findsNothing);
      await tester.pump(kAppViewLightNoticeTime + const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(note, findsNothing);
    });

    appTest('the light note does not take the pointer', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      s.simulateAppViewNotice(AppViewNoticeKind.inputBlocked);
      await _settleNotice(tester);
      final note = find.byKey(const ValueKey('app-view-light-text'));
      expect(note, findsOneWidget);
      // What is under it gets the click: the picture, not the note.
      final blocking = tester
          .widgetList<IgnorePointer>(find.ancestor(of: note, matching: find.byType(IgnorePointer)))
          .where((w) => w.ignoring);
      expect(blocking, isNotEmpty);
    });

    appTest('a click that landed on somebody else names who', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      s.simulateAppViewNotice(
        AppViewNoticeKind.inputBlocked,
        appName: 'Google Chrome',
        owner: 'Finder',
      );
      await _settleNotice(tester);
      expect(find.text('That click landed on “Finder”, so it was not sent'), findsOneWidget);
    });

    appTest('a system dialog says which one, and has the way to the full desktop', (
      tester,
    ) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      s.simulateAppViewNotice(
        AppViewNoticeKind.systemWindow,
        appName: 'Google Chrome',
        owner: 'SecurityAgent',
      );
      await _settleNotice(tester);
      final text = find.text(
        'The other computer showed a “SecurityAgent” dialog that cannot be seen in the app\'s picture',
      );
      expect(text, findsOneWidget);
      expect(find.textContaining('Google Chrome” dialog'), findsNothing);
      expectInTheCorner(tester, find.byKey(const ValueKey('app-view-notice-severe')));
      await tester.tap(find.byKey(const ValueKey('app-view-notice-full-desktop')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(controls.shownSessionTabs, [s]);
      expect(find.byKey(const ValueKey('app-view-notice-full-desktop')), findsNothing);
    });

    appTest('another app in front says which, and can be put away', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      s.simulateAppViewNotice(
        AppViewNoticeKind.foregroundChanged,
        appName: 'Google Chrome',
        owner: 'Finder',
      );
      await _settleNotice(tester);
      expect(
        find.text(
          '“Finder” came to the front on the other computer, so keys cannot reach this app for now',
        ),
        findsOneWidget,
      );
      expectInTheCorner(tester, find.byKey(const ValueKey('app-view-notice-medium')));
      await tester.tap(find.byKey(const ValueKey('app-view-notice-dismiss')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('app-view-notice-text')), findsNothing);
    });

    appTest('the louder one is the more serious one', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      s.simulateAppViewNotice(AppViewNoticeKind.foregroundChanged, owner: 'Finder');
      await _settleNotice(tester);
      final medium = tester.getSize(find.byKey(const ValueKey('app-view-notice-medium')));
      final mediumFrame =
          tester.widget<Container>(find.byKey(const ValueKey('app-view-notice-medium'))).decoration!
              as BoxDecoration;
      s.simulateAppViewNotice(AppViewNoticeKind.systemWindow, owner: 'SecurityAgent');
      await _settleNotice(tester);
      final severeFrame =
          tester.widget<Container>(find.byKey(const ValueKey('app-view-notice-severe'))).decoration!
              as BoxDecoration;
      expect(
        (severeFrame.border! as Border).top.width,
        greaterThan((mediumFrame.border! as Border).top.width),
      );
      expect(medium.height, lessThan(200));
      // A newer one takes the place of the older.
      expect(find.byKey(const ValueKey('app-view-notice-medium')), findsNothing);
    });

    appTest('a reminder without a name still says what it is about', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      s.simulateAppViewNotice(AppViewNoticeKind.systemWindow, appName: 'Google Chrome');
      await _settleNotice(tester);
      expect(
        find.text(
          "The other computer showed a system dialog that cannot be seen in the app's picture",
        ),
        findsOneWidget,
      );
      s.simulateAppViewNotice(
        AppViewNoticeKind.foregroundChanged,
        appName: 'Google Chrome',
        owner: '',
      );
      await _settleNotice(tester);
      expect(
        find.text(
          'Another app came to the front on the other computer, so keys cannot reach this app for now',
        ),
        findsOneWidget,
      );
    });

    appTest('stay clear of the picture\'s top, where the toolbar is out too', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      s.simulateAppViewNotice(AppViewNoticeKind.systemWindow, owner: 'SecurityAgent');
      await _settleNotice(tester);
      await _revealToolbar(tester);
      final toast = tester.getRect(find.byKey(const ValueKey('app-view-notice-severe')));
      final bar = tester.getRect(find.byKey(const ValueKey('app-view-toolbar')));
      expect(toast.overlaps(bar), isFalse);
      expect(toast.top, greaterThan(window.height / 2));
    });

    appTest('the same reminder is shown once, a newer one again', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      final appView = await _openWindow(tester, s, controls);
      final shown = <int>[];
      void listen() {
        final seq = appView.notice?.seq;
        if (seq != null && (shown.isEmpty || shown.last != seq)) shown.add(seq);
      }

      appView.addListener(listen);
      s.simulateAppViewNotice(AppViewNoticeKind.systemWindow, owner: 'A', seq: 12);
      await _settle(tester);
      appView.dismissNotice();
      await _settle(tester);
      // The same state delivered twice, as a repeat does.
      s.simulateAppViewNotice(AppViewNoticeKind.systemWindow, owner: 'A', seq: 12);
      await _settle(tester);
      expect(appView.notice, isNull);
      s.simulateAppViewNotice(AppViewNoticeKind.systemWindow, owner: 'A', seq: 13);
      await _settle(tester);
      expect(appView.notice?.seq, 13);
      expect(shown, [12, 13]);
    });

    appTest('reads in Chinese, and in the dark', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(
        tester,
        s,
        controls,
        locale: const Locale('zh'),
        brightness: Brightness.dark,
      );
      s.simulateAppViewNotice(
        AppViewNoticeKind.systemWindow,
        appName: 'Google Chrome',
        owner: 'SecurityAgent',
      );
      await _settleNotice(tester);
      expect(find.text('被控端弹出了「SecurityAgent」对话框，在应用画面里看不到'), findsOneWidget);
      expect(find.text('切到完整桌面'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  group('when somebody else has it', () {
    const occupied = MockOptions.test(
      remoteVirtualDisplays: true,
      appView: MockAppViewOptions(occupantName: 'Mia Chen'),
    );

    appTest('says who, and offers to take it over', (tester) async {
      await _pumpMain(tester, session: _AppMac(options: occupied));
      await _openDisplayMenu(tester);
      expect(_enabled(tester, find.byKey(_entry)), isFalse);
      expect(find.byKey(const ValueKey('app-view-occupant')), findsOneWidget);
      expect(find.text('Mia Chen is using a remote app'), findsOneWidget);
      expect(_enabled(tester, find.byKey(const ValueKey('app-view-takeover'))), isTrue);
      expect(find.text('Ends the remote app Mia Chen is using and opens yours'), findsOneWidget);
    });

    appTest('taking it over lists the apps with a warning, and opens the window for it', (
      tester,
    ) async {
      final (s, controls) = await _pumpMain(tester, session: _AppMac(options: occupied));
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(const ValueKey('app-view-takeover')));
      await tester.pumpAndSettle();
      expect(
        find.text('Mia Chen is using a remote app. Opening one here ends theirs.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('app-picker-row-2')));
      await tester.pumpAndSettle();
      expect(controls.appViewWindows.single.$2, 'Google Chrome · Remote');
      await _openWindow(tester, s, controls, takeOver: true);
      expect(s.tookOver.single.$1, 2);
      expect(s.started, isEmpty);
      expect(SessionAppView.of(s)!.active, isTrue);
    });

    appTest('a viewer who does not operate sees it greyed out, with what to do', (
      tester,
    ) async {
      final (s, _) = await _pumpMain(
        tester,
        session: _AppMac(
          options: const MockOptions.test(
            remoteVirtualDisplays: true,
            appView: MockAppViewOptions(occupantName: 'Mia Chen', occupantHoldsControl: true),
          ),
        ),
      );
      await _openDisplayMenu(tester);
      expect(_enabled(tester, find.byKey(const ValueKey('app-view-takeover'))), isFalse);
      expect(find.text('Take control first, then take over'), findsOneWidget);
      expect(s.tookOver, isEmpty);
    });

    appTest('an app that was taken over says by whom, and can be opened again', (tester) async {
      final (s, controls) = await _pumpMain(tester, session: _AppMac(options: occupied));
      final mia = s.mockCollaboration.state.participants.singleWhere(
        (p) => p.displayName == 'Mia Chen',
      );
      s.simulateAppViewOccupancy(null);
      final appView = await _openWindow(tester, s, controls);
      expect(appView.active, isTrue);
      s.simulateAppViewTakenOver(mia.id);
      await _settle(tester);
      expect(find.byKey(const ValueKey('app-view-ended')), findsOneWidget);
      expect(find.text('Mia Chen took over the remote app'), findsOneWidget);
      expect(find.byKey(const ValueKey('app-view-reopen')), findsOneWidget);
      expect(find.byKey(const ValueKey('app-view-close-window')), findsOneWidget);
    });
  });

  group('when it ends without the user', () {
    for (final (reason, text) in [
      (AppViewEndReason.appExited, 'Google Chrome has quit on the other computer'),
      (AppViewEndReason.hostEnded, 'The other computer ended the remote app'),
      (AppViewEndReason.failed, 'The remote app stopped because of an error'),
    ]) {
      appTest('says so in the window: ${reason.name}', (tester) async {
        final (s, controls) = await _pumpMain(tester);
        final appView = await _openWindow(tester, s, controls);
        final events = <AppViewEvent>[];
        appView.events.listen(events.add);
        s.simulateAppViewEnd(reason);
        await _settle(tester);
        expect(find.byKey(const ValueKey('app-view-ended')), findsOneWidget);
        expect(find.text(text), findsOneWidget);
        expect(find.byType(RemoteVideoView), findsNothing);
        expect(events.single.kind, AppViewEventKind.ended);
        expect(appView.phase, AppViewPhase.ended);
      });
    }

    appTest('the app can be opened again from the window', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      s.simulateAppViewEnd(AppViewEndReason.appExited);
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('app-view-reopen')));
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 50));
      expect(s.started, hasLength(2));
      expect(find.byType(RemoteVideoView), findsOneWidget);
    });

    appTest('closing the window needs no call to the other computer', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls);
      s.simulateAppViewEnd(AppViewEndReason.appExited);
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('app-view-close-window')));
      await _settle(tester);
      expect(controls.closedTabs, [Workspace.appViewTabId(s)]);
      await controls.appViewWindowClosers.single();
      expect(s.ended, 0);
    });

    appTest('the session tab says it too, once, while the user is there', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      final appView = SessionAppView.of(s)!;
      unawaited(appView.open(_browser, controls: controls, title: _title));
      await _settle(tester);
      // The window comes up (another page) and the app opens, then the tab is back.
      await pumpSession(tester, SessionPage(session: s, appView: true), controls: controls);
      await tester.pump(const Duration(milliseconds: 50));
      await pumpSession(tester, SessionPage(session: s), controls: controls);
      await _settle(tester);
      s.simulateAppViewEnd(AppViewEndReason.appExited);
      await _settle(tester);
      expect(find.text('Google Chrome has quit on the other computer'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });

    appTest('ending it by the toolbar is not told', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      final appView = await _openWindow(tester, s, controls);
      final events = <AppViewEvent>[];
      appView.events.listen(events.add);
      await _revealToolbar(tester);
      await tester.tap(find.byKey(const ValueKey('app-view-end')));
      await _settle(tester);
      expect(events, isEmpty);
    });

    appTest('the end of the connection is the session\'s to tell, not the app\'s', (
      tester,
    ) async {
      final (s, controls) = await _pumpMain(tester);
      final appView = await _openWindow(tester, s, controls);
      final events = <AppViewEvent>[];
      appView.events.listen(events.add);
      s.simulateRemoteDisconnect();
      await _settle(tester);
      expect(events, isEmpty);
      expect(find.byKey(const ValueKey('app-view-ended')), findsNothing);
      expect(find.text('Session ended'), findsOneWidget);
    });

    appTest('reads in Chinese', (tester) async {
      final (s, controls) = await _pumpMain(tester);
      await _openWindow(tester, s, controls, locale: const Locale('zh'));
      s.simulateAppViewEnd(AppViewEndReason.appExited);
      await _settle(tester);
      expect(find.text('对方电脑上的 Google Chrome 已退出'), findsOneWidget);
      expect(find.text('重新打开'), findsOneWidget);
      expect(find.text('关闭窗口'), findsOneWidget);
    });
  });

  group('where the keyboard is', () {
    appTest('while a remote app is up, each window tells the display it shows', (tester) async {
      final s = _AppMac();
      addTearDown(s.close);
      final tab = FakeWindowControls();
      final window = FakeWindowControls()..focusedValue.value = false;
      await _pumpBoth(tester, s, tab, window);
      // Nothing is in front but the tab, and there is no remote app yet to tell.
      await tester.pump(kAppViewFocusDelay + const Duration(milliseconds: 20));
      expect(s.focus, isEmpty);
      final appView = SessionAppView.of(s)!;
      unawaited(appView.open(_browser, controls: tab, title: _title));
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(kAppViewFocusDelay + const Duration(milliseconds: 20));
      expect(appView.active, isTrue);
      expect(s.focus, [1]);
      // The keyboard goes from the tab to the window of the app: one report.
      tab.focusedValue.value = false;
      window.focusedValue.value = true;
      await tester.pump(kAppViewFocusDelay + const Duration(milliseconds: 20));
      expect(s.focus, [1, appView.display!.id]);
    });

    appTest('no window of the session in front tells nothing, and coming back tells again', (
      tester,
    ) async {
      final s = _AppMac();
      addTearDown(s.close);
      final tab = FakeWindowControls();
      final window = FakeWindowControls()..focusedValue.value = false;
      await _pumpBoth(tester, s, tab, window);
      final appView = SessionAppView.of(s)!;
      unawaited(appView.open(_browser, controls: tab, title: _title));
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(kAppViewFocusDelay + const Duration(milliseconds: 20));
      tab.focusedValue.value = false;
      await tester.pump(kAppViewFocusDelay + const Duration(milliseconds: 20));
      expect(s.focus, [1, null]);
      window.focusedValue.value = true;
      await tester.pump(kAppViewFocusDelay + const Duration(milliseconds: 20));
      expect(s.focus, [1, null, appView.display!.id]);
    });

    appTest('a window that was rebuilt under a new ID tells the new one', (tester) async {
      final s = _AppMac();
      addTearDown(s.close);
      final tab = FakeWindowControls()..focusedValue.value = false;
      final window = FakeWindowControls();
      await _pumpBoth(tester, s, tab, window);
      final appView = SessionAppView.of(s)!;
      unawaited(appView.open(_browser, controls: tab, title: _title));
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(kAppViewFocusDelay + const Duration(milliseconds: 20));
      final before = appView.display!.id;
      expect(s.focus, [before]);
      tester.view.display.size = const Size(3840, 2160);
      tester.view.physicalSize = const Size(3000, 1500);
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 420));
      await tester.pump(kAppViewFocusDelay + const Duration(milliseconds: 20));
      expect(appView.display!.id, isNot(before));
      expect(s.focus, [before, appView.display!.id]);
    });

    test('the window that loses the keyboard and the one that gets it are told as one', () async {
      final s = _AppMac();
      addTearDown(s.close);
      final appView = SessionAppView.of(s)!;
      await s.startAppView(1, _size);
      const a = 'a';
      const b = 'b';
      appView.reportFocus(a, focused: true, displayId: 1);
      await Future<void>.delayed(kAppViewFocusDelay * 2);
      expect(s.focus, [1]);
      appView.reportFocus(a, focused: false, displayId: 1);
      appView.reportFocus(b, focused: true, displayId: 7);
      await Future<void>.delayed(kAppViewFocusDelay * 2);
      expect(s.focus, [1, 7]);
      // Said again, it is not told again.
      appView.reportFocus(b, focused: true, displayId: 7);
      await Future<void>.delayed(kAppViewFocusDelay * 2);
      expect(s.focus, [1, 7]);
      appView.forgetFocus(b);
      await Future<void>.delayed(kAppViewFocusDelay * 2);
      expect(s.focus, [1, 7, null]);
    });

    test('nothing is told while nothing is at the keyboard and nothing was told before', () async {
      final s = _AppMac();
      addTearDown(s.close);
      final appView = SessionAppView.of(s)!;
      await s.startAppView(1, _size);
      appView.reportFocus('a', focused: false, displayId: 1);
      await Future<void>.delayed(kAppViewFocusDelay * 2);
      expect(s.focus, isEmpty);
    });

    test('a host that does not know the request is asked once, and then left alone', () async {
      final s = _AppMac(
        options: const MockOptions.test(
          remoteVirtualDisplays: true,
          appView: MockAppViewOptions(focusSupported: false),
        ),
      );
      addTearDown(s.close);
      final appView = SessionAppView.of(s)!;
      await s.startAppView(1, _size);
      appView.reportFocus('a', focused: true, displayId: 1);
      await Future<void>.delayed(kAppViewFocusDelay * 2);
      appView.reportFocus('a', focused: true, displayId: 2);
      await Future<void>.delayed(kAppViewFocusDelay * 2);
      expect(s.focus, [1]);
    });

    test('nothing is told while there is no remote app', () async {
      final s = _AppMac();
      addTearDown(s.close);
      final appView = SessionAppView.of(s)!;
      appView.reportFocus('a', focused: true, displayId: 1);
      await Future<void>.delayed(kAppViewFocusDelay * 2);
      expect(s.focus, isEmpty);
    });

    test('a host that cannot do remote apps is not told', () async {
      final s = _AppMac(
        options: const MockOptions.test(
          remoteVirtualDisplays: true,
          appView: MockAppViewOptions(supported: false),
        ),
      );
      addTearDown(s.close);
      // No remote app, no controller of it: nothing to tell.
      expect(SessionAppView.of(s)!.supported, isFalse);
      SessionAppView.of(s)!.reportFocus('a', focused: true, displayId: 1);
      await Future<void>.delayed(kAppViewFocusDelay * 2);
      expect(s.focus, isEmpty);
    });
  });
}

/// A Mac whose start of a remote app waits for the test.
class _SlowMac extends _AppMac {
  _SlowMac(this.gate);

  final Completer<void> gate;
  int endedCount = 0;

  @override
  Future<AppViewDisplay> startAppView(
    int appId,
    MatchWindowSize size, {
    bool seamless = false,
  }) async {
    await gate.future;
    return super.startAppView(appId, size, seamless: seamless);
  }

  @override
  Future<void> endAppView({int? appViewId}) {
    endedCount++;
    return super.endAppView(appViewId: appViewId);
  }
}
