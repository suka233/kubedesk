// Renders reference images of adding this phone to My devices: the option in the sign-in sheet,
// the list with this phone in it, the line that offers to add it, the line that says it waits for
// the server, and the question before a device is taken out of the list. Only runs when
// KD_SHOT_DIR names a folder to write them to (see _shot_support.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/account/address_book_sheets.dart';
import 'package:kubedesk_mobile/features/account/my_devices.dart';
import 'package:kubedesk_mobile/features/account/sign_in_sheet.dart';
import 'package:kubedesk_mobile/l10n/l10n.dart';

import '../features/connect/settle.dart';
import '_shot_support.dart';

const _owner = 'user-1';

List<AccountDevice> _devices({required bool withThisPhone}) => [
  if (withThisPhone)
    const AccountDevice(
      id: 'desk-482907',
      name: 'Studio phone',
      platform: 'android',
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

Widget _list() => Scaffold(
  body: SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: MyDevicesSection(onConnect: (_) {}),
    ),
  ),
);

/// A sheet drawn in place, over a scrim, the way the modal route shows it. Drawing it inline
/// keeps the label font of the picture's theme on its buttons.
Widget _sheet(
  BuildContext context, {
  required String title,
  required Widget child,
  Widget? behind,
}) {
  final t = context.kd;
  return Stack(
    children: [
      if (behind != null) Positioned.fill(child: behind),
      Positioned.fill(child: ColoredBox(color: t.scrim)),
      Align(
        alignment: Alignment.bottomCenter,
        child: Material(
          color: t.surfaceRaised,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(KdTokens.rDialog)),
          ),
          child: KdSheetBody(title: title, child: child),
        ),
      ),
    ],
  );
}

void main() {
  setUpAll(loadShotFonts);

  // Light in Chinese, dark in English, so that both languages are seen.
  const looks = [
    ('light', LanguageSetting.zh, ThemeSetting.light),
    ('dark', LanguageSetting.en, ThemeSetting.dark),
  ];

  for (final (look, language, theme) in looks) {
    testWidgets('phone sign-in option $look', (tester) async {
      await startShot(
        tester,
        (context) => Scaffold(
          body: _sheet(context, title: context.l10n.signInTitle, child: const SignInForm()),
        ),
        account: null,
        language: language,
        theme: theme,
        size: const Size(390, 640),
      );
      await tester.enterText(find.byKey(const ValueKey('sign-in-username')), 'alex');
      await tester.enterText(find.byKey(const ValueKey('sign-in-password')), 'demo-password');
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'mobile-sign-in-claim-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('phone my devices with this phone $look', (tester) async {
      await startShot(
        tester,
        (_) => _list(),
        account: MockAccounts.plain,
        language: language,
        theme: theme,
        size: const Size(390, 520),
        setup: (c) => c.mockAccountDevices = _devices(withThisPhone: true),
      );
      await saveShot(tester, 'mobile-my-devices-local-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('phone my devices remove confirmation $look', (tester) async {
      await startShot(
        tester,
        (context) => _sheet(
          context,
          behind: _list(),
          title: context.l10n.myDevicesRemoveTitle('Build box'),
          child: ConfirmChangeBody(
            body: context.l10n.myDevicesRemoveBody,
            action: context.l10n.myDevicesRemoveConfirm,
            onCancel: () {},
            onConfirm: () {},
          ),
        ),
        account: MockAccounts.plain,
        language: language,
        theme: theme,
        size: const Size(390, 700),
        setup: (c) => c.mockAccountDevices = _devices(withThisPhone: true),
      );
      await settle(tester);
      await saveShot(tester, 'mobile-my-devices-remove-confirm-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('phone my devices menu $look', (tester) async {
      await startShot(
        tester,
        (context) => _sheet(
          context,
          behind: _list(),
          title: 'Build box',
          child: Padding(
            padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
            child: KdListGroup(
              children: [
                KdNavRow(
                  icon: Icons.playlist_remove_rounded,
                  tone: KdTone.danger,
                  title: context.l10n.myDevicesRemove,
                  trailing: const SizedBox.shrink(),
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
        account: MockAccounts.plain,
        language: language,
        theme: theme,
        size: const Size(390, 520),
        setup: (c) => c.mockAccountDevices = _devices(withThisPhone: true),
      );
      await settle(tester);
      await saveShot(tester, 'mobile-my-devices-menu-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('phone my devices add line $look', (tester) async {
      await startShot(
        tester,
        (_) => _list(),
        account: MockAccounts.plain,
        language: language,
        theme: theme,
        size: const Size(390, 520),
        setup: (c) => c.mockAccountDevices = _devices(withThisPhone: false),
      );
      await saveShot(tester, 'mobile-my-devices-add-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('phone my devices waiting for the server $look', (tester) async {
      final client = await startShot(
        tester,
        (_) => _list(),
        account: MockAccounts.plain,
        language: language,
        theme: theme,
        size: const Size(390, 520),
        setup: (c) => c.mockAccountDevices = _devices(withThisPhone: false),
      );
      client.simulateServerOffline();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byKey(const ValueKey('device-claim-add')));
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 8),
      );
      ScaffoldMessenger.of(tester.element(find.byType(Scaffold).first)).clearSnackBars();
      await tester.pumpAndSettle();
      await saveShot(tester, 'mobile-my-devices-pending-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);
  }
}
