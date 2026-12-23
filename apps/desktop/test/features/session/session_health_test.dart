import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_status.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/util/second_clock.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '_harness.dart';

MockRemoteSession _mock({String peer = 'office-pc'}) => MockRemoteSession(
  options: const MockOptions.test(),
  sessionId: 'health-1',
  peerId: peer,
  peerName: 'Office PC',
);

Future<TestGesture> _mouse(WidgetTester tester) async {
  final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await g.addPointer(location: const Offset(500, 4));
  addTearDown(g.removePointer);
  return g;
}

const _centre = Offset(500, 300);

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

/// Lets notices finish fading and their timers run out.
Future<void> _later(WidgetTester tester, [Duration by = const Duration(milliseconds: 400)]) async {
  await tester.pump(by);
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _click(WidgetTester tester, TestGesture g) async {
  await g.moveTo(_centre);
  await g.down(_centre);
  await g.up();
}

List<String> _sent(MockRemoteSession s) =>
    s.debugInputLog.where((e) => e != 'release-all').toList();

void main() {
  group('a link that stops delivering', () {
    testWidgets('dims the picture, says it is reconnecting, and goes away by itself', (
      tester,
    ) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      expect(find.byKey(const ValueKey('session-link-overlay')), findsNothing);

      s.simulateLinkStalled();
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('session-link-overlay')), findsOneWidget);
      expect(find.text('Network unstable, waiting for the other side…'), findsOneWidget);

      s.simulateLinkReconnecting(attempt: 3);
      await _flush(tester);
      expect(find.text('Network unstable, reconnecting… (attempt 3)'), findsOneWidget);
      expect(find.text('Network unstable, waiting for the other side…'), findsNothing);
      expect(
        find.text('The picture carries on by itself once the connection recovers.'),
        findsOneWidget,
      );

      s.simulateLinkRecovered();
      await _flush(tester);
      expect(find.byKey(const ValueKey('session-link-overlay')), findsNothing);
      expect(find.textContaining('Network unstable'), findsNothing);
      await _later(tester, const Duration(seconds: 5));
    });

    testWidgets('a reconnect without a counted attempt does not invent one', (tester) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      s.simulateLinkStatus(const LinkStatus(LinkHealth.reconnecting));
      await _flush(tester);
      expect(find.text('Network unstable, reconnecting…'), findsOneWidget);
      await _later(tester, const Duration(seconds: 5));
    });

    testWidgets('a stall counts the seconds of silence', (tester) async {
      final since = DateTime(2026, 11, 17, 10);
      SecondClock.source = () => since.add(const Duration(seconds: 12));
      addTearDown(() => SecondClock.source = DateTime.now);
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      s.simulateLinkStalled(since: since);
      await _flush(tester);
      expect(
        find.textContaining('Nothing has arrived from the other side for 12 s.'),
        findsOneWidget,
      );
      await _later(tester, const Duration(seconds: 5));
    });

    testWidgets('input waits: nothing is sent while it is down, and flows again after', (
      tester,
    ) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      final g = await _mouse(tester);

      s.simulateLinkStalled();
      await _flush(tester);
      await _click(tester, g);
      await _later(tester);
      expect(_sent(s), isEmpty);
      // The overlay explains; there is no second notice about blocked input.
      expect(find.text('View-only mode is on'), findsNothing);
      expect(find.text('The other side has not allowed control'), findsNothing);

      s.simulateLinkRecovered();
      await _flush(tester);
      await _click(tester, g);
      await _flush(tester);
      expect(_sent(s), contains('button left down'));
      await _later(tester, const Duration(seconds: 6));
    });

    testWidgets('the toolbar stays usable, so the session can still be ended', (tester) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      s.simulateLinkReconnecting();
      await _flush(tester);

      await tester.tap(find.byIcon(Icons.power_settings_new_rounded));
      await _flush(tester);
      expect(s.isClosed, isTrue);
    });

    testWidgets('a session that cannot report its health shows nothing of this', (tester) async {
      final s = FakeRemoteSession();
      await giveFrame(tester, s);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      expect(find.byKey(const ValueKey('session-link-overlay')), findsNothing);
      expect(find.text('Your actions may not arrive'), findsNothing);
      await _later(tester, const Duration(seconds: 5));
    });

    testWidgets('reads in Chinese and dark in a small window', (tester) async {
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
      s.simulateLinkReconnecting(attempt: 2);
      await _flush(tester);
      expect(find.text('网络不稳定，正在重连…（第 2 次）'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _later(tester, const Duration(seconds: 5));
    });
  });

  group('the other computer cannot apply input', () {
    const titles = {
      HostInputIssue.secureDesktop:
          'The other computer is showing a sign-in or administrator prompt',
      HostInputIssue.accessibilityMissing: 'The other Mac has not allowed Accessibility yet',
      HostInputIssue.elevatedWindow: 'The other computer is showing an administrator window',
      HostInputIssue.injectionFailed:
          'The other computer may not be receiving your keyboard and mouse',
    };

    for (final entry in titles.entries) {
      testWidgets('${entry.key.name}: a click says why and what to do, and is still sent', (
        tester,
      ) async {
        final s = _mock();
        addTearDown(s.close);
        await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
        s.simulateHostInputIssue(entry.key);
        await _flush(tester);
        final g = await _mouse(tester);

        await _click(tester, g);
        await _flush(tester);
        expect(find.text(entry.value), findsOneWidget);
        // Nothing is held back: the other side may be about to fix it, or the
        // report may be wrong.
        expect(_sent(s), contains('button left down'));
        // Only the other side can fix it: no button here.
        expect(find.text('Turn off'), findsNothing);
        // The notice never says the input is switched off.
        expect(find.textContaining('unavailable'), findsNothing);
        expect(find.textContaining('paused'), findsNothing);
        // A badge says it too, with the same explanation as its tooltip.
        expect(find.text('Your actions may not arrive'), findsOneWidget);
        await _later(tester, const Duration(seconds: 7));
      });
    }

    testWidgets('the secure-desktop notice names the way out', (tester) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      s.simulateHostInputIssue(HostInputIssue.secureDesktop);
      await _flush(tester);
      final g = await _mouse(tester);
      await _click(tester, g);
      await _flush(tester);
      expect(
        find.textContaining('Ask them to install the service, or to deal with that window'),
        findsOneWidget,
      );
      await _later(tester, const Duration(seconds: 7));
    });

    testWidgets('entering the picture says it once per cause, and a new cause says it again', (
      tester,
    ) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      s.simulateHostInputIssue(HostInputIssue.secureDesktop);
      await _flush(tester);
      final g = await _mouse(tester);

      await g.moveTo(_centre);
      await _flush(tester);
      expect(find.textContaining('sign-in or administrator prompt'), findsOneWidget);
      await _later(tester, const Duration(seconds: 6));
      expect(find.textContaining('sign-in or administrator prompt'), findsNothing);

      await g.moveTo(const Offset(500, 4));
      await g.moveTo(_centre);
      await _later(tester);
      expect(find.textContaining('sign-in or administrator prompt'), findsNothing);

      s.simulateHostInputIssue(HostInputIssue.accessibilityMissing);
      await _flush(tester);
      await g.moveTo(const Offset(500, 4));
      await g.moveTo(_centre);
      await _flush(tester);
      expect(find.text('The other Mac has not allowed Accessibility yet'), findsOneWidget);
      await _later(tester, const Duration(seconds: 7));
    });

    testWidgets('when the cause changes while the notice is up, its words change', (tester) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      s.simulateHostInputIssue(HostInputIssue.secureDesktop);
      await _flush(tester);
      final g = await _mouse(tester);
      await _click(tester, g);
      await _flush(tester);
      expect(find.textContaining('sign-in or administrator prompt'), findsOneWidget);

      s.simulateHostInputIssue(HostInputIssue.elevatedWindow);
      await _flush(tester);
      await _later(tester);
      expect(find.textContaining('sign-in or administrator prompt'), findsNothing);
      expect(find.text('The other computer is showing an administrator window'), findsOneWidget);
      await _later(tester, const Duration(seconds: 7));
    });

    testWidgets('when it recovers the notice and badge go', (tester) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      s.simulateHostInputIssue(HostInputIssue.secureDesktop);
      await _flush(tester);
      final g = await _mouse(tester);
      await _click(tester, g);
      await _flush(tester);
      expect(find.text('Your actions may not arrive'), findsOneWidget);
      expect(_sent(s).where((e) => e == 'button left down'), hasLength(1));

      s.simulateHostInputIssue(null);
      await _flush(tester);
      await _later(tester);
      expect(find.textContaining('sign-in or administrator prompt'), findsNothing);
      expect(find.text('Your actions may not arrive'), findsNothing);

      // Input kept flowing the whole time; nothing to catch up on.
      await _click(tester, g);
      await _flush(tester);
      expect(_sent(s).where((e) => e == 'button left down'), hasLength(2));
      expect(find.textContaining('sign-in or administrator prompt'), findsNothing);
      await _later(tester, const Duration(seconds: 6));
    });

    testWidgets('a permission the other side withheld is named before what its machine can do', (
      tester,
    ) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      s.simulatePermissions(SessionPermission.values.toSet()..remove(SessionPermission.input));
      s.simulateHostInputIssue(HostInputIssue.secureDesktop);
      await _flush(tester);
      final g = await _mouse(tester);
      await _click(tester, g);
      await _flush(tester);
      expect(find.text('The other side has not allowed control'), findsOneWidget);
      expect(find.textContaining('sign-in or administrator prompt'), findsNothing);
      await _later(tester, const Duration(seconds: 7));
    });

    testWidgets('your own view-only switch is named first; their trouble stays a badge', (
      tester,
    ) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      await s.setViewOnly(true);
      s.simulateHostInputIssue(HostInputIssue.accessibilityMissing);
      await _flush(tester);
      final g = await _mouse(tester);
      await _click(tester, g);
      await _flush(tester);
      // View-only really holds input back, and turning it off is the user's to do.
      expect(find.text('View-only mode is on'), findsOneWidget);
      expect(find.text('The other Mac has not allowed Accessibility yet'), findsNothing);
      expect(_sent(s), isEmpty);
      expect(find.text('Your actions may not arrive'), findsOneWidget);
      expect(find.text('View only'), findsOneWidget);

      // Once view-only is off the actions go out, with their trouble told.
      await tester.tap(find.text('Turn off'));
      await _flush(tester);
      await _later(tester);
      await _click(tester, g);
      await _flush(tester);
      expect(_sent(s), contains('button left down'));
      expect(find.text('The other Mac has not allowed Accessibility yet'), findsOneWidget);
      await _later(tester, const Duration(seconds: 7));
    });

    testWidgets('pointer, wheel and keys are sent, and the local cursor follows its usual rule', (
      tester,
    ) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      SystemMouseCursor? cursorOf() =>
          RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1) as SystemMouseCursor?;
      final g = await _mouse(tester);

      await g.moveTo(_centre);
      await _flush(tester);
      final withoutTrouble = cursorOf();
      // The remote cursor is drawn in the picture, so the local one is hidden.
      expect(withoutTrouble, SystemMouseCursors.none);

      s.simulateHostInputIssue(HostInputIssue.secureDesktop);
      await _flush(tester);
      await g.moveTo(const Offset(520, 310));
      await g.down(const Offset(520, 310));
      await g.up();
      await tester.sendKeyDownEvent(
        LogicalKeyboardKey.keyA,
        physicalKey: PhysicalKeyboardKey.keyA,
        character: 'a',
      );
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA, physicalKey: PhysicalKeyboardKey.keyA);
      await _flush(tester);

      final sent = _sent(s);
      expect(sent.any((e) => e.startsWith('move')), isTrue);
      expect(sent, contains('button left down'));
      expect(sent.any((e) => e.startsWith('key ')), isTrue);
      // The same rule as without the trouble: nothing about the cursor changed.
      expect(cursorOf(), withoutTrouble);
      await _later(tester, const Duration(seconds: 7));
    });

    testWidgets('reads in Chinese and dark in a small window', (tester) async {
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
      s.simulateHostInputIssue(HostInputIssue.secureDesktop);
      await _flush(tester);
      final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await g.addPointer(location: const Offset(320, 4));
      addTearDown(g.removePointer);
      await g.moveTo(const Offset(320, 210));
      await g.down(const Offset(320, 210));
      await g.up();
      await _flush(tester);
      expect(find.text('对方正在登录界面或管理员确认窗口'), findsOneWidget);
      expect(find.textContaining('请对方安装后台服务'), findsOneWidget);
      expect(find.text('对方可能收不到你的操作'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _later(tester, const Duration(seconds: 7));
    });
  });

  group('the other side ended it on purpose', () {
    Future<void> end(WidgetTester tester, String reason, {Locale? locale}) async {
      final s = _mock();
      addTearDown(s.close);
      final tab = TabState(id: 'tab', kind: TabKind.session, session: s);
      await pumpSession(
        tester,
        SessionPage(session: s),
        controls: FakeWindowControls(),
        tab: tab,
        locale: locale ?? const Locale('en'),
      );
      s.mockEndSession(reason);
      await _flush(tester);
    }

    testWidgets('they pressed Disconnect: said plainly, and no push to reconnect', (tester) async {
      await end(tester, KdErrorCode.disconnectedByHost);
      expect(find.text('Session ended'), findsOneWidget);
      expect(find.text('The person at the other computer disconnected you.'), findsOneWidget);
      expect(
        find.text('They did it on purpose. If you still need access, talk to them first.'),
        findsOneWidget,
      );
      expect(find.text('Reconnect'), findsNothing);
      expect(find.widgetWithText(FilledButton, 'Close tab'), findsOneWidget);
      expect(find.byIcon(Icons.person_off_outlined), findsOneWidget);
    });

    testWidgets('their app or service quit: connect again once it is back', (tester) async {
      await end(tester, KdErrorCode.hostShutdown);
      expect(
        find.text('The other computer’s app or service quit, or the computer is shutting down.'),
        findsOneWidget,
      );
      expect(
        find.text('You can connect again once it is switched back on and the app is running.'),
        findsOneWidget,
      );
      expect(find.widgetWithText(FilledButton, 'Reconnect'), findsOneWidget);
      expect(find.byIcon(Icons.power_settings_new_rounded), findsWidgets);
    });

    testWidgets('away for too long: says so, and only then', (tester) async {
      await end(tester, KdErrorCode.connectionLost);
      expect(
        find.text('You were disconnected for too long, so the other side ended this session.'),
        findsOneWidget,
      );
      expect(find.widgetWithText(FilledButton, 'Reconnect'), findsOneWidget);
    });

    testWidgets('lost without a stated cause: names none', (tester) async {
      await end(tester, KdErrorCode.peerSessionLost);
      expect(
        find.text('The session was lost and could not be restored. Connect again to continue.'),
        findsOneWidget,
      );
      expect(find.widgetWithText(FilledButton, 'Reconnect'), findsOneWidget);
    });

    testWidgets('a rule ended it: not a network fault, and no reconnect', (tester) async {
      await end(tester, KdErrorCode.endedByPolicy);
      expect(find.text('A server or administrator rule ended this session.'), findsOneWidget);
      expect(
        find.text(
          'It is a rule, not a network fault. Ask your administrator if you need to continue.',
        ),
        findsOneWidget,
      );
      expect(find.text('Reconnect'), findsNothing);
      expect(find.byIcon(Icons.policy_outlined), findsOneWidget);
    });

    testWidgets('read in Chinese', (tester) async {
      await end(tester, KdErrorCode.disconnectedByHost, locale: const Locale('zh'));
      expect(find.text('对方断开了你的连接。'), findsOneWidget);
      expect(find.text('这是对方主动断开的。如果还需要访问，请先和对方沟通。'), findsOneWidget);
      expect(find.text('重新连接'), findsNothing);
    });

    test('every ending has words in both languages, an icon and a tone', () async {
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      final zh = await AppLocalizations.delegate.load(const Locale('zh'));
      for (final reason in [
        KdErrorCode.disconnectedByHost,
        KdErrorCode.disconnectedByParticipant,
        KdErrorCode.hostShutdown,
        KdErrorCode.endedByPolicy,
      ]) {
        expect(sessionCloseMessage(en, reason), isNot(en.sessionEndedUnknown), reason: reason);
        expect(sessionCloseMessage(zh, reason), isNot(zh.sessionEndedUnknown), reason: reason);
        expect(sessionCloseHint(en, reason), isNotNull, reason: reason);
        expect(sessionCloseHint(zh, reason), isNotNull, reason: reason);
        expect(sessionCloseIcon(reason), isNot(Icons.link_off_rounded), reason: reason);
      }
      expect(sessionCloseOffersReconnect(KdErrorCode.disconnectedByHost), isFalse);
      expect(sessionCloseOffersReconnect(KdErrorCode.endedByPolicy), isFalse);
      expect(sessionCloseOffersReconnect(KdErrorCode.disconnectedByParticipant), isTrue);
      expect(sessionCloseOffersReconnect(KdErrorCode.hostShutdown), isTrue);
      expect(sessionCloseOffersReconnect('local'), isFalse);
      expect(sessionCloseOffersReconnect('remote'), isTrue);
      expect(sessionCloseOffersReconnect(KdErrorCode.network), isTrue);
    });
  });

  group('notices over the picture', () {
    testWidgets('switching display says which one is shown now', (tester) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      expect(find.byKey(const ValueKey('session-display-note')), findsNothing);

      await s.selectDisplay(2);
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Now showing: display 2 (1440 × 900)'), findsOneWidget);

      await _later(tester, const Duration(seconds: 3));
      expect(find.byKey(const ValueKey('session-display-note')), findsNothing);

      await s.selectDisplay(1);
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Now showing: display 1 (1920 × 1080)'), findsOneWidget);
      await _later(tester, const Duration(seconds: 3));
    });

    testWidgets('a session with a single display says nothing', (tester) async {
      final s = FakeRemoteSession();
      await giveFrame(tester, s);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      await s.selectDisplay(1);
      await _flush(tester);
      expect(find.byKey(const ValueKey('session-display-note')), findsNothing);
      await _later(tester, const Duration(seconds: 5));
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
      await s.selectDisplay(2);
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('当前：显示器 2（1440 × 900）'), findsOneWidget);
      await _later(tester, const Duration(seconds: 3));
    });
  });

  group('a chat message while the chat panel is closed', () {
    testWidgets('shows over the picture for a few seconds, and a click opens the chat', (
      tester,
    ) async {
      ignorePanelOverflow();
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());

      s.simulateRemoteChat('Can you scroll down a bit?');
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Office PC: Can you scroll down a bit?'), findsOneWidget);

      await _later(tester, const Duration(seconds: 8));
      expect(find.byKey(const ValueKey('session-chat-preview')), findsNothing);

      // The next one shows again.
      s.simulateRemoteChat('Thanks!');
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Office PC: Thanks!'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('session-chat-preview')));
      await _flush(tester);
      await _later(tester);
      expect(find.byKey(const ValueKey('session-chat-preview')), findsNothing);
      // The chat panel is open now and shows both.
      expect(find.text('Can you scroll down a bit?'), findsOneWidget);
      expect(find.text('Thanks!'), findsOneWidget);
    });

    testWidgets('waits for a window that is not in front, then stays a few seconds', (
      tester,
    ) async {
      final s = _mock();
      addTearDown(s.close);
      final controls = FakeWindowControls()..focusedValue.value = false;
      await pumpSession(tester, SessionPage(session: s), controls: controls);

      s.simulateRemoteChat('Are you still there?');
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Office PC: Are you still there?'), findsOneWidget);

      // Nobody looked: it is still there a minute later.
      await tester.pump(const Duration(minutes: 1));
      expect(find.text('Office PC: Are you still there?'), findsOneWidget);

      controls.focusedValue.value = true;
      await _flush(tester);
      expect(find.text('Office PC: Are you still there?'), findsOneWidget);
      await _later(tester, const Duration(seconds: 8));
      expect(find.byKey(const ValueKey('session-chat-preview')), findsNothing);
    });

    testWidgets('not for messages you wrote yourself', (tester) async {
      ignorePanelOverflow();
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      await s.chat.send('On my way');
      await _flush(tester);
      expect(find.byKey(const ValueKey('session-chat-preview')), findsNothing);
      await _later(tester, const Duration(seconds: 5));
    });

    testWidgets('a name that is only the ID is replaced by the ID once', (tester) async {
      final s = MockRemoteSession(
        options: const MockOptions.test(),
        sessionId: 'h',
        peerId: '482907133',
        peerName: '482 907 133',
      );
      addTearDown(s.close);
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      s.simulateRemoteChat('Hello');
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('482907133: Hello'), findsOneWidget);
      await _later(tester, const Duration(seconds: 8));
    });

    testWidgets('reads in Chinese and dark', (tester) async {
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(
        tester,
        SessionPage(session: s),
        controls: FakeWindowControls(),
        brightness: Brightness.dark,
        locale: const Locale('zh'),
      );
      s.simulateRemoteChat('你好');
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Office PC：你好'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _later(tester, const Duration(seconds: 8));
    });
  });
}
