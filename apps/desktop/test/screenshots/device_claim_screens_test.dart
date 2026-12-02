// Renders reference images of adding this computer to My devices on the desktop: the option in the
// sign-in dialog, the list with this computer in it, the line that offers to add it, the line that
// says it waits for the server, and the question before a device is taken out of the list. Only
// runs when KD_SHOT_DIR names a folder to write them to (see _shot_support.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/account/account_card.dart';
import 'package:kubedesk_desktop/features/account/sign_in_dialog.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';

import '../features/account/_account_harness.dart';
import '_shot_support.dart';

const _owner = 'user-1';

List<AccountDevice> _devices({required bool withThisComputer}) => [
  if (withThisComputer)
    const AccountDevice(
      id: 'desk-482907',
      name: 'Studio Mac',
      platform: 'macos',
      online: true,
      ownerId: _owner,
    ),
  const AccountDevice(
    id: 'office-pc',
    name: 'Office PC',
    platform: 'windows',
    online: true,
    ownerId: _owner,
  ),
  const AccountDevice(
    id: 'mac-mini',
    name: 'Mac mini (living room)',
    alias: 'Living room Mac',
    platform: 'macos',
    online: true,
    ownerId: _owner,
  ),
  const AccountDevice(
    id: 'pad-1',
    name: 'iPad',
    platform: 'ios',
    online: true,
    ownerId: _owner,
  ),
  AccountDevice(
    id: 'build-box',
    name: 'Build box',
    platform: 'linux',
    online: false,
    lastSeenAt: DateTime.now().subtract(const Duration(hours: 3)),
    ownerId: _owner,
  ),
];

void main() {
  setUpAll(loadShotFonts);
  setUp(HomeNavigation.reset);

  // Light in Chinese, dark in English, so that both languages are seen.
  const looks = [
    ('light', Brightness.light, Locale('zh')),
    ('dark', Brightness.dark, Locale('en')),
  ];

  Future<AccountEnv> pumpCard(
    WidgetTester tester,
    Brightness brightness,
    Locale locale, {
    required bool withThisComputer,
    bool serverUp = true,
  }) async {
    final env = await AccountEnv.create(tester);
    env.client.mockAccountDevices = _devices(withThisComputer: withThisComputer);
    if (!serverUp) env.client.simulateServerOffline();
    shotSize(tester, const Size(680, 560));
    await tester.pumpWidget(
      shotApp(
        SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: AccountCard(gap: 0, onConnect: (_) {}),
        ),
        brightness: brightness,
        locale: locale,
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    return env;
  }

  for (final (look, brightness, locale) in looks) {
    final zh = locale.languageCode == 'zh';

    testWidgets('desktop sign-in option $look', (tester) async {
      await AccountEnv.create(tester, signedIn: false);
      shotSize(tester, const Size(900, 760));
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
      await tester.enterText(find.byKey(const ValueKey('sign-in-username')), 'alex');
      await tester.enterText(find.byKey(const ValueKey('sign-in-password')), 'a-password');
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'desktop-sign-in-claim-$look');
    }, skip: !canShoot);

    testWidgets('desktop my devices with this computer $look', (tester) async {
      await pumpCard(tester, brightness, locale, withThisComputer: true);
      await saveShot(tester, 'desktop-my-devices-local-$look');
    }, skip: !canShoot);

    testWidgets('desktop my devices add line $look', (tester) async {
      await pumpCard(tester, brightness, locale, withThisComputer: false);
      await saveShot(tester, 'desktop-my-devices-add-$look');
    }, skip: !canShoot);

    testWidgets('desktop my devices waiting for the server $look', (tester) async {
      await pumpCard(tester, brightness, locale, withThisComputer: false, serverUp: false);
      await tester.tap(find.byKey(const ValueKey('device-claim-add')));
      await tester.pump();
      await tester.pump();
      // The toast has gone; the line stays.
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(seconds: 2));
      }
      await saveShot(tester, 'desktop-my-devices-pending-$look');
    }, skip: !canShoot);

    testWidgets('desktop my devices remove question $look', (tester) async {
      await pumpCard(tester, brightness, locale, withThisComputer: true);
      await tester.tap(find.byKey(const ValueKey('device-more-mac-mini')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('menu-remove-device')));
      await tester.pumpAndSettle();
      expect(
        zh ? find.textContaining('从我的设备移除') : find.textContaining('My devices?'),
        findsWidgets,
      );
      await saveShot(tester, 'desktop-my-devices-remove-confirm-$look');
    }, skip: !canShoot);
  }
}
