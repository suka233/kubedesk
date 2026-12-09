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
        final first = timers.single;
        first.fire();
        await Future<void>.delayed(Duration.zero);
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
            final settings = maintenance.automaticUpdateSettings!;
            await settings.setAutoCheckForUpdates(false);
            final download = maintenance.downloadUpdate();
            try {
              expect(maintenance.currentUpdate.phase, UpdatePhase.downloading);
              await settings.setAutoCheckForUpdates(true);
              expect(updater.checks, 1);
              if (!keepEnabled) await settings.setAutoCheckForUpdates(false);
            } finally {
              updater.download!.complete();
              await download;
            }
            expect(updater.checks, keepEnabled ? 2 : 1);
          });
        },
      );
    }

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
  }, skip: !Platform.isMacOS && !Platform.isWindows);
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
}

class _TestUpdater implements rust.DesktopUpdater {
  _TestUpdater({this.enabled = true, this.download});
  final bool enabled;
  final Completer<void>? download;
  int checks = 0;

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
        return jsonEncode({'enabled': enabled, 'brand': {}, 'version': '1.0.0'});
      case 1:
        checks++;
        return download == null
            ? '{}'
            : jsonEncode({
                'available': {
                  'channel': {'version': '2.0.0', 'notes': 'Example changes'},
                },
              });
      case 2:
        await download!.future;
        return '{}';
      case 7:
        return '{}';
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
