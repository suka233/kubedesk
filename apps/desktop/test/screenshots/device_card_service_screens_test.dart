// Renders reference images of the home card for a Remote Desktop sign-in: the read-only card for
// each reason the passwords are not shown, the card of an older background service, and the
// "Learn more" dialog of both. Each in both languages and both brightnesses. Only runs when
// KD_SHOT_DIR names a folder to write them to (see _shot_support.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/home/device_card.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';

import '../features/home/_harness.dart' show SpyClient, TestEnv, createEnv;
import '_shot_support.dart';

const _looks = [
  ('light-zh', Brightness.light, Locale('zh')),
  ('light-en', Brightness.light, Locale('en')),
  ('dark-zh', Brightness.dark, Locale('zh')),
  ('dark-en', Brightness.dark, Locale('en')),
];

WindowsHostStatus _status(
  HostServiceReadOnlyReason? reason, {
  WindowsSessionKind kind = WindowsSessionKind.rdp,
}) => WindowsHostStatus(
  deviceId: '482113906',
  deviceName: 'Office PC',
  serverStatus: ServerStatusKind.online,
  readOnlyReason: reason,
  currentWindowsSessionId: 2,
  windowsSessions: [
    const HostWindowsSession(
      id: 1,
      kind: WindowsSessionKind.console,
      username: 'Example Owner',
      selectable: true,
    ),
    HostWindowsSession(id: 2, kind: kind, username: 'Example User', selectable: true),
  ],
);

void main() {
  setUpAll(loadShotFonts);

  Future<TestEnv> home(
    WidgetTester tester,
    Brightness brightness,
    Locale locale, {
    Size size = const Size(1100, 640),
  }) async {
    // The sign-in this card is about only exists on Windows.
    final env = await createEnv(
      tester,
      createClient: (options) => SpyClient(
        options: MockOptions.test(
          platform: DevicePlatform.windows,
          initialSettings: options.initialSettings,
        ),
      ),
    );
    shotSize(tester, size);
    await tester.pumpWidget(shotApp(const HomePage(), brightness: brightness, locale: locale));
    await tester.pump();
    await tester.pump();
    return env;
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
    // The line that offered to add this computer closes.
    await tester.pump(const Duration(milliseconds: 400));
  }

  for (final (look, brightness, locale) in _looks) {
    final cases = [
      (
        'different-user',
        HostServiceReadOnlyReason.differentConsoleUser,
        WindowsSessionKind.rdp,
      ),
      (
        'vacant-console',
        HostServiceReadOnlyReason.vacantConsoleNeedsAdministrator,
        WindowsSessionKind.rdp,
      ),
      (
        'unavailable',
        HostServiceReadOnlyReason.fullPanelUnavailable,
        WindowsSessionKind.console,
      ),
    ];
    for (final (name, reason, kind) in cases) {
      testWidgets('read-only home card, $name ($look)', (tester) async {
        final env = await home(tester, brightness, locale);
        env.client.setHostServiceConnection(
          HostServiceConnection.readOnly,
          status: _status(reason, kind: kind),
        );
        await settle(tester);
        await saveShot(tester, 'desktop-home-read-only-$name-$look');
      }, skip: !canShoot);
    }

    testWidgets('read-only home card, Learn more ($look)', (tester) async {
      final env = await home(tester, brightness, locale);
      env.client.setHostServiceConnection(
        HostServiceConnection.readOnly,
        status: _status(HostServiceReadOnlyReason.differentConsoleUser),
      );
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('device-card-learn-more')));
      await tester.pumpAndSettle();
      await saveShot(tester, 'desktop-home-read-only-learn-more-$look');
    }, skip: !canShoot);

    testWidgets('read-only home card, narrow window ($look)', (tester) async {
      final env = await createEnv(
        tester,
        createClient: (options) => SpyClient(
          options: MockOptions.test(
            platform: DevicePlatform.windows,
            initialSettings: options.initialSettings,
          ),
        ),
      );
      shotSize(tester, const Size(400, 460));
      await tester.pumpWidget(
        shotApp(
          const SingleChildScrollView(padding: EdgeInsets.all(16), child: DeviceCard()),
          brightness: brightness,
          locale: locale,
        ),
      );
      env.client.setHostServiceConnection(
        HostServiceConnection.readOnly,
        status: _status(HostServiceReadOnlyReason.vacantConsoleNeedsAdministrator),
      );
      await settle(tester);
      await saveShot(tester, 'desktop-home-read-only-narrow-$look');
    }, skip: !canShoot);

    testWidgets('home card of an older service ($look)', (tester) async {
      final env = await home(tester, brightness, locale);
      env.client.setHostServiceConnection(HostServiceConnection.otherSession);
      await settle(tester);
      await saveShot(tester, 'desktop-home-other-session-$look');
    }, skip: !canShoot);

    testWidgets('home card of an older service, Learn more ($look)', (tester) async {
      final env = await home(tester, brightness, locale);
      env.client.setHostServiceConnection(HostServiceConnection.otherSession);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('device-card-learn-more')));
      await tester.pumpAndSettle();
      await saveShot(tester, 'desktop-home-other-session-learn-more-$look');
    }, skip: !canShoot);
  }
}
