import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/onboarding/permission_guide.dart';
import 'package:kubedesk_desktop/features/settings/maintenance_settings.dart';

import '../onboarding/_harness.dart';

class MaintenanceFake implements DesktopMaintenance {
  final events = StreamController<UpdateStatus>.broadcast();
  late final Completer<void> download;
  bool? forced;
  int helperChecks = 0;
  int uninstalls = 0;
  SystemPermission? openedHelperPermission;
  @override
  String get productName => 'KubeDesk Dev';
  @override
  String get applicationId => 'com.usekube.kubedesk.dev';
  @override
  String get version => '0.1.0';
  @override
  bool get hostServiceSupported => true;
  @override
  UpdateStatus currentUpdate = const UpdateStatus(
    phase: UpdatePhase.ready,
    version: '0.2.0',
    notes: 'A verified release',
  );
  @override
  Stream<UpdateStatus> get updates => events.stream;
  @override
  int get activeSessionCount => 0;
  @override
  Stream<int> get activeSessionCountChanges => const Stream.empty();
  @override
  WhatsNew? get whatsNew => null;
  @override
  Future<void> dismissWhatsNew() async {}
  @override
  Future<void> checkForUpdates() async {}

  Future<void> simulateDownload() async {
    download = Completer<void>();
    currentUpdate = const UpdateStatus(
      phase: UpdatePhase.downloading,
      version: '0.2.0',
      progress: 0.4,
    );
    events.add(currentUpdate);
    await download.future;
    currentUpdate = const UpdateStatus(
      phase: UpdatePhase.failed,
      error: 'Installer hash mismatch',
      errorKind: UpdateErrorKind.verification,
    );
    events.add(currentUpdate);
  }

  @override
  Future<void> restartToUpdate({bool force = false}) async => forced = force;

  @override
  Future<void> cancelPendingUpdate() async {}

  @override
  Future<HostServiceStatus> hostServiceStatus() async =>
      const HostServiceStatus(deviceId: 'host-example');
  @override
  Future<void> setHostServicePassword(String password) async {}

  @override
  Future<HostServiceChangeResult> setHostServiceEnabled(bool enabled) async =>
      enabled ? const HostServiceChangeResult.enabled() : const HostServiceChangeResult.disabled();
  @override
  Future<void> uninstallHostService() async {
    uninstalls++;
  }

  @override
  Future<void> openLoginSettings() async {}
  @override
  Future<SystemPermissionStatus> helperPermissions() async {
    helperChecks++;
    return const SystemPermissionStatus(applicable: true, screenRecording: true);
  }

  @override
  Future<void> openHelperSettings(SystemPermission permission) async {
    openedHelperPermission = permission;
  }
}

/// A maintenance object that also keeps the automatic-check preference, and can be told to fail.
class AutoCheckFake extends MaintenanceFake implements AutomaticUpdateSettings {
  final changes = StreamController<bool>.broadcast();
  final calls = <bool>[];
  bool value = true;
  bool _idleEnabled = true;
  Object? failWith;
  @override
  bool get autoInstallWhenIdle => _idleEnabled;
  @override
  Stream<bool> get autoInstallWhenIdleChanges => const Stream.empty();
  @override
  Future<void> setAutoInstallWhenIdle(bool enabled) async => _idleEnabled = enabled;

  @override
  bool get autoCheckForUpdates => value;
  @override
  Stream<bool> get autoCheckForUpdatesChanges => changes.stream;
  @override
  Future<void> setAutoCheckForUpdates(bool enabled) async {
    calls.add(enabled);
    if (failWith != null) throw failWith!;
    if (enabled == value) return;
    value = enabled;
    changes.add(enabled);
  }
}

class PermissionClient extends MockKubeDeskClient implements DesktopMaintenanceClient {
  PermissionClient(this.maintenance) : super(options: const MockOptions.test());
  @override
  final DesktopMaintenance maintenance;
  int foregroundChecks = 0;
  SystemPermission? openedForegroundPermission;
  @override
  Future<SystemPermissionStatus> checkSystemPermissions() async {
    foregroundChecks++;
    return const SystemPermissionStatus(applicable: true, accessibility: true);
  }

  @override
  Future<void> openSystemSettings(SystemPermission permission) async {
    openedForegroundPermission = permission;
  }
}

