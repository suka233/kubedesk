import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/settings/maintenance_notice.dart';
import 'package:kubedesk_desktop/features/settings/unattended_status.dart';

import '../onboarding/_harness.dart';
import '_settings_harness.dart';

// The settings of a Linux desktop that has the background service of the deb
// package: the service shows as a row with its state, unattended access is back,
// and a sign-in that is not an administrator sees it all but cannot change it.

const _x11 = HostPlatformSupport(level: HostSupportLevel.experimental, sessionType: 'x11');
const _portal = HostPlatformSupport(
  level: HostSupportLevel.experimental,
  sessionType: 'wayland',
  backend: HostCaptureBackend.portal,
  consent: HostConsent.once,
);

const _runningHint =
    'The background service runs under systemd and starts with the computer, so it can be '
    'reached with this window closed. To stop or remove it, use systemd or your package manager.';
const _stoppedHint =
    'The background service is installed but not running. Start it with systemd. '
    'To remove it, use your package manager.';
const _sleepBody =
    'While someone is connected, KubeDesk keeps this computer from going to sleep, and lets it '
    'sleep again once everyone has disconnected. With nobody connected, a sleeping computer '
    'can’t be reached, so in your system settings turn automatic sleep off or set it much longer.';
const _readOnlyNote =
    'You’re not an administrator of this computer, so you can only view these settings. '
    'A member of the sudo, admin or wheel group can change them.';

final _readOnlyKey = find.byKey(const ValueKey('settings-service-read-only'));
final _state = find.byKey(const ValueKey('settings-background-state'));
final _open = find.byKey(const ValueKey('settings-unattended-open'));
Finder _item(String kind) => find.byKey(ValueKey('wizard-item-$kind'));
Finder _action(String kind) => find.byKey(ValueKey('wizard-action-$kind'));

/// The maintenance of a Linux desktop with the service. The scheduled update
/// check is off, so that a test ends without a timer.
MockLinuxServiceMaintenance _service({bool running = true, bool readOnly = false}) =>
    MockLinuxServiceMaintenance(running: running, readOnly: readOnly, autoCheckForUpdates: false);

/// The settings page of a Linux desktop. With [service], the deb package's
/// background service is installed; while it runs, the app is its panel.
Future<MockKubeDeskClient> _linux(
  WidgetTester tester, {
  MockLinuxServiceMaintenance? service,
  HostPlatformSupport support = _x11,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  Size size = const Size(940, 7000),
}) async {
  final env = await TestEnv.create(
    platform: DevicePlatform.linux,
    initial: settingsConfigured,
    createClient: (options) => MockKubeDeskClient(
      options: MockOptions.test(
        platform: DevicePlatform.linux,
        initialSettings: options.initialSettings,
        hostPlatformSupport: support,
      ),
      maintenance: service,
    ),
  );
  if (service?.running ?? false) env.client.setHostBackend(HostBackend.service);
  await pumpSettingsPage(tester, brightness: brightness, locale: locale, size: size);
  return env.client;
}

Future<void> _openWizard(WidgetTester tester) async {
  await tester.ensureVisible(_open);
  await tester.tap(_open);
  await tester.pumpAndSettle();
}

/// Buttons inside the wizard dialog; there is none when nothing can be fixed here.
Finder _wizardButtons() =>
    find.descendant(of: find.byType(KdDialog), matching: find.byType(OutlinedButton));

