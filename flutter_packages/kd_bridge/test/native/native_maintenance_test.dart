import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/native.dart';
import 'package:kd_bridge/src/native/generated/api.dart' as rust;
import 'package:kd_bridge/src/native/native_store.dart';

import '_settings_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
      default:
        throw StateError('Unexpected update operation $operation');
    }
  }
}
