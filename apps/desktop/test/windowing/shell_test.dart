import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/windowing/shortcuts.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import 'fake_window_host.dart';
import 'pump.dart';
import 'test_session.dart';

void main() {
  late FakeWindowHost host;
  late Workspace ws;

  Future<void> setUpWorkspace({
    WindowCapabilities caps = const WindowCapabilities(
      platform: 'windows',
      multiView: true,
    ),
  }) async {
    host = FakeWindowHost(caps: caps);
    host.addWindow(
      0,
      const Rect.fromLTWH(0, 0, 1000, 600),
      kind: WindowKind.main,
    );
    ws = Workspace(host: host);
    Workspace.instance = ws;
    await ws.init();
  }

  test(
    'normal quit installs after session shutdown and an update restart skips the quit install',
    () async {
      for (final restart in [false, true]) {
        final calls = <String>[];
        final host = FakeWindowHost();
        final workspace = Workspace(
          host: host,
          beginExit: () => calls.add('begin'),
          stopSessions: () async => calls.add('stop'),
          installOnExit: () async {
            expect(host.calls, isNot(contains('quit')));
            calls.add('install');
          },
        );
        await workspace.init();
        try {
          if (restart) {
            await workspace.quitForUpdate();
          } else {
            await workspace.closeWindowNow(workspace.mainWindow.viewId);
          }
          expect(calls, restart ? ['stop'] : ['begin', 'stop', 'install']);
          expect(host.calls, contains('quit'));
        } finally {
          workspace.dispose();
        }
      }
    },
  );

  group('closing a window asks first when sessions would end', () {
    testWidgets('quit dialog: cancel keeps everything', (tester) async {
      await setUpWorkspace();
      final s = TestSession('a');
      ws.openSession(s);
      await pumpShell(tester, ws, ws.mainWindow);

      await ws.requestCloseWindow(ws.mainWindow.viewId);
      await tester.pumpAndSettle();
      expect(find.text('Quit KubeDesk Dev?'), findsOneWidget);
      expect(find.textContaining('1 session is still open'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text('Quit KubeDesk Dev?'), findsNothing);
      expect(ws.mainWindow.closeRequested, isFalse);
      expect(s.closed, isFalse);
      expect(host.calls, isNot(contains('quit')));
    });

    testWidgets('quit dialog: confirm ends sessions and quits', (tester) async {
      await setUpWorkspace();
      final s = TestSession('a');
      ws.openSession(s);
      await pumpShell(tester, ws, ws.mainWindow);

      await ws.requestCloseWindow(ws.mainWindow.viewId);
      await tester.pumpAndSettle();
      await tester.tap(find.text('End sessions and quit'));
      await tester.pumpAndSettle();
      expect(s.closed, isTrue);
      expect(host.calls, contains('quit'));
    });

    testWidgets('quit dialog names the people controlling this computer', (tester) async {
      await setUpWorkspace();
      var hosted = 2;
      ws.hostSessionCount = () => hosted;
      await pumpShell(tester, ws, ws.mainWindow);

      // Only hosted sessions: just that line.
      await ws.requestCloseWindow(ws.mainWindow.viewId);
      await tester.pumpAndSettle();
      expect(find.text('Quit KubeDesk Dev?'), findsOneWidget);
      expect(
        find.text('2 people are controlling this computer. Quitting disconnects them.'),
        findsOneWidget,
      );
      expect(find.textContaining('still open'), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      // Both kinds: both lines.
      hosted = 1;
      ws.openSession(TestSession('a'));
      await ws.requestCloseWindow(ws.mainWindow.viewId);
      await tester.pumpAndSettle();
      expect(find.textContaining('1 session is still open'), findsOneWidget);
      expect(
        find.text('Someone is controlling this computer. Quitting disconnects them.'),
        findsOneWidget,
      );
      await tester.tap(find.text('End sessions and quit'));
      await tester.pumpAndSettle();
      expect(host.calls, contains('quit'));
    });

    testWidgets('secondary window uses the close wording', (tester) async {
      await setUpWorkspace();
      ws
        ..openSession(TestSession('a'))
        ..openSession(TestSession('b'));
      final w = (await ws.detachTab('tab-b'))!;
      await pumpShell(tester, ws, w);

      await ws.requestCloseWindow(w.viewId);
      await tester.pumpAndSettle();
      expect(find.text('Close this window?'), findsOneWidget);
      await tester.tap(find.text('End sessions and close'));
      await tester.pumpAndSettle();
      expect(ws.windows, hasLength(1));
      expect(ws.tabById('tab-a'), isNotNull);
    });
  });

  group('tab shortcuts (macOS)', () {
    late TabShortcuts shortcuts;

    void macTest(String name, Future<void> Function(WidgetTester) body) {
      testWidgets(name, (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        try {
          await body(tester);
        } finally {
          shortcuts.uninstall();
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }

    Future<void> chord(
      WidgetTester tester,
      List<LogicalKeyboardKey> modifiers,
      LogicalKeyboardKey key,
    ) async {
      for (final m in modifiers) {
        await tester.sendKeyDownEvent(m, platform: 'macos');
      }
      await tester.sendKeyDownEvent(key, platform: 'macos');
      await tester.sendKeyUpEvent(key, platform: 'macos');
      for (final m in modifiers.reversed) {
        await tester.sendKeyUpEvent(m, platform: 'macos');
      }
    }

    macTest('Cmd+W closes the active tab but not the home tab', (tester) async {
      await setUpWorkspace();
      shortcuts = TabShortcuts(ws)..install();
      final s = TestSession('a');
      ws.openSession(s);
      await chord(tester, [
        LogicalKeyboardKey.metaLeft,
      ], LogicalKeyboardKey.keyW);
      expect(s.closed, isTrue);
      expect(ws.mainWindow.tabs.map((t) => t.id), ['home']);
      await chord(tester, [
        LogicalKeyboardKey.metaLeft,
      ], LogicalKeyboardKey.keyW);
      expect(ws.mainWindow.tabs.map((t) => t.id), ['home']);
    });

    macTest('plain Ctrl+W is left for the remote machine', (tester) async {
      await setUpWorkspace();
      shortcuts = TabShortcuts(ws)..install();
      final s = TestSession('a');
      ws.openSession(s);
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
      ], LogicalKeyboardKey.keyW);
      expect(s.closed, isFalse);
      expect(ws.mainWindow.tabs, hasLength(2));
    });

    macTest('Cmd+number jumps, 9 goes to the last tab', (tester) async {
      await setUpWorkspace();
      shortcuts = TabShortcuts(ws)..install();
      ws
        ..openSession(TestSession('a'))
        ..openSession(TestSession('b'))
        ..openSession(TestSession('c'));
      await chord(tester, [
        LogicalKeyboardKey.metaLeft,
      ], LogicalKeyboardKey.digit1);
      expect(ws.mainWindow.activeTabId, 'home');
      await chord(tester, [
        LogicalKeyboardKey.metaLeft,
      ], LogicalKeyboardKey.digit3);
      expect(ws.mainWindow.activeTabId, 'tab-b');
      await chord(tester, [
        LogicalKeyboardKey.metaLeft,
      ], LogicalKeyboardKey.digit9);
      expect(ws.mainWindow.activeTabId, 'tab-c');
    });

    macTest('Ctrl+Tab and Ctrl+Shift+Tab cycle', (tester) async {
      await setUpWorkspace();
      shortcuts = TabShortcuts(ws)..install();
      ws
        ..openSession(TestSession('a'))
        ..openSession(TestSession('b'));
      // Active: tab-b (last). Next wraps to home.
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
      ], LogicalKeyboardKey.tab);
      expect(ws.mainWindow.activeTabId, 'home');
      await chord(tester, [
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.shiftLeft,
      ], LogicalKeyboardKey.tab);
      expect(ws.mainWindow.activeTabId, 'tab-b');
    });
  });

  testWidgets('without window support a tear-off tells the user instead', (
    tester,
  ) async {
    await setUpWorkspace(caps: const WindowCapabilities(platform: 'windows'));
    ws
      ..openSession(TestSession('a', peerName: 'Alpha'))
      ..openSession(TestSession('b', peerName: 'Beta'));
    await pumpShell(tester, ws, ws.mainWindow);

    final beta = tester.getCenter(find.text('Beta'));
    host.pointer = beta;
    final g = await tester.startGesture(beta);
    await g.moveBy(const Offset(10, 0));
    host.pointer = const Offset(1500, 400);
    await g.moveTo(const Offset(990, 590));
    await tester.pump();
    await tester.pump();
    expect(host.ghostVisible, isFalse);
    await g.up();
    await tester.pumpAndSettle();
    expect(ws.windows, hasLength(1));
    expect(ws.newWindowUnsupported.value, 1);
    expect(
      find.text('This system cannot open additional windows.'),
      findsOneWidget,
    );
  });
}
