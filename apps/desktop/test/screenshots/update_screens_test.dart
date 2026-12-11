// Renders reference images of the one-click update: the update row of the settings in each state
// of the update (up to date, downloading, ready with and without running sessions, waiting for
// the sessions, installing, failed), the confirmation of the immediate restart, the release notes,
// and the notice bar in its two states. Each in Chinese light and dark, and in English. Only runs
// when KD_SHOT_DIR names a folder to write them to (see _shot_support.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/settings/maintenance_notice.dart';
import 'package:kubedesk_desktop/features/settings/maintenance_settings.dart';
import 'package:kubedesk_desktop/features/settings/settings_page.dart';
import 'package:kubedesk_desktop/features/settings/settings_widgets.dart';
import 'package:kubedesk_desktop/features/settings/update_check_log.dart';
import 'package:kubedesk_desktop/features/settings/update_notice_memory.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/util/second_clock.dart';

import '../features/home/_harness.dart' show SpyClient, createEnv;
import '../features/onboarding/_harness.dart' as onboarding;
import '_shot_support.dart';

const _looks = [
  ('light-zh', Brightness.light, Locale('zh')),
  ('dark-zh', Brightness.dark, Locale('zh')),
  ('light-en', Brightness.light, Locale('en')),
];

const _notes =
    'Faster reconnects on unstable networks.\n'
    'Fixes a crash when a display is unplugged during a session.\n'
    'Smaller installer.';

const _ready = UpdateStatus(phase: UpdatePhase.ready, version: '0.2.0', notes: _notes);

/// Every state the update row can be in, in the order of the update.
final _states = <(String, UpdateStatus)>[
  (
    'downloading',
    const UpdateStatus(phase: UpdatePhase.downloading, version: '0.2.0', progress: 0.42),
  ),
  ('ready', _ready),
  (
    'ready-sessions',
    const UpdateStatus(
      phase: UpdatePhase.ready,
      version: '0.2.0',
      notes: _notes,
      activeSessions: 2,
    ),
  ),
  (
    'waiting',
    const UpdateStatus(
      phase: UpdatePhase.waitingForSessions,
      version: '0.2.0',
      notes: _notes,
      activeSessions: 2,
    ),
  ),
  ('installing', const UpdateStatus(phase: UpdatePhase.installing, version: '0.2.0')),
  (
    'failed',
    const UpdateStatus(
      phase: UpdatePhase.failed,
      version: '0.2.0',
      error: 'KdError(update: update download stalled)',
    ),
  ),
];

/// Shows the switch of the scheduled checks on, as it is by default, without running them.
class _ScheduleOff extends MockDesktopMaintenance {
  _ScheduleOff() : super(autoCheckForUpdates: false);

  @override
  bool get autoCheckForUpdates => true;
}

