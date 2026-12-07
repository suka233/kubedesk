// Renders reference images of the privacy lines and the update switch on the desktop: the update
// section of the settings, the first-run server step, the dialog that changes the server, and the
// install dialog. Only runs when KD_SHOT_DIR names a folder to write them to (see
// _shot_support.dart).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/install/install_dialog.dart';
import 'package:kubedesk_desktop/features/onboarding/onboarding_page.dart';
import 'package:kubedesk_desktop/features/onboarding/server_setup.dart';
import 'package:kubedesk_desktop/features/settings/maintenance_settings.dart';
import 'package:kubedesk_desktop/features/settings/settings_widgets.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';

import '../features/onboarding/_harness.dart' show TestEnv;
import '_shot_support.dart';

void main() {
  setUpAll(loadShotFonts);

  // Light in Chinese, dark in English, so that both languages are seen.
  const looks = [
    ('light-zh', Brightness.light, Locale('zh')),
    ('dark-en', Brightness.dark, Locale('en')),
  ];

  for (final (look, brightness, locale) in looks) {
    for (final enabled in [true, false]) {
      testWidgets('update section with automatic checks ${enabled ? 'on' : 'off'} $look', (
        tester,
      ) async {
        await TestEnv.create(platform: DevicePlatform.windows);
        // Starting with the checks off keeps the mock from scheduling anything while it is set up.
        final maintenance = MockDesktopMaintenance(autoCheckForUpdates: false)..start();
        addTearDown(maintenance.dispose);
        shotSize(tester, const Size(720, 330));
        await tester.pumpWidget(
          shotApp(
            Builder(
              builder: (context) => SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: SettingsSection(
                  title: context.l10n.settingsSectionSystem,
                  children: [MaintenanceSettings(maintenance: maintenance)],
                ),
              ),
            ),
            brightness: brightness,
            locale: locale,
          ),
        );
        await tester.pump();
        await tester.pump();
        if (enabled) {
          await maintenance.setAutoCheckForUpdates(true);
          // Lets the switch finish sliding.
          await tester.pumpAndSettle();
        }
        await saveShot(tester, 'settings-update-switch-${enabled ? 'on' : 'off'}-$look');
        // Stops the schedule the switch started.
        await maintenance.setAutoCheckForUpdates(false);
      }, skip: !canShoot);
    }

    testWidgets('first-run server step $look', (tester) async {
      await TestEnv.create(platform: DevicePlatform.windows);
      shotSize(tester, const Size(940, 640));
      await tester.pumpWidget(
        shotApp(
          OnboardingPage(onFinished: () {}, onSkip: () {}),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
      await saveShot(tester, 'onboarding-server-privacy-$look');
    }, skip: !canShoot);

    testWidgets('first-run server step with the link focused $look', (tester) async {
      await TestEnv.create(platform: DevicePlatform.windows);
      shotSize(tester, const Size(940, 640));
      await tester.pumpWidget(
        shotApp(
          OnboardingPage(onFinished: () {}, onSkip: () {}),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
      // The address field has the focus at first; the link is the next stop.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      await saveShot(tester, 'onboarding-server-privacy-link-focus-$look');
    }, skip: !canShoot);

    testWidgets('first-run server step in a narrow window $look', (tester) async {
      await TestEnv.create(platform: DevicePlatform.windows);
      shotSize(tester, const Size(420, 760));
      await tester.pumpWidget(
        shotApp(
          OnboardingPage(onFinished: () {}, onSkip: () {}),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
      await saveShot(tester, 'onboarding-server-privacy-narrow-$look');
    }, skip: !canShoot);

    testWidgets('dialog that changes the server $look', (tester) async {
      await TestEnv.create(platform: DevicePlatform.windows);
      shotSize(tester, const Size(760, 560));
      await tester.pumpWidget(
        shotApp(
          Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () => unawaited(
                  showDialog<void>(
                    context: context,
                    builder: (context) => KdDialog(
                      title: context.l10n.settingsServerChangeTitle,
                      icon: Icons.dns_outlined,
                      maxWidth: 520,
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(context).pop(),
                          child: Text(context.l10n.actionCancel),
                        ),
                      ],
                      child: ServerSetupPanel(
                        initialAddress: SettingsController.instance.value.serverAddress,
                        onTrusted: (_) {},
                      ),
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
      await saveShot(tester, 'change-server-privacy-$look');
    }, skip: !canShoot);

    testWidgets('install dialog $look', (tester) async {
      final client = MockKubeDeskClient(
        options: const MockOptions.test(
          platform: DevicePlatform.windows,
          windowsInstalled: false,
          initialSettings: AppSettings(serverAddress: 'https://example.com'),
        ),
      );
      KubeDeskClient.instance = client;
      await tester.runAsync(() => client.start(dataDir: 'test'));
      SettingsController.instance = SettingsController(client);
      await tester.runAsync(SettingsController.instance.load);
      addTearDown(() => unawaited(client.dispose()));
      shotSize(tester, const Size(760, 760));
      await tester.pumpWidget(
        shotApp(
          Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () => unawaited(showInstallDialog(context)),
                child: const Text('open'),
              ),
            ),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byKey(const ValueKey('install-note-privacy')), findsOneWidget);
      await saveShot(tester, 'install-dialog-privacy-$look');
    }, skip: !canShoot);
  }
}
