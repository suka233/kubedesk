// Renders reference images of the home page of the desktop app while the server connection is
// being recovered, has stopped, and while the background service serves another Windows login.
// Only runs when KD_SHOT_DIR names a folder to write them to (see _shot_support.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';

import '../features/home/_harness.dart' show TestEnv, createEnv;
import '_shot_support.dart';

void main() {
  setUpAll(loadShotFonts);

  // Light in Chinese, dark in English, so that both languages are seen.
  const looks = [
    ('light', Brightness.light, Locale('zh')),
    ('dark', Brightness.dark, Locale('en')),
  ];

  Future<TestEnv> home(WidgetTester tester, Brightness brightness, Locale locale) async {
    final env = await createEnv(tester);
    shotSize(tester, const Size(1100, 760));
    await tester.pumpWidget(shotApp(const HomePage(), brightness: brightness, locale: locale));
    await tester.pump();
    await tester.pump();
    return env;
  }

  for (final (look, brightness, locale) in looks) {
    testWidgets('desktop home reconnecting $look', (tester) async {
      final env = await home(tester, brightness, locale);
      env.client.simulateServerDisconnect(retryDelay: const Duration(seconds: 30));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await saveShot(tester, 'desktop-home-reconnecting-$look');
      // Cancels the pending automatic retry of the mock.
      env.client.simulateServerOffline();
    }, skip: !canShoot);

    testWidgets('desktop home error $look', (tester) async {
      final env = await home(tester, brightness, locale);
      env.client.setServerStatus(
        const ServerStatus.error(
          KdErrorCode.serverKeyMismatch,
          // What the core says is English whatever the language of the window.
          'The identity key of the server is not the one this computer trusts.',
        ),
      );
      await tester.pump();
      await tester.pump();
      await saveShot(tester, 'desktop-home-error-$look');
      await tester.tap(find.byKey(const ValueKey('server-error-toggle')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'desktop-home-error-details-$look');
    }, skip: !canShoot);

    testWidgets('desktop home service other session $look', (tester) async {
      final env = await home(tester, brightness, locale);
      env.client.setHostServiceConnection(HostServiceConnection.otherSession);
      await tester.pump();
      await tester.pump();
      // The line that offered to add this computer closes.
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'desktop-home-service-other-session-$look');
    }, skip: !canShoot);
  }
}
