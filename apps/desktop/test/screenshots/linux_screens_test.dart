// Renders reference images of the Linux desktop: the home card where hosting works with limits
// (an X11 session) and where it does not (a Wayland session, no display), the update notice and
// the update section when a new version has to be downloaded by hand, and the settings with what
// a Linux desktop does not have left out. Each in both languages and both brightnesses. Only runs
// when KD_SHOT_DIR names a folder to write them to (see _shot_support.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/settings/maintenance_notice.dart';
import 'package:kubedesk_desktop/features/settings/maintenance_settings.dart';
import 'package:kubedesk_desktop/features/settings/settings_accept.dart';
import 'package:kubedesk_desktop/features/settings/settings_page.dart';

import '../features/home/_harness.dart' show SpyClient, createEnv;
import '../features/onboarding/_harness.dart' as onboarding;
import '_shot_support.dart';

const _looks = [
  ('light-zh', Brightness.light, Locale('zh')),
  ('light-en', Brightness.light, Locale('en')),
  ('dark-zh', Brightness.dark, Locale('zh')),
  ('dark-en', Brightness.dark, Locale('en')),
];

const _x11 = HostPlatformSupport(level: HostSupportLevel.experimental, sessionType: 'x11');
const _wayland = HostPlatformSupport(
  level: HostSupportLevel.unavailable,
  reason: HostUnavailableReason.waylandSession,
  sessionType: 'wayland',
);
const _noDisplay = HostPlatformSupport(
  level: HostSupportLevel.unavailable,
  reason: HostUnavailableReason.noDisplay,
);

MockOptions _options(MockOptions base, HostPlatformSupport support) => MockOptions.test(
  platform: DevicePlatform.linux,
  initialSettings: base.initialSettings,
  hostPlatformSupport: support,
);

void main() {
  setUpAll(loadShotFonts);

  /// A schedule that is off, so that the test ends without a timer and the simulated check
  /// finds the new version only when asked to.
  Future<MockManualUpdateMaintenance> manualUpdate() async {
    final update = MockManualUpdateMaintenance(
      downloadUrl: 'https://example.com/KubeDesk-0.1.5-linux-x86_64.deb',
    );
    await update.setAutoCheckForUpdates(false);
    addTearDown(update.dispose);
    return update;
  }

  for (final (look, brightness, locale) in _looks) {
    for (final (name, support) in [
      ('x11', _x11),
      ('wayland', _wayland),
      ('no-display', _noDisplay),
    ]) {
      testWidgets('home, Linux $name ($look)', (tester) async {
        await createEnv(
          tester,
          createClient: (options) => SpyClient(options: _options(options, support)),
        );
        shotSize(tester, const Size(1100, 720));
        await tester.pumpWidget(shotApp(const HomePage(), brightness: brightness, locale: locale));
        await tester.pump();
        await tester.pump();
        await saveShot(tester, 'linux-home-$name-$look');
      }, skip: !canShoot);
    }

    for (final (name, support) in [('x11', _x11), ('wayland', _wayland)]) {
      testWidgets('home in a narrow window, Linux $name ($look)', (tester) async {
        await createEnv(
          tester,
          createClient: (options) => SpyClient(options: _options(options, support)),
        );
        shotSize(tester, const Size(420, 900));
        await tester.pumpWidget(shotApp(const HomePage(), brightness: brightness, locale: locale));
        await tester.pump();
        await tester.pump();
        await saveShot(tester, 'linux-home-narrow-$name-$look');
      }, skip: !canShoot);
    }

    testWidgets('home with the update notice, Linux x11 ($look)', (tester) async {
      final update = await manualUpdate();
      await createEnv(
        tester,
        createClient: (options) => SpyClient(options: _options(options, _x11), maintenance: update),
      );
      await tester.runAsync(update.checkForUpdates);
      shotSize(tester, const Size(1100, 720));
      await tester.pumpWidget(
        shotApp(
          const Column(
            children: [
              MaintenanceNotice(),
              Expanded(child: HomePage()),
            ],
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pump();
      await tester.pump();
      await saveShot(tester, 'linux-home-update-notice-$look');
    }, skip: !canShoot);

    Future<void> settings(
      WidgetTester tester, {
      required HostPlatformSupport support,
      required Size size,
      required Finder scrollTo,
      double alignment = 0.02,
    }) async {
      final update = await manualUpdate();
      await onboarding.TestEnv.create(
        platform: DevicePlatform.linux,
        initial: const AppSettings(serverAddress: 'https://example.com'),
        createClient: (options) =>
            MockKubeDeskClient(options: _options(options, support), maintenance: update),
      );
      await tester.runAsync(update.checkForUpdates);
      shotSize(tester, size);
      await tester.pumpWidget(
        shotApp(
          SettingsPage(onBack: () {}),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
      // Brings the part to look at into the window.
      await Scrollable.ensureVisible(tester.element(scrollTo.first), alignment: alignment);
      await tester.pumpAndSettle();
    }

    testWidgets('settings, the update with a new version, Linux ($look)', (tester) async {
      await settings(
        tester,
        support: _x11,
        size: const Size(860, 520),
        scrollTo: find.byType(MaintenanceSettings),
        alignment: 0.16,
      );
      await saveShot(tester, 'linux-settings-update-$look');
    }, skip: !canShoot);

    testWidgets('settings, security of a Linux desktop in an X11 session ($look)', (tester) async {
      await settings(
        tester,
        support: _x11,
        size: const Size(860, 1500),
        scrollTo: find.byType(AcceptModeOptions),
        alignment: 0.1,
      );
      await saveShot(tester, 'linux-settings-x11-security-$look');
    }, skip: !canShoot);

    testWidgets('settings, system of a Linux desktop in an X11 session ($look)', (tester) async {
      await settings(
        tester,
        support: _x11,
        size: const Size(860, 900),
        scrollTo: find.byType(MaintenanceSettings),
        alignment: 0.7,
      );
      await saveShot(tester, 'linux-settings-x11-system-$look');
    }, skip: !canShoot);

    testWidgets('settings, a Linux desktop in a Wayland session ($look)', (tester) async {
      await settings(
        tester,
        support: _wayland,
        size: const Size(860, 900),
        scrollTo: find.byKey(const ValueKey('host-support-unavailable')),
        alignment: 0.4,
      );
      await saveShot(tester, 'linux-settings-wayland-$look');
    }, skip: !canShoot);
  }
}