void main() {
  setUpAll(loadShotFonts);
  setUp(() {
    UpdateNoticeMemory.instance.reset();
    SecondClock.source = () => DateTime(2026, 12, 11, 14, 36);
    addTearDown(() => SecondClock.source = DateTime.now);
  });

  /// A mock maintenance, with the schedule off so that the test ends without a timer.
  MockDesktopMaintenance mock() {
    final maintenance = _ScheduleOff();
    addTearDown(maintenance.dispose);
    return maintenance;
  }

  /// The "System" card of the settings with the update rows, in a window of [size].
  Future<MockDesktopMaintenance> settingsCard(
    WidgetTester tester, {
    required UpdateStatus? status,
    required Brightness brightness,
    required Locale locale,
    Size size = const Size(780, 420),
  }) async {
    final maintenance = mock();
    await onboarding.TestEnv.create(
      createClient: (options) => MockKubeDeskClient(options: options, maintenance: maintenance),
    );
    if (status == null) {
      // The row that shows the time of the last check: one check has just finished.
      UpdateCheckLog.of(maintenance);
      maintenance.simulateUpdate(const UpdateStatus(phase: UpdatePhase.checking));
      maintenance.simulateUpdate(const UpdateStatus(phase: UpdatePhase.idle));
    } else {
      maintenance.simulateUpdate(status);
    }
    shotSize(tester, size);
    await tester.pumpWidget(
      shotApp(
        Builder(
          builder: (context) => SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: SettingsSection(
                  title: context.l10n.settingsSectionSystem,
                  children: [MaintenanceSettings(maintenance: maintenance)],
                ),
              ),
            ),
          ),
        ),
        brightness: brightness,
        locale: locale,
      ),
    );
    await tester.pump();
    await tester.pump();
    // A spinner draws nothing on its first frame.
    await tester.pump(const Duration(milliseconds: 700));
    return maintenance;
  }

  for (final (look, brightness, locale) in _looks) {
    testWidgets('settings, up to date ($look)', (tester) async {
      await settingsCard(tester, status: null, brightness: brightness, locale: locale);
      await saveShot(tester, 'update-settings-current-$look');
    }, skip: !canShoot);

    for (final (name, status) in _states) {
      testWidgets('settings, $name ($look)', (tester) async {
        await settingsCard(tester, status: status, brightness: brightness, locale: locale);
        await saveShot(tester, 'update-settings-$name-$look');
      }, skip: !canShoot);
    }

    testWidgets('settings in a narrow window, ready with sessions and waiting ($look)', (
      tester,
    ) async {
      final maintenance = await settingsCard(
        tester,
        status: _states[2].$2,
        brightness: brightness,
        locale: locale,
        size: const Size(380, 480),
      );
      await saveShot(tester, 'update-settings-narrow-ready-sessions-$look');
      maintenance.simulateUpdate(_states[3].$2);
      await tester.pump();
      await saveShot(tester, 'update-settings-narrow-waiting-$look');
      maintenance.simulateUpdate(_states.last.$2);
      await tester.pump();
      await saveShot(tester, 'update-settings-narrow-failed-$look');
    }, skip: !canShoot);

    testWidgets('the confirmation of the immediate restart ($look)', (tester) async {
      await settingsCard(
        tester,
        status: _states[3].$2,
        brightness: brightness,
        locale: locale,
        size: const Size(780, 460),
      );
      await tester.tap(find.byKey(const ValueKey('settings-update-restart-now')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'update-confirm-restart-$look');
    }, skip: !canShoot);

    testWidgets('the release notes ($look)', (tester) async {
      await settingsCard(
        tester,
        status: _ready,
        brightness: brightness,
        locale: locale,
        size: const Size(780, 460),
      );
      await tester.tap(find.byKey(const ValueKey('settings-update-notes')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'update-notes-$look');
    }, skip: !canShoot);

    for (final (name, status, size) in [
      ('ready', _ready, const Size(1100, 420)),
      ('ready-sessions', _states[2].$2, const Size(1100, 420)),
      ('waiting', _states[3].$2, const Size(1100, 420)),
      ('ready-narrow', _states[2].$2, const Size(420, 520)),
      ('waiting-narrow', _states[3].$2, const Size(420, 520)),
    ]) {
      testWidgets('the notice, $name ($look)', (tester) async {
        final maintenance = mock();
        await createEnv(
          tester,
          createClient: (options) => SpyClient(options: options, maintenance: maintenance),
        );
        maintenance.simulateUpdate(status);
        shotSize(tester, size);
        await tester.pumpWidget(
          shotApp(
            const Column(
              children: [
                MaintenanceNotice(),
                Expanded(child: HomePage()),
              ],
            ),
            brightness: brightness,
            locale: locale,
          ),
        );
        await tester.pump();
        await tester.pump();
        await saveShot(tester, 'update-notice-$name-$look');
      }, skip: !canShoot);
    }

    testWidgets('the whole settings page, with the update ready ($look)', (tester) async {
      final maintenance = mock();
      final env = await onboarding.TestEnv.create(
        initial: const AppSettings(serverAddress: 'https://example.com'),
        createClient: (options) => MockKubeDeskClient(options: options, maintenance: maintenance),
      );
      expect(env.client.desktopMaintenance, same(maintenance));
      maintenance.simulateUpdate(_states[2].$2);
      shotSize(tester, const Size(860, 640));
      await tester.pumpWidget(
        shotApp(
          SettingsPage(onBack: () {}),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
      await Scrollable.ensureVisible(
        tester.element(find.byType(MaintenanceSettings)),
        alignment: 0.4,
      );
      await tester.pumpAndSettle();
      await saveShot(tester, 'update-settings-page-$look');
    }, skip: !canShoot);
  }
}