void main() {
  group('the service runs and this sign-in is an administrator', () {
    testWidgets('shows unattended access and the state of the service', (tester) async {
      await _linux(tester, service: _service());

      expect(find.text('Unattended access'), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-unattended-pill')), findsOneWidget);
      expect(_open, findsOneWidget);
      expect(find.text('Run in the background (unattended)'), findsOneWidget);
      expect(_state, findsOneWidget);
      expect(find.text('Running'), findsOneWidget);
      expect(find.text(_runningHint), findsOneWidget);
      expect(_readOnlyKey, findsNothing);
    });

    testWidgets('has nothing for the login item, its permissions or its removal', (tester) async {
      await _linux(tester, service: _service());

      // Those are macOS's: systemd and the package manager run and remove this service.
      expect(find.byKey(const ValueKey('settings-launch-at-login')), findsNothing);
      expect(find.text('Background running: status and permissions'), findsNothing);
      expect(find.text('Login item settings'), findsNothing);
      expect(find.text('Turn off and remove the background process'), findsNothing);
      expect(find.text('Install…'), findsNothing);
      expect(find.byKey(const ValueKey('settings-background-install')), findsNothing);
      // Updates are still there.
      expect(find.text('Software updates'), findsOneWidget);
      // Still no switch to keep the computer awake, and no camera.
      expect(find.byKey(const ValueKey('settings-keep-awake')), findsNothing);
      expect(find.byKey(const ValueKey('settings-unattended-camera')), findsNothing);
    });

    testWidgets('the setup guide lists three things and no permissions', (tester) async {
      await _linux(tester, service: _service());
      await _openWizard(tester);

      expect(_item('fixedPassword'), findsOneWidget);
      expect(_item('background'), findsOneWidget);
      expect(_item('approval'), findsOneWidget);
      expect(_item('permissions'), findsNothing);
      expect(
        find.text(
          'Running in the background; the computer can be reached with this window closed.',
        ),
        findsOneWidget,
      );
      // The password and the accept mode can be fixed from here; the service cannot.
      expect(_action('fixedPassword'), findsOneWidget);
      expect(_action('approval'), findsNothing);
      expect(_action('background'), findsNothing);
    });

    testWidgets('the sleep reminder says what is done while connected and what is not', (
      tester,
    ) async {
      await _linux(tester, service: _service());
      await _openWizard(tester);

      expect(find.byKey(const ValueKey('wizard-sleep-reminder')), findsOneWidget);
      expect(find.text('A sleeping computer can’t be reached'), findsOneWidget);
      // With someone connected the computer is kept awake by itself; with nobody connected it is not.
      expect(find.text(_sleepBody), findsOneWidget);
      // There is nothing to switch.
      expect(find.byKey(const ValueKey('wizard-keep-awake')), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('wizard-sleep-reminder')),
          matching: find.byType(Switch),
        ),
        findsNothing,
      );
    });

    testWidgets('the sleep reminder reads in Chinese, dark and narrow', (tester) async {
      await _linux(
        tester,
        service: _service(),
        brightness: Brightness.dark,
        locale: const Locale('zh'),
        size: const Size(440, 9000),
      );
      await _openWizard(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('电脑睡眠后无法连接'), findsOneWidget);
      expect(
        find.text('有人连接期间，KubeDesk 会自动阻止电脑休眠，连接全部断开后恢复。没有人连接时，电脑一旦睡着就连不上，请在系统设置里把自动睡眠调长或关闭。'),
        findsOneWidget,
      );
    });

    testWidgets('works the same under Wayland', (tester) async {
      await _linux(tester, service: _service(), support: _portal);
      expect(find.text('Unattended access'), findsOneWidget);
      expect(find.text('Running'), findsOneWidget);
    });

    testWidgets('asks for no permission at startup, even when the desktop is unavailable', (
      tester,
    ) async {
      await _linux(tester, service: _DesktopUnavailable());
      await tester.pumpWidget(harness(const MaintenanceNotice()));
      await tester.pumpAndSettle();
      expect(find.text('System permissions'), findsNothing);
      expect(find.byType(KdDialog), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
    });
  });

  group('the service is installed but not running', () {
    testWidgets('says it is not running, and who starts it', (tester) async {
      await _linux(tester, service: _service(running: false));

      expect(_state, findsOneWidget);
      expect(find.text('Not running'), findsOneWidget);
      expect(find.text(_stoppedHint), findsOneWidget);
      expect(find.text(_runningHint), findsNothing);
      expect(_readOnlyKey, findsNothing);
    });

    testWidgets('the setup guide points to systemd and has no button for it', (tester) async {
      await _linux(tester, service: _service(running: false));
      await _openWizard(tester);

      expect(
        find.text(
          'The service is installed but not running. '
          'Start it with systemd: sudo systemctl start kubedesk-agent.',
        ),
        findsOneWidget,
      );
      expect(_action('background'), findsNothing);
    });
  });

  group('this sign-in is not an administrator', () {
    testWidgets('says why the settings cannot be changed', (tester) async {
      await _linux(tester, service: _service(readOnly: true));

      expect(_readOnlyKey, findsOneWidget);
      expect(find.text(_readOnlyNote), findsOneWidget);
      // What is shown is still the state of the service.
      expect(find.text('Running'), findsOneWidget);
      expect(find.text('Security of this device'), findsOneWidget);
      expect(find.text('Fixed password'), findsOneWidget);
    });

    testWidgets('nothing in the security settings answers a click', (tester) async {
      final client = await _linux(tester, service: _service(readOnly: true));
      final before = (await client.loadSettings()).approvalMode;

      await tester.ensureVisible(find.byKey(const ValueKey('settings-accept-alwaysConfirm')));
      await tester.tap(
        find.byKey(const ValueKey('settings-accept-alwaysConfirm')),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect((await client.loadSettings()).approvalMode, before);

      await tester.tap(find.byKey(const ValueKey('settings-otp-length')), warnIfMissed: false);
      await tester.tap(
        find.byKey(const ValueKey('settings-host-lock-on-end')),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('the setup guide shows where things stand and offers nothing to press', (
      tester,
    ) async {
      await _linux(tester, service: _service(readOnly: true));
      // The row says "View", not "Setup guide".
      expect(find.text('Setup guide…'), findsNothing);
      await _openWizard(tester);

      expect(
        find.text('Not set yet. Only an administrator of this computer can set it.'),
        findsOneWidget,
      );
      expect(_action('fixedPassword'), findsNothing);
      expect(_action('approval'), findsNothing);
      expect(_wizardButtons(), findsNothing);
    });

    testWidgets('an administrator gets the buttons', (tester) async {
      await _linux(tester, service: _service());
      expect(_readOnlyKey, findsNothing);
      await _openWizard(tester);
      expect(_action('fixedPassword'), findsOneWidget);
    });

    testWidgets('a stopped service is the app’s own, so nothing is read-only', (tester) async {
      await _linux(tester, service: _service(running: false, readOnly: true));
      expect(_readOnlyKey, findsNothing);
    });

    testWidgets('reads in Chinese, dark and narrow', (tester) async {
      await _linux(
        tester,
        service: _service(readOnly: true),
        brightness: Brightness.dark,
        locale: const Locale('zh'),
        size: const Size(440, 9000),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('你不是这台电脑的管理员，这些设置只能查看。sudo、admin 或 wheel 组的成员可以修改。'), findsOneWidget);
      expect(find.text('运行中'), findsOneWidget);
      expect(find.text('无人值守访问'), findsOneWidget);
    });
  });

  group('without a service (the AppImage)', () {
    testWidgets('stays as it was: no unattended access, no background row', (tester) async {
      await _linux(tester);

      expect(find.text('Unattended access'), findsNothing);
      expect(find.text('Run in the background (unattended)'), findsNothing);
      expect(_state, findsNothing);
      expect(_readOnlyKey, findsNothing);
      expect(find.text('Fixed password'), findsOneWidget);
    });
  });

  group('when the service starts and stops while the page is open', () {
    testWidgets('the rows come and go', (tester) async {
      final client = await _linux(tester, service: _service());
      expect(find.text('Running'), findsOneWidget);

      client.setHostBackend(HostBackend.app);
      await tester.pumpAndSettle();
      expect(find.text('Not running'), findsOneWidget);

      client.setHostBackend(HostBackend.service);
      await tester.pumpAndSettle();
      expect(find.text('Running'), findsOneWidget);
    });
  });

  group('readiness on Linux', () {
    UnattendedStatus status({
      bool password = true,
      bool available = true,
      bool enabled = true,
      ApprovalMode mode = ApprovalMode.fixedPasswordDirect,
    }) => UnattendedStatus(
      hasFixedPassword: password,
      backgroundAvailable: available,
      backgroundEnabled: enabled,
      permissionsGranted: true,
      approvalMode: mode,
    );

    test('has the password, the service and the accept mode', () {
      final r = UnattendedReadiness.from(
        status(),
        platform: DevicePlatform.linux,
        approvalManaged: false,
      );
      expect(r.items.map((i) => i.kind), [
        UnattendedKind.fixedPassword,
        UnattendedKind.background,
        UnattendedKind.approval,
      ]);
      expect(r.ready, isTrue);
    });

    test('a stopped service waits for systemd', () {
      final r = UnattendedReadiness.from(
        status(enabled: false),
        platform: DevicePlatform.linux,
        approvalManaged: false,
      );
      final item = r.items.singleWhere((i) => i.kind == UnattendedKind.background);
      expect(item.met, isFalse);
      expect(item.block, UnattendedBlock.serviceStopped);
      expect(item.actionable, isFalse);
    });

    test('a sign-in that may only look cannot fix what is missing', () {
      final r = UnattendedReadiness.from(
        status(password: false, mode: ApprovalMode.alwaysConfirm),
        platform: DevicePlatform.linux,
        approvalManaged: false,
        readOnly: true,
      );
      expect(r.readOnly, isTrue);
      expect(r.missing, 2);
      expect(r.items.where((i) => i.actionable), isEmpty);
      expect(
        r.items.where((i) => !i.met).map((i) => i.block),
        everyElement(UnattendedBlock.administrator),
      );
    });

    test('an administrator’s own choice stays managed first', () {
      final r = UnattendedReadiness.from(
        status(mode: ApprovalMode.alwaysConfirm),
        platform: DevicePlatform.linux,
        approvalManaged: true,
        readOnly: true,
      );
      expect(
        r.items.singleWhere((i) => i.kind == UnattendedKind.approval).block,
        UnattendedBlock.managed,
      );
    });
  });
}

/// A service whose desktop cannot be shared right now, which the macOS-style
/// permission guide must not be shown for.
class _DesktopUnavailable extends MockLinuxServiceMaintenance {
  _DesktopUnavailable() : super(autoCheckForUpdates: false);

  @override
  Future<SystemPermissionStatus> helperPermissions() async =>
      const SystemPermissionStatus(applicable: true);
}
