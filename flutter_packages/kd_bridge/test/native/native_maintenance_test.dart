import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart';
import 'package:kd_bridge/src/native/generated/api.dart' as rust;
import 'package:kd_bridge/src/native/native_maintenance.dart';
import 'package:kd_bridge/src/native/native_store.dart';

import '_settings_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Windows installer offers use the startup queue and replace the pending offer', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final directory = await Directory.systemTemp.createTemp('installer-offers-');
    addTearDown(() => directory.delete(recursive: true));
    final updater = _TestInstallerUpdater();
    final api = _UpdateApi(updater)..install();
    addTearDown(api.dispose);
    const channel = MethodChannel('kubedesk/installer-offers');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final pending = ['invalid.exe', 'Older setup.exe'];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'takePending');
      final paths = pending.toList();
      pending.clear();
      return paths;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<void> push(String path) async {
      pending.add(path);
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(const MethodCall('pending')),
        null,
      );
    }

    var sessions = 0;
    final maintenance = NativeDesktopMaintenance(
      dataDir: directory.path,
      store: NativeStore(directory),
      activeSessions: () => sessions,
      server: () => (address: '', pin: ''),
      proxy: () => null,
      hostDevice: () => throw StateError('Unexpected host request'),
      hasFixedPassword: () => false,
      setFixedPassword: (_) async {},
      beginHostHandoff: () async {},
      finishHostHandoff: () async {},
      prepareToExit: () async => fail('An active session must prevent exiting'),
    );
    addTearDown(maintenance.dispose);
    await maintenance.start();
    expect(pending, isEmpty);
    expect(maintenance.currentInstallerOffer?.kind, InstallerOfferKind.older);

    final outcome = maintenance.takeInstallOutcome();
    expect(outcome?.version, '2.0.0');
    expect(outcome?.succeeded, isFalse);
    expect(outcome?.cancelled, isTrue);
    expect(maintenance.takeInstallOutcome(), isNull);
    expect(updater.operations.where((op) => op == 7), hasLength(1));

    final changes = <InstallerOffer?>[];
    final changesSubscription = maintenance.installerOfferChanges.listen(changes.add);
    addTearDown(changesSubscription.cancel);
    final failures = <String>[];
    final failureSubscription = maintenance.installerOfferFailures.listen(
      (error) => failures.add(error.code),
    );
    addTearDown(failureSubscription.cancel);
    await Future<void>.delayed(Duration.zero);
    expect(failures, [KdErrorCode.unrecognizedInstaller]);

    final received = maintenance.installerOfferChanges.first;
    await push('Newer setup.exe');
    final offer = (await received)!;
    expect(offer.kind, InstallerOfferKind.newer);
    expect(offer.installedVersion, '1.0.0');
    expect(offer.fileName, 'Newer setup.exe');
    final rejected = maintenance.installerOfferFailures.first;
    await push('invalid.exe');
    expect((await rejected).code, KdErrorCode.unrecognizedInstaller);
    expect(maintenance.currentInstallerOffer, same(offer));
    expect(failures, List.filled(2, KdErrorCode.unrecognizedInstaller));

    sessions = 1;
    await expectLater(
      maintenance.installOffer(),
      throwsA(isA<KdError>().having((error) => error.code, 'code', 'busy')),
    );
    expect(maintenance.currentInstallerOffer, same(offer));
    expect(updater.operations, isNot(contains(5)));
    await maintenance.dismissOffer();
    await maintenance.dismissOffer();
    expect(maintenance.currentInstallerOffer, isNull);
    expect(changes, [offer, null]);
    expect(updater.operations.where((op) => op == 6), hasLength(1));
  });

  group('native desktop maintenance', () {
    late Directory directory;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('update-preferences-');
      addTearDown(() => directory.delete(recursive: true));
    });

    test('disabling cancels the timer immediately and manual checks still run', () async {
      final updater = _TestUpdater();
      await _withClient(directory, updater, (client, timers) async {
        final maintenance = client.desktopMaintenance!;
        final settings = maintenance.automaticUpdateSettings!;
        final changes = <bool>[];
        final subscription = settings.autoCheckForUpdatesChanges.listen(changes.add);
        addTearDown(subscription.cancel);

        expect(settings.autoCheckForUpdates, isTrue);
        expect(updater.checks, 1);
        await _until(() => maintenance.currentUpdate.phase == UpdatePhase.idle);
        final first = timers.single;
        first.fire();
        await _until(() => maintenance.currentUpdate.phase == UpdatePhase.idle);
        expect(updater.checks, 2);

        final disable = settings.setAutoCheckForUpdates(false);
        expect(first.isActive, isFalse);
        first.fire();
        await disable;
        expect(timers, hasLength(1));
        expect(updater.checks, 2);

        await maintenance.checkForUpdates();
        expect(updater.checks, 3);

        await settings.setAutoCheckForUpdates(true);
        expect(updater.checks, 4);
        expect(timers, hasLength(2));
        expect(timers.last.isActive, isTrue);
        await settings.setAutoCheckForUpdates(true);
        expect(changes, [false, true]);
        expect(timers, hasLength(2));
        expect(updater.checks, 4);
        timers.last.fire();
        expect(updater.checks, 5);
      });
    });

    test('legacy preferences default on and a saved opt-out survives client restart', () async {
      await File('${directory.path}/desktop.json').writeAsString(
        jsonEncode({
          'settings': {'theme': 'dark'},
        }),
      );
      final first = _TestUpdater();
      await _withClient(directory, first, (client, _) async {
        final settings = client.desktopMaintenance!.automaticUpdateSettings!;
        expect(settings.autoCheckForUpdates, isTrue);
        expect(first.checks, 1);
        await settings.setAutoCheckForUpdates(false);
        final appSettings = await client.loadSettings(localOnly: true);
        await client.saveSettings(appSettings.copyWith(theme: ThemeSetting.light));
      });

      final restarted = _TestUpdater();
      await _withClient(directory, restarted, (client, timers) async {
        final maintenance = client.desktopMaintenance!;
        expect(maintenance.automaticUpdateSettings!.autoCheckForUpdates, isFalse);
        expect(maintenance.currentUpdate.phase, UpdatePhase.idle);
        expect((await client.loadSettings(localOnly: true)).theme, ThemeSetting.light);
        expect(restarted.checks, 0);
        expect(timers, isEmpty);
      });
    });

    test('a build without an update channel saves the preference without checking', () async {
      final updater = _TestUpdater(enabled: false);
      await _withClient(directory, updater, (client, timers) async {
        final maintenance = client.desktopMaintenance!;
        final settings = maintenance.automaticUpdateSettings!;
        expect(maintenance.currentUpdate.phase, UpdatePhase.disabled);
        await settings.setAutoCheckForUpdates(false);
        await settings.setAutoCheckForUpdates(true);
        await maintenance.checkForUpdates();
        expect(updater.checks, 0);
        expect(timers, isEmpty);
        await settings.setAutoCheckForUpdates(false);
      });

      await _withClient(directory, _TestUpdater(enabled: false), (client, _) async {
        expect(client.desktopMaintenance!.automaticUpdateSettings!.autoCheckForUpdates, isFalse);
      });
    });

    for (final keepEnabled in [true, false]) {
      test(
        'a check deferred during download follows the latest preference ($keepEnabled)',
        () async {
          final updater = _TestUpdater(download: Completer<void>());
          await _withClient(directory, updater, (client, _) async {
            final maintenance = client.desktopMaintenance!;
            await _until(() => maintenance.currentUpdate.phase == UpdatePhase.downloading);
            final settings = maintenance.automaticUpdateSettings!;
            await settings.setAutoCheckForUpdates(false);
            final ready = maintenance.updates.firstWhere(
              (status) => status.phase == UpdatePhase.ready,
            );
            try {
              expect(maintenance.currentUpdate.phase, UpdatePhase.downloading);
              await settings.setAutoCheckForUpdates(true);
              expect(updater.checks, 1);
              if (!keepEnabled) await settings.setAutoCheckForUpdates(false);
            } finally {
              updater.download!.complete();
              await ready;
              await Future<void>.delayed(Duration.zero);
            }
            expect(updater.checks, keepEnabled ? 2 : 1);
          });
        },
      );
    }

    test('idle installation defaults on and the opt-out is saved', () async {
      await _withClient(directory, _TestUpdater(), (client, _) async {
        final settings = client.desktopMaintenance!.automaticUpdateSettings!;
        expect(settings.autoInstallWhenIdle, isTrue);
        final changed = settings.autoInstallWhenIdleChanges.first;
        await settings.setAutoInstallWhenIdle(false);
        expect(await changed, isFalse);
        final saved = NativeStore(directory);
        await saved.load();
        expect(saved.autoInstallWhenIdle, isFalse);
      });
    });

    test('an opt-out takes effect even when a write fails and can be saved on retry', () async {
      final temporary = await Directory('${directory.path}/.desktop.json.tmp').create();
      await _withClient(directory, _TestUpdater(), (client, timers) async {
        final settings = client.desktopMaintenance!.automaticUpdateSettings!;
        await expectLater(
          settings.setAutoCheckForUpdates(false),
          throwsA(isA<FileSystemException>()),
        );
        expect(settings.autoCheckForUpdates, isFalse);
        expect(timers.single.isActive, isFalse);
        await temporary.delete();

        await settings.setAutoCheckForUpdates(false);
        final saved = NativeStore(directory);
        await saved.load();
        expect(saved.autoCheckForUpdates, isFalse);
      });
    });

    test('overlapping preference writes preserve the last selection', () async {
      await _withClient(directory, _TestUpdater(), (client, timers) async {
        final settings = client.desktopMaintenance!.automaticUpdateSettings!;
        await Future.wait([
          settings.setAutoCheckForUpdates(false),
          settings.setAutoCheckForUpdates(true),
          settings.setAutoCheckForUpdates(false),
        ]);
        expect(settings.autoCheckForUpdates, isFalse);
        expect(timers.where((timer) => timer.isActive), isEmpty);
        final saved = NativeStore(directory);
        await saved.load();
        expect(saved.autoCheckForUpdates, isFalse);
      });
    });

    test('only verified checks advance the time and it survives an offline restart', () async {
      final store = NativeStore(directory)..autoCheckForUpdates = false;
      await store.save();
      final updater = _TestUpdater();
      late DateTime checked;
      await _withClient(directory, updater, (client, _) async {
        final maintenance = client.desktopMaintenance!;
        expect(maintenance.currentUpdate.lastCheckedAt, isNull);
        final before = DateTime.now().toUtc();
        await maintenance.checkForUpdates();
        checked = maintenance.currentUpdate.lastCheckedAt!;
        expect(checked.isUtc, isTrue);
        expect(checked.isBefore(before), isFalse);
        expect(checked.isAfter(DateTime.now().toUtc()), isFalse);
        for (final (code, kind) in [
          ('update_network', UpdateErrorKind.network),
          ('update_verification', UpdateErrorKind.verification),
          ('update_disk', UpdateErrorKind.disk),
          ('update_denied', UpdateErrorKind.denied),
          ('update_service_unavailable', UpdateErrorKind.serviceUnavailable),
          ('update_other', UpdateErrorKind.other),
        ]) {
          updater.checkError = rust.BridgeError(code: code, message: 'original diagnostic');
          await maintenance.checkForUpdates();
          expect(maintenance.currentUpdate.phase, UpdatePhase.failed);
          expect(maintenance.currentUpdate.errorKind, kind);
          expect(maintenance.currentUpdate.error, 'original diagnostic');
          expect(maintenance.currentUpdate.lastCheckedAt, checked);
        }
      });
      final offline = _TestUpdater();
      await _withClient(directory, offline, (client, _) async {
        expect(client.desktopMaintenance!.currentUpdate.lastCheckedAt, checked);
        expect(offline.checks, 0);
      });
    });

    test('a fresh installation marks the current release as seen', () async {
      await File('${directory.path}/core/state.lock').create(recursive: true);
      for (var run = 0; run < 2; run++) {
        final updater = _TestUpdater(currentNotes: 'Startup notes');
        await _withClient(directory, updater, (client, _) async {
          final maintenance = client.desktopMaintenance!;
          await _until(() => maintenance.currentUpdate.phase == UpdatePhase.idle);
          expect(updater.checks, 1);
          expect(maintenance.whatsNew, isNull);
        });
        final saved = NativeStore(directory);
        await saved.load();
        expect(saved.lastRunVersion, '1.0.0');
        expect(saved.dismissedReleaseNotes, {'1.0.0'});
        expect(saved.updateReleaseNotes, isEmpty);
      }
    });

    for (final marker in ['desktop.json', 'core/identity.key', 'core/embedding/settings.toml']) {
      test('existing $marker qualifies for upgrade notes without a version record', () async {
        final file = await File('${directory.path}/$marker').create(recursive: true);
        if (marker == 'desktop.json') await file.writeAsString('{"settings":{}}');
        await _withClient(directory, _TestUpdater(currentNotes: 'Startup notes'), (
          client,
          _,
        ) async {
          final maintenance = client.desktopMaintenance!;
          await _until(() => maintenance.currentUpdate.phase == UpdatePhase.idle);
          expect(maintenance.whatsNew?.version, '1.0.0');
          expect(maintenance.whatsNew?.notes, 'Startup notes');
        });
      });
    }

    test('notes staged for installation take priority and dismissal survives restart', () async {
      final initial = _TestUpdater(available: true);
      await _withClient(directory, initial, (client, _) async {
        final maintenance = client.desktopMaintenance! as NativeDesktopMaintenance;
        await _until(() => maintenance.currentUpdate.phase == UpdatePhase.ready);
        expect(maintenance.currentUpdate.notes, 'Example changes');
        expect(maintenance.whatsNew, isNull);
        await maintenance.installOnExit();
        expect(initial.installOperations, [9]);
      });
      Future<void> launch(String version, Future<void> Function(DesktopMaintenance) check) =>
          _withClient(directory, _TestUpdater(version: version, currentNotes: 'Startup notes'), (
            client,
            _,
          ) async {
            final maintenance = client.desktopMaintenance!;
            await _until(() => maintenance.currentUpdate.phase == UpdatePhase.idle);
            await check(maintenance);
          });
      await launch('2.0.0', (maintenance) async {
        expect(maintenance.whatsNew?.version, '2.0.0');
        expect(maintenance.whatsNew?.notes, 'Example changes');
      });
      await launch('2.0.0', (maintenance) async {
        expect(maintenance.whatsNew?.notes, 'Example changes');
        await maintenance.dismissWhatsNew();
        expect(maintenance.whatsNew, isNull);
      });
      await launch('2.0.0', (maintenance) async => expect(maintenance.whatsNew, isNull));
      await launch('3.0.0', (maintenance) async {
        expect(maintenance.whatsNew?.version, '3.0.0');
        expect(maintenance.whatsNew?.notes, 'Startup notes');
        await maintenance.dismissWhatsNew();
      });
      await launch('2.0.0', (maintenance) async => expect(maintenance.whatsNew, isNull));
    });

    test('a prerelease upgrade can fetch missing notes on a later launch', () async {
      final store = NativeStore(directory)..lastRunVersion = '1.0.0-rc.2';
      await store.save();
      const version = '1.0.0-rc.10';
      final offline = _TestUpdater(version: version)
        ..checkError = const rust.BridgeError(code: 'update_network', message: 'Offline');
      await _withClient(directory, offline, (client, _) async {
        final maintenance = client.desktopMaintenance!;
        await _until(() => maintenance.currentUpdate.phase == UpdatePhase.failed);
        expect(maintenance.whatsNew, isNull);
      });
      final online = _TestUpdater(version: version, currentNotes: 'Startup notes');
      await _withClient(directory, online, (client, _) async {
        final maintenance = client.desktopMaintenance!;
        await _until(() => maintenance.currentUpdate.phase == UpdatePhase.idle);
        expect(maintenance.whatsNew?.notes, 'Startup notes');
      });
    });

    test('a manual check after a startup without notes offers no release notes', () async {
      final store = NativeStore(directory)..lastRunVersion = '0.9.0';
      await store.save();
      final updater = _TestUpdater(currentNotes: '');
      await _withClient(directory, updater, (client, _) async {
        final maintenance = client.desktopMaintenance!;
        await _until(() => maintenance.currentUpdate.phase == UpdatePhase.idle);
        expect(maintenance.whatsNew, isNull);
        updater.currentNotes = 'Later channel notes';
        await maintenance.checkForUpdates();
        expect(maintenance.whatsNew, isNull);
      });
    });
  }, skip: !Platform.isMacOS && !Platform.isWindows);
  group('one-click update workflow', () {
    test('the automatically started download publishes byte progress', () async {
      await _withWorkflow((test) async {
        final download = test.updater.waitForDownload = Completer<void>();
        final checking = test.maintenance.checkForUpdates();
        try {
          await _until(() => test.updater.downloads == 1);
          expect(test.maintenance.currentUpdate.progress, 0);
          test.timers(const Duration(milliseconds: 250)).single.fire();
          await _until(() => test.maintenance.currentUpdate.progress == 0.5);
        } finally {
          download.complete();
          await checking;
        }
        expect(test.maintenance.currentUpdate.phase, UpdatePhase.ready);
        expect(test.maintenance.currentUpdate.progress, isNull);
      });
    });

    test('a stalled download backs off twice and eventually becomes ready', () async {
      await _withWorkflow((test) async {
        test.updater.failuresRemaining = 2;
        final changes = <UpdateStatus>[];
        final sub = test.maintenance.updates.listen(changes.add);
        try {
          await test.maintenance.checkForUpdates();
          expect(test.maintenance.currentUpdate.phase, UpdatePhase.failed);
          expect(test.timers(const Duration(seconds: 10)), isEmpty);
          test.timers(const Duration(seconds: 5)).single.fire();
          await _until(() => test.timers(const Duration(seconds: 10)).isNotEmpty);
          expect(test.updater.downloads, 2);
          test.timers(const Duration(seconds: 10)).single.fire();
          await _until(() => test.maintenance.currentUpdate.phase == UpdatePhase.ready);
          expect(test.updater.downloads, 3);
          expect(changes.where((status) => status.phase == UpdatePhase.downloading), hasLength(3));
          expect(changes.where((status) => status.error.contains('stalled')), hasLength(2));
        } finally {
          await sub.cancel();
        }
      });
    });

    test(
      'sessions hold a requested restart, a new session restarts the wait, and cancel clears it',
      () async {
        await _withWorkflow((test) async {
          await test.maintenance.checkForUpdates();
          test.updater.sessions = 2;
          expect(test.maintenance.currentUpdate.notes, 'Example changes');
          await test.maintenance.restartToUpdate();
          expect(test.maintenance.currentUpdate.notes, 'Example changes');
          expect(test.maintenance.currentUpdate.activeSessions, 2);
          expect(test.maintenance.currentUpdate.phase, UpdatePhase.waitingForSessions);
          final poll = test.timers(const Duration(seconds: 1)).single;
          Iterable<_ScheduleTimer> quietTimers() =>
              test.timers(const Duration(seconds: 3)).where((timer) => timer.isActive);
          expect(quietTimers(), isEmpty);

          test.updater.sessions = 0;
          poll.fire();
          await _until(
            () => test.maintenance.currentUpdate.activeSessions == 0 && quietTimers().isNotEmpty,
          );
          final first = quietTimers().single;
          expect(first.isActive, isTrue);
          test.updater.sessions = 1;
          poll.fire();
          await _until(() => !first.isActive);
          first.fire();
          expect(test.updater.installOperations, isEmpty);

          test.updater.sessions = 0;
          poll.fire();
          await _until(
            () => test.maintenance.currentUpdate.activeSessions == 0 && quietTimers().isNotEmpty,
          );
          final second = quietTimers().single;
          await test.maintenance.cancelPendingUpdate();
          expect(second.isActive, isFalse);
          expect(test.maintenance.currentUpdate.phase, UpdatePhase.ready);
          second.fire();
          expect(test.updater.installOperations, isEmpty);

          test.updater.sessions = 1;
          await test.maintenance.restartToUpdate();
          test.updater.sessions = 0;
          test.updater.idleMillis = 3000;
          poll.fire();
          await _until(
            () => test.maintenance.currentUpdate.activeSessions == 0 && quietTimers().isNotEmpty,
          );
          quietTimers().single.fire();
          await _until(() => test.quits == 1);
          expect(test.updater.installOperations, [17]);
        });
      },
    );

    test('force closes the local sessions and preserves the tray on relaunch', () async {
      await _withWorkflow((test) async {
        await test.maintenance.checkForUpdates();
        test.visible = false;
        test.mainOpen = false;
        test.updater.sessions = 2;
        await test.maintenance.restartToUpdate();
        await test.maintenance.restartToUpdate(force: true);
        expect(test.closedSessions, 2);
        expect(test.updater.installOperations, [15]);
        expect(test.quits, 1);
      });
    });

    test('quitting hands off the verified update without requesting a relaunch', () async {
      await _withWorkflow((test) async {
        await test.maintenance.checkForUpdates();
        test.maintenance.beginExit();
        await test.maintenance.installOnExit();
        expect(test.updater.installOperations, [9]);
        expect(test.quits, 0);
      });
    });

    test(
      'idle installation requires zero sessions, hidden windows, elapsed idle and the switch',
      () async {
        await _withWorkflow((test) async {
          await test.maintenance.checkForUpdates();
          final poll = test.timers(const Duration(seconds: 1)).single;
          Future<void> observe() async {
            final reads = test.updater.activityReads;
            poll.fire();
            await _until(() => test.updater.activityReads > reads);
            // The fake updater answers immediately; allow the auxiliary local service probe to settle.
            await Future<void>.delayed(const Duration(milliseconds: 20));
            expect(test.updater.installOperations, isEmpty);
          }

          test.updater.idleMillis = 600000;
          test.updater.sessions = 1;
          test.visible = false;
          test.mainOpen = false;
          test.inputIdle = const Duration(minutes: 10);
          await observe();

          test.updater.sessions = 0;
          test.visible = true;
          await observe();
          test.visible = false;
          test.hasTray = false;
          await observe();
          test.hasTray = true;
          test.inputIdle = const Duration(minutes: 9, seconds: 59);
          await observe();
          test.inputIdle = const Duration(minutes: 10);
          test.updater.idleMillis = 599999;
          await observe();
          test.updater.idleMillis = 600000;
          await test.maintenance.setAutoInstallWhenIdle(false);
          await observe();

          await test.maintenance.setAutoInstallWhenIdle(true);
          poll.fire();
          await _until(() => test.quits == 1);
          expect(test.updater.installOperations, [18]);
        });
      },
    );

    test('a windowed restart captures the main window at handoff', () async {
      await _withWorkflow((test) async {
        await test.maintenance.checkForUpdates();
        await test.maintenance.restartToUpdate();
        expect(test.updater.installOperations, [3]);
        expect(test.quits, 1);
      });
    });
  });
}

