import 'dart:async';
import 'dart:collection';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/src/native/native_windows_install.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('kubedesk/install/test');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Queue<Map<String, Object?>> responses;
  late List<MethodCall> calls;
  late NativeWindowsInstall setup;
  late int pauses;
  late int resumes;
  late int exits;
  late bool exitApp;
  late Map<String, bool> inspected;
  late bool cancelAccepted;
  FutureOr<Map<String, Object?>> Function()? poll;
  PlatformException? launchFailure;

  NativeWindowsInstall create({
    Duration inspectInterval = const Duration(seconds: 2),
    Duration elevationTimeout = const Duration(minutes: 2),
    Duration setupTimeout = const Duration(minutes: 5),
  }) => NativeWindowsInstall(
    channel: channel,
    pollInterval: Duration.zero,
    inspectInterval: inspectInterval,
    elevationTimeout: elevationTimeout,
    setupTimeout: setupTimeout,
    beginHostHandoff: () async {
      pauses++;
      return r'Example Data\core';
    },
    finishHostHandoff: () async {
      resumes++;
    },
    prepareToExit: () async {
      exits++;
    },
    requireIdle: () {},
  );

  setUp(() async {
    responses = Queue();
    calls = [];
    pauses = 0;
    resumes = 0;
    exits = 0;
    exitApp = false;
    inspected = {'available': true, 'installed': false};
    cancelAccepted = true;
    poll = null;
    launchFailure = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'uninstall' && launchFailure != null) throw launchFailure!;
      return switch (call.method) {
        'inspect' => inspected,
        'install' => false,
        'uninstall' => exitApp,
        'poll' => await (poll?.call() ?? responses.removeFirst()),
        'cancelInstall' => cancelAccepted,
        _ => null,
      };
    });
    setup = create();
    await setup.initialize('com.example.kubedesk');
  });

  TypeMatcher<KdError> error(String code, {String? reason}) => isA<KdError>()
      .having((failure) => failure.code, 'code', code)
      .having((failure) => failure.reasonCode, 'reason', reason);

  test(
    'reports missing launcher ahead of setup and detects external changes',
    () async {
      inspected = {'available': false, 'installed': false};
      final observer = create(inspectInterval: const Duration(milliseconds: 5));
      addTearDown(observer.dispose);
      await observer.initialize('com.example.kubedesk');
      expect(observer.installAvailable, isFalse);
      expect(observer.installState, WindowsInstallState.portable);
      await expectLater(
        observer.install(desktopShortcut: false, service: true),
        throwsA(error('launcher_missing')),
      );
      expect(calls.where((call) => call.method == 'install'), isEmpty);
      expect(pauses, 0);
      final onInstalled = observer.installStateChanges.first.timeout(
        const Duration(seconds: 2),
      );
      inspected = {'available': false, 'installed': true};
      expect(await onInstalled, WindowsInstallState.installed);
      expect(observer.installAvailable, isFalse);
    },
  );

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await setup.dispose();
  });

  test('passes settings through and delivers every phase once', () async {
    responses.addAll([
      {'status': 'copying\r\n'},
      {'status': 'copying\r\nservice\r\n'},
      {'status': 'copying\r\nservice\r\ndone\r\n', 'exitCode': 0},
    ]);
    final progress = setup.installProgress.take(4).toList();
    final doneState = setup.installProgress
        .where((progress) => progress == InstallProgress.done)
        .map((_) => setup.installState)
        .first;
    final states = setup.installStateChanges.take(2).toList();
    expect(setup.installAvailable, isTrue);
    final installing = setup.install(desktopShortcut: true, service: true);
    expect(setup.installState, WindowsInstallState.installing);
    await installing;
    expect(setup.installState, WindowsInstallState.installed);
    expect(await progress, InstallProgress.values);
    expect(await doneState, WindowsInstallState.installed);
    expect(await states, [
      WindowsInstallState.installing,
      WindowsInstallState.installed,
    ]);
    expect(calls.firstWhere((call) => call.method == 'install').arguments, {
      'applicationId': 'com.example.kubedesk',
      'desktopShortcut': true,
      'service': true,
        'migration': r'Example Data\core',
    });
    expect(pauses, 1);
    expect(resumes, 1);
    expect(calls.last.method, 'cleanCache');

    await setup.relaunchInstalled();
    expect(calls.last.method, 'relaunch');
    expect(exits, 1);
  });

  test('cancelling elevation resumes the portable host', () async {
    responses.add({'winError': 1223});
    await expectLater(
      setup.install(desktopShortcut: false, service: true),
      throwsA(
        isA<KdError>().having(
          (error) => error.code,
          'code',
          KdErrorCode.cancelled,
        ),
      ),
    );
    expect(pauses, 1);
    expect(resumes, 1);
    expect(setup.installState, WindowsInstallState.portable);
  });

  test(
    'application cancellation aborts pending elevation and restores the host',
    () async {
      final pending = Completer<void>();
      final reply = Completer<Map<String, Object?>>();
      poll = () {
        pending.complete();
        return reply.future;
      };
      final states = setup.installStateChanges.take(2).toList();
      final aborted = expectLater(
        setup.install(desktopShortcut: false, service: true),
        throwsA(error(KdErrorCode.cancelled)),
      );
      await pending.future;
      expect(await setup.cancelInstall(), isTrue);
      reply.complete({'started': false});
      await aborted;
      expect(
        calls.where((call) => call.method == 'cancelInstall'),
        hasLength(1),
      );
      expect(await states, [
        WindowsInstallState.installing,
        WindowsInstallState.portable,
      ]);
      expect(resumes, 1);
    },
  );

  test(
    'the elevation deadline invalidates the pending launch and restores portable state',
    () async {
      final urgent = create(elevationTimeout: Duration.zero);
      addTearDown(urgent.dispose);
      await urgent.initialize('com.example.kubedesk');
      await expectLater(
        urgent.install(desktopShortcut: false, service: true),
        throwsA(error(KdErrorCode.timeout)),
      );
      expect(urgent.installState, WindowsInstallState.portable);
      expect(calls.map((call) => call.method), contains('cancelInstall'));
      expect(pauses, 1);
      expect(resumes, 1);
    },
  );

  test(
    'applying timeout keeps the operation and settles after the installer exits',
    () async {
      final urgent = create(setupTimeout: Duration.zero);
      addTearDown(urgent.dispose);
      await urgent.initialize('com.example.kubedesk');
      final reply = Completer<Map<String, Object?>>();
      responses.add({'started': true, 'status': 'copying\r\n'});
      poll = () => responses.isNotEmpty ? responses.removeFirst() : reply.future;
      final states = urgent.installStateChanges.take(2).toList();
      await expectLater(
        urgent.install(desktopShortcut: false, service: true),
        throwsA(error(KdErrorCode.timeout)),
      );
      expect(urgent.installState, WindowsInstallState.installing);
      expect(await urgent.cancelInstall(), isFalse);
      await expectLater(
        urgent.install(desktopShortcut: false, service: true),
        throwsA(error('busy')),
      );
      expect(resumes, 0);
      reply.complete({
        'status': 'copying\r\nservice\r\ndone\r\n',
        'exitCode': 0,
      });
      expect(await states, [
        WindowsInstallState.installing,
        WindowsInstallState.installed,
      ]);
      expect(resumes, 1);
    },
  );

  test('failure reports the status file diagnostic', () async {
    responses.add({
      'status': 'copying\r\nreason:files_in_use\r\nerror:Files are locked.\r\n',
      'exitCode': 1,
    });
    await expectLater(
      setup.install(desktopShortcut: false, service: false),
      throwsA(
        error(
          'install_failed',
          reason: InstallFailureReason.filesInUse,
        ).having((error) => error.message, 'message', 'Files are locked.'),
      ),
    );
    expect(pauses, 0);
    expect(resumes, 0);
    expect(setup.installState, WindowsInstallState.portable);
  });

  test(
    'uninstall failures preserve stable reasons and fall back for old setups',
    () async {
      inspected['installed'] = true;
      launchFailure = PlatformException(
        code: 'uninstall_failed',
        message: 'App exit failed',
        details: 'app_exit',
      );
      await expectLater(
        setup.uninstall(),
        throwsA(
          error('uninstall_failed', reason: InstallFailureReason.appExit),
        ),
      );
      launchFailure = null;
      for (final (status, reason) in [
        (
          'reason:firewall\r\nerror:Rule is locked.\r\n',
          InstallFailureReason.firewall,
        ),
        ('error:Rule is locked.\r\n', InstallFailureReason.unknown),
      ]) {
        responses.add({'status': status});
        await expectLater(
          setup.uninstall(),
          throwsA(error('uninstall_failed', reason: reason)),
        );
        expect(setup.installState, WindowsInstallState.installed);
      }
    },
  );

  test(
    'removal waits for the worker before exiting the installed app',
    () async {
      exitApp = true;
      responses.addAll([
        {'exitCode': 0},
        {'status': 'ready\r\n', 'exitCode': 0},
      ]);
      await setup.uninstall();
      expect(responses, isEmpty);
      expect(exits, 1);
      expect(setup.installState, WindowsInstallState.portable);
    },
  );
}
