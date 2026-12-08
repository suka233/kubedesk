import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import 'fake_window_host.dart';
import 'test_session.dart';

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

  Future<TabState> openApp(TestSession session, {void Function()? onClose}) async {
    final opened = await ws.openAppViewWindow(
      session,
      title: 'Chrome (remote app)',
      onClose: onClose ?? () {},
    );
    expect(opened, isTrue);
    return ws.tabById(Workspace.appViewTabId(session))!;
  }

  group('opening', () {
    test('a remote app gets a window of its own that shares the session', () async {
      final a = TestSession('a');
      ws.openSession(a);
      final tab = await openApp(a);
      expect(tab.appView, isTrue);
      expect(tab.session, same(a));
      expect(tab.title, 'Chrome (remote app)');
      expect(ws.windows, hasLength(2));
      final window = ws.windowOfTab(tab.id)!;
      expect(window.isMain, isFalse);
      expect(window.tabs, [tab]);
      expect(host.calls, contains('create:${window.viewId}'));
      expect(ws.mainWindow.tabs.map((t) => t.id), ['home', 'tab-a']);
    });

    test('asking again brings its window forward, under the title it is given now', () async {
      final a = TestSession('a');
      ws.openSession(a);
      final first = await openApp(a);
      final window = ws.windowOfTab(first.id)!;
      final opened = await ws.openAppViewWindow(a, title: 'Safari (remote app)', onClose: () {});
      expect(opened, isTrue);
      expect(ws.windows, hasLength(2));
      expect(first.title, 'Safari (remote app)');
      expect(host.calls.last, 'focus:${window.viewId}');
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
      final opened = await ws.openAppViewWindow(a, title: 't', onClose: () {});
      expect(opened, isFalse);
      expect(ws.newWindowUnsupported.value, before + 1);
      expect(ws.windows, hasLength(1));
    });

    test('is not counted as a session of its own', () async {
      final a = TestSession('a');
      ws.openSession(a);
      await openApp(a);
      expect(ws.windows.expand((w) => w.sessionTabs), hasLength(1));
    });
  });

  group('closing', () {
    test('closing the window ends the app and leaves the session running', () async {
      final a = TestSession('a');
      ws.openSession(a);
      var ended = 0;
      final tab = await openApp(a, onClose: () => ended++);
      await ws.closeTab(tab.id);
      await Future<void>.delayed(Duration.zero);
      expect(ended, 1);
      expect(a.closed, isFalse);
      expect(ws.windows, hasLength(1));
    });

    test(
      'closing the tab of the session leaves the session running while the app is open',
      () async {
        final a = TestSession('a');
        final session = ws.openSession(a);
        await openApp(a);
        await ws.closeTab(session.id);
        await Future<void>.delayed(Duration.zero);
        expect(a.closed, isFalse);
      },
    );

    test('the window that is the last view of the session ends it when it closes', () async {
      final a = TestSession('a');
      final session = ws.openSession(a);
      final tab = await openApp(a);
      await ws.closeTab(session.id);
      await ws.closeTab(tab.id);
      await Future<void>.delayed(Duration.zero);
      expect(a.closed, isTrue);
    });

    test('is counted when closing a window asks whether sessions end', () async {
      final a = TestSession('a');
      final session = ws.openSession(a);
      final tab = await openApp(a);
      await ws.closeTab(session.id);
      expect(ws.sessionsAffectedByClosing(ws.windowOfTab(tab.id)!), 1);
    });
  });

  group('the tab of the session', () {
    test('is brought forward where it is, together with its window', () async {
      final a = TestSession('a');
      ws.openSession(a);
      ws.activateTab(homeTabId);
      await openApp(a);
      ws.showSessionTab(a);
      expect(ws.mainWindow.activeTabId, 'tab-a');
      expect(host.calls.last, 'focus:${ws.mainWindow.viewId}');
    });

    test('is opened again where the user closed it', () async {
      final a = TestSession('a');
      final session = ws.openSession(a);
      await openApp(a);
      await ws.closeTab(session.id);
      expect(ws.tabById('tab-a'), isNull);
      ws.showSessionTab(a);
      expect(ws.tabById('tab-a'), isNotNull);
      expect(ws.mainWindow.activeTabId, 'tab-a');
    });
  });
}
