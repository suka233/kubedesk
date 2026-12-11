import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/settings/unattended_status.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';

import '../onboarding/_harness.dart';
import '_settings_harness.dart';

const _open = ValueKey('settings-unattended-open');
const _granted = SystemPermissionStatus(
  applicable: true,
  screenRecording: true,
  accessibility: true,
);

Finder _item(String kind) => find.byKey(ValueKey('wizard-item-$kind'));
Finder _action(String kind) => find.byKey(ValueKey('wizard-action-$kind'));

String _summary(WidgetTester tester) => tester
    .widget<Text>(
      find.descendant(
        of: find.byKey(const ValueKey('wizard-summary')),
        matching: find.byType(Text),
      ),
    )
    .data!;

/// Action buttons inside the wizard dialog (there is none once everything is met).
Finder _noButtonsInWizard() =>
    find.descendant(of: find.byType(KdDialog), matching: find.byType(OutlinedButton));

Future<void> _openWizard(WidgetTester tester) async {
  await tester.tap(find.byKey(_open));
  await tester.pumpAndSettle();
}

class _BackgroundClient extends MockKubeDeskClient {
  _BackgroundClient(MockOptions options, this.pendingChange) : super(options: options);

  HostServiceChangeResult? pendingChange;

  @override
  Future<void> saveSettings(AppSettings settings) async {
    if (pendingChange case final result? when settings.launchAtLogin) {
      throw HostServiceChangeException(result);
    }
    await super.saveSettings(settings);
  }
}

/// A Windows client; with [installed] the service exists, as in the installed edition.
Future<MockKubeDeskClient> _windows({bool installed = false, bool launcher = true}) async {
  final client = MockKubeDeskClient(
    options: MockOptions.test(
      platform: DevicePlatform.windows,
      windowsInstalled: installed,
      windowsInstallAvailable: launcher,
      initialSettings: settingsConfigured,
    ),
  );
  KubeDeskClient.instance = client;
  await client.start(dataDir: 'test');
  final settings = SettingsController(client);
  SettingsController.instance = settings;
  await settings.load();
  return client;
}

