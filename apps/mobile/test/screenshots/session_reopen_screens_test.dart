// Renders reference images of a session whose connection was lost: while it is being restored,
// and the card once it could not be. Only runs when KD_SHOT_DIR names a folder to write them to
// (see _shot_support.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/open_session.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';

import '../features/connect/settle.dart';
import '_shot_support.dart';

void main() {
  setUpAll(loadShotFonts);
  setUp(skipSessionCoach);

  const looks = [
    ('light', LanguageSetting.zh, ThemeSetting.light, Size(390, 844)),
    ('dark', LanguageSetting.en, ThemeSetting.dark, Size(390, 844)),
    ('landscape-light', LanguageSetting.en, ThemeSetting.light, Size(844, 390)),
    ('landscape-dark', LanguageSetting.zh, ThemeSetting.dark, Size(844, 390)),
  ];

  for (final (look, language, theme, size) in looks) {
    Future<MockRemoteSession> start(WidgetTester tester) async {
      final session = MockRemoteSession(
        options: const MockOptions.test(platform: DevicePlatform.android),
        sessionId: 's1',
        peerId: 'office-pc',
        peerName: 'Office PC',
      );
      late final open = OpenSession(session, request: const ConnectRequest(peerId: 'office-pc'));
      await startShot(
        tester,
        (_) => SessionPage(session: session, open: open),
        account: null,
        language: language,
        theme: theme,
        size: size,
      );
      await settle(tester);
      return session;
    }

    testWidgets('session being restored $look', (tester) async {
      final session = await start(tester);
      session.simulateReopening();
      await settle(tester);
      await saveShot(tester, 'session-restoring-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    for (final reason in [
      KdErrorCode.connectionLost,
      KdErrorCode.hostShutdown,
      KdErrorCode.peerSessionLost,
      KdErrorCode.disconnectedByHost,
    ]) {
      testWidgets('session ended $reason $look', (tester) async {
        final session = await start(tester);
        session.mockEndSession(reason);
        await settle(tester);
        await saveShot(tester, 'session-ended-$reason-$look');
        await tester.pumpWidget(const SizedBox.shrink());
      }, skip: !canShoot);
    }

    testWidgets('session disconnected by another controller $look', (tester) async {
      final session = await start(tester);
      session.simulateParticipantDisconnect('Mia Chen');
      await settle(tester);
      await saveShot(tester, 'session-ended-by-participant-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);
  }
}
