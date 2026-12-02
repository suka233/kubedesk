import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_status.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../home/_harness.dart' as home;
import '_harness.dart';

/// A mock session that records the view-only switch.
MockRemoteSession _mock({String id = 'old', String peer = 'office-pc'}) => MockRemoteSession(
  options: const MockOptions.test(),
  sessionId: id,
  peerId: peer,
  peerName: 'Office PC',
);

Future<TestGesture> _mouse(WidgetTester tester) async {
  final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
  // Starts above the picture, in the black margin of the letterbox.
  await g.addPointer(location: const Offset(500, 4));
  addTearDown(g.removePointer);
  return g;
}

const _centre = Offset(500, 300);
const _outside = Offset(500, 4);

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

/// Lets the notice finish its fade, in and out.
Future<void> _later(WidgetTester tester, [Duration by = const Duration(milliseconds: 400)]) async {
  await tester.pump(by);
  await tester.pump(const Duration(milliseconds: 300));
}

Set<SessionPermission> _noInput() =>
    SessionPermission.values.toSet()..remove(SessionPermission.input);

const _deniedTitle = 'The other side has not allowed control';
const _viewOnlyTitle = 'View-only mode is on';

void main() {
  group('input that goes nowhere', () {
    testWidgets('a host that did not grant control: entering the picture says why, once', (
      tester,
    ) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      s.simulatePermissions(_noInput());
      await _flush(tester);
      final g = await _mouse(tester);

      await g.moveTo(_centre);
      await _flush(tester);
      expect(find.text(_deniedTitle), findsOneWidget);
      expect(find.textContaining('switch on “Keyboard and mouse”'), findsOneWidget);
      // Only the other side can change it: no button to turn anything off.
      expect(find.text('Turn off'), findsNothing);

      // It goes away on its own.
      await _later(tester, const Duration(seconds: 6));
      expect(find.text(_deniedTitle), findsNothing);

      // Moving out and in again does not repeat it ...
      await g.moveTo(_outside);
      await g.moveTo(_centre);
      await _later(tester);
      expect(find.text(_deniedTitle), findsNothing);

      // ... but a click on the picture does, every time.
      await g.down(_centre);
      await g.up();
      await _later(tester);
      expect(find.text(_deniedTitle), findsOneWidget);
      // Nothing was sent to the other side.
      expect(s.debugInputLog.where((e) => e != 'release-all'), isEmpty);
    });

    testWidgets('typing on a picture that sends nothing says so too', (tester) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      s.simulatePermissions(_noInput());
      await _flush(tester);
      final g = await _mouse(tester);
      await g.moveTo(_centre);
      await g.down(_centre);
      await g.up();
      await _later(tester, const Duration(seconds: 7));
      expect(find.text(_deniedTitle), findsNothing);

      await tester.sendKeyDownEvent(
        LogicalKeyboardKey.keyA,
        physicalKey: PhysicalKeyboardKey.keyA,
        character: 'a',
      );
      await _later(tester);
      expect(find.text(_deniedTitle), findsOneWidget);
      expect(s.debugInputLog.where((e) => e != 'release-all'), isEmpty);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA, physicalKey: PhysicalKeyboardKey.keyA);
      await _later(tester, const Duration(seconds: 7));
    });

    testWidgets('view-only mode offers to turn itself off, and then input flows', (tester) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      await s.setViewOnly(true);
      await _flush(tester);
      final g = await _mouse(tester);

      await g.moveTo(_centre);
      await _flush(tester);
      expect(find.text(_viewOnlyTitle), findsOneWidget);
      expect(find.text('Clicks and keys are not sent to the other computer.'), findsOneWidget);

      await tester.tap(find.text('Turn off'));
      await _later(tester);
      expect(s.viewOnly, isFalse);
      expect(find.text(_viewOnlyTitle), findsNothing);

      await g.down(_centre);
      await g.up();
      await _flush(tester);
      expect(s.debugInputLog, contains('button left down'));
    });

    testWidgets('the notice follows the reason: it goes when input becomes possible', (
      tester,
    ) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      s.simulatePermissions(_noInput());
      await _flush(tester);
      final g = await _mouse(tester);
      await g.moveTo(_centre);
      await _flush(tester);
      expect(find.text(_deniedTitle), findsOneWidget);

      s.simulatePermissions(SessionPermission.values.toSet());
      await _later(tester);
      expect(find.text(_deniedTitle), findsNothing);
    });

    testWidgets('a session that sends input shows no notice', (tester) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      final g = await _mouse(tester);
      await g.moveTo(_centre);
      await g.down(_centre);
      await g.up();
      await _later(tester);
      expect(find.text(_deniedTitle), findsNothing);
      expect(find.text(_viewOnlyTitle), findsNothing);
      expect(s.debugInputLog, contains('button left down'));
    });

    testWidgets('the notice reads in Chinese and dark without overflowing', (tester) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(
        tester,
        SessionPage(session: s),
        controls: FakeWindowControls(),
        size: const Size(640, 420),
        brightness: Brightness.dark,
        locale: const Locale('zh'),
      );
      await s.setViewOnly(true);
      await _flush(tester);
      final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await g.addPointer(location: const Offset(320, 4));
      addTearDown(g.removePointer);
      await g.moveTo(const Offset(320, 210));
      await _flush(tester);
      expect(find.text('当前是仅查看模式'), findsOneWidget);
      expect(find.text('关闭仅查看'), findsOneWidget);
      expect(tester.takeException(), isNull);

      s.simulatePermissions(_noInput());
      await _later(tester, const Duration(seconds: 7));
      await g.moveTo(const Offset(320, 4));
      await g.moveTo(const Offset(320, 210));
      await g.down(const Offset(320, 210));
      await g.up();
      await _later(tester);
      expect(find.text('对方没有授予键盘和鼠标权限'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('the toolbar handle', () {
    double handleOpacity(WidgetTester tester) => tester
        .widget<AnimatedOpacity>(
          find.ancestor(
            of: find.byKey(const ValueKey('session-toolbar-handle')),
            matching: find.byType(AnimatedOpacity),
          ),
        )
        .opacity;

    testWidgets('shows while the toolbar is hidden and gives way to it', (tester) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      // The toolbar is shown for the first seconds.
      expect(handleOpacity(tester), 0);
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 300));
      expect(handleOpacity(tester), 1);

      final g = await _mouse(tester);
      // Resting on the handle (the middle of the top edge) brings the toolbar.
      await g.moveTo(const Offset(500, 7));
      await _later(tester);
      expect(handleOpacity(tester), 0);
      await g.moveTo(_centre);
      await _later(tester, const Duration(seconds: 2));
      expect(handleOpacity(tester), 1);
    });

    testWidgets('is not there before the session is connected', (tester) async {
      final s = FakeRemoteSession(state: const SessionState(SessionStateKind.connecting));
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      expect(find.byKey(const ValueKey('session-toolbar-handle')), findsNothing);
    });
  });

  group('when the session has ended', () {
    testWidgets('says what happened, what to try, and offers to reconnect', (tester) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      s.mockEndSession(KdErrorCode.network);
      await _flush(tester);

      expect(find.text('Session ended'), findsOneWidget);
      expect(find.text('The network connection was lost.'), findsOneWidget);
      expect(find.text('Check your network, then reconnect.'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Reconnect'), findsOneWidget);
      expect(find.byIcon(Icons.wifi_off_rounded), findsOneWidget);
    });

    testWidgets('a withdrawn permission is named as such', (tester) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      s.mockEndSession(KdErrorCode.permissionDenied);
      await _flush(tester);
      expect(find.text('The other side withdrew your access.'), findsOneWidget);
      expect(find.text('Ask them to allow it again, then reconnect.'), findsOneWidget);
    });

    testWidgets('after your own disconnect there is nothing to reconnect to', (tester) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      s.mockEndSession('local');
      await _flush(tester);
      expect(find.text('You disconnected.'), findsOneWidget);
      expect(find.text('Reconnect'), findsNothing);
    });

    testWidgets('reads in Chinese', (tester) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(
        tester,
        SessionPage(session: s),
        controls: FakeWindowControls(),
        locale: const Locale('zh'),
      );
      s.mockEndSession('remote');
      await _flush(tester);
      expect(find.text('对方结束了会话。'), findsOneWidget);
      expect(find.text('对方可能主动断开了，或关闭了应用。'), findsOneWidget);
      expect(find.text('重新连接'), findsOneWidget);
    });

    testWidgets('Reconnect connects to the same device and replaces the tab', (tester) async {
      final env = await home.createEnv(tester);
      final s = _mock(id: 'old');
      addTearDown(s.close);
      final tab = TabState(id: 'tab-old', kind: TabKind.session, session: s);
      final controls = FakeWindowControls();
      await pumpSession(
        tester,
        SessionPage(session: s),
        controls: controls,
        tab: tab,
      );
      s.mockEndSession(KdErrorCode.timeout);
      await _flush(tester);

      await tester.tap(find.text('Reconnect'));
      await home.settle(tester);
      await home.settle(tester);

      expect(env.client.requests.map((r) => r.peerId), ['office-pc']);
      final opened = env.workspace.mainWindow.sessionTabs.map((t) => t.session!.peerId);
      expect(opened, ['office-pc']);
      // The ended tab is closed once the new one is open.
      expect(controls.closedTabs, ['tab-old']);
    });

    testWidgets('a refused reconnect leaves the ended card where it was', (tester) async {
      final env = await home.createEnv(tester);
      final s = _mock(id: 'old');
      addTearDown(s.close);
      final tab = TabState(id: 'tab-old', kind: TabKind.session, session: s);
      final controls = FakeWindowControls();
      await pumpSession(
        tester,
        SessionPage(session: s),
        controls: controls,
        tab: tab,
      );
      s.mockEndSession(KdErrorCode.timeout);
      await _flush(tester);
      env.client.failNextConnect(const KdError(KdErrorCode.offline));

      await tester.tap(find.text('Reconnect'));
      await home.settle(tester);
      await home.settle(tester);

      // The connection dialog explains; the old tab stays until it is closed.
      expect(controls.closedTabs, isEmpty);
      expect(env.workspace.mainWindow.sessionTabs, isEmpty);
    });
  });

  group('close messages', () {
    test('the new reasons have English and Chinese texts', () async {
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      final zh = await AppLocalizations.delegate.load(const Locale('zh'));
      for (final reason in [KdErrorCode.permissionDenied, KdErrorCode.network, 'remote']) {
        expect(sessionCloseMessage(en, reason), isNot(en.sessionEndedUnknown), reason: reason);
        expect(sessionCloseMessage(zh, reason), isNot(zh.sessionEndedUnknown), reason: reason);
        expect(sessionCloseHint(en, reason), isNotEmpty, reason: reason);
        expect(sessionCloseHint(zh, reason), isNotEmpty, reason: reason);
      }
      // Reasons that already say everything add no hint.
      expect(sessionCloseHint(en, 'local'), isNull);
      expect(sessionCloseHint(en, KdErrorCode.wrongPassword), isNull);
    });
  });
}
