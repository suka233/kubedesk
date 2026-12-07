// Renders reference images of the server check of the first-run wizard on the desktop when the
// server uses a self-signed certificate: the first use with its notice, and a server that was
// trusted before. Only runs when KD_SHOT_DIR names a folder to write them to (see
// _shot_support.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/onboarding/onboarding_page.dart';

import '../features/onboarding/_harness.dart' show TestEnv;
import '_shot_support.dart';

void main() {
  setUpAll(loadShotFonts);

  // Light in Chinese, dark in English, so that both languages and both themes are seen.
  const looks = [
    ('light-zh', Brightness.light, Locale('zh')),
    ('dark-en', Brightness.dark, Locale('en')),
  ];

  Future<void> checkServer(
    WidgetTester tester,
    Brightness brightness,
    Locale locale, {
    required bool trustedBefore,
  }) async {
    final env = await TestEnv.create(
      createClient: (o) => MockKubeDeskClient(
        options: MockOptions.test(
          platform: o.platform,
          initialSettings: o.initialSettings,
          selfSignedTls: true,
        ),
      ),
    );
    if (trustedBefore) {
      final probe = await env.client.probeServer('192.0.2.10');
      await env.client.trustServer(probe.address, probe.fingerprint);
    }
    shotSize(tester, const Size(900, 800));
    await tester.pumpWidget(
      shotApp(
        OnboardingPage(onFinished: () {}),
        brightness: brightness,
        locale: locale,
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '192.0.2.10');
    await tester.pump();
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
  }

  for (final (look, brightness, locale) in looks) {
    testWidgets('desktop self-signed first use $look', (tester) async {
      await checkServer(tester, brightness, locale, trustedBefore: false);
      await saveShot(tester, 'desktop-first-use-self-signed-$look');
    }, skip: !canShoot);

    testWidgets('desktop self-signed trusted $look', (tester) async {
      await checkServer(tester, brightness, locale, trustedBefore: true);
      await saveShot(tester, 'desktop-trusted-self-signed-$look');
    }, skip: !canShoot);
  }
}
