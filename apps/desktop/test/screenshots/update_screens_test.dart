// Renders reference images of the one-click update: the update row of the settings in each state
// of the update (up to date with the time of the last check, downloading, ready with and without
// running sessions, waiting for the sessions, installing, and each kind of failure), the preview
// of the release notes in it, the confirmation of the immediate restart, the full release notes,
// the notice bar with a line of the notes, and the card that welcomes the person to the version
// that was just installed. Each in Chinese light and dark, and in English. Only runs when
// KD_SHOT_DIR names a folder to write them to (see _shot_support.dart).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/settings/maintenance_notice.dart';
import 'package:kubedesk_desktop/features/settings/maintenance_settings.dart';
import 'package:kubedesk_desktop/features/settings/settings_page.dart';
import 'package:kubedesk_desktop/features/settings/settings_widgets.dart';
import 'package:kubedesk_desktop/features/settings/update_notice_memory.dart';
import 'package:kubedesk_desktop/features/settings/whats_new_dialog.dart';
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

const _notesEn =
    '## Highlights\n'
    '- **Faster reconnects** on unstable networks.\n'
    '- Fixes a crash when a display is unplugged during a session.\n'
    '- A smaller installer, so updates download quicker.\n'
    '- Clipboard sync now keeps images on Windows.\n'
    '\n'
    '## Also in this release\n'
    '- Read more in the [release notes](https://example.com/releases).';

const _notesZh =
    '## 本次亮点\n'
    '- **重连更快**：网络不稳定时也能很快恢复。\n'
    '- 修复会话中拔掉显示器导致的崩溃。\n'
    '- 安装包更小，更新下载更快。\n'
    '- Windows 上剪贴板同步现在支持图片。\n'
    '\n'
    '## 其他\n'
    '- 完整说明见[发布说明](https://example.com/releases)。';

String _notesIn(Locale locale) => locale.languageCode == 'zh' ? _notesZh : _notesEn;

UpdateStatus _ready(Locale locale, {int sessions = 0}) => UpdateStatus(
  phase: UpdatePhase.ready,
  version: '0.2.0',
  notes: _notesIn(locale),
  activeSessions: sessions,
);

UpdateStatus _waiting(Locale locale) => UpdateStatus(
  phase: UpdatePhase.waitingForSessions,
  version: '0.2.0',
  notes: _notesIn(locale),
  activeSessions: 2,
);

/// Every state the update row can be in besides the ones that carry notes.
final _states = <(String, UpdateStatus)>[
  (
    'downloading',
    const UpdateStatus(phase: UpdatePhase.downloading, version: '0.2.0', progress: 0.42),
  ),
  ('installing', const UpdateStatus(phase: UpdatePhase.installing, version: '0.2.0')),
];

