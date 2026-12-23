import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';

import '../../support/harness.dart';
import 'session_page_test.dart' show centre, inputs, pumpSession, tapAt;

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  setUp(resetSessionCoach);

  group('a link that stops delivering', () {
    testWidgets('dims the picture, names the attempt, and clears by itself', (tester) async {
      final s = await pumpSession(tester);
      expect(find.byKey(const ValueKey('session-link-overlay')), findsNothing);

      s.simulateLinkStalled();
      await _flush(tester);
      expect(find.byKey(const ValueKey('session-link-overlay')), findsOneWidget);
      expect(find.text('Network unstable, waiting for the other side…'), findsOneWidget);

      s.simulateLinkReconnecting(attempt: 2);
      await _flush(tester);
      expect(find.text('Network unstable, reconnecting… (attempt 2)'), findsOneWidget);

      s.simulateLinkRecovered();
      await _flush(tester);
      expect(find.byKey(const ValueKey('session-link-overlay')), findsNothing);
    });

    testWidgets('touches are held back while it is down and work again afterwards', (tester) async {
      final s = await pumpSession(tester);
      s.simulateLinkStalled();
      await _flush(tester);
      await tapAt(tester, centre);
      expect(inputs(s), isEmpty);
      // The overlay explains; no second message about blocked touches.
      expect(find.textContaining('View-only'), findsNothing);

      s.simulateLinkRecovered();
      await _flush(tester);
      await tapAt(tester, centre);
      expect(inputs(s), ['button left down', 'button left up']);
    });

    testWidgets('reads in Chinese and dark on a small phone', (tester) async {
      final s = MockRemoteSession(
        options: const MockOptions.test(platform: DevicePlatform.android),
        sessionId: 's2',
        peerId: 'office-pc',
        peerName: 'Office PC',
      );
      await pumpMobileApp(
        tester,
        SessionPage(session: s),
        size: kSmallPhone,
        settings: const AppSettings(
          serverAddress: kTestServer,
          language: LanguageSetting.zh,
          theme: ThemeSetting.dark,
        ),
      );
      s.simulateLinkReconnecting(attempt: 3);
      await _flush(tester);
      expect(find.text('网络不稳定，正在重连…（第 3 次）'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('touches that go nowhere, or may not arrive, say why', () {
    testWidgets(
      'the other computer cannot apply input: each cause has its sentence, and touches are sent',
      (
        tester,
      ) async {
        final s = await pumpSession(tester);
        final expected = {
          HostInputIssue.secureDesktop: 'sign-in or administrator prompt',
          HostInputIssue.accessibilityMissing: 'has not allowed Accessibility yet',
          HostInputIssue.elevatedWindow: 'the system there may block them',
          HostInputIssue.injectionFailed: 'may not be receiving your touches',
        };
        var taps = 0;
        for (final entry in expected.entries) {
          s.simulateHostInputIssue(entry.key);
          await _flush(tester);
          // The note is not repeated within a few seconds; let it pass.
          await tester.pump(const Duration(seconds: 5));
          await tapAt(tester, centre);
          taps++;
          expect(find.textContaining(entry.value), findsOneWidget, reason: entry.key.name);
          // The note says the touch is still sent, never that input is off.
          expect(find.textContaining('still sent'), findsOneWidget, reason: entry.key.name);
          await tester.pump(const Duration(seconds: 5));
        }
        // Every tap went out as a click: nothing was held back.
        expect(inputs(s).where((e) => e == 'button left down'), hasLength(taps));
        // A badge at the top says the same without a touch.
        expect(find.text('Your actions may not arrive'), findsOneWidget);
      },
    );

    testWidgets('when it can apply input again the badge goes, and touches kept working', (
      tester,
    ) async {
      final s = await pumpSession(tester);
      s.simulateHostInputIssue(HostInputIssue.secureDesktop);
      await _flush(tester);
      await tapAt(tester, centre);
      expect(inputs(s), ['button left down', 'button left up']);

      s.simulateHostInputIssue(null);
      await _flush(tester);
      // The earlier note runs out and fades away.
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Your actions may not arrive'), findsNothing);
      expect(find.textContaining('may not reach it'), findsNothing);
      await tapAt(tester, centre);
      expect(inputs(s), hasLength(4));
      expect(find.textContaining('may not reach it'), findsNothing);
    });

    testWidgets('the keyboard buttons stay on while the other computer cannot apply input', (
      tester,
    ) async {
      final s = await pumpSession(tester);
      s.simulateHostInputIssue(HostInputIssue.accessibilityMissing);
      await _flush(tester);
      final keyboard = find.byTooltip('Show keyboard');
      expect(keyboard, findsOneWidget);
      await tester.tap(keyboard);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byTooltip('Hide keyboard'), findsOneWidget);
    });

    testWidgets('view-only mode is named first and still holds touches back', (tester) async {
      final s = await pumpSession(tester);
      await s.setViewOnly(true);
      s.simulateHostInputIssue(HostInputIssue.secureDesktop);
      await _flush(tester);
      await tapAt(tester, centre);
      expect(find.text('View-only mode is on, so touches are not sent.'), findsOneWidget);
      expect(find.textContaining('may not reach it'), findsNothing);
      expect(inputs(s), isEmpty);
      expect(find.text('Your actions may not arrive'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('a host that did not grant control is named first', (tester) async {
      final s = await pumpSession(tester);
      s.simulatePermissions(SessionPermission.values.toSet()..remove(SessionPermission.input));
      s.simulateHostInputIssue(HostInputIssue.secureDesktop);
      await _flush(tester);
      await tapAt(tester, centre);
      expect(find.textContaining('has not allowed control'), findsOneWidget);
      expect(find.textContaining('sign-in or administrator prompt'), findsNothing);
      expect(inputs(s), isEmpty);
    });

    testWidgets('view-only mode says so on touch, but not again within a few seconds', (
      tester,
    ) async {
      final s = await pumpSession(tester);
      await s.setViewOnly(true);
      await _flush(tester);
      await tapAt(tester, centre);
      expect(find.text('View-only mode is on, so touches are not sent.'), findsOneWidget);
      expect(inputs(s), isEmpty);

      // A second touch right away does not stack another note.
      await tapAt(tester, centre);
      expect(find.text('View-only mode is on, so touches are not sent.'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('reads in Chinese', (tester) async {
      final s = MockRemoteSession(
        options: const MockOptions.test(platform: DevicePlatform.android),
        sessionId: 's3',
        peerId: 'office-pc',
        peerName: 'Office PC',
      );
      await pumpMobileApp(
        tester,
        SessionPage(session: s),
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      s.simulateHostInputIssue(HostInputIssue.secureDesktop);
      await _flush(tester);
      await tapAt(tester, centre);
      expect(find.textContaining('需要对方安装后台服务才能操作'), findsOneWidget);
      expect(find.text('对方可能收不到你的操作'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('a session that was lost', () {
    testWidgets('says that it is being restored, holds touches back, and carries on', (
      tester,
    ) async {
      final s = await pumpSession(tester);
      s.simulateReopening();
      await _flush(tester);
      expect(find.text('Restoring the connection…'), findsOneWidget);
      await tapAt(tester, centre);
      expect(inputs(s), isEmpty);

      s.simulateReopened();
      await _flush(tester);
      expect(find.text('Restoring the connection…'), findsNothing);
      await tapAt(tester, centre);
      expect(inputs(s), ['button left down', 'button left up']);
    });

    testWidgets('can be given up while it is being restored', (tester) async {
      final s = await pumpSession(tester);
      s.simulateReopening();
      await _flush(tester);
      await tester.tap(find.text('Cancel and disconnect'));
      await _flush(tester);
      expect(s.currentState.isClosed, isTrue);
    });

    for (final (reason, text) in [
      (KdErrorCode.connectionLost, 'disconnected for too long'),
      (KdErrorCode.hostShutdown, 'app or service quit'),
      // The device did not say why, so no cause is given.
      (KdErrorCode.peerSessionLost, 'could not be restored'),
    ]) {
      testWidgets('names the cause it knows: $reason', (tester) async {
        final s = await pumpSession(tester);
        s.simulateReopening();
        s.mockEndSession(reason);
        await _flush(tester);
        expect(find.text('Restoring the connection…'), findsNothing);
        for (final each in [
          'disconnected for too long',
          'app or service quit',
          'not be restored',
        ]) {
          expect(find.textContaining(each), text.contains(each) ? findsOneWidget : findsNothing);
        }
        // This page was not opened by a connection that could be repeated.
        expect(find.text('Reconnect'), findsNothing);
        expect(find.text('Back to home'), findsOneWidget);
      });
    }
  });

  testWidgets('shows a specific error when video decoding fails', (tester) async {
    final session = await pumpSession(tester);
    session.mockEndSession('video_decode');
    await _flush(tester);
    expect(find.text('Session ended'), findsOneWidget);
    expect(find.textContaining('The remote video could not be decoded.'), findsOneWidget);
  });

  group('the other side ended it on purpose', () {
    Future<void> end(WidgetTester tester, String reason) async {
      final s = await pumpSession(tester);
      s.mockEndSession(reason);
      await _flush(tester);
    }

    testWidgets('they pressed Disconnect', (tester) async {
      await end(tester, KdErrorCode.disconnectedByHost);
      expect(find.text('Session ended'), findsOneWidget);
      expect(
        find.textContaining('The person at the other computer disconnected you.'),
        findsOneWidget,
      );
      expect(
        find.text('They did it on purpose. If you still need access, talk to them first.'),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.person_off_outlined), findsOneWidget);
    });

    testWidgets('their app or service quit', (tester) async {
      await end(tester, KdErrorCode.hostShutdown);
      expect(find.textContaining('app or service quit'), findsOneWidget);
      expect(find.textContaining('once it is switched back on'), findsOneWidget);
    });

    testWidgets('a rule ended it', (tester) async {
      await end(tester, KdErrorCode.endedByPolicy);
      expect(find.textContaining('rule ended this session'), findsOneWidget);
      expect(find.textContaining('not a network fault'), findsOneWidget);
      expect(find.byIcon(Icons.policy_outlined), findsOneWidget);
    });
  });
}
