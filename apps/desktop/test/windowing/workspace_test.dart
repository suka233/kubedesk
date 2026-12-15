import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import 'fake_window_host.dart';
import 'test_session.dart';

void main() {
  late FakeWindowHost host;
  late Workspace ws;

  setUp(() async {
    host = FakeWindowHost();
    host.addWindow(
      0,
      const Rect.fromLTWH(0, 0, 1100, 720),
      kind: WindowKind.main,
    );
    ws = Workspace(host: host);
    Workspace.instance = ws;
    await ws.init();
  });

  List<String> ids(WindowState w) => w.tabs.map((t) => t.id).toList();

  test('starts with the home tab in the main window', () {
    expect(ws.windows, hasLength(1));
    expect(ws.mainWindow.isMain, isTrue);
    expect(ids(ws.mainWindow), ['home']);
    expect(ws.mainWindow.activeTab!.kind, TabKind.home);
    expect(ws.mainWindow.tabs.first.isHome, isTrue);
  });

  test('a tab is titled with the name of the peer, or its ID when the name adds nothing', () {
    expect(ws.openSession(TestSession('a', peerName: 'Office PC')).title, 'Office PC');
    // `TestSession` has the peer ID `peer-b`.
    expect(ws.openSession(TestSession('b', peerName: 'peer-b')).title, 'peer-b');
    expect(ws.openSession(TestSession('c', peerName: '')).title, 'peer-c');
    // A title that is given explicitly wins.
    expect(ws.openSession(TestSession('d'), title: 'Mine').title, 'Mine');
  });

  test('openSession adds and activates a tab in the main window', () {
    final tab = ws.openSession(TestSession('a'));
    expect(ids(ws.mainWindow), ['home', 'tab-a']);
    expect(ws.mainWindow.activeTabId, tab.id);
    expect(ws.windowOfTab('tab-a'), ws.mainWindow);
  });

  test('reorderTab keeps the home tab first', () {
    ws
      ..openSession(TestSession('a'))
      ..openSession(TestSession('b'))
      ..openSession(TestSession('c'));
    ws.reorderTab('tab-c', 0);
    expect(ids(ws.mainWindow), ['home', 'tab-c', 'tab-a', 'tab-b']);
    ws.reorderTab('home', 3);
    expect(ids(ws.mainWindow).first, 'home');
    ws.reorderTab('tab-c', 99);
    expect(ids(ws.mainWindow), ['home', 'tab-a', 'tab-b', 'tab-c']);
  });

  test('closeTab ends the session and never closes the home tab', () async {
    final s = TestSession('a');
    ws.openSession(s);
    await ws.closeTab('home');
    expect(ids(ws.mainWindow), ['home', 'tab-a']);
    await ws.closeTab('tab-a');
    expect(ids(ws.mainWindow), ['home']);
    expect(s.closed, isTrue);
    expect(ws.mainWindow.activeTabId, 'home');
  });

  test('detachTab creates a window holding the tab', () async {
    ws
      ..openSession(TestSession('a'))
      ..openSession(TestSession('b'));
    final w = await ws.detachTab('tab-b', topLeft: const Offset(300, 200));
    expect(w, isNotNull);
    expect(w!.isMain, isFalse);
    expect(ids(w), ['tab-b']);
    expect(ids(ws.mainWindow), ['home', 'tab-a']);
    expect(ws.windows, hasLength(2));
    expect(host.windows.first.content.topLeft, const Offset(300, 200));
  });

  test(
    'detaching the only tab of a secondary window moves that window',
    () async {
      ws
        ..openSession(TestSession('a'))
        ..openSession(TestSession('b'));
      final w = (await ws.detachTab('tab-b', topLeft: const Offset(300, 200)))!;
      final again = await ws.detachTab('tab-b', topLeft: const Offset(50, 60));
      expect(again, same(w));
      expect(ws.windows, hasLength(2));
      expect(host.calls, contains('move:${w.viewId}:50,60'));
    },
  );

  test('moveTab into another window; the emptied window closes', () async {
    ws
      ..openSession(TestSession('a'))
      ..openSession(TestSession('b'));
    final w = (await ws.detachTab('tab-b'))!;
    await ws.moveTab('tab-b', ws.mainWindow.viewId);
    expect(ids(ws.mainWindow), ['home', 'tab-a', 'tab-b']);
    expect(ws.mainWindow.activeTabId, 'tab-b');
    expect(ws.windows, hasLength(1));
    expect(host.calls, contains('close:${w.viewId}'));
  });

  test('moveTab at an index; never before the home tab', () async {
    ws
      ..openSession(TestSession('a'))
      ..openSession(TestSession('b'));
    final w = (await ws.detachTab('tab-b'))!;
    await ws.moveTab('tab-b', ws.mainWindow.viewId, index: 0);
    expect(ids(ws.mainWindow), ['home', 'tab-b', 'tab-a']);
    expect(ws.windows.contains(w), isFalse);
  });

  test('moving a session tab keeps the same session object', () async {
    final s = TestSession('a');
    ws
      ..openSession(s)
      ..openSession(TestSession('b'));
    final tab = ws.tabById('tab-a')!;
    final w = (await ws.detachTab('tab-a'))!;
    expect(ws.tabById('tab-a'), same(tab));
    expect(ws.tabById('tab-a')!.session, same(s));
    expect(ws.windowOfTab('tab-a'), w);
  });

  test(
    'closing the last tab of a secondary window closes the window',
    () async {
      ws
        ..openSession(TestSession('a'))
        ..openSession(TestSession('b'));
      final w = (await ws.detachTab('tab-b'))!;
      await ws.closeTab('tab-b');
      expect(ws.windows, hasLength(1));
      expect(host.calls, contains('close:${w.viewId}'));
    },
  );

  test('closeOtherTabs keeps the chosen tab and the home tab', () async {
    ws
      ..openSession(TestSession('a'))
      ..openSession(TestSession('b'))
      ..openSession(TestSession('c'));
    await ws.closeOtherTabs('tab-b');
    expect(ids(ws.mainWindow), ['home', 'tab-b']);
  });

  test('rename sets, and an empty name resets to the default title', () {
    final tab = ws.openSession(TestSession('a', peerName: 'Office PC'));
    expect(tab.title, 'Office PC');
    ws.renameTab(tab.id, '  Work  ');
    expect(tab.title, 'Work');
    expect(tab.isRenamed, isTrue);
    ws.renameTab(tab.id, '   ');
    expect(tab.title, 'Office PC');
    expect(tab.isRenamed, isFalse);
  });

  group('closing windows', () {
    test('main window without sessions quits at once', () async {
      await ws.requestCloseWindow(ws.mainWindow.viewId);
      expect(host.calls, contains('quit'));
    });

    test('main window with a live session asks first', () async {
      final s = TestSession('a');
      ws.openSession(s);
      await ws.requestCloseWindow(ws.mainWindow.viewId);
      expect(host.calls, isNot(contains('quit')));
      expect(ws.mainWindow.closeRequested, isTrue);
      expect(ws.sessionsAffectedByClosing(ws.mainWindow), 1);

      ws.cancelCloseRequest(ws.mainWindow.viewId);
      expect(ws.mainWindow.closeRequested, isFalse);

      await ws.closeWindowNow(ws.mainWindow.viewId);
      expect(s.closed, isTrue);
      expect(host.calls, contains('quit'));
    });

    test('quitting while somebody controls this computer asks first', () async {
      var hosted = 1;
      ws.hostSessionCount = () => hosted;
      await ws.requestCloseWindow(ws.mainWindow.viewId);
      expect(host.calls, isNot(contains('quit')));
      expect(ws.mainWindow.closeRequested, isTrue);
      expect(ws.sessionsAffectedByClosing(ws.mainWindow), 0);
      expect(ws.hostSessionsAffectedByClosing(ws.mainWindow), 1);

      ws.cancelCloseRequest(ws.mainWindow.viewId);
      hosted = 0;
      await ws.requestCloseWindow(ws.mainWindow.viewId);
      expect(host.calls, contains('quit'));
    });

    test('sessions that already ended do not need confirmation', () async {
      final s = TestSession(
        'a',
        state: const SessionState(SessionStateKind.closed),
      );
      ws.openSession(s);
      await ws.requestCloseWindow(ws.mainWindow.viewId);
      expect(host.calls, contains('quit'));
    });

    test(
      'secondary window with a live session asks, then closes its tabs',
      () async {
        final a = TestSession('a');
        final b = TestSession('b');
        ws
          ..openSession(a)
          ..openSession(b);
        final w = (await ws.detachTab('tab-b'))!;
        await ws.requestCloseWindow(w.viewId);
        expect(w.closeRequested, isTrue);
        expect(host.userClosedWindows, isEmpty);
        await ws.closeWindowNow(w.viewId);
        expect(host.userClosedWindows, [w.viewId]);
        expect(b.closed, isTrue);
        expect(a.closed, isFalse);
        expect(ws.windows, hasLength(1));
      },
    );

    test('a native close that bypassed us ends the sessions', () async {
      final b = TestSession('b');
      ws
        ..openSession(TestSession('a'))
        ..openSession(b);
      final w = (await ws.detachTab('tab-b'))!;
      host.emit(WindowClosed(w.viewId));
      await Future<void>.delayed(Duration.zero);
      expect(b.closed, isTrue);
      expect(ws.windows, hasLength(1));
    });
  });

  group('aux windows', () {
    test('open, close and onClosed callback', () async {
      var closed = 0;
      final id = await ws.openAuxWindow(
        title: 'Request',
        size: const Size(400, 300),
        builder: (_) => throw UnimplementedError(),
        onClosed: () => closed++,
      );
      expect(ws.auxWindows.containsKey(id), isTrue);
      expect(ws.windowByView(id), isNull);
      ws.closeAuxWindow(id);
      expect(ws.auxWindows, isEmpty);
      expect(closed, 1);
      expect(host.calls, contains('close:$id'));
    });

    test('closing an aux window natively triggers onClosed once', () async {
      var closed = 0;
      final id = await ws.openAuxWindow(
        title: 'Request',
        size: const Size(400, 300),
        builder: (_) => throw UnimplementedError(),
        onClosed: () => closed++,
      );
      host.emit(WindowCloseRequested(id));
      await Future<void>.delayed(Duration.zero);
      expect(closed, 1);
      expect(ws.auxWindows, isEmpty);
    });
  });

  test('a window that was in full screen before the interface started is in it', () async {
    final restored = FakeWindowHost();
    restored.windows.add(
      const ScreenWindow(
        viewId: 0,
        kind: WindowKind.main,
        frame: Rect.fromLTWH(0, 0, 1728, 1084),
        content: Rect.fromLTWH(0, 0, 1728, 1084),
        fullscreen: true,
      ),
    );
    final workspace = Workspace(host: restored);
    await workspace.init();
    expect(workspace.mainWindow.fullscreen.value, isTrue);
    workspace.dispose();
    // And one that was not, is not.
    expect(ws.mainWindow.fullscreen.value, isFalse);
  });

  test('focus and fullscreen events update the window state', () async {
    host.emit(const WindowFocusChanged(0, false));
    host.emit(const WindowFullscreenChanged(0, true));
    await Future<void>.delayed(Duration.zero);
    expect(ws.mainWindow.focused.value, isFalse);
    expect(ws.mainWindow.fullscreen.value, isTrue);
  });
}