/// One failure of each kind, with what a real updater would say.
final _failures = <(String, UpdateStatus)>[
  (
    'network',
    const UpdateStatus(
      phase: UpdatePhase.failed,
      version: '0.2.0',
      error: 'KdError(update: update download stalled for 30 s)',
      errorKind: UpdateErrorKind.network,
    ),
  ),
  (
    'verification',
    const UpdateStatus(
      phase: UpdatePhase.failed,
      version: '0.2.0',
      error: 'KdError(update: artifact SHA-256 does not match the signed channel)',
      errorKind: UpdateErrorKind.verification,
    ),
  ),
  (
    'disk',
    const UpdateStatus(
      phase: UpdatePhase.failed,
      version: '0.2.0',
      error: 'KdError(update: no space left on device)',
      errorKind: UpdateErrorKind.disk,
    ),
  ),
  (
    'denied',
    const UpdateStatus(
      phase: UpdatePhase.failed,
      version: '0.2.0',
      error: 'KdError(update: installation was cancelled)',
      errorKind: UpdateErrorKind.denied,
    ),
  ),
  (
    'service',
    const UpdateStatus(
      phase: UpdatePhase.failed,
      version: '0.2.0',
      error: 'KdError(update: update service did not answer)',
      errorKind: UpdateErrorKind.serviceUnavailable,
    ),
  ),
  (
    'other',
    const UpdateStatus(
      phase: UpdatePhase.failed,
      version: '0.2.0',
      error: 'KdError(update: unexpected response)',
      errorKind: UpdateErrorKind.other,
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
      maintenance.simulateUpdate(
        UpdateStatus(
          phase: UpdatePhase.idle,
          lastCheckedAt: DateTime(2026, 12, 11, 14, 36).toUtc(),
        ),
      );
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

    for (final (name, status) in [
      ('ready', _ready(locale)),
      ('ready-sessions', _ready(locale, sessions: 2)),
      ('waiting', _waiting(locale)),
    ]) {
      testWidgets('settings, $name, with the first lines of the notes ($look)', (tester) async {
        await settingsCard(
          tester,
          status: status,
          brightness: brightness,
          locale: locale,
          size: const Size(780, 520),
        );
        await saveShot(tester, 'update-settings-$name-$look');
      }, skip: !canShoot);
    }

    testWidgets('settings, ready with notes that are short ($look)', (tester) async {
      await settingsCard(
        tester,
        status: UpdateStatus(
          phase: UpdatePhase.ready,
          version: '0.2.0',
          notes: locale.languageCode == 'zh' ? '重连更快。\n修复已知问题。' : 'Faster reconnects.\nBug fixes.',
        ),
        brightness: brightness,
        locale: locale,
      );
      await saveShot(tester, 'update-settings-ready-short-notes-$look');
    }, skip: !canShoot);

    testWidgets('settings, ready without notes ($look)', (tester) async {
      await settingsCard(
        tester,
        status: const UpdateStatus(phase: UpdatePhase.ready, version: '0.2.0'),
        brightness: brightness,
        locale: locale,
      );
      await saveShot(tester, 'update-settings-ready-no-notes-$look');
    }, skip: !canShoot);

    for (final (name, status) in _failures) {
      testWidgets('settings, failed: $name ($look)', (tester) async {
        await settingsCard(tester, status: status, brightness: brightness, locale: locale);
        await saveShot(tester, 'update-settings-failed-$name-$look');
      }, skip: !canShoot);
    }

    testWidgets('settings, failed with the technical details open ($look)', (tester) async {
      await settingsCard(
        tester,
        status: _failures.first.$2,
        brightness: brightness,
        locale: locale,
      );
      await tester.tap(find.byKey(const ValueKey('settings-update-details-toggle')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'update-settings-failed-network-details-$look');
    }, skip: !canShoot);

    testWidgets('settings in a narrow window, ready, waiting and failed ($look)', (tester) async {
      final maintenance = await settingsCard(
        tester,
        status: _ready(locale, sessions: 2),
        brightness: brightness,
        locale: locale,
        size: const Size(380, 640),
      );
      await saveShot(tester, 'update-settings-narrow-ready-sessions-$look');
      maintenance.simulateUpdate(_waiting(locale));
      await tester.pump();
      await saveShot(tester, 'update-settings-narrow-waiting-$look');
      maintenance.simulateUpdate(_failures.first.$2);
      await tester.pump();
      await saveShot(tester, 'update-settings-narrow-failed-$look');
    }, skip: !canShoot);

    testWidgets('the confirmation of the immediate restart ($look)', (tester) async {
      await settingsCard(
        tester,
        status: _waiting(locale),
        brightness: brightness,
        locale: locale,
        size: const Size(780, 520),
      );
      await tester.tap(find.byKey(const ValueKey('settings-update-restart-now')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'update-confirm-restart-$look');
    }, skip: !canShoot);

    testWidgets('all the release notes ($look)', (tester) async {
      await settingsCard(
        tester,
        status: _ready(locale),
        brightness: brightness,
        locale: locale,
        size: const Size(780, 600),
      );
      await tester.tap(find.byKey(const ValueKey('settings-update-notes')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'update-notes-$look');
    }, skip: !canShoot);

    for (final (name, status, size) in [
      ('ready', _ready(locale), const Size(1100, 420)),
      ('ready-sessions', _ready(locale, sessions: 2), const Size(1100, 420)),
      ('waiting', _waiting(locale), const Size(1100, 420)),
      ('ready-narrow', _ready(locale, sessions: 2), const Size(420, 520)),
      ('waiting-narrow', _waiting(locale), const Size(420, 520)),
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

    for (final (name, size) in [
      ('', const Size(900, 700)),
      ('-narrow', const Size(380, 700)),
    ]) {
      testWidgets('the card of the new version$name ($look)', (tester) async {
        final maintenance = mock();
        await createEnv(
          tester,
          createClient: (options) => SpyClient(options: options, maintenance: maintenance),
        );
        shotSize(tester, size);
        await tester.pumpWidget(shotApp(const HomePage(), brightness: brightness, locale: locale));
        await tester.pump();
        await tester.pump();
        unawaited(
          showWhatsNew(
            tester.element(find.byType(HomePage)),
            WhatsNew(version: '0.2.0', notes: _notesIn(locale)),
          ),
        );
        await tester.pumpAndSettle();
        await saveShot(tester, 'whats-new-card$name-$look');
      }, skip: !canShoot);
    }

    testWidgets('the card of the new version, at the first moment ($look)', (tester) async {
      final maintenance = mock();
      await createEnv(
        tester,
        createClient: (options) => SpyClient(options: options, maintenance: maintenance),
      );
      shotSize(tester, const Size(900, 700));
      await tester.pumpWidget(shotApp(const HomePage(), brightness: brightness, locale: locale));
      await tester.pump();
      await tester.pump();
      unawaited(
        showWhatsNew(
          tester.element(find.byType(HomePage)),
          WhatsNew(version: '0.2.0', notes: _notesIn(locale)),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 280));
      await saveShot(tester, 'whats-new-card-intro-$look');
      await tester.pumpAndSettle();
    }, skip: !canShoot);

    testWidgets('the whole settings page, with the update ready ($look)', (tester) async {
      final maintenance = mock();
      final env = await onboarding.TestEnv.create(
        initial: const AppSettings(serverAddress: 'https://example.com'),
        createClient: (options) => MockKubeDeskClient(options: options, maintenance: maintenance),
      );
      expect(env.client.desktopMaintenance, same(maintenance));
      maintenance.simulateUpdate(_ready(locale, sessions: 2));
      shotSize(tester, const Size(860, 760));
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
