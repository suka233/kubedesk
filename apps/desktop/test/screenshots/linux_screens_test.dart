// Renders reference images of the Linux desktop: the home card where hosting works with limits
// (an X11 session, a Wayland session shared through the desktop portal, with and without the
// background service) and where it does not (a Wayland session without the portal, no display),
// the update notice and the update section when a new version has to be downloaded by hand, and
// the settings with what a Linux desktop does not have left out or has because of the service,
// also for a sign-in that is not an administrator, the switch for capturing the sign-in and lock
// screens, and the errors shown for a Linux computer that refuses a connection. Each in both
// languages and both brightnesses. Only runs when KD_SHOT_DIR names a folder to write them to (see
// _shot_support.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/connect/connect_dialogs.dart';
import 'package:kubedesk_desktop/features/connect/connect_errors.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/settings/maintenance_notice.dart';
import 'package:kubedesk_desktop/features/settings/maintenance_settings.dart';
import 'package:kubedesk_desktop/features/settings/settings_accept.dart';
import 'package:kubedesk_desktop/features/settings/settings_page.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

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
const _portalUnavailable = HostPlatformSupport(
  level: HostSupportLevel.unavailable,
  reason: HostUnavailableReason.portalUnavailable,
  sessionType: 'wayland',
);

HostPlatformSupport _portal(HostConsent consent, {bool viewOnly = false}) => HostPlatformSupport(
  level: HostSupportLevel.experimental,
  sessionType: 'wayland',
  backend: HostCaptureBackend.portal,
  consent: consent,
  viewOnly: viewOnly,
);

