import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

void main() {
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
