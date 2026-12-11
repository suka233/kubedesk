import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

void main() {
  test('mock offers release notes once per version and publishes typed update states', () async {
    final mock = MockDesktopMaintenance(autoCheckForUpdates: false);
    addTearDown(mock.dispose);
    final DesktopMaintenance maintenance = mock;
    const first = WhatsNew(version: '1.0.0', notes: 'The first release');
    const next = WhatsNew(version: '1.0.1', notes: 'The next release');
    mock.simulateWhatsNew(first);
    expect(maintenance.whatsNew, first);
    await maintenance.dismissWhatsNew();
    mock.simulateWhatsNew(first);
    expect(maintenance.whatsNew, isNull);
    mock.simulateWhatsNew(next);
    expect(maintenance.whatsNew, next);
    final at = DateTime.utc(2026, 1, 1);
    mock.simulateUpdate(
      UpdateStatus(
        phase: UpdatePhase.failed,
        errorKind: UpdateErrorKind.disk,
        lastCheckedAt: at,
      ),
    );
    expect(maintenance.currentUpdate.errorKind, UpdateErrorKind.disk);
    expect(maintenance.currentUpdate.lastCheckedAt, at);
  });

  test('mock can seed a pending installer and a one-time outcome', () async {
    final maintenance = MockDesktopMaintenance();
    addTearDown(maintenance.dispose);
    final changes = <InstallerOffer?>[];
    final subscription = maintenance.installerOfferChanges.listen(changes.add);
    addTearDown(subscription.cancel);

    const first = InstallerOffer(
      kind: InstallerOfferKind.same,
      version: '1.0.0',
      installedVersion: '1.0.0',
      fileName: 'Setup.exe',
    );
    const next = InstallerOffer(
      kind: InstallerOfferKind.newer,
      version: '1.0.1',
      installedVersion: '1.0.0',
      fileName: 'New Setup.exe',
    );
    const outcome = InstallOutcome(succeeded: true, version: '1.0.0');
    maintenance.simulateInstallerOffer(first);
    maintenance.simulateInstallerOffer(next);
    expect(maintenance.currentInstallerOffer, same(next));
    await maintenance.installOffer();
    expect(maintenance.currentInstallerOffer, isNull);
    await Future<void>.delayed(Duration.zero);
    expect(changes, [first, next, null]);

    maintenance.simulateInstallOutcome(outcome);
    expect(maintenance.takeInstallOutcome(), same(outcome));
    expect(maintenance.takeInstallOutcome(), isNull);
  });

  test('mock can display every update phase and exercise the restart controls', () async {
    final maintenance = MockDesktopMaintenance(autoCheckForUpdates: false);
    addTearDown(maintenance.dispose);
    for (final phase in UpdatePhase.values) {
      final status = UpdateStatus(
        phase: phase,
        version: '2.0.0',
        progress: phase == UpdatePhase.downloading ? 0.4 : null,
        activeSessions: phase == UpdatePhase.ready || phase == UpdatePhase.waitingForSessions
            ? 2
            : 0,
        error: phase == UpdatePhase.failed ? 'Download failed' : '',
      );
      final event = maintenance.updates.first;
      maintenance.simulateUpdate(status);
      expect(await event, same(status));
      expect(maintenance.currentUpdate, same(status));
    }
    maintenance.simulateUpdate(const UpdateStatus(phase: UpdatePhase.ready, activeSessions: 2));
    await maintenance.restartToUpdate();
    expect(maintenance.currentUpdate.phase, UpdatePhase.waitingForSessions);
    await maintenance.cancelPendingUpdate();
    expect(maintenance.currentUpdate.phase, UpdatePhase.ready);
    await maintenance.restartToUpdate(force: true);
    expect(maintenance.currentUpdate.phase, UpdatePhase.installing);
  });

  testWidgets('mock checks at startup and every six hours while enabled', (tester) async {
    final client = MockKubeDeskClient(
      options: const MockOptions.test(),
      maintenance: MockDesktopMaintenance(),
    );
    final maintenance = client.desktopMaintenance!;
    final settings = maintenance.automaticUpdateSettings!;
    final changes = <bool>[];
    final checkPhases = <UpdateStatus>[];
    final updates = maintenance.updates
        .where((status) => status.phase == UpdatePhase.checking)
        .listen(checkPhases.add);
    final preferences = settings.autoCheckForUpdatesChanges.listen(changes.add);
    const interval = Duration(hours: 6);
    const minute = Duration(minutes: 1);
    try {
      await client.start(dataDir: 'test');
      await tester.pump();
      expect(settings.autoCheckForUpdates, isTrue);
      expect(checkPhases, hasLength(1));
      expect(changes, isEmpty);

      await tester.pump(interval - minute);
      expect(checkPhases, hasLength(1));
      await tester.pump(minute);
      expect(checkPhases, hasLength(2));

      await settings.setAutoCheckForUpdates(false);
      await tester.pump(interval * 2);
      expect(settings.autoCheckForUpdates, isFalse);
      expect(checkPhases, hasLength(2));
      await maintenance.checkForUpdates();
      await tester.pump();
      expect(checkPhases, hasLength(3));

      await settings.setAutoCheckForUpdates(true);
      await settings.setAutoCheckForUpdates(true);
      await tester.pump();
      expect(checkPhases, hasLength(4));
      expect(changes, [false, true]);
      await tester.pump(interval);
      expect(checkPhases, hasLength(5));
    } finally {
      await tester.runAsync(() async {
        await updates.cancel();
        await preferences.cancel();
        await client.dispose();
      });
    }
  });
}
