import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/settings/settings_read_only.dart';
import 'package:kubedesk_desktop/features/settings/unattended_status.dart';

import '../onboarding/_harness.dart';
import '_settings_harness.dart';

// The switch for reading the sign-in and lock screens straight from the graphics card, which the
// background service of a Linux desktop offers: where it shows, what it does when it is pressed
// and what it does when this sign-in may only look.

const _x11 = HostPlatformSupport(level: HostSupportLevel.experimental, sessionType: 'x11');

const _title = 'Screen capture at sign-in and lock screens (DRM)';
const _hint =
    'When on, the service reads the screen straight from the graphics card on the Wayland '
    'sign-in screen, on the lock screen, and whenever the desktop portal has not given '
    'permission, and it types with a virtual keyboard and mouse. This lets you sign in and '
    'unlock this computer remotely.';

final _row = find.byKey(const ValueKey('settings-drm-capture'));
final _switch = find.byKey(const ValueKey('settings-drm-capture-switch'));
final _tag = find.byKey(const ValueKey('settings-drm-capture-tag'));

/// A client that writes down what the switch asks of the service, and can refuse it.
class _DrmClient extends MockKubeDeskClient {
  _DrmClient({required super.options, super.maintenance, this.refuse, this.needsPin = false});

  final KdError? refuse;

  /// When set, the service answers only after this completes.
  Completer<void>? gate;

  /// Fails like a locked settings page until the PIN is entered.
  final bool needsPin;

  final List<bool> asked = [];

  @override
  Future<void> setDrmCapture(bool enabled) async {
    asked.add(enabled);
    await gate?.future;
    if (refuse != null) throw refuse!;
    if (needsPin) requireMockSettingsUnlocked();
    return super.setDrmCapture(enabled);
  }
}

MockLinuxServiceMaintenance _service({bool running = true, bool readOnly = false}) =>
    MockLinuxServiceMaintenance(running: running, readOnly: readOnly, autoCheckForUpdates: false);

/// The settings page of a Linux desktop, or of [platform]. With [service] the deb package's
/// background service is installed; while it runs the app is its panel.
Future<_DrmClient> _pump(
  WidgetTester tester, {
  DevicePlatform platform = DevicePlatform.linux,
  MockLinuxServiceMaintenance? service,
  KdError? refuse,
  bool needsPin = false,
  bool drmOn = false,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  Size size = const Size(940, 7000),
}) async {
  late _DrmClient client;
  final env = await TestEnv.create(
    platform: platform,
    initial: settingsConfigured,
    createClient: (options) => client = _DrmClient(
      options: MockOptions.test(
        platform: platform,
        initialSettings: options.initialSettings,
        hostPlatformSupport: _x11,
      ),
      maintenance: service,
      refuse: refuse,
      needsPin: needsPin,
    ),
  );
  if (service?.running ?? false) env.client.setHostBackend(HostBackend.service);
  if (drmOn) {
    await env.client.connectTargets.setDrmCapture(true);
    client.asked.clear();
  }
  await pumpSettingsPage(tester, brightness: brightness, locale: locale, size: size);
  return client;
}

bool _isOn(WidgetTester tester) => tester.widget<Switch>(_switch).value;

/// Presses Tab until the focus is on the switch. False when the keyboard goes round the whole
/// page without ever stopping there.
Future<bool> _tabToSwitch(WidgetTester tester) async {
  bool onSwitch() {
    var found = false;
    FocusManager.instance.primaryFocus?.context?.visitAncestorElements((element) {
      found = element.widget is Switch && element.widget.key == _switch.evaluate().first.widget.key;
      return !found;
    });
    return found;
  }

  for (var i = 0; i < 300; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    if (onSwitch()) return true;
  }
  return false;
}

