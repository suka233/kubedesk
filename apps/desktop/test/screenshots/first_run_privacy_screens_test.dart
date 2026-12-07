// Renders reference images of the one-time privacy notice on the home page of builds that ship a
// default server: shown, in a narrow window, on a Windows copy that is not installed, and after it
// was dismissed. Only runs when KD_SHOT_DIR names a folder to write them to (see
// _shot_support.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';

import '../features/home/_harness.dart';
import '_shot_support.dart';

Future<TestEnv> _env(WidgetTester tester, DevicePlatform platform) => createEnv(
  tester,
  settings: const AppSettings(serverAddress: 'https://example.com'),
  createClient: (options) => SpyClient(
    options: MockOptions.test(
      defaultServer: 'https://example.com',
      platform: platform,
      windowsInstalled: false,
      initialSettings: options.initialSettings,
    ),
  ),
);

void main() {
  setUpAll(loadShotFonts);

  // Light in Chinese, dark in English, so that both languages are seen.
  const looks = [
    ('light-zh', Brightness.light, Locale('zh')),
    ('dark-en', Brightness.dark, Locale('en')),
  ];

  for (final (look, brightness, locale) in looks) {
    testWidgets('home page with the notice $look', (tester) async {
      await _env(tester, DevicePlatform.macos);
      shotSize(tester, const Size(1100, 720));
      await tester.pumpWidget(shotApp(const HomePage(), brightness: brightness, locale: locale));
      await tester.pumpAndSettle();
      await saveShot(tester, 'first-run-home-notice-$look');
    }, skip: !canShoot);

    testWidgets('home page with the notice in a narrow window $look', (tester) async {
      await _env(tester, DevicePlatform.macos);
      shotSize(tester, const Size(520, 860));
      await tester.pumpWidget(shotApp(const HomePage(), brightness: brightness, locale: locale));
      await tester.pumpAndSettle();
      await saveShot(tester, 'first-run-home-notice-narrow-$look');
    }, skip: !canShoot);

    testWidgets('home page on a Windows copy that is not installed $look', (tester) async {
      await _env(tester, DevicePlatform.windows);
      shotSize(tester, const Size(1100, 760));
      await tester.pumpWidget(shotApp(const HomePage(), brightness: brightness, locale: locale));
      await tester.pumpAndSettle();
      await saveShot(tester, 'first-run-home-notice-windows-portable-$look');
    }, skip: !canShoot);

    testWidgets('home page after the notice was dismissed $look', (tester) async {
      await _env(tester, DevicePlatform.macos);
      shotSize(tester, const Size(1100, 720));
      await tester.pumpWidget(shotApp(const HomePage(), brightness: brightness, locale: locale));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('home-privacy-dismiss')));
      await tester.pumpAndSettle();
      await saveShot(tester, 'first-run-home-dismissed-$look');
    }, skip: !canShoot);
  }
}
