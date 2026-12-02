import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import 'fake_window_host.dart';
import 'pump.dart';
import 'test_session.dart';

void main() {
  late FakeWindowHost host;
  late Workspace ws;

  Future<void> setUpWorkspace({WindowCapabilities? caps}) async {
    host = FakeWindowHost(
      caps: caps ?? const WindowCapabilities(platform: 'windows', multiView: true),
    );
    host.addWindow(
      0,
      const Rect.fromLTWH(0, 0, 1000, 600),
      kind: WindowKind.main,
    );
    ws = Workspace(host: host);
    Workspace.instance = ws;
    await ws.init();
  }

  group('layout', () {
    testWidgets('home tab and session tabs sit inside the strip', (
      tester,
    ) async {
      await setUpWorkspace(caps: macChrome);
      ws.openSession(TestSession('a', peerName: 'Office PC'));
      await pumpShell(tester, ws, ws.mainWindow);
      final home = tester.getRect(find.text('Home'));
      final office = tester.getRect(find.text('Office PC'));
      expect(home.top, greaterThanOrEqualTo(0));
      expect(home.bottom, lessThanOrEqualTo(40));
      expect(office.top, greaterThanOrEqualTo(0));
      expect(office.bottom, lessThanOrEqualTo(40));
      expect(home.left, greaterThanOrEqualTo(78));
      expect(office.left, greaterThan(home.right));
    });

    testWidgets('vertical strip stacks tabs under the window buttons', (
      tester,
    ) async {
      await setUpWorkspace(caps: macChrome);
      ws.openSession(TestSession('a', peerName: 'Office PC'));
      await pumpShell(tester, ws, ws.mainWindow, position: TabBarPosition.left);
      final home = tester.getRect(find.text('Home'));
      final office = tester.getRect(find.text('Office PC'));
      expect(home.top, greaterThanOrEqualTo(40));
      expect(office.top, greaterThan(home.bottom));
      expect(office.left, lessThan(224));
      expect(find.text('content tab-a'), findsOneWidget);
    });

    testWidgets('only the active tab content is painted', (tester) async {
      await setUpWorkspace();
      ws.openSession(TestSession('a'));
      await pumpShell(tester, ws, ws.mainWindow);
      expect(find.text('content tab-a'), findsOneWidget);
      expect(find.text('content home'), findsNothing);
      expect(find.text('content home', skipOffstage: false), findsOneWidget);
      await tester.tap(find.text('Home'));
      await tester.pump();
      expect(find.text('content home'), findsOneWidget);
    });
  });

  group('rename', () {
    Future<void> pumpWithTab(WidgetTester tester) async {
      await setUpWorkspace();
      ws.openSession(TestSession('a', peerName: 'Office PC'));
      await pumpShell(tester, ws, ws.mainWindow);
    }

    testWidgets('double click edits, Enter commits', (tester) async {
      await pumpWithTab(tester);
      await tester.tap(find.text('Office PC'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('Office PC'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Billing');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Billing'), findsOneWidget);
      expect(ws.tabById('tab-a')!.title, 'Billing');
    });

    testWidgets('Escape cancels the edit', (tester) async {
      await pumpWithTab(tester);
      await tester.tap(find.text('Office PC'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('Office PC'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Something else');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(ws.tabById('tab-a')!.title, 'Office PC');
    });

    testWidgets('an empty name resets to the default title', (tester) async {
      await pumpWithTab(tester);
      ws.renameTab('tab-a', 'Custom');
      await tester.pump();
      expect(find.text('Custom'), findsOneWidget);
      await tester.tap(find.text('Custom'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('Custom'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(ws.tabById('tab-a')!.title, 'Office PC');
      expect(find.text('Office PC'), findsOneWidget);
    });

    testWidgets('context menu offers Rename', (tester) async {
      await pumpWithTab(tester);
      await tester.tap(find.text('Office PC'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      expect(find.text('Rename'), findsOneWidget);
      expect(find.text('Close'), findsOneWidget);
      await tester.tap(find.text('Rename'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('context menu gives the toolbar back to a session that hid it', (tester) async {
      await pumpWithTab(tester);
      final session = ws.tabById('tab-a')!.session!;
      await tester.tap(find.text('Office PC'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      // Nothing to give back while the toolbar is there.
      expect(find.text('Show toolbar'), findsNothing);
      await tester.tapAt(const Offset(5, 590));
      await tester.pumpAndSettle();

      SessionViewState.of(session).toolbarHidden = true;
      await tester.tap(find.text('Office PC'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show toolbar'));
      await tester.pumpAndSettle();
      expect(SessionViewState.of(session).toolbarHidden, isFalse);
    });

    testWidgets('the home tab cannot be renamed', (tester) async {
      await pumpWithTab(tester);
      await tester.tap(find.text('Home'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('Home'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
    });
  });

  group('closing tabs', () {
    testWidgets('close button ends the session', (tester) async {
      await setUpWorkspace();
      final s = TestSession('a', peerName: 'Office PC');
      ws.openSession(s);
      await pumpShell(tester, ws, ws.mainWindow);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(s.closed, isTrue);
      expect(ws.mainWindow.tabs.map((t) => t.id), ['home']);
    });

    testWidgets('middle click closes a tab', (tester) async {
      await setUpWorkspace();
      final s = TestSession('a', peerName: 'Office PC');
      ws.openSession(s);
      await pumpShell(tester, ws, ws.mainWindow);
      await tester.tap(find.text('Office PC'), buttons: kMiddleMouseButton);
      await tester.pumpAndSettle();
      expect(s.closed, isTrue);
    });
  });

  group('dragging', () {
    Future<void> setUpTwoTabs(WidgetTester tester) async {
      await setUpWorkspace(caps: macChrome);
      ws
        ..openSession(TestSession('a', peerName: 'Alpha'))
        ..openSession(TestSession('b', peerName: 'Beta'))
        ..openSession(TestSession('c', peerName: 'Gamma'));
      await pumpShell(tester, ws, ws.mainWindow);
    }

    List<String> order() => ws.mainWindow.tabs.map((t) => t.id).toList();

    testWidgets('dragging inside the strip reorders live', (tester) async {
      await setUpTwoTabs(tester);
      final alpha = tester.getCenter(find.text('Alpha'));
      final gamma = tester.getCenter(find.text('Gamma'));
      host.pointer = alpha;
      final g = await tester.startGesture(alpha);
      await g.moveBy(const Offset(20, 0));
      host.pointer = gamma;
      await g.moveTo(gamma);
      await tester.pump();
      await tester.pump();
      expect(ws.drag.active, isTrue);
      expect(order(), ['home', 'tab-b', 'tab-c', 'tab-a']);
      await g.up();
      await tester.pumpAndSettle();
      expect(ws.drag.active, isFalse);
      expect(order(), ['home', 'tab-b', 'tab-c', 'tab-a']);
      expect(ws.windows, hasLength(1));
    });

    testWidgets('the home tab cannot be dragged', (tester) async {
      await setUpTwoTabs(tester);
      final home = tester.getCenter(find.text('Home'));
      final g = await tester.startGesture(home);
      await g.moveBy(const Offset(300, 0));
      await tester.pump();
      expect(ws.drag.active, isFalse);
      await g.up();
    });

    testWidgets('releasing outside every window opens a new window', (
      tester,
    ) async {
      await setUpTwoTabs(tester);
      host.pointer = tester.getCenter(find.text('Beta'));
      final g = await tester.startGesture(tester.getCenter(find.text('Beta')));
      await g.moveBy(const Offset(10, 0));
      host.pointer = const Offset(1500, 400); // outside the 1000x600 window
      await g.moveTo(const Offset(990, 590));
      await tester.pump();
      await tester.pump();
      expect(ws.drag.resolution.kind.name, 'newWindow');
      expect(host.ghostVisible, isTrue);
      await g.up();
      await tester.pumpAndSettle();
      expect(ws.windows, hasLength(2));
      expect(ws.windows.last.tabs.single.id, 'tab-b');
      expect(order(), ['home', 'tab-a', 'tab-c']);
      expect(host.ghostVisible, isFalse);
      // The pointer ends up over the new window's first tab.
      final created = host.windows.firstWhere(
        (w) => w.viewId == ws.windows.last.viewId,
      );
      expect(created.content.left, closeTo(1500 - (78 + 70), 0.01));
      expect(created.content.top, closeTo(400 - 20, 0.01));
    });

    testWidgets('the new window is placed in screen units of a scaled window', (
      tester,
    ) async {
      // A Windows-like window at 200% scale: screen units are physical pixels.
      host = FakeWindowHost(
        caps: const WindowCapabilities(
          platform: 'windows',
          multiView: true,
          chromeHeight: 40,
        ),
      );
      host.addWindow(
        0,
        const Rect.fromLTWH(0, 0, 2000, 1200),
        kind: WindowKind.main,
        scale: 2,
      );
      ws = Workspace(host: host);
      Workspace.instance = ws;
      await ws.init();
      ws
        ..openSession(TestSession('a', peerName: 'Alpha'))
        ..openSession(TestSession('b', peerName: 'Beta'));
      await pumpShell(tester, ws, ws.mainWindow);

      final beta = tester.getCenter(find.text('Beta'));
      host.pointer = beta * 2;
      final g = await tester.startGesture(beta);
      await g.moveBy(const Offset(10, 0));
      host.pointer = const Offset(3000, 800);
      await g.moveTo(const Offset(990, 590));
      await tester.pump();
      await tester.pump();
      await g.up();
      await tester.pumpAndSettle();
      final created = host.windows.firstWhere(
        (w) => w.viewId == ws.windows.last.viewId,
      );
      // 70 logical pixels in x and half the 40 pixel strip in y, doubled.
      expect(created.content.left, closeTo(3000 - 140, 0.01));
      expect(created.content.top, closeTo(800 - 40, 0.01));
    });

    testWidgets('releasing over another window moves the tab there', (
      tester,
    ) async {
      await setUpTwoTabs(tester);
      host.addWindow(7, const Rect.fromLTWH(1100, 50, 800, 500));
      final other = WindowState(viewId: 7, isMain: false, host: host);
      ws.windows.add(other);
      other.tabs.add(
        TabState(
          id: 'x',
          kind: TabKind.session,
          session: TestSession('x', peerName: 'Other'),
          title: 'Other',
        ),
      );
      other.activeTabId = 'x';

      host.pointer = tester.getCenter(find.text('Beta'));
      final g = await tester.startGesture(tester.getCenter(find.text('Beta')));
      await g.moveBy(const Offset(10, 0));
      // The middle of the other window's content area, not its tab strip.
      host.pointer = const Offset(1500, 350);
      await g.moveTo(const Offset(995, 300));
      await tester.pump();
      await tester.pump();
      expect(ws.drag.mergeTargetViewId, 7);
      await g.up();
      await tester.pumpAndSettle();
      expect(other.tabs.map((t) => t.id), ['x', 'tab-b']);
      expect(other.activeTabId, 'tab-b');
      expect(order(), ['home', 'tab-a', 'tab-c']);
      expect(host.calls, contains('focus:7'));
    });

    testWidgets('Escape cancels a drag', (tester) async {
      await setUpTwoTabs(tester);
      host.pointer = tester.getCenter(find.text('Beta'));
      final g = await tester.startGesture(tester.getCenter(find.text('Beta')));
      await g.moveBy(const Offset(10, 0));
      // Reorder first, then leave the window; Escape must restore the order.
      host.pointer = tester.getCenter(find.text('Gamma'));
      await g.moveTo(tester.getCenter(find.text('Gamma')));
      await tester.pump();
      await tester.pump();
      expect(order(), ['home', 'tab-a', 'tab-c', 'tab-b']);
      host.pointer = const Offset(1500, 400);
      await g.moveTo(const Offset(990, 590));
      await tester.pump();
      expect(ws.drag.active, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(ws.drag.active, isFalse);
      await g.up();
      await tester.pumpAndSettle();
      expect(ws.windows, hasLength(1));
      expect(order(), ['home', 'tab-a', 'tab-b', 'tab-c']);
    });
  });

  group('recording dot', () {
    final dot = find.byWidgetPredicate((w) => w is KdStatusDot && w.tone == KdTone.danger);

    testWidgets('a tab shows a red dot only while its session is recorded', (tester) async {
      await setUpWorkspace();
      final session = MockRemoteSession(
        options: const MockOptions.test(),
        sessionId: 'rec',
        peerId: 'office-pc',
        peerName: 'Office PC',
      );
      addTearDown(session.close);
      ws.openSession(session, title: 'Office PC');
      await pumpShell(tester, ws, ws.mainWindow);
      expect(dot, findsNothing);

      await session.startRecording('office.kdvr');
      await tester.pump();
      await tester.pump();
      expect(dot, findsOneWidget);
      expect(
        find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Recording'),
        findsOneWidget,
      );

      await session.stopRecording();
      await tester.pump();
      await tester.pump();
      expect(dot, findsNothing);
    });

    testWidgets('sessions without the assistance interface show no dot', (tester) async {
      await setUpWorkspace();
      ws.openSession(TestSession('a', peerName: 'Office PC'));
      await pumpShell(tester, ws, ws.mainWindow);
      expect(dot, findsNothing);
    });
  });
  group('unread chat dot', () {
    final dot = find.byWidgetPredicate((w) => w is KdStatusDot && w.tone == KdTone.accent);

    MockRemoteSession newSession() => MockRemoteSession(
      options: const MockOptions.test(),
      sessionId: 'chat',
      peerId: 'office-pc',
      peerName: 'Office PC',
    );

    testWidgets('a tab shows a dot while messages from the other side are unread', (tester) async {
      await setUpWorkspace();
      final session = newSession();
      addTearDown(session.close);
      ws.openSession(session, title: 'Office PC');
      await pumpShell(tester, ws, ws.mainWindow);
      expect(dot, findsNothing);

      session.simulateRemoteChat('Are you there?');
      await tester.pump();
      await tester.pump();
      expect(dot, findsOneWidget);
      expect(
        find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'New messages'),
        findsOneWidget,
      );

      // Reading them (the chat panel marks everything as seen) clears it.
      SessionViewState.of(session).chatOpen = true;
      await tester.pump();
      expect(dot, findsNothing);
    });

    testWidgets('messages you wrote yourself do not count', (tester) async {
      await setUpWorkspace();
      final session = newSession();
      addTearDown(session.close);
      ws.openSession(session, title: 'Office PC');
      await pumpShell(tester, ws, ws.mainWindow);
      await session.chat.send('On my way');
      await tester.pump();
      await tester.pump();
      expect(dot, findsNothing);
    });

    testWidgets('an open chat panel in a tab that is not in front still shows it', (tester) async {
      await setUpWorkspace();
      final session = newSession();
      addTearDown(session.close);
      ws.openSession(session, title: 'Office PC');
      // Another tab comes to the front.
      ws.openSession(TestSession('other', peerName: 'Other'), title: 'Other');
      await pumpShell(tester, ws, ws.mainWindow);
      SessionViewState.of(session).chatOpen = true;
      session.simulateRemoteChat('Hello');
      await tester.pump();
      await tester.pump();
      expect(dot, findsOneWidget);
    });
  });
}