void main() {
  late MaintenanceFake maintenance;
  setUp(() async {
    await TestEnv.create();
    maintenance = MaintenanceFake();
  });
  tearDown(() => maintenance.events.close());

  testWidgets('foreground and helper permission guides query and open their own process settings', (
    tester,
  ) async {
    setTestSize(tester, const Size(940, 900));
    final client = PermissionClient(maintenance);
    await client.start(dataDir: 'test');
    KubeDeskClient.instance = client;
    await tester.pumpWidget(harness(const PermissionGuide(forService: true)));
    await tester.pumpAndSettle();
    expect(maintenance.helperChecks, greaterThan(0));
    expect(client.foregroundChecks, 0);
    await tester.tap(find.text('Open System Settings'));
    await tester.pumpAndSettle();
    expect(maintenance.openedHelperPermission, SystemPermission.accessibility);
    await tester.pumpWidget(const SizedBox.shrink());
    final helperChecks = maintenance.helperChecks;
    await tester.pumpWidget(harness(const PermissionGuide()));
    await tester.pumpAndSettle();
    expect(client.foregroundChecks, greaterThan(0));
    await tester.pump(const Duration(seconds: 3));
    expect(maintenance.helperChecks, helperChecks);
    await tester.tap(find.text('Open System Settings'));
    await tester.pumpAndSettle();
    expect(client.openedForegroundPermission, SystemPermission.screenRecording);
    expect(maintenance.openedHelperPermission, SystemPermission.accessibility);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('verified release shows loading and a hash failure without an install action', (
    tester,
  ) async {
    setTestSize(tester, const Size(940, 900));
    await tester.pumpWidget(
      harness(SingleChildScrollView(child: MaintenanceSettings(maintenance: maintenance))),
    );
    await tester.pumpAndSettle();
    expect(find.text('Version 0.2.0 is ready'), findsOneWidget);
    expect(find.text('Restart to update'), findsOneWidget);
    // One identity: the service shows no ID or password of its own.
    expect(find.textContaining('host-example'), findsNothing);
    unawaited(maintenance.simulateDownload());
    await tester.pump();
    await tester.pumpAndSettle();
    expect(
      tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value,
      0.4,
    );
    expect(find.text('Restart to update'), findsNothing);
    maintenance.download.complete();
    await tester.pump();
    await tester.pumpAndSettle();
    // The sentence says what it means; the updater's own words are folded under it.
    expect(
      find.text('The downloaded update didn’t pass verification, so it wasn’t installed'),
      findsOneWidget,
    );
    expect(find.text('Installer hash mismatch'), findsNothing);
    await tester.tap(find.text('Technical details'));
    await tester.pumpAndSettle();
    expect(find.text('Installer hash mismatch'), findsOneWidget);
    expect(find.text('Restart to update'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('immediate restart confirms the number of active sessions', (tester) async {
    setTestSize(tester, const Size(940, 900));
    maintenance.currentUpdate = const UpdateStatus(
      phase: UpdatePhase.waitingForSessions,
      version: '0.2.0',
      activeSessions: 2,
    );
    await tester.pumpWidget(
      harness(SingleChildScrollView(child: MaintenanceSettings(maintenance: maintenance))),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Restart now'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('This will disconnect 2 active sessions.'), findsOneWidget);
    expect(maintenance.forced, isNull);
    await tester.tap(find.byKey(const ValueKey('update-confirm-restart')));
    await tester.pumpAndSettle();
    expect(maintenance.forced, isTrue);
  });

  testWidgets('the background block has no separate password and reads on a narrow dark layout', (
    tester,
  ) async {
    setTestSize(tester, const Size(375, 900));
    await tester.pumpWidget(
      harness(
        SingleChildScrollView(child: MaintenanceSettings(maintenance: maintenance)),
        brightness: Brightness.dark,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Background running: status and permissions'), findsOneWidget);
    expect(find.text('Set service password'), findsNothing);
    expect(find.textContaining('device ID'), findsNothing);
    expect(find.text('Turn off and remove the background process'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('removing the background process asks for the PIN first and stops when declined', (
    tester,
  ) async {
    final env = await TestEnv.create();
    await env.client.setSettingsPin('1234');
    setTestSize(tester, const Size(700, 900));
    await tester.pumpWidget(
      harness(SingleChildScrollView(child: MaintenanceSettings(maintenance: maintenance))),
    );
    await tester.pumpAndSettle();
    // The page shows a busy bar while it waits for the PIN, so it never settles.
    Future<void> step() => tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Turn off and remove the background process'));
    await step();
    expect(find.text('Enter your PIN to unlock settings'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await step();
    await step();
    expect(maintenance.uninstalls, 0);

    await tester.tap(find.text('Turn off and remove the background process'));
    await step();
    await tester.enterText(find.byKey(const ValueKey('settings-unlock-pin')), '1234');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('settings-unlock-submit')));
    await step();
    await step();
    expect(maintenance.uninstalls, 1);
  });
  group('automatic update checks', () {
    const switchKey = ValueKey('settings-auto-update-check');
    bool switchValue(WidgetTester tester) => tester.widget<Switch>(find.byKey(switchKey)).value;

    Future<MockDesktopMaintenance> pumpMock(
      WidgetTester tester, {
      bool value = true,
      Size size = const Size(940, 900),
      Brightness brightness = Brightness.light,
      Locale locale = const Locale('en'),
    }) async {
      final mock = MockDesktopMaintenance(autoCheckForUpdates: value);
      addTearDown(mock.dispose);
      setTestSize(tester, size);
      await tester.pumpWidget(
        harness(
          SingleChildScrollView(child: MaintenanceSettings(maintenance: mock)),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
      return mock;
    }

    testWidgets('there is no row when the build cannot keep the preference', (tester) async {
      setTestSize(tester, const Size(940, 900));
      await tester.pumpWidget(
        harness(SingleChildScrollView(child: MaintenanceSettings(maintenance: maintenance))),
      );
      await tester.pumpAndSettle();
      expect(maintenance.automaticUpdateSettings, isNull);
      expect(find.byKey(switchKey), findsNothing);
      expect(find.text('Check for updates automatically'), findsNothing);
      // The verified update can still be installed.
      expect(find.text('Restart to update'), findsOneWidget);
    });

    testWidgets('the row explains what is downloaded and shows the saved value', (tester) async {
      await pumpMock(tester);
      expect(find.text('Check for updates automatically'), findsOneWidget);
      expect(
        find.text(
          'At startup and every 6 hours, downloads a small signed update manifest from the '
          'project website. A new version is then downloaded in the background. You can still '
          'check manually when it’s off.',
        ),
        findsOneWidget,
      );
      expect(switchValue(tester), isTrue);
      await tester.pumpWidget(const SizedBox.shrink());

      await pumpMock(tester, value: false);
      expect(switchValue(tester), isFalse);
    });

    testWidgets('it is in Chinese with the Chinese language', (tester) async {
      await pumpMock(tester, locale: const Locale('zh'));
      expect(find.text('自动检查更新'), findsOneWidget);
      expect(find.text('启动时和每 6 小时从官网获取一个签名的更新清单，发现新版本后在后台自动下载。关掉后仍可手动检查。'), findsOneWidget);
    });

    testWidgets('the status line no longer promises a schedule the switch may have turned off', (
      tester,
    ) async {
      final mock = await pumpMock(tester);
      mock.start();
      // Stream events arrive between frames.
      await tester.pump();
      await tester.pump();
      expect(find.text('You’re up to date'), findsOneWidget);
      await mock.setAutoCheckForUpdates(false);
      await tester.pump();
      expect(find.textContaining('Checks run at startup'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('turning the switch calls the setter with the new value', (tester) async {
      final fake = AutoCheckFake();
      addTearDown(fake.changes.close);
      setTestSize(tester, const Size(940, 900));
      await tester.pumpWidget(
        harness(SingleChildScrollView(child: MaintenanceSettings(maintenance: fake))),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(switchKey));
      await tester.pumpAndSettle();
      expect(fake.calls, [false]);
      expect(switchValue(tester), isFalse);
      await tester.tap(find.byKey(switchKey));
      await tester.pumpAndSettle();
      expect(fake.calls, [false, true]);
      expect(switchValue(tester), isTrue);
    });

    testWidgets('a change made elsewhere shows in the switch', (tester) async {
      final mock = await pumpMock(tester);
      expect(switchValue(tester), isTrue);
      await mock.setAutoCheckForUpdates(false);
      await tester.pump();
      expect(switchValue(tester), isFalse);
      await mock.setAutoCheckForUpdates(true);
      await tester.pump();
      expect(switchValue(tester), isTrue);
    });

    testWidgets('the switch works from the keyboard', (tester) async {
      final mock = await pumpMock(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(mock.autoCheckForUpdates, isFalse);
      expect(switchValue(tester), isFalse);
    });

    testWidgets('a save that fails is said so, without hiding the other actions', (tester) async {
      final fake = AutoCheckFake()..failWith = StateError('disk full');
      addTearDown(fake.changes.close);
      setTestSize(tester, const Size(940, 900));
      await tester.pumpWidget(
        harness(SingleChildScrollView(child: MaintenanceSettings(maintenance: fake))),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(switchKey));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.text('Could not save this setting. It may revert the next time the app starts.'),
        findsOneWidget,
      );
      expect(find.text('Restart to update'), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 4));
    });

    testWidgets('reads well on a narrow dark layout', (tester) async {
      await pumpMock(
        tester,
        size: const Size(375, 900),
        brightness: Brightness.dark,
        locale: const Locale('zh'),
      );
      expect(tester.takeException(), isNull);
      expect(find.byKey(switchKey), findsOneWidget);
      expect(
        tester.getRect(find.byKey(switchKey)).right,
        lessThanOrEqualTo(375),
      );
    });
  });
}