void main() {
  group('on a Linux desktop with the background service running', () {
    testWidgets('shows the switch, off, with what it does and that it is experimental', (
      tester,
    ) async {
      await _pump(tester, service: _service());

      expect(_row, findsOneWidget);
      expect(find.text(_title), findsOneWidget);
      expect(find.text(_hint), findsOneWidget);
      expect(find.descendant(of: _tag, matching: find.text('Experimental')), findsOneWidget);
      expect(_isOn(tester), isFalse);
    });

    testWidgets('sits with unattended access, in the security settings', (tester) async {
      await _pump(tester, service: _service());

      final security = tester.getTopLeft(find.text('Security of this device')).dy;
      final unattended = tester.getTopLeft(find.text('Unattended access')).dy;
      final drm = tester.getTopLeft(find.text(_title)).dy;
      final system = tester.getTopLeft(find.text('Run in the background (unattended)')).dy;
      expect(security, lessThan(unattended));
      expect(unattended, lessThan(drm));
      expect(drm, lessThan(system));
    });

    testWidgets('shows the setting as it is when it is already on', (tester) async {
      await _pump(tester, service: _service(), drmOn: true);
      expect(_isOn(tester), isTrue);
    });

    testWidgets('pressing it asks the service to turn it on, and again to turn it off', (
      tester,
    ) async {
      final client = await _pump(tester, service: _service());

      await tester.tap(_switch);
      await tester.pumpAndSettle();
      expect(client.asked, [true]);
      expect(_isOn(tester), isTrue);

      await tester.tap(_switch);
      await tester.pumpAndSettle();
      expect(client.asked, [true, false]);
      expect(_isOn(tester), isFalse);
    });

    testWidgets('the keyboard can turn it on', (tester) async {
      final client = await _pump(tester, service: _service());

      expect(await _tabToSwitch(tester), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(client.asked, [true]);
      expect(_isOn(tester), isTrue);
    });

    testWidgets('a refused change says why and leaves the switch where it was', (tester) async {
      final client = await _pump(
        tester,
        service: _service(),
        refuse: const KdError(KdErrorCode.permissionDenied),
      );

      await tester.tap(_switch);
      await tester.pumpAndSettle();
      expect(client.asked, [true]);
      expect(_isOn(tester), isFalse);
      expect(
        find.text('This sign-in can’t change this. Ask an administrator of this computer.'),
        findsOneWidget,
      );
    });

    testWidgets('any other failure gets the general sentence, in Chinese too', (tester) async {
      await _pump(
        tester,
        service: _service(),
        refuse: const KdError(KdErrorCode.offline, 'The Linux service panel is unavailable'),
        locale: const Locale('zh'),
      );

      await tester.tap(_switch);
      await tester.pumpAndSettle();
      expect(_isOn(tester), isFalse);
      expect(find.text('连不上服务器，请检查网络后重试'), findsOneWidget);
    });

    testWidgets('asks for the PIN when the settings are locked, then applies the change', (
      tester,
    ) async {
      final client = await _pump(tester, service: _service(), needsPin: true);
      await client.setSettingsPin('1234');
      await tester.pump();

      Future<void> step() => tester.pump(const Duration(milliseconds: 400));
      await tester.tap(_switch);
      await step();
      expect(find.text('Enter your PIN to unlock settings'), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('settings-unlock-pin')), '1234');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('settings-unlock-submit')));
      await step();
      await step();
      await step();
      expect(client.asked, [true, true]);
      expect(_isOn(tester), isTrue);
    });

    testWidgets('shows the new position while the service answers, and ignores a second press', (
      tester,
    ) async {
      final client = await _pump(tester, service: _service());
      client.gate = Completer<void>();

      await tester.tap(_switch);
      await tester.pump();
      expect(_isOn(tester), isTrue);
      await tester.tap(_switch);
      await tester.pump();
      expect(_isOn(tester), isTrue);

      client.gate!.complete();
      await tester.pumpAndSettle();
      expect(client.asked, [true]);
      expect(_isOn(tester), isTrue);
    });

    testWidgets('reads in Chinese, dark and narrow', (tester) async {
      await _pump(
        tester,
        service: _service(),
        locale: const Locale('zh'),
        brightness: Brightness.dark,
        size: const Size(440, 9000),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('登录界面和锁屏的屏幕采集（DRM）'), findsOneWidget);
      expect(
        find.text('开启后，Wayland 的登录界面、锁屏，以及没有桌面门户授权时，服务会直接从显卡读取画面，并用虚拟键盘鼠标输入，这样就能远程登录和解锁。'),
        findsOneWidget,
      );
      expect(find.descendant(of: _tag, matching: find.text('实验性')), findsOneWidget);
    });
  });

  group('where the service does not offer it', () {
    testWidgets('a Linux desktop without the service (the AppImage) has no row', (tester) async {
      await _pump(tester);
      expect(_row, findsNothing);
      expect(find.text(_title), findsNothing);
    });

    testWidgets('a service that is installed but not running has no row', (tester) async {
      await _pump(tester, service: _service(running: false));
      // The rest of the unattended settings are there.
      expect(find.text('Unattended access'), findsOneWidget);
      expect(_row, findsNothing);
    });

    for (final platform in [DevicePlatform.macos, DevicePlatform.windows]) {
      testWidgets('${platform.name} has no row', (tester) async {
        await _pump(tester, platform: platform);
        expect(find.text('Unattended access'), findsOneWidget);
        expect(_row, findsNothing);
      });
    }

    testWidgets('the row goes when the service stops and comes back when it starts', (
      tester,
    ) async {
      final client = await _pump(tester, service: _service());
      expect(_row, findsOneWidget);

      client.setHostBackend(HostBackend.app);
      await tester.pumpAndSettle();
      expect(_row, findsNothing);

      client.setHostBackend(HostBackend.service);
      await tester.pumpAndSettle();
      expect(_row, findsOneWidget);
    });
  });

  group('this sign-in is not an administrator', () {
    ReadOnlyScope scopeOfSwitch(WidgetTester tester) => tester.widget<ReadOnlyScope>(
      find.ancestor(of: _switch, matching: find.byType(ReadOnlyScope)).first,
    );

    testWidgets('shows how the setting stands, and nothing answers a press', (tester) async {
      final client = await _pump(tester, service: _service(readOnly: true), drmOn: true);

      expect(_row, findsOneWidget);
      expect(_isOn(tester), isTrue);
      expect(scopeOfSwitch(tester).readOnly, isTrue);

      await tester.tap(_switch, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(client.asked, isEmpty);
      expect(_isOn(tester), isTrue);
    });

    testWidgets('the keyboard does not reach it', (tester) async {
      final client = await _pump(tester, service: _service(readOnly: true));

      expect(await _tabToSwitch(tester), isFalse);
      expect(client.asked, isEmpty);
    });

    testWidgets('an administrator’s page is not read-only', (tester) async {
      await _pump(tester, service: _service());
      expect(scopeOfSwitch(tester).readOnly, isFalse);
    });

    testWidgets('the service panel reporting it is enough, too', (tester) async {
      // The panel of the service says read-only in the status of unattended access, while the
      // maintenance channel does not.
      final client = await _pump(tester, service: _service());
      client.setHostServiceConnection(HostServiceConnection.readOnly);
      await tester.pumpAndSettle();

      expect(_row, findsOneWidget);
      expect(scopeOfSwitch(tester).readOnly, isTrue);
      await tester.tap(_switch, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(client.asked, isEmpty);
    });
  });

  group('readiness', () {
    UnattendedStatus status({bool? drm}) => UnattendedStatus(
      hasFixedPassword: true,
      backgroundAvailable: true,
      backgroundEnabled: true,
      permissionsGranted: true,
      approvalMode: ApprovalMode.fixedPasswordDirect,
      drmCapture: drm,
    );

    test('carries the setting, and null where the service does not offer it', () {
      for (final drm in [true, false, null]) {
        final r = UnattendedReadiness.from(
          status(drm: drm),
          platform: DevicePlatform.linux,
          approvalManaged: false,
        );
        expect(r.drmCapture, drm);
      }
    });
  });
}
