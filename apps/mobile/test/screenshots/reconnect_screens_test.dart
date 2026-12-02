// Renders reference images of how the phone app shows a lost connection to the server: the line
// on the home page in its three states, the list that stays when it cannot be read again, and the
// sheet for a connection that failed because our own server is down. Only runs when KD_SHOT_DIR
// names a folder to write them to (see _shot_support.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/account/my_devices.dart';
import 'package:kubedesk_mobile/features/connect/connect_errors.dart';
import 'package:kubedesk_mobile/features/connect/connect_sheets.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/l10n/l10n.dart';

import '../features/connect/settle.dart';
import '_shot_support.dart';

const _owner = 'user-1';

List<AccountDevice> _devices() => [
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
    id: 'mac-mini',
    name: 'Mac mini (living room)',
    alias: 'Living room Mac',
    platform: 'macos',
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

  // Light in Chinese, dark in English, so that both languages are seen.
  const looks = [
    ('light', LanguageSetting.zh, ThemeSetting.light),
    ('dark', LanguageSetting.en, ThemeSetting.dark),
  ];

  for (final (look, language, theme) in looks) {
    testWidgets('phone home online $look', (tester) async {
      await startShot(
        tester,
        (_) => const HomePage(),
        account: MockAccounts.plain,
        language: language,
        theme: theme,
        setup: (c) => c.mockAccountDevices = _devices(),
      );
      await saveShot(tester, 'mobile-home-online-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('phone home reconnecting $look', (tester) async {
      final client = await startShot(
        tester,
        (_) => const HomePage(),
        account: MockAccounts.plain,
        language: language,
        theme: theme,
        setup: (c) => c.mockAccountDevices = _devices(),
      );
      client.simulateServerDisconnect(retryDelay: const Duration(seconds: 30));
      // The spinner draws a longer arc a little way into its turn.
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 650));
      await saveShot(tester, 'mobile-home-reconnecting-$look');
      client.simulateServerOffline();
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('phone home gave up $look', (tester) async {
      final client = await startShot(
        tester,
        (_) => const HomePage(),
        account: MockAccounts.plain,
        language: language,
        theme: theme,
        setup: (c) => c.mockAccountDevices = _devices(),
      );
      client.setServerStatus(
        const ServerStatus.error(
          KdErrorCode.serverKeyMismatch,
          'The identity key of the server is not the one this phone trusts.',
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await saveShot(tester, 'mobile-home-error-$look');
      // The core's own message, English whatever the language, opens on request.
      await tester.tap(find.byKey(const ValueKey('server-error-toggle')));
      await tester.pumpAndSettle();
      await saveShot(tester, 'mobile-home-error-details-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('phone my devices keeps the last list $look', (tester) async {
      final client = await startShot(
        tester,
        (_) => Scaffold(
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: MyDevicesSection(onConnect: (_) {}),
            ),
          ),
        ),
        account: MockAccounts.plain,
        language: language,
        theme: theme,
        size: const Size(390, 520),
        setup: (c) => c.mockAccountDevices = _devices(),
      );
      client.failNext('devices', const KdError(KdErrorCode.network));
      await tester.tap(find.byKey(const ValueKey('my-devices-refresh')));
      await tester.pumpAndSettle();
      await saveShot(tester, 'mobile-my-devices-stale-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);

    testWidgets('phone connect error server down $look', (tester) async {
      await startShot(
        tester,
        (context) {
          final t = context.kd;
          final info = describeConnectError(
            context.l10n,
            const KdError(KdErrorCode.serverUnavailable),
            peerId: 'office-pc',
          );
          return Scaffold(
            backgroundColor: t.scrim,
            body: Align(
              alignment: Alignment.bottomCenter,
              child: Material(
                color: t.surfaceRaised,
                shape: const RoundedRectangleBorder(
                  borderRadius: BorderRadius.vertical(top: Radius.circular(KdTokens.rDialog)),
                ),
                child: ConnectErrorSheet(info: info),
              ),
            ),
          );
        },
        account: MockAccounts.plain,
        language: language,
        theme: theme,
        size: const Size(390, 640),
      );
      await settle(tester);
      await saveShot(tester, 'mobile-connect-server-down-$look');
      await tester.pumpWidget(const SizedBox.shrink());
    }, skip: !canShoot);
  }
}
