import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/host/host_entry_page.dart';
import 'package:kubedesk_mobile/features/onboarding/server_setup.dart';
import 'package:kubedesk_mobile/features/settings/settings_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:kubedesk_mobile/shell/settings_controller.dart';

import '../../support/harness.dart';

/// Tall enough for the whole page to be built at once.
const _tall = Size(390, 5200);

/// Records what the app puts on the system clipboard.
List<String> _captureClipboard(WidgetTester tester) {
  final copied = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
    call,
  ) async {
    if (call.method == 'Clipboard.setData') {
      copied.add((call.arguments as Map<Object?, Object?>)['text']! as String);
    }
    return null;
  });
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return copied;
}

Finder _inside(String key, String text) =>
    find.descendant(of: find.byKey(ValueKey(key)), matching: find.text(text));

AppSettings get _settings => SettingsController.instance.value;

void main() {
  group('sections', () {
    testWidgets('an Android phone shows every section including the host group', (tester) async {
      await pumpMobileApp(tester, const SettingsPage(), size: _tall);
      for (final title in [
        'Server',
        'Appearance',
        'Touch control',
        'Connection defaults',
        'Share this phone',
        'About',
      ]) {
        expect(find.text(title), findsOneWidget, reason: title);
      }
      expect(find.text('Experimental'), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-host-entry')), findsOneWidget);
    });

    testWidgets('an iPhone has no host group', (tester) async {
      await pumpMobileApp(tester, const SettingsPage(), platform: DevicePlatform.ios, size: _tall);
      expect(find.text('Share this phone'), findsNothing);
      expect(find.byKey(const ValueKey('settings-host-entry')), findsNothing);
      expect(find.byKey(const ValueKey('settings-require-confirm')), findsNothing);
      expect(find.text('Touch control'), findsOneWidget);
    });

    testWidgets('rows and segments are at least 44 high', (tester) async {
      await pumpMobileApp(tester, const SettingsPage(), size: _tall);
      for (final row in tester.widgetList<KdNavRow>(find.byType(KdNavRow))) {
        expect(row.minHeight, greaterThanOrEqualTo(kdMinTouchTarget));
      }
      for (final key in ['settings-theme', 'settings-language', 'settings-keyboard']) {
        final box = tester.getSize(find.byKey(ValueKey(key)));
        expect(box.height, greaterThanOrEqualTo(kdMinTouchTarget), reason: key);
      }
      final inkWell = find.descendant(
        of: find.byKey(const ValueKey('settings-theme')),
        matching: find.byType(InkWell),
      );
      for (final e in inkWell.evaluate()) {
        expect(tester.getSize(find.byWidget(e.widget)).height, greaterThanOrEqualTo(44));
      }
    });
  });

  group('server', () {
    testWidgets('shows the address and follows the server status', (tester) async {
      final client = await pumpMobileApp(tester, const SettingsPage(), size: _tall);
      expect(find.text(kTestServer), findsOneWidget);
      expect(find.text('Online'), findsOneWidget);
      client.setServerStatus(const ServerStatus.error('network'));
      await tester.idle();
      await tester.pump();
      expect(find.text('Connection problem'), findsOneWidget);
      client.setServerStatus(const ServerStatus.connecting());
      await tester.idle();
      await tester.pump();
      expect(find.text('Connecting…'), findsOneWidget);
      client.simulateServerOffline();
      await tester.idle();
      await tester.pump();
      expect(find.text('Offline'), findsOneWidget);
    });

    testWidgets('without a server the row offers to set one up', (tester) async {
      await pumpMobileApp(tester, const SettingsPage(), settings: const AppSettings(), size: _tall);
      expect(find.text('Not configured'), findsOneWidget);
      expect(find.text('Set up server…'), findsOneWidget);
      expect(find.text('Offline'), findsNothing);
    });

    testWidgets('changing the server opens the setup panel in a sheet and confirms', (
      tester,
    ) async {
      await pumpMobileApp(tester, const SettingsPage(), size: _tall);
      await tester.tap(find.text('Change server…'));
      await tester.pumpAndSettle();
      expect(find.byType(ServerSetupPanel), findsOneWidget);
      final panel = tester.widget<ServerSetupPanel>(find.byType(ServerSetupPanel));
      expect(panel.initialAddress, kTestServer);

      panel.onTrusted('https://other.example.com');
      await tester.pumpAndSettle();
      expect(find.byType(ServerSetupPanel), findsNothing);
      expect(find.text('Server updated'), findsOneWidget);
    });
  });

  group('appearance', () {
    testWidgets('theme choice is stored and applied at once', (tester) async {
      await pumpMobileApp(tester, const SettingsPage(), size: _tall);
      expect(_settings.theme, ThemeSetting.system);
      await tester.tap(_inside('settings-theme', 'Dark'));
      await tester.pumpAndSettle();
      expect(_settings.theme, ThemeSetting.dark);
      expect(Theme.of(tester.element(find.byType(KdPage))).brightness, Brightness.dark);
      await tester.tap(_inside('settings-theme', 'Light'));
      await tester.pumpAndSettle();
      expect(_settings.theme, ThemeSetting.light);
      expect(Theme.of(tester.element(find.byType(KdPage))).brightness, Brightness.light);
    });

    testWidgets('switching the language changes the visible texts at once', (tester) async {
      await pumpMobileApp(tester, const SettingsPage(), size: _tall);
      expect(find.text('Settings'), findsOneWidget);
      await tester.tap(_inside('settings-language', '中文'));
      await tester.pumpAndSettle();
      expect(_settings.language, LanguageSetting.zh);
      expect(find.text('设置'), findsOneWidget);
      expect(find.text('Settings'), findsNothing);
      expect(find.text('外观'), findsOneWidget);

      await tester.tap(_inside('settings-language', 'English'));
      await tester.pumpAndSettle();
      expect(_settings.language, LanguageSetting.en);
      expect(find.text('Settings'), findsOneWidget);
    });
  });

  group('touch control', () {
    testWidgets('the default mode is stored; each choice explains itself', (tester) async {
      final prefs = MobilePrefs();
      await pumpMobileApp(tester, const SettingsPage(), size: _tall, prefs: prefs);
      // Without a saved choice a phone starts in the touchpad mode, and there are
      // only two modes to choose from.
      expect(prefs.touchMode, TouchMode.touchpad);
      expect(
        find.textContaining('Slide to move the cursor like on a laptop touchpad'),
        findsOneWidget,
      );
      expect(find.textContaining('jumps to where your finger'), findsOneWidget);
      expect(find.text('Workspace mode'), findsNothing);
      expect(find.byKey(const ValueKey('touch-mode-direct')), findsOneWidget);
      expect(find.byKey(const ValueKey('touch-mode-touchpad')), findsOneWidget);
      await tester.tap(_inside('settings-touch-mode', 'Direct tap'));
      await tester.pumpAndSettle();
      expect(prefs.touchMode, TouchMode.direct);
      await tester.tap(_inside('settings-touch-mode', 'Touchpad mode'));
      await tester.pumpAndSettle();
      expect(prefs.touchMode, TouchMode.touchpad);
    });

    testWidgets('cursor speed slider updates the value and can be reset', (tester) async {
      final prefs = MobilePrefs();
      await pumpMobileApp(tester, const SettingsPage(), size: _tall, prefs: prefs);
      expect(find.text('Cursor speed'), findsOneWidget);
      Finder value(String v) => find.descendant(
        of: find.byKey(const ValueKey('settings-pointer-speed-value')),
        matching: find.text(v),
        matchRoot: true,
      );
      expect(value('1.0×'), findsOneWidget);
      final reset = find.byKey(const ValueKey('settings-pointer-speed-reset'));
      expect(tester.widget<TextButton>(reset).onPressed, isNull);

      await tester.drag(find.byKey(const ValueKey('settings-pointer-speed')), const Offset(80, 0));
      await tester.pumpAndSettle();
      expect(prefs.pointerSpeed, greaterThan(1.0));
      expect(prefs.pointerSpeed, lessThanOrEqualTo(MobilePrefs.maxSpeed));
      expect(
        find.text('${prefs.pointerSpeed.toStringAsFixed(1)}×'),
        findsOneWidget,
      );
      expect(tester.widget<TextButton>(reset).onPressed, isNotNull);

      await tester.tap(reset);
      await tester.pumpAndSettle();
      expect(prefs.pointerSpeed, 1.0);
      expect(value('1.0×'), findsOneWidget);
    });

    testWidgets('natural scrolling and vibration switches write the preferences', (tester) async {
      final prefs = MobilePrefs();
      await pumpMobileApp(tester, const SettingsPage(), size: _tall, prefs: prefs);
      expect(prefs.naturalScroll, isTrue);
      expect(prefs.haptics, isTrue);
      await tester.tap(find.byKey(const ValueKey('settings-natural-scroll')));
      await tester.pump();
      expect(prefs.naturalScroll, isFalse);
      // The whole row is the target, not only the switch.
      await tester.tap(find.text('Vibration feedback'));
      await tester.pump();
      expect(prefs.haptics, isFalse);
      await tester.tap(find.text('Vibration feedback'));
      await tester.pump();
      expect(prefs.haptics, isTrue);
    });
  });

  group('connection defaults', () {
    testWidgets('quality is picked from a sheet', (tester) async {
      await pumpMobileApp(tester, const SettingsPage(), size: _tall);
      expect(_settings.defaultQuality, QualityPreset.auto);
      expect(_inside('settings-quality', 'Auto'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('settings-quality')));
      await tester.pumpAndSettle();
      for (final label in ['Auto', 'Speed', 'Balanced', 'Quality']) {
        expect(find.text(label), findsWidgets, reason: label);
      }
      await tester.tap(find.text('Speed'));
      await tester.pumpAndSettle();
      expect(_settings.defaultQuality, QualityPreset.speed);
      expect(_inside('settings-quality', 'Speed'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('settings-quality')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Quality').last);
      await tester.pumpAndSettle();
      expect(_settings.defaultQuality, QualityPreset.quality);
    });

    testWidgets('keyboard mode is stored', (tester) async {
      await pumpMobileApp(tester, const SettingsPage(), size: _tall);
      expect(_settings.keyboardMode, KeyboardMode.mapped);
      await tester.tap(_inside('settings-keyboard', 'Translate'));
      await tester.pumpAndSettle();
      expect(_settings.keyboardMode, KeyboardMode.translate);
      await tester.tap(_inside('settings-keyboard', 'Mapped'));
      await tester.pumpAndSettle();
      expect(_settings.keyboardMode, KeyboardMode.mapped);
    });
  });

  group('host group', () {
    testWidgets('the accept mode replaces the old confirmation switch', (tester) async {
      await pumpMobileApp(tester, const SettingsPage(), size: _tall);
      expect(find.byKey(const ValueKey('settings-require-confirm')), findsNothing);
      expect(_settings.approvalMode, ApprovalMode.fixedPasswordDirect);
      expect(find.byKey(const ValueKey('settings-accept-mode')), findsOneWidget);
    });

    testWidgets('password length is stored', (tester) async {
      await pumpMobileApp(tester, const SettingsPage(), size: _tall);
      expect(_settings.otpLength, 6);
      await tester.tap(_inside('settings-otp-length', '8'));
      await tester.pumpAndSettle();
      expect(_settings.otpLength, 8);
      await tester.tap(_inside('settings-otp-length', '10'));
      await tester.pumpAndSettle();
      expect(_settings.otpLength, 10);
    });

    testWidgets('the host row opens the host page', (tester) async {
      await pumpMobileApp(tester, const SettingsPage(), size: _tall);
      await tester.tap(find.byKey(const ValueKey('settings-host-entry')));
      await tester.pumpAndSettle();
      expect(find.byType(HostEntryPage), findsOneWidget);
    });
  });

  group('fixed password', () {
    Future<void> openSheet(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('settings-fixed-password')));
      await tester.pumpAndSettle();
    }

    FilledButton saveButton(WidgetTester tester) =>
        tester.widget<FilledButton>(find.byKey(const ValueKey('fixed-password-save')));

    testWidgets('validates length and confirmation, then saves', (tester) async {
      final client = await pumpMobileApp(tester, const SettingsPage(), size: _tall);
      expect(find.text('Not set'), findsOneWidget);
      await openSheet(tester);
      expect(saveButton(tester).onPressed, isNull);

      await tester.enterText(find.byKey(const ValueKey('fixed-password')), 'abc');
      await tester.pump();
      expect(find.text('Use at least 6 characters'), findsOneWidget);
      expect(saveButton(tester).onPressed, isNull);

      await tester.enterText(find.byKey(const ValueKey('fixed-password')), 'secret1');
      await tester.enterText(find.byKey(const ValueKey('fixed-password-confirm')), 'secret2');
      await tester.pump();
      expect(find.text('Use at least 6 characters'), findsNothing);
      expect(find.text('The passwords do not match'), findsOneWidget);
      expect(saveButton(tester).onPressed, isNull);

      await tester.enterText(find.byKey(const ValueKey('fixed-password-confirm')), 'secret1');
      await tester.pump();
      expect(find.text('The passwords do not match'), findsNothing);
      expect(saveButton(tester).onPressed, isNotNull);

      await tester.tap(find.byKey(const ValueKey('fixed-password-save')));
      await tester.pumpAndSettle();
      expect(client.hasFixedPassword, isTrue);
      expect(client.debugFixedPassword, 'secret1');
      expect(find.text('Fixed password saved'), findsOneWidget);
      expect(find.text('Set'), findsOneWidget);
    });

    testWidgets('the password can be shown and hidden', (tester) async {
      await pumpMobileApp(tester, const SettingsPage(), size: _tall);
      await openSheet(tester);
      bool obscured() =>
          tester.widget<TextField>(find.byKey(const ValueKey('fixed-password'))).obscureText;
      expect(obscured(), isTrue);
      await tester.tap(find.byTooltip('Show').first);
      await tester.pump();
      expect(obscured(), isFalse);
    });

    testWidgets('cancelling changes nothing', (tester) async {
      final client = await pumpMobileApp(tester, const SettingsPage(), size: _tall);
      await openSheet(tester);
      await tester.enterText(find.byKey(const ValueKey('fixed-password')), 'secret1');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(client.hasFixedPassword, isFalse);
      expect(find.text('Fixed password saved'), findsNothing);
    });

    testWidgets('an existing password can be removed after a confirmation', (tester) async {
      final client = await pumpMobileApp(tester, const SettingsPage(), size: _tall);
      await client.setFixedPassword('secret1');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('settings-fixed-password')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove fixed password'));
      await tester.pumpAndSettle();
      expect(find.text('Clear the fixed password?'), findsOneWidget);
      // Keeping it leaves the password alone.
      await tester.tap(find.text('Keep it'));
      await tester.pumpAndSettle();
      expect(find.text('Clear the fixed password?'), findsNothing);
      expect(client.hasFixedPassword, isTrue);

      await tester.tap(find.text('Remove fixed password'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('remove-confirm-button')));
      await tester.pumpAndSettle();
      expect(client.hasFixedPassword, isFalse);
      expect(find.text('Fixed password cleared'), findsOneWidget);
      expect(find.text('Not set'), findsOneWidget);
    });
  });

  group('about', () {
    testWidgets('lists the product and this device, and copies the ID and fingerprint', (
      tester,
    ) async {
      final copied = _captureClipboard(tester);
      final client = await pumpMobileApp(tester, const SettingsPage(), size: _tall);
      final device = client.localDevice;
      expect(device.id, isNotNull);
      expect(find.text('KubeDesk Dev'), findsOneWidget);
      expect(find.text('0.1.0'), findsOneWidget);
      expect(find.text(device.name), findsOneWidget);
      expect(find.text(device.id!), findsOneWidget);
      expect(find.text('Android'), findsOneWidget);
      expect(find.text(device.fingerprint.split(' ').first), findsOneWidget);

      await tester.tap(find.byTooltip('Copy').first);
      await tester.pump();
      expect(copied, [device.id]);
      await tester.tap(find.byTooltip('Copy').last);
      await tester.pump();
      expect(copied.last, device.fingerprint);
      expect(find.byTooltip('Copied'), findsNWidgets(2));
    });

    testWidgets('an unregistered device says so and has nothing to copy', (tester) async {
      await pumpMobileApp(
        tester,
        const SettingsPage(),
        settings: const AppSettings(),
        size: _tall,
      );
      expect(find.text('Not registered'), findsOneWidget);
    });

    testWidgets('the licences row opens the licence page', (tester) async {
      await pumpMobileApp(tester, const SettingsPage(), size: _tall);
      await tester.tap(find.text('Open-source licences'));
      await tester.pumpAndSettle();
      expect(find.byType(LicensePage), findsOneWidget);
    });
  });

  group('layout', () {
    testWidgets('narrow phone with large text does not overflow', (tester) async {
      await pumpMobileApp(
        tester,
        const SettingsPage(),
        size: const Size(320, 4600),
        textScale: 1.3,
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(KdNavRow), findsWidgets);
    });

    testWidgets('landscape keeps the content width readable and does not overflow', (tester) async {
      await pumpMobileApp(tester, const SettingsPage(), size: const Size(844, 3400));
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byType(KdListGroup).first).width, lessThanOrEqualTo(640));
    });

    testWidgets('scrolls to the bottom on a real phone height', (tester) async {
      await pumpMobileApp(tester, const SettingsPage());
      await tester.scrollUntilVisible(
        find.text('Open-source licences'),
        400,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Open-source licences'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('Chinese texts', (tester) async {
    await pumpMobileApp(
      tester,
      const SettingsPage(),
      settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      size: _tall,
    );
    for (final text in ['设置', '触控', '外观', '共享本机', '实验性', '光标速度', '自然滚动', '开源许可']) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    expect(tester.takeException(), isNull);
  });
}
