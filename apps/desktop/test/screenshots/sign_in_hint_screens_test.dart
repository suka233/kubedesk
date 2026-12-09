// Renders reference images of how the desktop tells people that signing in is optional: the home
// page signed out and signed in, the note in the sign-in dialog, and the account row in the
// settings. Only runs when KD_SHOT_DIR names a folder to write them to (see _shot_support.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/account/account_settings.dart';
import 'package:kubedesk_desktop/features/account/sign_in_dialog.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';

import '../features/account/_account_harness.dart';
import '../features/home/_harness.dart' show SpyClient, createEnv;
import '_shot_support.dart';

const _owner = 'user-1';

const _devices = [
  AccountDevice(
    id: 'office-pc',
    name: 'Office PC',
    platform: 'windows',
    online: true,
    ownerId: _owner,
  ),
  AccountDevice(
    id: 'mac-mini',
    name: 'Mac mini (living room)',
    alias: 'Living room Mac',
    platform: 'macos',
    online: true,
    ownerId: _owner,
  ),
];

void main() {
  setUpAll(loadShotFonts);
  setUp(HomeNavigation.reset);

  const looks = [
    ('zh-light', Brightness.light, Locale('zh')),
    ('zh-dark', Brightness.dark, Locale('zh')),
    ('en-light', Brightness.light, Locale('en')),
    ('en-dark', Brightness.dark, Locale('en')),
  ];

  Future<void> pumpHome(
    WidgetTester tester,
    Brightness brightness,
    Locale locale, {
    required bool signedIn,
    Size size = const Size(1100, 720),
  }) async {
    final env = await createEnv(
      tester,
      createClient: (options) => SpyClient(
        options: MockOptions.test(
          initialSettings: options.initialSettings,
          initialAccount: signedIn ? MockAccounts.plain : null,
        ),
      ),
    );
    if (signedIn) env.client.mockAccountDevices = _devices;
    shotSize(tester, size);
    await tester.pumpWidget(shotApp(const HomePage(), brightness: brightness, locale: locale));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  for (final (look, brightness, locale) in looks) {
    testWidgets('home signed out $look', (tester) async {
      await pumpHome(tester, brightness, locale, signedIn: false);
      await saveShot(tester, 'home-signed-out-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('sign-in dialog note $look', (tester) async {
      await AccountEnv.create(tester, signedIn: false);
      shotSize(tester, const Size(760, 640));
      await tester.pumpWidget(
        shotApp(
          Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () => showSignInDialog(context),
                child: const Text('open'),
              ),
            ),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await saveShot(tester, 'sign-in-note-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);
  }

  // A narrow window: the columns stack and the header turns into icons.
  for (final (look, brightness, locale) in const [
    ('zh-light', Brightness.light, Locale('zh')),
    ('en-dark', Brightness.dark, Locale('en')),
  ]) {
    testWidgets('home signed out, narrow window $look', (tester) async {
      await pumpHome(tester, brightness, locale, signedIn: false, size: const Size(520, 720));
      await tester.dragUntilVisible(
        find.byKey(const ValueKey('account-card-sign-in')),
        find.byType(SingleChildScrollView).first,
        const Offset(0, -200),
      );
      await tester.pump();
      await saveShot(tester, 'home-signed-out-narrow-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);
  }

  testWidgets('home signed in light-zh', (tester) async {
    await pumpHome(tester, Brightness.light, const Locale('zh'), signedIn: true);
    await saveShot(tester, 'home-signed-in-zh-light');
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !canShoot);

  // Light in Chinese, dark in English, so that both languages and both brightnesses are seen.
  for (final (look, brightness, locale) in const [
    ('zh-light', Brightness.light, Locale('zh')),
    ('en-dark', Brightness.dark, Locale('en')),
  ]) {
    testWidgets('settings account row signed out $look', (tester) async {
      await AccountEnv.create(tester, signedIn: false);
      shotSize(tester, const Size(900, 260));
      await tester.pumpWidget(
        shotApp(
          const SingleChildScrollView(
            padding: EdgeInsets.all(24),
            child: AccountSettingsSection(),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
      await saveShot(tester, 'settings-account-signed-out-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);
  }
}
