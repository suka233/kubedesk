import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

import '../onboarding/_harness.dart';

/// The mock updater, writing down what the interface asked of it.
class RecordingMaintenance extends MockDesktopMaintenance {
  RecordingMaintenance({super.autoCheckForUpdates = false});

  /// One entry per call, in order: `check`, `restart`, `restart(force)`, `cancel`.
  final calls = <String>[];

  /// Thrown by [restartToUpdate] when set.
  Object? restartError;
  UpdateStatus? restartFailure;

  /// Thrown by [setAutoInstallWhenIdle] when set.
  Object? saveError;

  @override
  Future<void> checkForUpdates() {
    calls.add('check');
    return super.checkForUpdates();
  }

  @override
  Future<void> restartToUpdate({bool force = false}) async {
    calls.add(force ? 'restart(force)' : 'restart');
    if (restartFailure case final failure?) simulateUpdate(failure);
    if (restartError != null) throw restartError!;
    await super.restartToUpdate(force: force);
  }

  @override
  Future<void> cancelPendingUpdate() {
    calls.add('cancel');
    return super.cancelPendingUpdate();
  }

  @override
  Future<void> setAutoInstallWhenIdle(bool enabled) async {
    if (saveError != null) throw saveError!;
    await super.setAutoInstallWhenIdle(enabled);
  }
}

/// Installs a [RecordingMaintenance] in a mock client as the app does, with the
/// scheduled check off so that a test ends without a timer.
Future<RecordingMaintenance> installMaintenance({bool autoInstallWhenIdle = true}) async {
  final maintenance = RecordingMaintenance();
  if (!autoInstallWhenIdle) await maintenance.setAutoInstallWhenIdle(false);
  addTearDown(maintenance.dispose);
  await TestEnv.create(
    createClient: (options) => MockKubeDeskClient(options: options, maintenance: maintenance),
  );
  return maintenance;
}

const readyUpdate = UpdateStatus(
  phase: UpdatePhase.ready,
  version: '0.2.0',
  notes: 'Faster reconnects.\nSmaller installer.',
);

const readyWithSessions = UpdateStatus(
  phase: UpdatePhase.ready,
  version: '0.2.0',
  notes: 'Faster reconnects.\nSmaller installer.',
  activeSessions: 2,
);

const waitingUpdate = UpdateStatus(
  phase: UpdatePhase.waitingForSessions,
  version: '0.2.0',
  notes: 'Faster reconnects.\nSmaller installer.',
  activeSessions: 2,
);
