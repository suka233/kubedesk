import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/settings/unattended_status.dart';

import '../onboarding/_harness.dart';
import '_settings_harness.dart';

const _experimental = HostPlatformSupport(
  level: HostSupportLevel.experimental,
  sessionType: 'x11',
);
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
const _portal = HostPlatformSupport(
  level: HostSupportLevel.experimental,
  sessionType: 'wayland',
  backend: HostCaptureBackend.portal,
  consent: HostConsent.once,
);

Future<void> _linux(
  WidgetTester tester,
  HostPlatformSupport support, {
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  Size size = const Size(940, 7000),
}) async {
  await TestEnv.create(
    platform: DevicePlatform.linux,
    initial: settingsConfigured,
    createClient: (options) => MockKubeDeskClient(
      options: MockOptions.test(
        platform: DevicePlatform.linux,
        initialSettings: options.initialSettings,
        hostPlatformSupport: support,
      ),
    ),
  );
  await pumpSettingsPage(tester, brightness: brightness, locale: locale, size: size);
}

void main() {
  group('on Linux in an X11 session', () {
    testWidgets('leaves out what only macOS and Windows have', (tester) async {
      await _linux(tester, _experimental);

      // No background mode, unattended access, login item, or installed service.
      expect(find.text('Run in the background (unattended)'), findsNothing);
      expect(find.text('Unattended access'), findsNothing);
      expect(find.byKey(const ValueKey('settings-launch-at-login')), findsNothing);
      expect(find.byKey(const ValueKey('settings-unattended-open')), findsNothing);
      expect(find.text('Background running: status and permissions'), findsNothing);
      // Nothing for keeping the computer awake, the camera, or virtual displays.
      expect(find.byKey(const ValueKey('settings-keep-awake')), findsNothing);
      expect(find.byKey(const ValueKey('settings-unattended-camera')), findsNothing);
      expect(find.byKey(const ValueKey('settings-workspace-virtual-display')), findsNothing);
      // The rest of being controlled is there.
      expect(find.text('Security of this device'), findsOneWidget);
      expect(find.text('How to accept connections'), findsOneWidget);
      expect(find.text('Fixed password'), findsOneWidget);
      expect(find.text('Host security'), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-fraud-warnings')), findsOneWidget);
      expect(find.byKey(const ValueKey('host-support-unavailable')), findsNothing);
    });

    testWidgets('has no such rows on a narrow dark window in Chinese either', (tester) async {
      await _linux(
        tester,
        _experimental,
        brightness: Brightness.dark,
        locale: const Locale('zh'),
        size: const Size(440, 9000),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('无人值守访问'), findsNothing);
      expect(find.text('后台运行（无人值守）'), findsNothing);
      expect(find.text('本机安全'), findsOneWidget);
    });
  });

  group('on Linux in a Wayland session shared through the desktop portal', () {
    testWidgets('keeps the settings for being controlled, like an X11 session', (tester) async {
      await _linux(tester, _portal);

      expect(find.byKey(const ValueKey('host-support-unavailable')), findsNothing);
      expect(find.text('How to accept connections'), findsOneWidget);
      expect(find.text('Fixed password'), findsOneWidget);
      expect(find.text('Host security'), findsOneWidget);
      // Without the background service there is nothing to run in the background.
      expect(find.text('Unattended access'), findsNothing);
      expect(find.text('Run in the background (unattended)'), findsNothing);
    });
  });

  for (final (name, support) in [
    ('Wayland', _wayland),
    ('Wayland without the portal', _portalUnavailable),
    ('no display', _noDisplay),
  ]) {
    group('on Linux with $name', () {
      testWidgets('collapses what is about being controlled into one note', (tester) async {
        await _linux(tester, support);

        expect(find.text('Security of this device'), findsOneWidget);
        expect(find.byKey(const ValueKey('host-support-unavailable')), findsOneWidget);
        expect(find.textContaining('be controlled for now'), findsOneWidget);
        expect(
          find.text(
            'Settings for being controlled, such as passwords and approval, '
            'appear here once this computer can be controlled.',
          ),
          findsOneWidget,
        );
        for (final title in [
          'How to accept connections',
          'Default permissions',
          'One-time password length',
          'Fixed password',
          'Host security',
          'Discovery and agents',
        ]) {
          expect(find.text(title), findsNothing, reason: title);
        }
        // Settings that are about controlling others, or about the app, stay.
        expect(find.text('Server'), findsOneWidget);
        expect(find.text('Connection defaults'), findsOneWidget);
        expect(find.text('Protect settings with a PIN'), findsOneWidget);
        expect(find.byKey(const ValueKey('settings-quality')), findsOneWidget);
      });

      testWidgets('reads in Chinese', (tester) async {
        await _linux(tester, support, locale: const Locale('zh'));
        expect(find.text('这台电脑暂时不能被远程控制'), findsOneWidget);
        expect(find.textContaining('被控制相关的设置'), findsOneWidget);
      });
    });
  }

  testWidgets('macOS and Windows keep every row', (tester) async {
    for (final platform in [DevicePlatform.macos, DevicePlatform.windows]) {
      await TestEnv.create(platform: platform, initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(find.text('Unattended access'), findsOneWidget, reason: platform.name);
      expect(find.text('Run in the background (unattended)'), findsOneWidget);
      expect(find.text('How to accept connections'), findsOneWidget);
      expect(find.text('Host security'), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-keep-awake')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-unattended-camera')), findsOneWidget);
      expect(find.byKey(const ValueKey('host-support-unavailable')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  test('unattended access is a thing of every desktop, and of Linux only with its service', () {
    expect(UnattendedReadiness.appliesTo(DevicePlatform.linux), isFalse);
    expect(UnattendedReadiness.appliesTo(DevicePlatform.macos), isTrue);
    expect(UnattendedReadiness.appliesTo(DevicePlatform.windows), isTrue);
  });
}
