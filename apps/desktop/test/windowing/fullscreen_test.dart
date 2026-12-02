import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/windowing/tab_strip.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../features/session/_harness.dart' show FakeRemoteSession;
import 'fake_window_host.dart';
import 'pump.dart';

// Esc as the other computer is told about it: the USB usage 0x70029.
const _escape = 458793;

void main() {
  late FakeWindowHost host;
  late Workspace ws;

  Future<void> setUpWorkspace(
    WidgetTester tester, {
    WindowCapabilities caps = const WindowCapabilities(platform: 'windows', multiView: true),
  }) async {
    host = FakeWindowHost(caps: caps);
    host.addWindow(0, const Rect.fromLTWH(0, 0, 1000, 600), kind: WindowKind.main);
    ws = Workspace(host: host);
    Workspace.instance = ws;
    await ws.init();
    host.emit(const WindowFocusChanged(0, true));
    await tester.pump();
  }

  /// What the native layer does when the window goes full screen or leaves it.
  Future<void> setFullscreen(WidgetTester tester, bool value) async {
    host.emit(WindowFullscreenChanged(0, value));
    // One frame for the event to arrive, one to build what it changed.
    await tester.pump();
    await tester.pump();
  }

  Future<TestGesture> mouse(WidgetTester tester, Offset at) async {
    final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: at);
    addTearDown(g.removePointer);
    await tester.pump();
    return g;
  }

  late FakeRemoteSession session;

  /// A window in full screen that shows a session.
  Future<void> pumpSessionShell(WidgetTester tester, {Size size = const Size(1000, 600)}) async {
    await setUpWorkspace(tester);
    session = FakeRemoteSession();
    ws.openSession(session);
    await pumpShell(
      tester,
      ws,
      ws.mainWindow,
      size: size,
      tabBuilder: (context, tab) =>
          tab.session == null ? const SizedBox() : SessionPage(session: tab.session!),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await setFullscreen(tester, true);
  }

  final strip = find.byType(TabStrip);
  double stripTop(WidgetTester tester) => tester.getTopLeft(strip).dy;
  double stripLeft(WidgetTester tester) => tester.getTopLeft(strip).dx;
  const slide = Duration(milliseconds: 400);
  final content = find.text('content home');

  group('the tab strip in full screen', () {
    testWidgets('is put away, and the picture fills the window', (tester) async {
      await setUpWorkspace(tester);
      await pumpShell(tester, ws, ws.mainWindow);
      expect(stripTop(tester), 0);
      final windowed = tester.getCenter(content).dy;
      expect(windowed, 320); // the strip's 40 above the middle of the 600

      await setFullscreen(tester, true);
      await tester.pump(slide);
      expect(stripTop(tester), -40);
      expect(tester.getCenter(content).dy, 300);

      await setFullscreen(tester, false);
      await tester.pump(slide);
      expect(stripTop(tester), 0);
      expect(tester.getCenter(content).dy, windowed);
    });

    testWidgets('slides out when the pointer rests at the very top, and back when it leaves', (
      tester,
    ) async {
      await setUpWorkspace(tester);
      await pumpShell(tester, ws, ws.mainWindow);
      await setFullscreen(tester, true);
      await tester.pump(slide);
      final g = await mouse(tester, const Offset(500, 300));

      await g.moveTo(const Offset(500, 1));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(slide);
      expect(stripTop(tester), -40, reason: 'not yet: it has to rest');

      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump(slide);
      expect(stripTop(tester), 0);
      // It slid over the picture; the picture did not move.
      expect(tester.getCenter(content).dy, 300);

      // On the strip it stays, as long as the pointer does.
      await g.moveTo(const Offset(400, 20));
      await tester.pump(const Duration(seconds: 2));
      expect(stripTop(tester), 0);

      // Away from it, it goes after a moment.
      await g.moveTo(const Offset(500, 300));
      await tester.pump(const Duration(milliseconds: 200));
      expect(stripTop(tester), 0);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(slide);
      expect(stripTop(tester), -40);
    });

    testWidgets('a pointer that only passes the edge does not bring it out', (tester) async {
      await setUpWorkspace(tester);
      await pumpShell(tester, ws, ws.mainWindow);
      await setFullscreen(tester, true);
      final g = await mouse(tester, const Offset(500, 300));
      await g.moveTo(const Offset(500, 2));
      await tester.pump(const Duration(milliseconds: 100));
      await g.moveTo(const Offset(500, 300));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(slide);
      expect(stripTop(tester), -40);
    });

    testWidgets('the tabs can be used while it is out', (tester) async {
      await setUpWorkspace(tester);
      ws.openSession(FakeRemoteSession());
      await pumpShell(tester, ws, ws.mainWindow);
      await setFullscreen(tester, true);
      final g = await mouse(tester, const Offset(500, 1));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(slide);
      expect(stripTop(tester), 0);
      await g.moveTo(tester.getCenter(find.text('Home')));
      await g.down(tester.getCenter(find.text('Home')));
      await g.up();
      await tester.pump();
      expect(ws.mainWindow.activeTabId, homeTabId);
    });

    testWidgets('a vertical strip comes from the left edge', (tester) async {
      await setUpWorkspace(tester);
      await pumpShell(tester, ws, ws.mainWindow, position: TabBarPosition.left);
      expect(stripLeft(tester), 0);
      await setFullscreen(tester, true);
      await tester.pump(slide);
      expect(stripLeft(tester), -TabStrip.verticalWidth);
      expect(tester.getCenter(content).dx, 500);

      final g = await mouse(tester, const Offset(500, 300));
      // The top edge is not its edge.
      await g.moveTo(const Offset(500, 1));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(slide);
      expect(stripLeft(tester), -TabStrip.verticalWidth);

      await g.moveTo(const Offset(1, 300));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(slide);
      expect(stripLeft(tester), 0);
    });

    testWidgets('does not move or zoom the window any more, where it is the title bar', (
      tester,
    ) async {
      await setUpWorkspace(tester, caps: macChrome);
      await pumpShell(tester, ws, ws.mainWindow);
      // Windowed, an empty place of the strip is the title bar.
      const empty = Offset(700, 20);
      await tester.tapAt(empty);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(empty);
      await tester.pump();
      expect(host.calls, contains('zoom:0'));
      host.calls.clear();

      await setFullscreen(tester, true);
      final g = await mouse(tester, const Offset(700, 1));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(slide);
      expect(stripTop(tester), 0);
      await g.moveTo(empty);
      await tester.tapAt(empty);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(empty);
      await tester.pump();
      expect(host.calls.where((c) => c.startsWith('zoom') || c.startsWith('drag')), isEmpty);
    });

    testWidgets('comes back when the system leaves full screen', (tester) async {
      await setUpWorkspace(tester);
      await pumpShell(tester, ws, ws.mainWindow);
      await setFullscreen(tester, true);
      await setFullscreen(tester, false);
      await tester.pump(slide);
      expect(stripTop(tester), 0);
      expect(find.byKey(const ValueKey('window-fullscreen-hint')), findsNothing);
    });

    testWidgets('the page keeps its state when full screen comes and goes', (tester) async {
      await setUpWorkspace(tester);
      final s = FakeRemoteSession();
      ws.openSession(s);
      await pumpShell(
        tester,
        ws,
        ws.mainWindow,
        tabBuilder: (context, tab) =>
            tab.session == null ? const SizedBox() : SessionPage(session: tab.session!),
      );
      final before = tester.state(find.byType(SessionPage));
      await setFullscreen(tester, true);
      await tester.pump(slide);
      expect(tester.state(find.byType(SessionPage)), same(before));
      await setFullscreen(tester, false);
      await tester.pump(slide);
      expect(tester.state(find.byType(SessionPage)), same(before));
    });
  });

  group('leaving full screen', () {
    Future<void> pressEscape(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await tester.pump();
    }

    bool leftFullscreen() => host.calls.contains('fullscreen:0:false');

    testWidgets('Esc twice does, and the first Esc reaches the other computer as usual', (
      tester,
    ) async {
      await pumpSessionShell(tester);
      await pressEscape(tester);
      expect(leftFullscreen(), isFalse);
      expect(session.log, containsAllInOrder(['key $_escape down', 'key $_escape up']));

      await tester.pump(const Duration(milliseconds: 300));
      await pressEscape(tester);
      expect(leftFullscreen(), isTrue);
      // The pair is one press for the other computer.
      expect(session.count('key $_escape down'), 1);
      expect(session.count('key $_escape up'), 1);
    });

    testWidgets('two Esc more than a second apart do not', (tester) async {
      await pumpSessionShell(tester);
      await pressEscape(tester);
      await tester.pump(const Duration(milliseconds: 1100));
      await pressEscape(tester);
      expect(leftFullscreen(), isFalse);
      expect(session.count('key $_escape down'), 2);

      // The second one began a new pair.
      await tester.pump(const Duration(milliseconds: 400));
      await pressEscape(tester);
      expect(leftFullscreen(), isTrue);
    });

    testWidgets('a held Esc is one press', (tester) async {
      await pumpSessionShell(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(leftFullscreen(), isFalse);
    });

    testWidgets('Esc with another key held does not count', (tester) async {
      await pumpSessionShell(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await pressEscape(tester);
      await pressEscape(tester);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(leftFullscreen(), isFalse);
    });

    testWidgets('Esc is nobody\'s business when the window is not in full screen', (
      tester,
    ) async {
      await pumpSessionShell(tester);
      await setFullscreen(tester, false);
      await pressEscape(tester);
      await pressEscape(tester);
      expect(host.calls.where((c) => c.startsWith('fullscreen')), isEmpty);
      expect(session.count('key $_escape down'), 2);
    });

    testWidgets('the exit button of the toolbar does, and it says how else', (tester) async {
      await pumpSessionShell(tester);
      expect(find.byTooltip('Exit full screen\nOr press Esc twice.'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(SessionToolbar),
          matching: find.byIcon(Icons.fullscreen_exit_rounded),
        ),
      );
      await tester.pump();
      expect(leftFullscreen(), isTrue);
    });

    testWidgets('the system leaving full screen takes the window out of it at once', (
      tester,
    ) async {
      await pumpSessionShell(tester);
      await pressEscape(tester);
      await setFullscreen(tester, false);
      await tester.pump(slide);
      expect(stripTop(tester), 0);
      // The pair that was begun is over: a new Esc starts again.
      await setFullscreen(tester, true);
      await pressEscape(tester);
      expect(leftFullscreen(), isFalse);
    });
  });

  group('the top edge of a window in full screen with a session', () {
    double toolbarOpacity(WidgetTester tester) => tester
        .widget<AnimatedOpacity>(
          find
              .ancestor(of: find.byType(SessionToolbar), matching: find.byType(AnimatedOpacity))
              .first,
        )
        .opacity;

    testWidgets('belongs to the strip at the very edge and to the toolbar just below', (
      tester,
    ) async {
      await pumpSessionShell(tester);
      // The first seconds show the toolbar; let them pass.
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(slide);
      expect(toolbarOpacity(tester), 0);
      final g = await mouse(tester, const Offset(500, 300));

      // At the edge, in the middle where the toolbar's handle is: the strip.
      await g.moveTo(const Offset(500, 1));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(slide);
      expect(stripTop(tester), 0);
      expect(toolbarOpacity(tester), 0);

      // Back in the picture, and then a little below the edge: the toolbar.
      await g.moveTo(const Offset(500, 300));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(slide);
      expect(stripTop(tester), -40);
      await g.moveTo(const Offset(500, 9));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(slide);
      expect(toolbarOpacity(tester), 1);
      expect(stripTop(tester), -40);
    });

    testWidgets('the picture still gets the pointer along the very top', (tester) async {
      // A window of the picture's shape, so that the picture reaches the edge.
      await pumpSessionShell(tester, size: const Size(1280, 720));
      await tester.pump(const Duration(seconds: 4));
      final g = await mouse(tester, const Offset(300, 300));
      await g.moveTo(const Offset(300, 1));
      await g.down(const Offset(300, 1));
      await g.up();
      await tester.pump();
      expect(session.log, contains('button left down'));
    });
  });

  group('the note about leaving', () {
    final hint = find.byKey(const ValueKey('window-fullscreen-hint'));
    double opacity(WidgetTester tester) => tester
        .widget<AnimatedOpacity>(find.ancestor(of: hint, matching: find.byType(AnimatedOpacity)))
        .opacity;

    testWidgets('shows for a few seconds after entering full screen', (tester) async {
      await setUpWorkspace(tester);
      await pumpShell(tester, ws, ws.mainWindow);
      expect(hint, findsNothing);
      await setFullscreen(tester, true);
      await tester.pump(slide);
      expect(opacity(tester), 1);
      expect(find.text('Press Esc twice to exit full screen'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(opacity(tester), 1);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(slide);
      expect(opacity(tester), 0);
    });

    testWidgets('on a session it names the toolbar button too', (tester) async {
      await setUpWorkspace(tester);
      ws.openSession(FakeRemoteSession());
      await pumpShell(tester, ws, ws.mainWindow);
      await setFullscreen(tester, true);
      await tester.pump(slide);
      expect(
        find.text('Press Esc twice, or use the toolbar button, to exit full screen'),
        findsOneWidget,
      );
    });

    testWidgets('speaks Chinese, in dark, in a small window, without overflow', (tester) async {
      await setUpWorkspace(tester);
      ws.openSession(FakeRemoteSession());
      await pumpShell(
        tester,
        ws,
        ws.mainWindow,
        size: const Size(360, 640),
        locale: const Locale('zh'),
        brightness: Brightness.dark,
      );
      await setFullscreen(tester, true);
      await tester.pump(slide);
      expect(find.text('按两次 Esc，或点工具栏上的按钮，退出全屏'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('does not take clicks', (tester) async {
      await setUpWorkspace(tester);
      await pumpShell(
        tester,
        ws,
        ws.mainWindow,
        tabBuilder: (context, tab) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => host.calls.add('tapped'),
          child: const SizedBox.expand(),
        ),
      );
      await setFullscreen(tester, true);
      await tester.pump(slide);
      await tester.tapAt(tester.getCenter(hint));
      expect(host.calls, contains('tapped'));
    });
  });
}
