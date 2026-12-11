import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_state_overlay.dart';
import 'package:kubedesk_desktop/features/session/session_status.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '_harness.dart';

void main() {
  group('close reason messages', () {
    const expectedEn = {
      null: 'You disconnected.',
      'local': 'You disconnected.',
      'remote': 'The other side ended the session.',
      KdErrorCode.offline: 'The device went offline.',
      KdErrorCode.notFound: 'The device could not be found.',
      KdErrorCode.wrongPassword: 'The password was rejected.',
      KdErrorCode.rejected: 'The request was declined.',
      KdErrorCode.timeout: 'The other side did not respond in time.',
      KdErrorCode.peerKeyChanged:
          'The identity key of the device changed. Reconnect and review the warning.',
      KdErrorCode.serverKeyMismatch: 'The server identity does not match the trusted one.',
      KdErrorCode.rateLimited: 'Too many attempts. Try again later.',
      KdErrorCode.network: 'The network connection was lost.',
      'something-new': 'The session ended unexpectedly.',
    };

    test('every error code has an English and a Chinese text', () async {
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      final zh = await AppLocalizations.delegate.load(const Locale('zh'));
      for (final entry in expectedEn.entries) {
        expect(
          sessionCloseMessage(en, entry.key),
          entry.value,
          reason: '${entry.key}',
        );
        final chinese = sessionCloseMessage(zh, entry.key);
        expect(chinese, isNotEmpty);
        expect(
          chinese,
          isNot(entry.value),
          reason: 'no Chinese text for ${entry.key}',
        );
      }
      for (final code in KdErrorCode.all) {
        expect(
          expectedEn.containsKey(code),
          isTrue,
          reason: '$code is not covered',
        );
      }
    });
  });

  group('SessionStateOverlay', () {
    Future<void> pump(
      WidgetTester tester,
      SessionState state, {
      bool hasPicture = false,
      VoidCallback? onClose,
    }) => pumpSession(
      tester,
      SessionStateOverlay(
        state: state,
        peerName: 'Office PC',
        hasPicture: hasPicture,
        onCloseTab: onClose,
      ),
    );

    testWidgets('shows progress text for each connection step', (tester) async {
      await pump(tester, const SessionState(SessionStateKind.connecting));
      expect(find.text('Connecting to Office PC…'), findsOneWidget);
      await pump(tester, const SessionState(SessionStateKind.authenticating));
      expect(find.text('Verifying identity…'), findsOneWidget);
      await pump(tester, const SessionState(SessionStateKind.waitingApproval));
      expect(find.text('Waiting for Office PC to accept…'), findsOneWidget);
      expect(
        find.text('Someone at the other computer needs to click Allow.'),
        findsOneWidget,
      );
    });

    testWidgets('connected: asks for the picture, then disappears', (
      tester,
    ) async {
      await pump(tester, const SessionState(SessionStateKind.connected));
      expect(find.text('Waiting for the first picture…'), findsOneWidget);
      await pump(
        tester,
        const SessionState(SessionStateKind.connected),
        hasPicture: true,
      );
      expect(find.byType(Card), findsNothing);
      expect(find.textContaining('Waiting'), findsNothing);
    });

    testWidgets('progress cards let pointer events through', (tester) async {
      await pump(tester, const SessionState(SessionStateKind.connecting));
      expect(find.byType(IgnorePointer), findsWidgets);
    });

    testWidgets('closed: shows the reason and a close button that works', (
      tester,
    ) async {
      var closed = 0;
      await pump(
        tester,
        const SessionState(
          SessionStateKind.closed,
          closeReason: KdErrorCode.network,
        ),
        onClose: () => closed++,
      );
      expect(find.text('Session ended'), findsOneWidget);
      expect(find.text('The network connection was lost.'), findsOneWidget);
      await tester.tap(find.text('Close tab'));
      expect(closed, 1);
    });

    testWidgets('closed without a tab has no close button', (tester) async {
      await pump(
        tester,
        const SessionState(SessionStateKind.closed, closeReason: 'remote'),
      );
      expect(find.text('The other side ended the session.'), findsOneWidget);
      expect(find.text('Close tab'), findsNothing);
    });

    testWidgets('Chinese texts render', (tester) async {
      await pumpSession(
        tester,
        const SessionStateOverlay(
          state: SessionState(
            SessionStateKind.closed,
            closeReason: KdErrorCode.rejected,
          ),
          peerName: 'Office PC',
          hasPicture: false,
        ),
        locale: const Locale('zh'),
      );
      expect(find.text('会话已结束'), findsOneWidget);
      expect(find.text('对方拒绝了请求。'), findsOneWidget);
    });
  });

  group('SessionPage states', () {
    testWidgets(
      'a session that ends shows the card and the tab can be closed',
      (tester) async {
        final s = FakeRemoteSession();
        await giveFrame(tester, s);
        final tab = TabState(id: 'tab-9', kind: TabKind.session, session: s);
        final controls = FakeWindowControls();
        await pumpSession(
          tester,
          SessionPage(session: s),
          controls: controls,
          tab: tab,
        );
        s.emitState(
          const SessionState(
            SessionStateKind.closed,
            closeReason: KdErrorCode.timeout,
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(
          find.text('The other side did not respond in time.'),
          findsOneWidget,
        );
        await tester.tap(find.text('Close tab'));
        expect(controls.closedTabs, ['tab-9']);
      },
    );

    testWidgets('a session that is still connecting shows progress', (
      tester,
    ) async {
      final s = FakeRemoteSession(
        state: const SessionState(SessionStateKind.waitingApproval),
      );
      await pumpSession(
        tester,
        SessionPage(session: s),
        controls: FakeWindowControls(),
      );
      expect(
        find.text('Waiting for Office PC to accept. Ask them to click Allow.'),
        findsOneWidget,
      );
      s.emitState(const SessionState(SessionStateKind.connected));
      await giveFrame(tester, s);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('Waiting for Office'), findsNothing);
    });
  });

  group('qualityTone', () {
    test('maps latency and frame rate to a colour role', () {
      expect(qualityTone(const SessionStats()), KdTone.neutral);
      expect(
        qualityTone(const SessionStats(fps: 30, rttMs: 20)),
        KdTone.success,
      );
      expect(
        qualityTone(const SessionStats(fps: 25, rttMs: 59)),
        KdTone.success,
      );
      expect(
        qualityTone(const SessionStats(fps: 25, rttMs: 60)),
        KdTone.warning,
      );
      expect(
        qualityTone(const SessionStats(fps: 12, rttMs: 20)),
        KdTone.warning,
      );
      expect(
        qualityTone(const SessionStats(fps: 30, rttMs: 150)),
        KdTone.danger,
      );
      expect(qualityTone(const SessionStats(fps: 5, rttMs: 20)), KdTone.danger);
    });
  });
}
