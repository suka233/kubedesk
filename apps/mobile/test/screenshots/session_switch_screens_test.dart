// Renders reference images of several sessions at once on the phone: the home page with the open
// sessions, the note after the first return, the cards of the session page upright and lying down,
// and the question which one to disconnect when there is no room. Only runs when KD_SHOT_DIR names a
// folder to write them to (see _shot_support.dart).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/connect/connect_flow.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/features/session/open_sessions.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:kubedesk_mobile/shell/routes.dart';

import '../features/connect/settle.dart';
import '../support/harness.dart';
import '_shot_support.dart';

/// Pages and sheets open inside the frame of the picture, with its fonts.
Widget _home(BuildContext _) => Builder(
  builder: (context) {
    final theme = Theme.of(context);
    final toast = theme.snackBarTheme.contentTextStyle!.copyWith(
      fontFamily: theme.textTheme.bodyMedium!.fontFamily,
    );
    return Theme(
      data: theme.copyWith(snackBarTheme: theme.snackBarTheme.copyWith(contentTextStyle: toast)),
      child: Navigator(
        onGenerateRoute: (_) => MaterialPageRoute<void>(builder: (_) => const HomePage()),
      ),
    );
  },
);

Future<void> _connect(WidgetTester tester, String peerId) async {
  unawaited(ConnectFlow.run(tester.element(find.byType(HomePage)), ConnectRequest(peerId: peerId)));
  await settle(tester);
}

Future<void> _leave(WidgetTester tester) async {
  Navigator.of(tester.element(find.byType(SessionPage))).pop();
  await settle(tester);
}

/// Connects three computers; the first has ended and the second is coming back.
Future<void> _threeSessions(WidgetTester tester, MockKubeDeskClient client) async {
  await MobilePrefs.instance.markKeptNoteSeen();
  for (final peer in ['build-box', 'mac-mini', 'office-pc']) {
    await _connect(tester, peer);
    final session = client.mockSessions.last;
    await _leave(tester);
    if (peer == 'build-box') session.simulateRemoteDisconnect();
    if (peer == 'mac-mini') session.simulateLinkReconnecting();
  }
  await settle(tester);
}

void main() {
  setUpAll(loadShotFonts);
  setUp(() {
    ConnectFlow.running.value = false;
    skipSessionCoach();
  });
  tearDown(resetSessionCoach);

  const looks = [
    ('light', LanguageSetting.zh, ThemeSetting.light),
    ('dark', LanguageSetting.en, ThemeSetting.dark),
  ];

  for (final (look, language, theme) in looks) {
    Future<MockKubeDeskClient> start(WidgetTester tester, {Size size = kPhone}) =>
        startMockShot(tester, _home, language: language, theme: theme, size: size);

    Future<void> end(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 6));
    }

    testWidgets('home with open sessions $look', (tester) async {
      final client = await start(tester);
      await _threeSessions(tester, client);
      await saveShot(tester, 'home-sessions-$look');
      await end(tester);
    }, skip: !canShoot);

    testWidgets('home lying down $look', (tester) async {
      final client = await start(tester, size: kPhoneLandscape);
      await _threeSessions(tester, client);
      await saveShot(tester, 'home-sessions-landscape-$look');
      await end(tester);
    }, skip: !canShoot);

    testWidgets('first return $look', (tester) async {
      await start(tester);
      await _connect(tester, 'office-pc');
      await saveShot(tester, 'session-toolbar-$look');
      await _leave(tester);
      await saveShot(tester, 'home-first-return-$look');
      await end(tester);
    }, skip: !canShoot);

    for (final (shape, size) in [('portrait', kPhone), ('landscape', kPhoneLandscape)]) {
      testWidgets('cards $shape $look', (tester) async {
        final client = await start(tester, size: size);
        await _threeSessions(tester, client);
        unawaited(
          AppRoutes.showSession(
            tester.element(find.byType(HomePage)),
            OpenSessions.instance.all.first,
          ),
        );
        await settle(tester);
        await tester.tap(find.byKey(const ValueKey('toolbar-switch')));
        await settle(tester);
        await saveShot(tester, 'switcher-$shape-$look');
        await end(tester);
      }, skip: !canShoot);
    }

    testWidgets('no room $look', (tester) async {
      await start(tester);
      await MobilePrefs.instance.markKeptNoteSeen();
      for (final peer in ['build-box', 'mac-mini', 'office-pc', 'studio-pc']) {
        await _connect(tester, peer);
        await _leave(tester);
      }
      unawaited(
        ConnectFlow.run(
          tester.element(find.byType(HomePage)),
          const ConnectRequest(peerId: 'spare-pc'),
        ),
      );
      await settle(tester);
      await saveShot(tester, 'no-room-$look');
      await end(tester);
    }, skip: !canShoot);
  }
}