Future<void> _withClient(
  Directory directory,
  _TestUpdater updater,
  Future<void> Function(NativeKubeDeskClient, List<_ScheduleTimer>) run,
) async {
  final api = _UpdateApi(updater)..install();
  final client = NativeKubeDeskClient();
  final timers = <_ScheduleTimer>[];
  try {
    await runZoned(
      () async {
        await client.start(dataDir: directory.path);
        await run(client, timers);
      },
      zoneSpecification: ZoneSpecification(
        createPeriodicTimer: (_, parent, zone, duration, callback) {
          if (duration != const Duration(hours: 6)) {
            return parent.createPeriodicTimer(zone, duration, callback);
          }
          final timer = _ScheduleTimer(callback);
          timers.add(timer);
          return timer;
        },
      ),
    );
  } finally {
    try {
      await client.dispose();
    } finally {
      await api.dispose();
    }
  }
  expect(timers.where((timer) => timer.isActive), isEmpty);
  expect(updater.isDisposed, isTrue);
}

Future<void> _until(bool Function() condition) async {
  for (var attempt = 0; attempt < 500; attempt++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  fail('The expected update state was not reached');
}

Future<void> _withWorkflow(Future<void> Function(_WorkflowFixture) test) async {
  final directory = await Directory.systemTemp.createTemp('update-workflow-');
  final fixture = _WorkflowFixture(directory);
  final api = _UpdateApi(fixture.updater)..install();
  try {
    await runZoned(
      () async {
        await fixture.maintenance.start();
        await test(fixture);
      },
      zoneSpecification: ZoneSpecification(
        createPeriodicTimer: (_, parent, zone, duration, callback) {
          if (duration == const Duration(seconds: 1) ||
              duration == const Duration(milliseconds: 250)) {
            final timer = _ScheduleTimer(callback);
            fixture.record(duration, timer);
            return timer;
          }
          return parent.createPeriodicTimer(zone, duration, callback);
        },
        createTimer: (_, parent, zone, duration, callback) {
          if (const [3, 5, 10].contains(duration.inSeconds) &&
              duration.inMilliseconds % 1000 == 0) {
            late final _ScheduleTimer timer;
            timer = _ScheduleTimer((_) {
              timer.cancel();
              callback();
            });
            fixture.record(duration, timer);
            return timer;
          }
          return parent.createTimer(zone, duration, callback);
        },
      ),
    );
  } finally {
    await fixture.maintenance.dispose();
    await api.dispose();
    await directory.delete(recursive: true);
  }
}

class _WorkflowFixture {
  _WorkflowFixture(Directory directory) {
    final store = NativeStore(directory)..autoCheckForUpdates = false;
    maintenance = NativeDesktopMaintenance(
      dataDir: directory.path,
      store: store,
      activeSessions: () => updater.sessions,
      server: () => (address: '', pin: ''),
      proxy: () => null,
      hostDevice: () => throw StateError('Unexpected host request'),
      hasFixedPassword: () => false,
      setFixedPassword: (_) async {},
      beginHostHandoff: () async {},
      finishHostHandoff: () async {},
      closeUpdateSessions: () async {
        closedSessions += updater.sessions;
        updater.sessions = 0;
      },
      prepareToExit: () async => fail('Expected the workspace to handle quitting'),
    );
    maintenance.configureUpdateLifecycle(
      presence: () async =>
          (visible: visible, mainOpen: mainOpen, hasTray: hasTray, idle: inputIdle),
      quit: () async => quits++,
    );
  }

  final updater = _TestUpdater(available: true);
  late final NativeDesktopMaintenance maintenance;
  final _timers = <Duration, List<_ScheduleTimer>>{};
  int quits = 0;
  int closedSessions = 0;
  bool visible = true;
  bool mainOpen = true;
  bool hasTray = true;
  Duration inputIdle = Duration.zero;

  void record(Duration duration, _ScheduleTimer timer) =>
      _timers.putIfAbsent(duration, () => []).add(timer);
  List<_ScheduleTimer> timers(Duration duration) => _timers[duration] ?? [];
}

class _ScheduleTimer implements Timer {
  _ScheduleTimer(this._callback);
  final void Function(Timer) _callback;

  @override
  bool isActive = true;
  @override
  int tick = 0;
  @override
  void cancel() => isActive = false;

  void fire() {
    if (!isActive) return;
    tick++;
    _callback(this);
  }
}

class _UpdateApi extends FakeSettingsApi {
  _UpdateApi(this.updater);
  final _TestUpdater updater;

  @override
  Future<rust.DesktopUpdater> crateApiCreateDesktopUpdater() async => updater;

  @override
  bool crateApiLockUpdateSessions({required bool lock}) => !lock || updater.sessions == 0;
}

class _TestUpdater implements rust.DesktopUpdater {
  _TestUpdater({
    this.enabled = true,
    this.download,
    this.available = false,
    this.version = '1.0.0',
    this.currentNotes,
  });
  final bool enabled;
  final Completer<void>? download;
  final bool available;
  final String version;
  String? currentNotes;
  rust.BridgeError? checkError;
  int checks = 0;
  int downloads = 0;
  int failuresRemaining = 0;
  int sessions = 0;
  int idleMillis = 0;
  int activityReads = 0;
  bool downloaded = false;
  Completer<void>? waitForDownload;
  final installOperations = <int>[];

  @override
  bool isDisposed = false;

  @override
  void dispose() => isDisposed = true;

  @override
  Future<String> request({
    required int operation,
    required int activeSessions,
    String? proxy,
    String? installerPath,
  }) async {
    switch (operation) {
      case 0:
        return jsonEncode({'enabled': enabled, 'brand': {}, 'version': version});
      case 1:
        checks++;
        if (checkError case final error?) throw error;
        return !available && download == null
            ? jsonEncode({'currentNotes': currentNotes})
            : jsonEncode({
                'available': {
                  'channel': {'version': '2.0.0', 'notes': 'Example changes'},
                },
                'downloaded': downloaded,
              });
      case 2:
        downloads++;
        if (failuresRemaining > 0) {
          failuresRemaining--;
          throw const rust.BridgeError(code: 'update_network', message: 'update download stalled');
        }
        await (waitForDownload ?? download)?.future;
        downloaded = true;
        return '{}';
      case 3 || 8 || 9 || 14 || 15 || 17 || 18:
        installOperations.add(operation);
        return '{}';
      case 7 || 11 || 16:
        return '{}';
      case 10:
        return '{"progress":0.5}';
      case 12:
        activityReads++;
        return jsonEncode({'active': sessions, 'idleMillis': idleMillis});
      case 13 || 19:
        return jsonEncode({'locked': operation == 13 || sessions == 0});
      default:
        throw StateError('Unexpected update operation $operation');
    }
  }
}

class _TestInstallerUpdater extends _TestUpdater {
  _TestInstallerUpdater() : super(enabled: false);

  final operations = <int>[];

  @override
  Future<String> request({
    required int operation,
    required int activeSessions,
    String? proxy,
    String? installerPath,
  }) async {
    operations.add(operation);
    switch (operation) {
      case 4:
        if (installerPath == 'invalid.exe') {
          throw const rust.BridgeError(code: KdErrorCode.unrecognizedInstaller, message: 'Invalid');
        }
        final older = installerPath == 'Older setup.exe';
        return jsonEncode({
          'kind': older ? 'older' : 'newer',
          'version': older ? '0.9.0' : '2.0.0',
          'installed_version': '1.0.0',
          'file_name': installerPath,
        });
      case 6:
        return '{}';
      case 7:
        return jsonEncode({
          'outcome': {
            'succeeded': false,
            'cancelled': true,
            'error': '',
            'exit_code': 1223,
            'version': '2.0.0',
          },
        });
      default:
        return super.request(operation: operation, activeSessions: activeSessions, proxy: proxy);
    }
  }
}
