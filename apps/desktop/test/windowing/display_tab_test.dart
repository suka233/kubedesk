import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/connect/connection_tab.dart';
import 'package:kubedesk_desktop/features/session/session_displays.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import 'fake_window_host.dart';
import 'pump.dart';
import 'test_session.dart';

MockRemoteSession _mac(String id, {MockOptions options = const MockOptions.test()}) =>
    MockRemoteSession(
      options: options,
      sessionId: id,
      peerId: 'mac-$id',
      peerName: 'Office Mac',
      peerPlatform: DevicePlatform.macos,
    );

class _RetainingMac extends MockRemoteSession implements SessionDisplayTextureRetention {
  _RetainingMac()
    : super(
        options: const MockOptions.test(),
        sessionId: 'retaining',
        peerId: 'example-mac',
        peerName: 'Office Mac',
        peerPlatform: DevicePlatform.macos,
      );

  final requests = <(List<int>, Set<int>?)>[];

  @override
  Future<void> subscribeDisplays(List<int> displayIds, {Set<int>? retainTextures}) async {
    requests.add((displayIds, retainTextures));
    await super.subscribeDisplays(displayIds);
  }
}

void main() {
  late FakeWindowHost host;
  late Workspace ws;

  setUp(() async {
    host = FakeWindowHost();
    host.addWindow(0, const Rect.fromLTWH(0, 0, 1100, 720), kind: WindowKind.main);
    ws = Workspace(host: host);
    Workspace.instance = ws;
    await ws.init();
  });

  List<String> ids(WindowState w) => w.tabs.map((t) => t.id).toList();
  Future<void> settleSubscriptions() => Future<void>.delayed(Duration.zero);

  Future<TabState> openDisplay(
    RemoteSession session,
    int display, {
    void Function()? onClose,
  }) async {
    final opened = await ws.openDisplayWindow(
      session,
      displayId: display,
      title: 'Office · Display $display',
      onClose: onClose ?? () {},
    );
    expect(opened, isTrue);
    return ws.tabById(Workspace.displayTabId(session, display))!;
  }

  group('opening', () {
    test(
      'opening in a tab reuses the display across the current window and a newly detached one',
      () async {
        final a = _mac('a');
        addTearDown(a.close);
        ws.openSession(a);
        final views = SessionDisplayViews.of(a)!;
        final controls = ws.mainWindow.controls;
        const title = 'Office Mac · Display 2';
        expect(await views.openTab(2, controls: controls, title: title), isTrue);
        await settleSubscriptions();
        final tab = ws.mainWindow.activeTab!;
        expect(tab.session, same(a));
        expect(tab.displayId, 2);
        expect(a.subscribedDisplayIds, [2]);
        expect(ws.windows, hasLength(1));

        expect(await views.openWindow(2, controls: controls, title: title), isTrue);
        await settleSubscriptions();
        expect(ws.windows, hasLength(2));
        expect(ws.windows.last.tabs, [tab]);
        expect(a.subscribedDisplayIds, [1, 2]);
        expect(await views.openTab(2, controls: controls, title: title), isTrue);
        await settleSubscriptions();
        expect(ws.windows, hasLength(1));
        expect(ws.mainWindow.activeTab, same(tab));
        expect(a.subscribedDisplayIds, [2]);
      },
    );

    for (final enabled in [true, false]) {
      test('a new connection uses the saved display tab setting ($enabled)', () async {
        final settings = SettingsController(MockKubeDeskClient(options: const MockOptions.test()));
        await settings.load(
          initial: enabled
              ? const AppSettings(language: LanguageSetting.en)
              : const AppSettings(language: LanguageSetting.en, openDisplayTabs: false),
        );
        ws = Workspace(host: host, settings: settings);
        Workspace.instance = ws;
        await ws.init();
        final session = _mac('a');
        addTearDown(session.close);
        final main = ws.openConnection(ConnectionTab('Office Mac'));
        expect(ws.mainWindow.tabs.map((tab) => tab.kind), [TabKind.home, TabKind.connecting]);
        expect(ws.completeConnection(main, session), isTrue);
        await Future<void>.delayed(Duration.zero);
        expect(ws.mainWindow.activeTab, same(main));
        expect(ws.windows, hasLength(1));
        expect(session.subscribedDisplayIds, [1]);
        expect(main.title, enabled ? 'Office Mac · Display 1' : 'Office Mac');
        final second = ws.tabById(Workspace.displayTabId(session, 2));
        if (enabled) {
          expect(second!.title, 'Office Mac · Display 2');
          expect(second.session, same(session));
          await ws.closeTab(main.id);
          await Future<void>.delayed(Duration.zero);
          expect(session.currentState.isClosed, isFalse);
          expect(ws.mainWindow.activeTab?.id, homeTabId);
          expect(session.subscribedDisplayIds, isEmpty);
          ws.activateTab(second.id);
          await settleSubscriptions();
          expect(session.subscribedDisplayIds, [2]);
          await ws.closeTab(second.id);
        } else {
          expect(second, isNull);
          await ws.closeTab(main.id);
        }
        expect(session.currentState.isClosed, isTrue);
      });
    }

    test('a display gets a window of its own that shares the session', () async {
      final a = TestSession('a');
      ws.openSession(a);
      final tab = await openDisplay(a, 2);
      expect(tab.kind, TabKind.display);
      expect(tab.displayId, 2);
      expect(tab.session, same(a));
      expect(tab.title, 'Office · Display 2');
      expect(ws.windows, hasLength(2));
      final window = ws.windowOfTab(tab.id)!;
      expect(window.isMain, isFalse);
      expect(window.tabs, [tab]);
      expect(window.activeTabId, tab.id);
      expect(ids(ws.mainWindow), ['home', 'tab-a']);
      expect(host.calls, contains('create:${window.viewId}'));
    });

    test('asking again for the same display brings its window forward', () async {
      final a = TestSession('a');
      ws.openSession(a);
      final first = await openDisplay(a, 2);
      final window = ws.windowOfTab(first.id)!;
      final second = await openDisplay(a, 2);
      expect(second, same(first));
      expect(ws.windows, hasLength(2));
      expect(host.calls.last, 'focus:${window.viewId}');
    });

    test('two displays make two windows', () async {
      final a = TestSession('a');
      ws.openSession(a);
      await openDisplay(a, 2);
      await openDisplay(a, 3);
      expect(ws.windows, hasLength(3));
    });

    test('where windows cannot be opened it says so and opens none', () async {
      final noWindows = FakeWindowHost(
        caps: const WindowCapabilities(platform: 'windows', multiView: false),
      )..addWindow(0, const Rect.fromLTWH(0, 0, 1100, 720), kind: WindowKind.main);
      ws = Workspace(host: noWindows);
      Workspace.instance = ws;
      await ws.init();
      final a = TestSession('a');
      ws.openSession(a);
      final before = ws.newWindowUnsupported.value;
      final opened = await ws.openDisplayWindow(
        a,
        displayId: 2,
        title: 't',
        onClose: () {},
      );
      expect(opened, isFalse);
      expect(ws.newWindowUnsupported.value, before + 1);
      expect(ws.windows, hasLength(1));
    });

    test('a display tab is not counted as a session of its own', () async {
      final a = TestSession('a');
      ws.openSession(a);
      await openDisplay(a, 2);
      expect(ws.windows.expand((w) => w.sessionTabs), hasLength(1));
    });
  });

  group('closing', () {
    test('closing the window lets go of the display and leaves the session running', () async {
      final a = TestSession('a');
      ws.openSession(a);
      var released = 0;
      final tab = await openDisplay(a, 2, onClose: () => released++);
      final window = ws.windowOfTab(tab.id)!;
      await ws.closeTab(tab.id);
      await Future<void>.delayed(Duration.zero);
      expect(released, 1);
      expect(a.closed, isFalse);
      expect(ws.windows, hasLength(1));
      expect(host.calls, contains('close:${window.viewId}'));
    });

    test(
      'closing the session tab keeps the session for as long as a display window is open',
      () async {
        final a = TestSession('a');
        ws.openSession(a);
        final tab = await openDisplay(a, 2);
        await ws.closeTab('tab-a');
        await Future<void>.delayed(Duration.zero);
        expect(a.closed, isFalse);
        expect(ids(ws.mainWindow), ['home']);
        expect(ws.tabById(tab.id), isNotNull);
        // The last window that shows it ends it.
        await ws.closeTab(tab.id);
        await Future<void>.delayed(Duration.zero);
        expect(a.closed, isTrue);
      },
    );

    test('the last of several display windows ends the session, the others do not', () async {
      final a = TestSession('a');
      ws.openSession(a);
      final two = await openDisplay(a, 2);
      final three = await openDisplay(a, 3);
      await ws.closeTab('tab-a');
      await ws.closeTab(two.id);
      await Future<void>.delayed(Duration.zero);
      expect(a.closed, isFalse);
      await ws.closeTab(three.id);
      await Future<void>.delayed(Duration.zero);
      expect(a.closed, isTrue);
    });

    test('the camera of the session goes away with its last window', () async {
      final a = TestSession('a');
      ws.openSession(a);
      final tab = await openDisplay(a, 2);
      ws.openCamera(a, title: 'Camera', onClose: () {});
      await ws.closeTab('tab-a');
      await ws.closeTab(tab.id);
      await Future<void>.delayed(Duration.zero);
      expect(a.closed, isTrue);
      expect(ws.tabById('camera-a'), isNull);
    });

    test('closing the window the user asked to close behaves the same', () async {
      final a = TestSession('a');
      ws.openSession(a);
      var released = 0;
      final tab = await openDisplay(a, 2, onClose: () => released++);
      final window = ws.windowOfTab(tab.id)!;
      await ws.closeWindowNow(window.viewId);
      await Future<void>.delayed(Duration.zero);
      expect(released, 1);
      expect(a.closed, isFalse);
      expect(ids(ws.mainWindow), ['home', 'tab-a']);
    });

    test('a window closed by the system lets go of its display too', () async {
      final a = TestSession('a');
      ws.openSession(a);
      var released = 0;
      final tab = await openDisplay(a, 2, onClose: () => released++);
      final window = ws.windowOfTab(tab.id)!;
      host.emit(WindowClosed(window.viewId));
      await Future<void>.delayed(Duration.zero);
      expect(released, 1);
      expect(a.closed, isFalse);
      expect(ws.windows, hasLength(1));
    });

    test('quitting from the main window ends every session, display windows included', () async {
      final a = TestSession('a');
      final b = TestSession('b');
      ws
        ..openSession(a)
        ..openSession(b);
      await openDisplay(a, 2);
      await ws.closeWindowNow(ws.mainWindow.viewId);
      await Future<void>.delayed(Duration.zero);
      expect(a.closed, isTrue);
      expect(b.closed, isTrue);
      expect(host.calls, contains('quit'));
    });

    test(
      'what closing a window would end counts the sessions with no view left outside it',
      () async {
        final a = TestSession('a');
        final b = TestSession('b');
        ws
          ..openSession(a)
          ..openSession(b);
        final tab = await openDisplay(a, 2);
        final window = ws.windowOfTab(tab.id)!;
        // Closing the display window leaves the session tab: nothing ends.
        expect(ws.sessionsAffectedByClosing(window), 0);
        // Quitting ends both sessions.
        expect(ws.sessionsAffectedByClosing(ws.mainWindow), 2);
        // Once the session tab is gone the display window is all that is left of it.
        await ws.closeTab('tab-a');
        expect(ws.sessionsAffectedByClosing(window), 1);
        expect(ws.sessionsAffectedByClosing(ws.mainWindow), 2);
      },
    );

    test('closing the window that is the last view asks first, like closing a session', () async {
      final a = TestSession('a');
      ws.openSession(a);
      final tab = await openDisplay(a, 2);
      await ws.closeTab('tab-a');
      final window = ws.windowOfTab(tab.id)!;
      await ws.requestCloseWindow(window.viewId);
      expect(window.closeRequested, isTrue);
      expect(a.closed, isFalse);
    });

    test('closing a display window with the session tab still open does not ask', () async {
      final a = TestSession('a');
      ws.openSession(a);
      final tab = await openDisplay(a, 2);
      final window = ws.windowOfTab(tab.id)!;
      await ws.requestCloseWindow(window.viewId);
      expect(ws.windows, hasLength(1));
    });
  });

  group('with the displays of the session', () {
    test('only the visible desktop tab streams alongside an app window', () async {
      final s = _mac('m', options: const MockOptions.test(remoteVirtualDisplays: true));
      addTearDown(s.close);
      final desktop = ws.openSession(s);
      final views = SessionDisplayViews.of(s)!;
      final app = await s.startAppView(
        (await s.listAppViewApps()).first.id,
        const MatchWindowSize(
          width: 800,
          height: 600,
          hiDpi: false,
          maxWidth: 1920,
          maxHeight: 1080,
        ),
      );
      await settleSubscriptions();
      expect(s.subscribedDisplayIds, [1, app.id]);

      final subscriptions = <List<int>>[];
      addTearDown(s.displaySubscriptionChanges.listen(subscriptions.add).cancel);
      await views.openTab(2, controls: ws.mainWindow.controls, title: 'Display 2', activate: false);
      await settleSubscriptions();
      expect(s.subscribedDisplayIds, [1, app.id]);
      expect(subscriptions, isEmpty);
      final displayTab = Workspace.displayTabId(s, 2);
      ws.activateTab(displayTab);
      await settleSubscriptions();
      expect(s.subscribedDisplayIds, [2, app.id]);
      ws.activateTab(homeTabId);
      await settleSubscriptions();
      expect(s.subscribedDisplayIds, [app.id]);
      ws.activateTab(desktop.id);
      await settleSubscriptions();
      expect(subscriptions, [
        [2, app.id],
        [app.id],
        [1, app.id],
      ]);

      host.emit(WindowVisibilityChanged(ws.mainWindow.viewId, false));
      await settleSubscriptions();
      expect(s.subscribedDisplayIds, [app.id]);
      host.emit(WindowVisibilityChanged(ws.mainWindow.viewId, true));
      await settleSubscriptions();
      expect(s.subscribedDisplayIds, [1, app.id]);
      await ws.closeTab(displayTab);
      await settleSubscriptions();
      expect(s.subscribedDisplayIds, [1, app.id]);
    });

    test('window matching only keeps physical displays with a visible view', () async {
      final s = _mac('m', options: const MockOptions.test(remoteVirtualDisplays: true));
      addTearDown(s.close);
      final main = ws.openSession(s);
      final views = SessionDisplayViews.of(s)!;
      final controls = ws.mainWindow.controls;
      const title = 'Display 2';
      await views.openTab(2, controls: controls, title: title, activate: false);
      await settleSubscriptions();
      expect(s.subscribedDisplayIds, [1]);

      final matched = await s.startMatchWindow(
        const MatchWindowSize(
          width: 800,
          height: 600,
          hiDpi: false,
          maxWidth: 1920,
          maxHeight: 1080,
        ),
      );
      await settleSubscriptions();
      expect(s.subscribedDisplayIds, [matched.id]);

      ws.activateTab(Workspace.displayTabId(s, 2));
      await settleSubscriptions();
      expect(s.subscribedDisplayIds, [2]);
      ws.activateTab(main.id);
      await settleSubscriptions();
      expect(s.subscribedDisplayIds, [matched.id]);

      await views.openWindow(2, controls: controls, title: title);
      await settleSubscriptions();
      expect(s.subscribedDisplayIds, [matched.id, 2]);
      await ws.closeTab(Workspace.displayTabId(s, 2));
      await settleSubscriptions();
      expect(s.subscribedDisplayIds, [matched.id]);

      await s.endMatchWindow();
      await settleSubscriptions();
      expect(s.subscribedDisplayIds, [1]);
    });

    test('a window subscribes its display, and closing it lets go again', () async {
      final s = _mac('m');
      addTearDown(s.close);
      ws.openSession(s);
      final views = SessionDisplayViews.of(s)!;
      expect(
        await views.openWindow(2, controls: ws.mainWindow.controls, title: 'Mac · Display 2'),
        isTrue,
      );
      expect(s.subscribedDisplayIds, [1, 2]);
      expect(views.windowDisplays, {2});
      await ws.closeTab(Workspace.displayTabId(s, 2));
      await Future<void>.delayed(Duration.zero);
      expect(views.windowDisplays, isEmpty);
      expect(s.subscribedDisplayIds, [1]);
      expect(s.isClosed, isFalse);
    });

    test('closing a minimized window releases its frozen texture', () async {
      final s = _RetainingMac();
      addTearDown(s.close);
      ws.openSession(s);
      await SessionDisplayViews.of(s)!.openWindow(
        2,
        controls: ws.mainWindow.controls,
        title: 'Display 2',
      );
      final window = ws.windowOfTab(Workspace.displayTabId(s, 2))!;

      host.emit(WindowVisibilityChanged(window.viewId, false));
      await settleSubscriptions();
      expect(s.requests.last.$1, [1]);
      expect(s.requests.last.$2, {2});

      await ws.closeWindowNow(window.viewId);
      await settleSubscriptions();
      expect(s.requests.last.$1, [1]);
      expect(s.requests.last.$2, isEmpty);
      expect(s.isClosed, isFalse);
    });

    test(
      'the display window keeps the session when its tab is gone, and its closing ends it',
      () async {
        final s = _mac('n');
        ws.openSession(s);
        final views = SessionDisplayViews.of(s)!;
        await views.openWindow(2, controls: ws.mainWindow.controls, title: 'Mac · Display 2');
        await ws.closeTab('tab-n');
        await Future<void>.delayed(Duration.zero);
        expect(s.isClosed, isFalse);
        expect(s.subscribedDisplayIds, [2]);
        await ws.closeTab(Workspace.displayTabId(s, 2));
        await Future<void>.delayed(Duration.zero);
        expect(s.isClosed, isTrue);
      },
    );
  });

  group('in the window', () {
    testWidgets('the window shows the title with the computer and the display', (tester) async {
      final a = TestSession('a');
      ws.openSession(a);
      final tab = await openDisplay(a, 2);
      final window = ws.windowOfTab(tab.id)!;
      await pumpShell(tester, ws, window);
      expect(find.text('Office · Display 2'), findsOneWidget);
      expect(host.titles[window.viewId], 'Office · Display 2');
    });
  });
}
