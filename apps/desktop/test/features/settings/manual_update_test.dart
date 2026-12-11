import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/settings/maintenance_notice.dart';
import 'package:kubedesk_desktop/features/settings/maintenance_settings.dart';

import '../onboarding/_harness.dart';

const _url = 'https://example.com/download/KubeDesk-0.1.5-linux-x86_64.deb';

/// A package that cannot reach the browser.
class _NoBrowser extends MockManualUpdateMaintenance {
  @override
  Future<void> openUpdateDownload() async => throw StateError('no browser');
}

Future<MockManualUpdateMaintenance> _linux(
  WidgetTester tester, {
  MockManualUpdateMaintenance? maintenance,
  bool checked = true,
}) async {
  final update = maintenance ?? MockManualUpdateMaintenance();
  addTearDown(update.dispose);
  // Without this the client's start would check at once and find the update. Its schedule is
  // also what would leave a timer behind at the end of the test; the one test of the switch
  // turns it on and off again.
  await update.setAutoCheckForUpdates(false);
  await TestEnv.create(
    platform: DevicePlatform.linux,
    createClient: (options) => MockKubeDeskClient(
      options: MockOptions.test(
        platform: DevicePlatform.linux,
        initialSettings: options.initialSettings,
      ),
      maintenance: update,
    ),
  );
  if (checked) await update.checkForUpdates();
  return update;
}

Future<void> _pumpSettings(
  WidgetTester tester,
  MockManualUpdateMaintenance update, {
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  Size size = const Size(760, 700),
}) async {
  setTestSize(tester, size);
  await tester.pumpWidget(
    harness(
      SingleChildScrollView(child: MaintenanceSettings(maintenance: update)),
      brightness: brightness,
      locale: locale,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('the update section of a build that is installed by hand', () {
    testWidgets('offers the download, not the installer', (tester) async {
      final update = await _linux(tester);
      await _pumpSettings(tester, update);

      expect(
        find.text(
          'Version 0.1.5 is available. The Linux app needs the new package downloaded '
          'and installed by hand.',
        ),
        findsOneWidget,
      );
      expect(find.text('Download new version'), findsOneWidget);
      expect(find.text('Check for updates'), findsOneWidget);
      expect(find.text('Download update'), findsNothing);
      expect(find.text('Install and restart'), findsNothing);
      // The service block is for Windows and macOS.
      expect(find.text('Background running: status and permissions'), findsNothing);

      await tester.tap(find.text('Download new version'));
      await tester.pumpAndSettle();
      expect(update.opened, 1);
    });

    testWidgets('keeps the switch for the automatic checks', (tester) async {
      final update = await _linux(tester);
      await _pumpSettings(tester, update);
      const key = ValueKey('settings-auto-update-check');
      expect(tester.widget<Switch>(find.byKey(key)).value, isFalse);
      await tester.tap(find.byKey(key));
      await tester.pumpAndSettle();
      expect(update.autoCheckForUpdates, isTrue);
      expect(tester.widget<Switch>(find.byKey(key)).value, isTrue);
      // Stops the schedule the switch started.
      await update.setAutoCheckForUpdates(false);
      await tester.pump();
    });

    testWidgets('has no download before there is a new version', (tester) async {
      final update = await _linux(tester, checked: false);
      await _pumpSettings(tester, update);
      expect(find.text('You’re up to date'), findsOneWidget);
      expect(find.text('Download new version'), findsNothing);
    });

    testWidgets('says where to download when the browser did not start', (tester) async {
      final update = await _linux(tester, maintenance: _NoBrowser());
      await _pumpSettings(tester, update);
      await tester.tap(find.text('Download new version'));
      await tester.pumpAndSettle();
      expect(find.text('Couldn’t open the browser. Download it from $_url'), findsOneWidget);
      // The button is there for another try.
      expect(find.text('Download new version'), findsOneWidget);
    });

    testWidgets('reads in Chinese, dark and narrow', (tester) async {
      final update = await _linux(tester);
      await _pumpSettings(
        tester,
        update,
        brightness: Brightness.dark,
        locale: const Locale('zh'),
        size: const Size(380, 800),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('有新版本 0.1.5。Linux 版需要下载后手动安装。'), findsOneWidget);
      expect(find.text('下载新版本'), findsOneWidget);
      expect(find.text('下载更新'), findsNothing);
      expect(find.text('安装并重启'), findsNothing);
    });
  });

  group('the notice bar of a build that is installed by hand', () {
    Future<void> pumpNotice(
      WidgetTester tester, {
      Locale locale = const Locale('en'),
      Brightness brightness = Brightness.light,
    }) async {
      setTestSize(tester, const Size(900, 200));
      await tester.pumpWidget(
        harness(const MaintenanceNotice(), locale: locale, brightness: brightness),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('names the new version and opens the download', (tester) async {
      final update = await _linux(tester);
      await pumpNotice(tester);
      expect(
        find.textContaining('Version 0.1.5 is available. The Linux app needs the new package'),
        findsOneWidget,
      );
      expect(find.text('Download new version'), findsOneWidget);
      expect(find.text('Download update'), findsNothing);
      expect(find.text('Install and restart'), findsNothing);
      // The bar for an update that is installed by hand is only a pointer, not a notice to close.
      expect(find.byKey(const ValueKey('update-notice-close')), findsNothing);
      await tester.tap(find.text('Download new version'));
      await tester.pumpAndSettle();
      expect(update.opened, 1);
    });

    testWidgets('is not there before a check finds something', (tester) async {
      await _linux(tester, checked: false);
      await pumpNotice(tester);
      expect(find.textContaining('available'), findsNothing);
      expect(find.byType(TextButton), findsNothing);
    });

    testWidgets('reads in Chinese', (tester) async {
      await _linux(tester);
      await pumpNotice(tester, locale: const Locale('zh'), brightness: Brightness.dark);
      expect(find.text('有新版本 0.1.5。Linux 版需要下载后手动安装。'), findsOneWidget);
      expect(find.text('下载新版本'), findsOneWidget);
    });
  });
}