void main() {
  group('readiness', () {
    UnattendedStatus status({
      bool password = true,
      bool available = true,
      bool enabled = true,
      bool permissions = true,
      ApprovalMode mode = ApprovalMode.fixedPasswordDirect,
    }) => UnattendedStatus(
      hasFixedPassword: password,
      backgroundAvailable: available,
      backgroundEnabled: enabled,
      permissionsGranted: permissions,
      approvalMode: mode,
    );

    test('a Mac needs all four conditions', () {
      final r = UnattendedReadiness.from(
        status(
          password: false,
          enabled: false,
          permissions: false,
          mode: ApprovalMode.alwaysConfirm,
        ),
        platform: DevicePlatform.macos,
        approvalManaged: false,
      );
      expect(r.items.map((i) => i.kind), [
        UnattendedKind.fixedPassword,
        UnattendedKind.background,
        UnattendedKind.permissions,
        UnattendedKind.approval,
      ]);
      expect(r.missing, 4);
      expect(r.items.every((i) => i.actionable), isTrue);
      expect(r.ready, isFalse);
    });

    test('both direct-connect modes count as accepting without a click', () {
      for (final mode in [ApprovalMode.fixedPasswordDirect, ApprovalMode.passwordDirect]) {
        final r = UnattendedReadiness.from(
          status(mode: mode),
          platform: DevicePlatform.macos,
          approvalManaged: false,
        );
        expect(r.ready, isTrue, reason: mode.name);
      }
    });

    test('Windows has no permission item; portable mode cannot run in the background', () {
      final r = UnattendedReadiness.from(
        status(available: false, enabled: false),
        platform: DevicePlatform.windows,
        approvalManaged: false,
      );
      expect(r.items.map((i) => i.kind), isNot(contains(UnattendedKind.permissions)));
      final background = r.items.firstWhere((i) => i.kind == UnattendedKind.background);
      expect(background.met, isFalse);
      expect(background.block, UnattendedBlock.afterInstall);
      expect(background.actionable, isFalse);
    });

    test('an installed service that is not running has no button, a running one is met', () {
      final stopped = UnattendedReadiness.from(
        status(enabled: false),
        platform: DevicePlatform.windows,
        approvalManaged: false,
      ).items.firstWhere((i) => i.kind == UnattendedKind.background);
      expect(stopped.block, UnattendedBlock.serviceStopped);
      final running = UnattendedReadiness.from(
        status(),
        platform: DevicePlatform.windows,
        approvalManaged: false,
      ).items.firstWhere((i) => i.kind == UnattendedKind.background);
      expect(running.met, isTrue);
    });

    test('an administrator-fixed "always confirm" is unmet but cannot be fixed here', () {
      final item = UnattendedReadiness.from(
        status(mode: ApprovalMode.alwaysConfirm),
        platform: DevicePlatform.macos,
        approvalManaged: true,
      ).items.firstWhere((i) => i.kind == UnattendedKind.approval);
      expect(item.met, isFalse);
      expect(item.block, UnattendedBlock.managed);
      expect(item.actionable, isFalse);
    });
  });

  group('wizard on a Mac', () {
    testWidgets('the settings row says what is missing and opens the wizard', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(find.text('Unattended access'), findsWidgets);
      expect(
        find.text('3 to go: fixed password, run in the background, system permissions'),
        findsOneWidget,
      );
      await _openWizard(tester);
      expect(_summary(tester), '3 to go');
      for (final kind in ['fixedPassword', 'background', 'permissions', 'approval']) {
        expect(_item(kind), findsOneWidget, reason: kind);
      }
      expect(_action('fixedPassword'), findsOneWidget);
      expect(_action('approval'), findsNothing, reason: 'the default accept mode already works');
      expect(find.text('A sleeping computer can’t be reached'), findsOneWidget);
    });

    testWidgets('each action does its job and the list follows', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      await _openWizard(tester);

      await tester.tap(_action('fixedPassword'));
      await tester.pumpAndSettle();
      await typeInto(tester, const ValueKey('fixed-password'), 'example-password');
      await typeInto(tester, const ValueKey('fixed-password-confirm'), 'example-password');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(env.client.hasFixedPassword, isTrue);
      expect(_action('fixedPassword'), findsNothing);
      expect(_summary(tester), '2 to go');

      await tester.tap(_action('background'));
      await tester.pumpAndSettle();
      expect(env.settings.value.launchAtLogin, isTrue);
      expect(_action('background'), findsNothing);
      expect(
        find.text(
          'Running in the background; the computer can be reached with this window closed.',
        ),
        findsOneWidget,
      );
      expect(_summary(tester), '1 to go');

      await tester.tap(_action('permissions'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Done'), findsWidgets);
      env.client.setSystemPermissions(_granted);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Done').last);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(_summary(tester), 'Ready');
      expect(_noButtonsInWizard(), findsNothing);
    });

    testWidgets('background approval explains System Settings and can be retried', (tester) async {
      var opened = 0;
      final env = await TestEnv.create(
        initial: settingsConfigured,
        createClient: (options) => _BackgroundClient(
          options,
          HostServiceChangeResult.requiresApproval(() async {
            opened++;
          }),
        ),
      );
      await pumpSettingsPage(tester, locale: const Locale('zh'));
      await _openWizard(tester);
      await tester.tap(_action('background'));
      await tester.pumpAndSettle();
      expect(env.settings.value.launchAtLogin, isFalse);
      expect(find.textContaining('系统设置 › 通用 › 登录项与扩展'), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, '登录项设置').last);
      await tester.pumpAndSettle();
      expect(opened, 1);
      expect(find.textContaining('回到这里重新开启'), findsOneWidget);

      (env.client as _BackgroundClient).pendingChange = null;
      await tester.tap(_action('background'));
      await tester.pumpAndSettle();
      expect(env.settings.value.launchAtLogin, isTrue);
      expect(find.textContaining('回到这里重新开启'), findsNothing);
    });

    final blockedChanges = {
      'requires a trusted server': (
        const HostServiceChangeResult.requiresTrustedServer(),
        'Connect to a trusted server in Settings before turning on background running.',
      ),
      'preserves the macOS error': (
        HostServiceChangeResult.failed(
          PlatformException(
            code: 'agent',
            message: 'Operation could not be completed',
            details: {'domain': 'ExampleService', 'code': 42},
          ),
        ),
        'Operation could not be completed (ExampleService 42)',
      ),
    };
    for (final entry in blockedChanges.entries) {
      testWidgets('background change ${entry.key}', (tester) async {
        final (result, text) = entry.value;
        final env = await TestEnv.create(
          initial: settingsConfigured,
          createClient: (options) => _BackgroundClient(options, result),
        );
        await pumpSettingsPage(tester);
        await _openWizard(tester);
        await tester.tap(_action('background'));
        await tester.pumpAndSettle();
        expect(find.text(text), findsOneWidget);
        expect(env.settings.value.launchAtLogin, isFalse);
      });
    }

    testWidgets('"always confirm" shows as unmet and one click moves to the recommended way', (
      tester,
    ) async {
      final env = await TestEnv.create(
        initial: settingsConfigured.copyWith(approvalMode: ApprovalMode.alwaysConfirm),
      );
      await pumpSettingsPage(tester);
      await _openWizard(tester);
      expect(find.textContaining('“Always ask me to confirm”'), findsOneWidget);
      await tester.tap(_action('approval'));
      await tester.pumpAndSettle();
      expect(env.settings.value.approvalMode, ApprovalMode.fixedPasswordDirect);
      expect(_action('approval'), findsNothing);
    });

    testWidgets('an administrator-fixed accept mode has no button, only the reason', (
      tester,
    ) async {
      final env = await TestEnv.create(
        initial: settingsConfigured.copyWith(approvalMode: ApprovalMode.alwaysConfirm),
      );
      env.client.simulateHostSecurity(const HostSecuritySettings(managed: {'approvalMode'}));
      await pumpSettingsPage(tester);
      await _openWizard(tester);
      expect(_action('approval'), findsNothing);
      expect(
        find.text(
          'Your administrator requires a confirmation every time. It can’t be changed here.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('everything in place shows Ready', (tester) async {
      final env = await TestEnv.create(
        initial: settingsConfigured.copyWith(launchAtLogin: true),
      );
      await env.client.setFixedPassword('example-password');
      env.client.setSystemPermissions(_granted);
      await pumpSettingsPage(tester);
      expect(
        find.text('Ready: the fixed password connects directly, with nobody at the computer.'),
        findsOneWidget,
      );
      await _openWizard(tester);
      expect(_summary(tester), 'Ready');
      expect(_noButtonsInWizard(), findsNothing);
    });

    testWidgets('the sleep reminder carries the keep-awake switch', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      await _openWizard(tester);
      expect(find.byKey(const ValueKey('wizard-sleep-reminder')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('wizard-keep-awake')));
      await tester.pumpAndSettle();
      expect(env.client.hostSecurity.keepAwake, isTrue);

      env.client.simulateHostSecurity(
        const HostSecuritySettings(keepAwake: true, managed: {'keepAwake'}),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<Switch>(find.byKey(const ValueKey('wizard-keep-awake'))).onChanged,
        isNull,
      );
    });

    testWidgets('the protected actions ask for the PIN first', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);
      await _openWizard(tester);
      await tester.tap(_action('background'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Enter your PIN to unlock settings'), findsOneWidget);
      expect(env.settings.value.launchAtLogin, isFalse);
      await typeInto(tester, const ValueKey('settings-unlock-pin'), '1234');
      await tester.tap(find.byKey(const ValueKey('settings-unlock-submit')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(env.settings.value.launchAtLogin, isTrue);
    });

    testWidgets('reads in Chinese and dark on a narrow window', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(
        tester,
        size: const Size(480, 7000),
        brightness: Brightness.dark,
        locale: const Locale('zh'),
      );
      await _openWizard(tester);
      expect(find.text('无人值守访问'), findsWidgets);
      expect(_summary(tester), '还差 3 项');
      expect(find.text('电脑睡眠后无法连接'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('wizard on Windows', () {
    testWidgets('portable mode: the background item is fixed by installing', (tester) async {
      await _windows();
      await pumpSettingsPage(tester);
      await _openWizard(tester);
      expect(_item('permissions'), findsNothing);
      // The "after installing" pill is a button now.
      expect(find.byKey(const ValueKey('wizard-after-install')), findsNothing);
      expect(find.byKey(const ValueKey('wizard-install')), findsOneWidget);
      expect(find.text('Install'), findsOneWidget);
      expect(_action('background'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('wizard-install')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('install-dialog')), findsOneWidget);
      // Cancel leaves the wizard as it was.
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('wizard-summary')), findsOneWidget);
    });

    testWidgets('installing from the wizard turns the item into "running"', (tester) async {
      final client = await _windows();
      await pumpSettingsPage(tester);
      await _openWizard(tester);
      await tester.tap(find.byKey(const ValueKey('wizard-install')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('install-start')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('install-done')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('install-later')));
      await tester.pumpAndSettle();

      expect(client.hostBackend, HostBackend.service);
      expect(find.byKey(const ValueKey('wizard-install')), findsNothing);
      expect(
        find.text(
          'Running in the background; the computer can be reached with this window closed.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('a copy that cannot install keeps the plain pill and no button', (tester) async {
      await _windows(launcher: false);
      await pumpSettingsPage(tester);
      await _openWizard(tester);
      expect(find.byKey(const ValueKey('wizard-after-install')), findsOneWidget);
      expect(find.text('Available after installing'), findsWidgets);
      expect(find.byKey(const ValueKey('wizard-install')), findsNothing);
    });

    testWidgets('settings show an Install button in the system section, no switch', (
      tester,
    ) async {
      await _windows();
      await pumpSettingsPage(tester);
      expect(find.byKey(const ValueKey('settings-launch-at-login')), findsNothing);
      expect(find.byKey(const ValueKey('settings-background-state')), findsNothing);
      expect(find.byKey(const ValueKey('settings-background-install')), findsOneWidget);
      expect(find.text('Install…'), findsOneWidget);
    });

    testWidgets('the installed service is shown as running without any control', (tester) async {
      final client = await _windows(installed: true);
      client.setHostBackend(HostBackend.service);
      await pumpSettingsPage(tester);
      expect(find.text('Running'), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-launch-at-login')), findsNothing);
    });
  });
}