/// The deb package's background service, with the scheduled update check off so that a test ends
/// without a timer and the update row stays quiet.
MockLinuxServiceMaintenance _service({bool running = true, bool readOnly = false}) =>
    MockLinuxServiceMaintenance(
      running: running,
      readOnly: readOnly,
      availableVersion: '',
      autoCheckForUpdates: false,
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

    // The home card with the notes of the Linux desktop as of the background service and the
    // desktop portal. [makeService] is null for a computer without the service (the AppImage);
    // each picture gets its own, because the client closes it when the test ends.
    for (final (name, support, makeService)
        in <(String, HostPlatformSupport, MockLinuxServiceMaintenance Function()?)>[
          ('service-x11', _x11, _service),
          ('service-stopped-x11', _x11, () => _service(running: false)),
          ('portal-once', _portal(HostConsent.once), null),
          ('portal-each-time', _portal(HostConsent.eachTime), null),
          ('service-portal-view-only', _portal(HostConsent.eachTime, viewOnly: true), _service),
          ('portal-unavailable', _portalUnavailable, null),
        ]) {
      for (final (frame, size) in [
        ('', const Size(1100, 980)),
        ('narrow-', const Size(420, 1500)),
      ]) {
        testWidgets('home ${frame.isEmpty ? '' : 'in a narrow window, '}Linux $name ($look)', (
          tester,
        ) async {
          final service = makeService?.call();
          final env = await createEnv(
            tester,
            createClient: (options) =>
                SpyClient(options: _options(options, support), maintenance: service),
          );
          if (service?.running ?? false) env.client.setHostBackend(HostBackend.service);
          shotSize(tester, size);
          await tester.pumpWidget(
            shotApp(const HomePage(), brightness: brightness, locale: locale),
          );
          await tester.pump();
          await tester.pump();
          await saveShot(tester, 'linux-home-$frame$name-$look');
        }, skip: !canShoot);
      }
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

    Future<MockKubeDeskClient> settings(
      WidgetTester tester, {
      required HostPlatformSupport support,
      required Size size,
      required Finder scrollTo,
      double alignment = 0.02,
      MockManualUpdateMaintenance? maintenance,
      bool drmOn = false,
    }) async {
      final update = maintenance ?? await manualUpdate();
      final env = await onboarding.TestEnv.create(
        platform: DevicePlatform.linux,
        initial: const AppSettings(serverAddress: 'https://example.com'),
        createClient: (options) =>
            MockKubeDeskClient(options: _options(options, support), maintenance: update),
      );
      if (maintenance is MockLinuxServiceMaintenance && maintenance.running) {
        env.client.setHostBackend(HostBackend.service);
      }
      if (drmOn) await env.client.connectTargets.setDrmCapture(true);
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
      return env.client;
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

    // With the background service: unattended access in the security settings, the service on its
    // row in the system settings, the setup guide, and all of it for a sign-in that may only look.
    for (final (name, readOnly) in [('', false), ('-read-only', true)]) {
      testWidgets('settings, security of a Linux desktop with the service$name ($look)', (
        tester,
      ) async {
        await settings(
          tester,
          support: _x11,
          size: const Size(860, 1500),
          // The section starts with its note where a sign-in may only look.
          scrollTo: find.byKey(
            readOnly
                ? const ValueKey('settings-service-read-only')
                : const ValueKey('settings-accept-fixedPasswordDirect'),
          ),
          alignment: readOnly ? 0.1 : 0.08,
          maintenance: _service(readOnly: readOnly),
        );
        await saveShot(tester, 'linux-settings-service$name-security-$look');
      }, skip: !canShoot);

      testWidgets('settings, setup guide of a Linux desktop with the service$name ($look)', (
        tester,
      ) async {
        await settings(
          tester,
          support: _x11,
          size: const Size(860, 900),
          scrollTo: find.byKey(const ValueKey('settings-unattended-open')),
          alignment: 0.5,
          maintenance: _service(readOnly: readOnly),
        );
        await tester.tap(find.byKey(const ValueKey('settings-unattended-open')));
        await tester.pumpAndSettle();
        await saveShot(tester, 'linux-wizard-service$name-$look');
      }, skip: !canShoot);
    }

    testWidgets('settings, system of a Linux desktop with the service ($look)', (tester) async {
      await settings(
        tester,
        support: _x11,
        size: const Size(860, 900),
        scrollTo: find.byKey(const ValueKey('settings-background-state')),
        alignment: 0.3,
        maintenance: _service(),
      );
      await saveShot(tester, 'linux-settings-service-system-$look');
    }, skip: !canShoot);

    testWidgets('settings, the service installed but stopped ($look)', (tester) async {
      await settings(
        tester,
        support: _x11,
        size: const Size(860, 900),
        scrollTo: find.byKey(const ValueKey('settings-background-state')),
        alignment: 0.3,
        maintenance: _service(running: false),
      );
      await saveShot(tester, 'linux-settings-service-stopped-system-$look');
    }, skip: !canShoot);

    // The switch for reading the sign-in and lock screens from the graphics card: off, on, and as
    // a sign-in that may only look sees it.
    for (final (name, readOnly, drmOn) in [
      ('off', false, false),
      ('on', false, true),
      ('read-only', true, true),
    ]) {
      testWidgets('settings, capture of the sign-in and lock screens, $name ($look)', (
        tester,
      ) async {
        await settings(
          tester,
          support: _x11,
          size: const Size(860, 640),
          scrollTo: find.byKey(const ValueKey('settings-drm-capture')),
          alignment: 0.5,
          maintenance: _service(readOnly: readOnly),
          drmOn: drmOn,
        );
        await saveShot(tester, 'linux-settings-drm-$name-$look');
      }, skip: !canShoot);
    }

    testWidgets('settings, capture of the sign-in and lock screens, in a narrow window ($look)', (
      tester,
    ) async {
      await settings(
        tester,
        support: _x11,
        size: const Size(420, 760),
        scrollTo: find.byKey(const ValueKey('settings-drm-capture')),
        alignment: 0.5,
        maintenance: _service(),
        drmOn: true,
      );
      await saveShot(tester, 'linux-settings-drm-narrow-$look');
    }, skip: !canShoot);

    testWidgets('setup guide, the sleep reminder, with the service ($look)', (tester) async {
      await settings(
        tester,
        support: _x11,
        size: const Size(860, 900),
        scrollTo: find.byKey(const ValueKey('settings-unattended-open')),
        alignment: 0.5,
        maintenance: _service(),
      );
      await tester.tap(find.byKey(const ValueKey('settings-unattended-open')));
      await tester.pumpAndSettle();
      await saveShot(tester, 'linux-wizard-sleep-$look');
    }, skip: !canShoot);

    // The error a person gets for a Linux computer that refuses the connection.
    for (final (name, code) in [
      ('wayland-sign-in', KdErrorCode.linuxWaylandSignIn),
      ('text-console', KdErrorCode.linuxTextConsole),
      ('no-graphical-session', KdErrorCode.linuxNoGraphicalSession),
      ('desktop-helper-pending', KdErrorCode.linuxDesktopHelperPending),
      ('confirmation-unavailable', KdErrorCode.linuxDesktopConfirmationUnavailable),
    ]) {
      testWidgets('connect error, $name ($look)', (tester) async {
        shotSize(tester, const Size(720, 460));
        await tester.pumpWidget(
          shotApp(
            Builder(
              builder: (context) => Center(
                child: FilledButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => ConnectErrorDialog(
                      info: describeConnectError(
                        context.l10n,
                        KdError(code),
                        peerId: 'a40552016',
                      ),
                    ),
                  ),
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
        await saveShot(tester, 'linux-connect-error-$name-$look');
      }, skip: !canShoot);
    }

    testWidgets('settings, a Linux desktop in a Wayland session without the portal ($look)', (
      tester,
    ) async {
      await settings(
        tester,
        support: _portalUnavailable,
        size: const Size(860, 900),
        scrollTo: find.byKey(const ValueKey('host-support-unavailable')),
        alignment: 0.4,
      );
      await saveShot(tester, 'linux-settings-portal-unavailable-$look');
    }, skip: !canShoot);
  }
}
