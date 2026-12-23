import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/windowing/drop_target.dart';
import 'package:kubedesk_desktop/windowing/tab_strip.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import 'fake_window_host.dart';
import 'pump.dart';
import 'test_session.dart';

void main() {
  late FakeWindowHost host;
  late Workspace ws;

  Future<void> setUpWorkspace({
    WindowCapabilities caps = const WindowCapabilities(platform: 'windows', multiView: true),
  }) async {
    host = FakeWindowHost(caps: caps);
    host.addWindow(0, const Rect.fromLTWH(0, 0, 1100, 720), kind: WindowKind.main);
    ws = Workspace(host: host);
    Workspace.instance = ws;
    await ws.init();
  }

  Future<WindowState> openApp(TestSession session, {Uint8List? icon}) async {
    await ws.openAppViewWindow(session, title: 'Chrome · Remote', icon: icon, onClose: () {});
    return ws.windowOfTab(Workspace.appViewTabId(session))!;
  }

  group('the window of a remote app', () {
    testWidgets('has no tab strip, and the app has the whole window under the title bar of the '
        'system (Linux)', (tester) async {
      await setUpWorkspace(caps: const WindowCapabilities(platform: 'linux', multiView: true));
      final a = TestSession('a');
      ws.openSession(a);
      final window = await openApp(a);
      expect(window.immersive, isTrue);
      await pumpShell(tester, ws, window, size: const Size(900, 600));
      expect(find.byType(TabStrip), findsNothing);
      expect(find.byKey(const ValueKey('window-slim-title')), findsNothing);
      // The content starts at the very top, and reaches the sides and the bottom.
      final content = find.text('content app-view-a');
      expect(content, findsOneWidget);
      expect(tester.getTopLeft(find.byType(Scaffold)).dy, 0);
      expect(tester.getSize(find.byType(Scaffold)), const Size(900, 600));
      expect(tester.getCenter(content), const Offset(450, 300));
    });

    testWidgets('a window with tabs of the session keeps its strip', (tester) async {
      await setUpWorkspace();
      final a = TestSession('a');
      ws.openSession(a);
      await pumpShell(tester, ws, ws.mainWindow);
      expect(find.byType(TabStrip), findsOneWidget);
      expect(ws.mainWindow.immersive, isFalse);
    });

    testWidgets('where the window has its own title bar (macOS) a slim title takes the strip\'s '
        'place, with the app and no tabs', (tester) async {
      await setUpWorkspace(caps: macChrome);
      final a = TestSession('a');
      ws.openSession(a);
      final icon = Uint8List.fromList(const [1, 2, 3]);
      final window = await openApp(a, icon: icon);
      await pumpShell(tester, ws, window, size: const Size(900, 600));
      expect(find.byType(TabStrip), findsNothing);
      final title = find.byKey(const ValueKey('window-slim-title'));
      expect(title, findsOneWidget);
      expect(tester.getSize(title).height, 40);
      expect(
        find.descendant(of: title, matching: find.text('Chrome · Remote')),
        findsOneWidget,
      );
      // The title is in the middle, clear of the window buttons.
      expect(tester.getCenter(find.text('Chrome · Remote')).dx, closeTo(450, 60));
      expect(tester.getTopLeft(find.text('content app-view-a')).dy, greaterThanOrEqualTo(40));
    });

    testWidgets('the slim title moves the window like a title bar does', (tester) async {
      await setUpWorkspace(caps: macChrome);
      final a = TestSession('a');
      ws.openSession(a);
      final window = await openApp(a);
      await pumpShell(tester, ws, window);
      final title = find.byKey(const ValueKey('window-slim-title'));
      await tester.dragFrom(tester.getCenter(title), const Offset(40, 0));
      await tester.pump();
      expect(host.calls, contains('drag:${window.viewId}'));
      await tester.tap(title);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(title);
      await tester.pump(const Duration(seconds: 1));
      expect(host.calls, contains('zoom:${window.viewId}'));
    });

    testWidgets('full screen leaves nothing but the app, even on macOS', (tester) async {
      await setUpWorkspace(caps: macChrome);
      final a = TestSession('a');
      ws.openSession(a);
      final window = await openApp(a);
      window.fullscreen.value = true;
      await pumpShell(tester, ws, window, size: const Size(900, 600));
      expect(find.byKey(const ValueKey('window-slim-title')), findsNothing);
      expect(find.byType(TabStrip), findsNothing);
      expect(tester.getCenter(find.text('content app-view-a')), const Offset(450, 300));
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('the title of the native window is the title of the app', (tester) async {
      await setUpWorkspace();
      final a = TestSession('a');
      ws.openSession(a);
      final window = await openApp(a);
      await pumpShell(tester, ws, window);
      await tester.pump();
      expect(host.titles[window.viewId], 'Chrome · Remote');
    });

    testWidgets('another tab that gets in brings the strip back', (tester) async {
      await setUpWorkspace();
      final a = TestSession('a');
      final session = ws.openSession(a);
      final window = await openApp(a);
      window.tabs.add(session);
      window.touch();
      expect(window.immersive, isFalse);
      await pumpShell(tester, ws, window);
      expect(find.byType(TabStrip), findsOneWidget);
    });
  });

  group('the window of a remote app takes no tabs', () {
    test('a tab dragged to it is not moved there', () async {
      await setUpWorkspace();
      final a = TestSession('a');
      final b = TestSession('b');
      ws.openSession(a);
      final other = ws.openSession(b);
      final window = await openApp(a);
      await ws.moveTab(other.id, window.viewId);
      expect(window.tabs, hasLength(1));
      expect(ws.windowOfTab(other.id), ws.mainWindow);
    });

    test('the pointer over it does not offer to merge', () async {
      await setUpWorkspace();
      final a = TestSession('a');
      final b = TestSession('b');
      ws.openSession(a);
      final other = ws.openSession(b);
      final window = await openApp(a);
      final frame = host.windows.firstWhere((w) => w.viewId == window.viewId).frame;
      host.pointer = frame.center;
      await ws.drag.begin(other, ws.mainWindow.viewId);
      expect(ws.drag.mergeTargetViewId, isNull);
      expect(ws.drag.resolution.kind, DropKind.none);
      ws.drag.cancel();
    });

    test('a connection started from it goes into the main window', () async {
      await setUpWorkspace();
      final a = TestSession('a');
      ws.openSession(a);
      final window = await openApp(a);
      final opened = ws.openSession(TestSession('b'), viewId: window.viewId);
      expect(ws.windowOfTab(opened.id), ws.mainWindow);
      expect(window.tabs, hasLength(1));
    });

    test('the main window is never one', () async {
      await setUpWorkspace();
      expect(ws.mainWindow.immersive, isFalse);
    });
  });

  group('the icon of the window', () {
    test('is the app\'s picture, where there is one', () async {
      await setUpWorkspace();
      final a = TestSession('a');
      ws.openSession(a);
      final icon = Uint8List.fromList(const [137, 80, 78, 71]);
      final window = await openApp(a, icon: icon);
      await Future<void>.delayed(Duration.zero);
      expect(host.icons[window.viewId], icon);
    });

    test('is left as it is where the app has no picture', () async {
      await setUpWorkspace();
      final a = TestSession('a');
      ws.openSession(a);
      final window = await openApp(a);
      await Future<void>.delayed(Duration.zero);
      expect(host.icons.containsKey(window.viewId), isFalse);
    });
  });
}
