import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/onboarding/permission_guide.dart';
import 'package:kubedesk_desktop/features/settings/maintenance_settings.dart';

import '../onboarding/_harness.dart';

class MaintenanceFake implements DesktopMaintenance {
  final events = StreamController<UpdateStatus>.broadcast();
  late final Completer<void> download;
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
    phase: UpdatePhase.available,
    version: '0.2.0',
    notes: 'A verified release',
  );
  @override
  Stream<UpdateStatus> get updates => events.stream;
  @override
  Future<void> checkForUpdates() async {}
  @override
  Future<void> downloadUpdate() async {
    download = Completer<void>();
    currentUpdate = const UpdateStatus(phase: UpdatePhase.downloading, version: '0.2.0');
    events.add(currentUpdate);
    await download.future;
    currentUpdate = const UpdateStatus(phase: UpdatePhase.failed, error: 'Installer hash mismatch');
    events.add(currentUpdate);
  }

  @override
  Future<void> installUpdate() async {
    throw const KdError('busy', 'End active sessions');
  }

  @override
  Future<HostServiceStatus> hostServiceStatus() async =>
      const HostServiceStatus(deviceId: 'host-example');
  @override
  Future<void> setHostServicePassword(String password) async {}

  @override
  Future<void> setHostServiceEnabled(bool enabled) async {}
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
    expect(find.text('Version 0.2.0 is available'), findsOneWidget);
    // One identity: the service shows no ID or password of its own.
    expect(find.textContaining('host-example'), findsNothing);
    await tester.tap(find.text('Download update'));
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsWidgets);
    expect(find.text('Install and restart'), findsNothing);
    maintenance.download.complete();
    await tester.pumpAndSettle();
    expect(find.text('Installer hash mismatch'), findsOneWidget);
    expect(find.text('Install and restart'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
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
}
