import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_bridge/native.dart';

Matcher errorCode(String code) =>
    isA<KdError>().having((error) => error.code, 'code', code);

void main() {
  test('only the Windows native client implements the optional interface', () {
    expect(NativeKubeDeskClient() is WindowsInstallAccess, Platform.isWindows);
  });

  for (final service in [true, false]) {
    final label = service ? 'with' : 'without';
    test('mock installs $label a service', () async {
      final client = MockKubeDeskClient(
        options: const MockOptions.test(platform: DevicePlatform.windows),
      );
      addTearDown(client.dispose);
      final WindowsInstallAccess setup = client;
      expect(setup.installState, WindowsInstallState.portable);

      final progress = setup.installProgress.take(service ? 4 : 3).toList();
      final states = setup.installStateChanges.take(2).toList();
      final installing = setup.install(desktopShortcut: true, service: service);
      expect(setup.installState, WindowsInstallState.installing);
      await expectLater(
        setup.install(desktopShortcut: false, service: service),
        throwsA(errorCode('busy')),
      );
      await installing;
      expect(await progress, [
        InstallProgress.elevating,
        InstallProgress.copying,
        if (service) InstallProgress.service,
        InstallProgress.done,
      ]);
      expect(setup.installState, WindowsInstallState.installed);
      expect(await states, [
        WindowsInstallState.installing,
        WindowsInstallState.installed,
      ]);
      expect(
        client.hostBackend,
        service ? HostBackend.service : HostBackend.app,
      );
      expect((await client.unattendedStatus()).backgroundEnabled, service);
      await setup.relaunchInstalled();
      await setup.uninstall();
      expect(setup.installState, WindowsInstallState.portable);
      expect(client.hostBackend, HostBackend.app);
    });
  }

  test(
    'mock can advertise a missing launcher without blocking uninstall',
    () async {
      final client = MockKubeDeskClient(
        options: const MockOptions.test(
          windowsInstallAvailable: false,
          windowsInstalled: true,
        ),
      );
      addTearDown(client.dispose);
      final WindowsInstallAccess setup = client;
      expect(setup.installAvailable, isFalse);
      expect(setup.installState, WindowsInstallState.installed);
      await expectLater(
        setup.install(desktopShortcut: false, service: false),
        throwsA(errorCode('launcher_missing')),
      );
      await setup.uninstall();
      expect(setup.installState, WindowsInstallState.portable);
    },
  );

  test('mock can cancel before copying and returns to portable', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    addTearDown(client.dispose);
    final states = client.installStateChanges.take(2).toList();
    final result = expectLater(
      client.install(desktopShortcut: false, service: true),
      throwsA(errorCode(KdErrorCode.cancelled)),
    );
    expect(await client.cancelInstall(), isTrue);
    await result;
    expect(await states, [
      WindowsInstallState.installing,
      WindowsInstallState.portable,
    ]);
    expect(await client.cancelInstall(), isFalse);
  });

  for (final outcome in [
    MockInstallOutcome.elevationTimeout,
    MockInstallOutcome.setupTimeout,
  ]) {
    test('mock reports ${outcome.name}', () async {
      final client = MockKubeDeskClient(
        options: MockOptions.test(windowsInstallOutcome: outcome),
      );
      addTearDown(client.dispose);
      final progress = <InstallProgress>[];
      final watch = client.installProgress.listen(progress.add);
      addTearDown(watch.cancel);
      await expectLater(
        client.install(desktopShortcut: false, service: true),
        throwsA(errorCode(KdErrorCode.timeout)),
      );
      expect(progress, [
        InstallProgress.elevating,
        if (outcome == MockInstallOutcome.setupTimeout) InstallProgress.copying,
      ]);
      expect(client.installState, WindowsInstallState.portable);
    });
  }

  test(
    'mock scripts a specific reason on install and uninstall errors',
    () async {
      final client = MockKubeDeskClient(
        options: const MockOptions.test(
          windowsInstalled: true,
          windowsInstallOutcome: MockInstallOutcome.failure,
          windowsInstallFailureReason: InstallFailureReason.firewall,
        ),
      );
      addTearDown(client.dispose);
      final reason = isA<KdError>().having(
        (error) => error.reasonCode,
        'reason',
        InstallFailureReason.firewall,
      );
      await expectLater(
        client.install(desktopShortcut: false, service: true),
        throwsA(allOf(errorCode('install_failed'), reason)),
      );
      await expectLater(
        client.uninstall(),
        throwsA(allOf(errorCode('uninstall_failed'), reason)),
      );
      expect(client.installState, WindowsInstallState.installed);
    },
  );

  for (final outcome in [
    MockInstallOutcome.failure,
    MockInstallOutcome.cancelled,
  ]) {
    final name = outcome.name;
    test('mock reports $name and keeps portable state', () async {
      final client = MockKubeDeskClient(
        options: MockOptions.test(windowsInstallOutcome: outcome),
      );
      addTearDown(client.dispose);
      final WindowsInstallAccess setup = client;
      final events = <InstallProgress>[];
      final watch = setup.installProgress.listen(events.add);
      addTearDown(watch.cancel);

      final cancelled = outcome == MockInstallOutcome.cancelled;
      await expectLater(
        setup.install(desktopShortcut: false, service: true),
        throwsA(
          errorCode(cancelled ? KdErrorCode.cancelled : 'install_failed'),
        ),
      );
      expect(setup.installState, WindowsInstallState.portable);
      expect(events, [
        InstallProgress.elevating,
        if (!cancelled) InstallProgress.copying,
      ]);
    });
  }
}
