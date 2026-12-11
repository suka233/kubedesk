import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/settings/maintenance_settings.dart';
import 'package:kubedesk_desktop/features/settings/update_check_log.dart';
import 'package:kubedesk_desktop/features/settings/update_tile.dart';
import 'package:kubedesk_desktop/util/second_clock.dart';

import '../onboarding/_harness.dart';
import '_update_harness.dart';

const _restart = ValueKey('settings-update-restart');
const _check = ValueKey('settings-update-check');
const _retry = ValueKey('settings-update-retry');
const _cancel = ValueKey('settings-update-cancel');
const _restartNow = ValueKey('settings-update-restart-now');
const _notes = ValueKey('settings-update-notes');
const _idleSwitch = ValueKey('settings-auto-install-update');

/// The main (filled) buttons of the update row: the one action that belongs to the state.
Finder _mainButtons() =>
    find.descendant(of: find.byType(UpdateTile), matching: find.bySubtype<FilledButton>());

/// The buttons inside the update row, not counting the switches below it.
Finder _buttons() =>
    find.descendant(of: find.byType(UpdateTile), matching: find.bySubtype<ButtonStyleButton>());

void main() {
  setUp(() {
    SecondClock.source = () => DateTime(2026, 12, 11, 14, 36);
    addTearDown(() => SecondClock.source = DateTime.now);
  });

  Future<RecordingMaintenance> pumpRow(
    WidgetTester tester, {
    UpdateStatus? status,
    Size size = const Size(940, 900),
    Brightness brightness = Brightness.light,
    Locale locale = const Locale('en'),
  }) async {
    final maintenance = await installMaintenance();
    if (status != null) maintenance.simulateUpdate(status);
    setTestSize(tester, size);
    await tester.pumpWidget(
      harness(
        SingleChildScrollView(child: MaintenanceSettings(maintenance: maintenance)),
        brightness: brightness,
        locale: locale,
      ),
    );
    // A spinner or an indeterminate bar never settles, so a frame is all that is awaited.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    return maintenance;
  }

  /// Lets a status that was just simulated reach the screen.
  Future<void> flush(WidgetTester tester) async {
    // Stream events arrive between frames, and an animation starts on the frame it is first drawn.
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  group('without a new version', () {
    testWidgets('shows the version, then the time of the check that has just finished', (
      tester,
    ) async {
      final maintenance = await pumpRow(tester);
      expect(find.text('You’re up to date'), findsOneWidget);
      expect(find.text('Version 0.1.0'), findsOneWidget);
      // No check was seen yet, so no time is made up.
      expect(find.textContaining('Last checked'), findsNothing);
      expect(_buttons(), findsOneWidget);

      await tester.tap(find.byKey(_check));
      await flush(tester);
      expect(maintenance.calls, ['check']);
      expect(find.textContaining('Version 0.1.0 · Last checked '), findsOneWidget);
      expect(find.textContaining('2:36'), findsOneWidget);
    });

    testWidgets('names the day when the check was not today', (tester) async {
      final maintenance = await pumpRow(tester);
      await maintenance.checkForUpdates();
      await flush(tester);
      SecondClock.source = () => DateTime(2026, 12, 12, 9, 0);
      await maintenance.checkForUpdates();
      // The second check is the one that counts, and it was today.
      await flush(tester);
      expect(find.textContaining('Dec'), findsNothing);
      SecondClock.source = () => DateTime(2026, 12, 14, 9, 0);
      // Rebuilds with the clock moved on.
      maintenance.simulateUpdate(const UpdateStatus(phase: UpdatePhase.idle));
      await flush(tester);
      expect(find.textContaining('Dec 12'), findsOneWidget);
    });

    testWidgets('a check that fails is not a check that was made', (tester) async {
      final maintenance = await pumpRow(tester);
      final log = UpdateCheckLog.of(maintenance);
      maintenance
        ..simulateUpdate(const UpdateStatus(phase: UpdatePhase.checking))
        ..simulateUpdate(const UpdateStatus(phase: UpdatePhase.failed, error: 'x'));
      await flush(tester);
      expect(log.lastChecked, isNull);
    });

    testWidgets('while checking it only says so', (tester) async {
      await pumpRow(tester, status: const UpdateStatus(phase: UpdatePhase.checking));
      expect(find.text('Checking for updates…'), findsOneWidget);
      expect(_buttons(), findsNothing);
    });

    testWidgets('a build without a channel says so and has no action', (tester) async {
      await pumpRow(tester, status: const UpdateStatus(phase: UpdatePhase.disabled));
      expect(find.text('No signed update channel is configured for this build.'), findsOneWidget);
      expect(_buttons(), findsNothing);
    });
  });

  group('downloading', () {
    testWidgets('shows the progress quietly and offers nothing to press', (tester) async {
      await pumpRow(
        tester,
        status: const UpdateStatus(phase: UpdatePhase.downloading, version: '0.2.0', progress: 0.4),
      );
      expect(find.text('Downloading version 0.2.0'), findsOneWidget);
      expect(find.text('40%'), findsOneWidget);
      expect(
        tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value,
        closeTo(0.4, 0.001),
      );
      expect(_buttons(), findsNothing);
      // The old step that asked the person to download is gone.
      expect(find.textContaining('Download update'), findsNothing);
    });

    testWidgets('moves along with the progress', (tester) async {
      final maintenance = await pumpRow(
        tester,
        status: const UpdateStatus(phase: UpdatePhase.downloading, version: '0.2.0', progress: 0.1),
      );
      expect(find.text('10%'), findsOneWidget);
      maintenance.simulateUpdate(
        const UpdateStatus(phase: UpdatePhase.downloading, version: '0.2.0', progress: 0.75),
      );
      await flush(tester);
      expect(find.text('75%'), findsOneWidget);
      expect(
        tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value,
        closeTo(0.75, 0.001),
      );
    });

    testWidgets('without a measure the bar only moves', (tester) async {
      await pumpRow(
        tester,
        status: const UpdateStatus(phase: UpdatePhase.downloading, version: '0.2.0'),
      );
      expect(
        tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value,
        isNull,
      );
      expect(find.textContaining('%'), findsNothing);
    });

    testWidgets('a new version that was found only says that it is being fetched', (tester) async {
      await pumpRow(
        tester,
        status: const UpdateStatus(phase: UpdatePhase.available, version: '0.2.0'),
      );
      expect(find.text('Version 0.2.0 found. Getting ready to download…'), findsOneWidget);
      expect(_buttons(), findsNothing);
    });
  });

  group('ready', () {
    testWidgets('has one button, the version and the notes', (tester) async {
      await pumpRow(tester, status: readyUpdate);
      expect(find.text('Version 0.2.0 is ready'), findsOneWidget);
      expect(find.text('Restart to start using it.'), findsOneWidget);
      // The restart is the only main button; the notes are a link beside the headline.
      expect(_mainButtons(), findsOneWidget);
      expect(find.byKey(_restart), findsOneWidget);
      expect(find.text('Restart to update'), findsOneWidget);
      expect(find.textContaining('sessions are in progress'), findsNothing);

      await tester.tap(find.byKey(_notes));
      await tester.pumpAndSettle();
      expect(find.text('What’s new in 0.2.0'), findsOneWidget);
      expect(find.textContaining('Faster reconnects.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('update-notes-close')));
      await tester.pumpAndSettle();
      expect(find.text('What’s new in 0.2.0'), findsNothing);
    });

    testWidgets('has no entry to notes that there are none of', (tester) async {
      await pumpRow(
        tester,
        status: const UpdateStatus(phase: UpdatePhase.ready, version: '0.2.0'),
      );
      expect(find.byKey(_notes), findsNothing);
    });

    testWidgets('without sessions the restart goes straight to installing', (tester) async {
      final maintenance = await pumpRow(tester, status: readyUpdate);
      await tester.tap(find.byKey(_restart));
      await flush(tester);
      expect(maintenance.calls, ['restart']);
      expect(find.text('Installing the update…'), findsOneWidget);
      expect(find.text('The app reopens by itself when it is done.'), findsOneWidget);
      expect(_buttons(), findsNothing);
    });

    testWidgets('with sessions it says beside the button what the restart will do', (
      tester,
    ) async {
      await pumpRow(tester, status: readyWithSessions);
      expect(
        find.text(
          '2 sessions are in progress. Restarting waits for them to end, then updates '
          'automatically.',
        ),
        findsOneWidget,
      );
      expect(find.text('Restart to update'), findsOneWidget);
      expect(_mainButtons(), findsOneWidget);
    });

    testWidgets('says it in the singular for one session', (tester) async {
      await pumpRow(
        tester,
        status: const UpdateStatus(phase: UpdatePhase.ready, version: '0.2.0', activeSessions: 1),
      );
      expect(
        find.text(
          '1 session is in progress. Restarting waits for it to end, then updates automatically.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('with sessions the restart waits for them', (tester) async {
      final maintenance = await pumpRow(tester, status: readyWithSessions);
      await tester.tap(find.byKey(_restart));
      await flush(tester);
      expect(maintenance.calls, ['restart']);
      expect(find.text('Updates when sessions end (2 in progress)'), findsOneWidget);
      expect(
        find.text('It restarts and reopens on its own once they are all done.'),
        findsOneWidget,
      );
      expect(find.byKey(_restart), findsNothing);
      expect(find.byKey(_cancel), findsOneWidget);
      expect(find.byKey(_restartNow), findsOneWidget);
    });

    testWidgets('a restart that is refused says so beside the row', (tester) async {
      final maintenance = await pumpRow(tester, status: readyUpdate);
      maintenance.restartError = StateError('update download stalled');
      await tester.tap(find.byKey(_restart));
      await flush(tester);
      expect(
        find.text(
          'Couldn’t get the update from the server. Check your network or proxy and try again.',
        ),
        findsOneWidget,
      );
      // The button is back for another try.
      expect(tester.widget<FilledButton>(find.byKey(_restart)).onPressed, isNotNull);
    });
  });

  group('waiting for sessions', () {
    testWidgets('says how many sessions it waits for, and offers cancel and restart now', (
      tester,
    ) async {
      await pumpRow(tester, status: waitingUpdate);
      expect(find.text('Updates when sessions end (2 in progress)'), findsOneWidget);
      expect(find.text('Cancel update'), findsOneWidget);
      expect(find.text('Restart now'), findsOneWidget);
      expect(find.text('Restart to update'), findsNothing);
      expect(find.byKey(_notes), findsOneWidget);
    });

    testWidgets('once the last session has ended it says the update follows', (tester) async {
      await pumpRow(
        tester,
        status: const UpdateStatus(
          phase: UpdatePhase.waitingForSessions,
          version: '0.2.0',
          activeSessions: 0,
        ),
      );
      expect(find.text('Sessions have ended. Updating in a moment…'), findsOneWidget);
      expect(find.textContaining('(0 in progress)'), findsNothing);
    });

    testWidgets('cancel returns to the restart button', (tester) async {
      final maintenance = await pumpRow(tester, status: waitingUpdate);
      await tester.tap(find.byKey(_cancel));
      await flush(tester);
      expect(maintenance.calls, ['cancel']);
      expect(find.text('Version 0.2.0 is ready'), findsOneWidget);
      expect(find.byKey(_restart), findsOneWidget);
      expect(find.byKey(_cancel), findsNothing);
    });

    testWidgets('restart now asks first, naming the sessions it disconnects', (tester) async {
      final maintenance = await pumpRow(tester, status: waitingUpdate);
      await tester.tap(find.byKey(_restartNow));
      await tester.pumpAndSettle();
      expect(find.text('Restart and update now?'), findsOneWidget);
      expect(find.textContaining('This will disconnect 2 active sessions.'), findsOneWidget);
      expect(maintenance.calls, isEmpty);

      // Declining leaves the wait as it was.
      await tester.tap(find.text('Cancel').last);
      await tester.pumpAndSettle();
      expect(maintenance.calls, isEmpty);
      expect(find.text('Updates when sessions end (2 in progress)'), findsOneWidget);

      await tester.tap(find.byKey(_restartNow));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('update-confirm-restart')));
      await flush(tester);
      expect(maintenance.calls, ['restart(force)']);
      expect(find.text('Installing the update…'), findsOneWidget);
    });

    testWidgets('restart now with no session left has nothing to confirm', (tester) async {
      final maintenance = await pumpRow(
        tester,
        status: const UpdateStatus(
          phase: UpdatePhase.waitingForSessions,
          version: '0.2.0',
          activeSessions: 0,
        ),
      );
      await tester.tap(find.byKey(_restartNow));
      await flush(tester);
      expect(find.text('Restart and update now?'), findsNothing);
      expect(maintenance.calls, ['restart(force)']);
    });

    testWidgets('a wait that ended while the question was open is not restarted', (tester) async {
      final maintenance = await pumpRow(tester, status: waitingUpdate);
      await tester.tap(find.byKey(_restartNow));
      await tester.pumpAndSettle();
      // The last session ended and the update went ahead on its own.
      maintenance.simulateUpdate(
        const UpdateStatus(phase: UpdatePhase.installing, version: '0.2.0'),
      );
      await tester.tap(find.byKey(const ValueKey('update-confirm-restart')));
      await flush(tester);
      expect(maintenance.calls, isEmpty);
    });
  });

  group('installing and failing', () {
    testWidgets('installing is one short line without actions', (tester) async {
      await pumpRow(
        tester,
        status: const UpdateStatus(phase: UpdatePhase.installing, version: '0.2.0'),
      );
      expect(find.text('Installing the update…'), findsOneWidget);
      expect(_buttons(), findsNothing);
    });

    testWidgets('a failure is told in a sentence, with the updater’s words below', (tester) async {
      final maintenance = await pumpRow(
        tester,
        status: const UpdateStatus(
          phase: UpdatePhase.failed,
          version: '0.2.0',
          error: 'KdError(update: update download stalled)',
        ),
      );
      expect(
        find.text(
          'Couldn’t get the update from the server. Check your network or proxy and try again.',
        ),
        findsOneWidget,
      );
      expect(find.text('update download stalled'), findsOneWidget);
      expect(find.textContaining('KdError'), findsNothing);
      expect(_buttons(), findsOneWidget);
      await tester.tap(find.byKey(_retry));
      await flush(tester);
      expect(maintenance.calls, ['check']);
      expect(find.text('You’re up to date'), findsOneWidget);
    });

    testWidgets('a failure the app cannot tell is still a plain sentence', (tester) async {
      await pumpRow(
        tester,
        status: const UpdateStatus(phase: UpdatePhase.failed, error: 'oops'),
      );
      expect(
        find.text('Something went wrong while updating. Try again in a moment.'),
        findsOneWidget,
      );
      expect(find.text('oops'), findsOneWidget);
    });

    testWidgets('a failure without any words has no second line', (tester) async {
      await pumpRow(tester, status: const UpdateStatus(phase: UpdatePhase.failed));
      expect(
        find.text('Something went wrong while updating. Try again in a moment.'),
        findsOneWidget,
      );
    });
  });

  group('the switch for updating when idle', () {
    testWidgets('says when it acts and shows the saved value', (tester) async {
      await pumpRow(tester);
      expect(find.text('Update when idle'), findsOneWidget);
      expect(
        find.text(
          'With no sessions and no open windows (only in the tray or menu bar), after 10 idle '
          'minutes the update installs and the app reopens by itself.',
        ),
        findsOneWidget,
      );
      expect(tester.widget<Switch>(find.byKey(_idleSwitch)).value, isTrue);
    });

    testWidgets('shows a value that is off', (tester) async {
      final maintenance = RecordingMaintenance();
      await maintenance.setAutoInstallWhenIdle(false);
      addTearDown(maintenance.dispose);
      setTestSize(tester, const Size(940, 900));
      await tester.pumpWidget(
        harness(SingleChildScrollView(child: MaintenanceSettings(maintenance: maintenance))),
      );
      await tester.pump();
      expect(tester.widget<Switch>(find.byKey(_idleSwitch)).value, isFalse);
    });

    testWidgets('turning it writes the preference, and a change elsewhere shows', (tester) async {
      final maintenance = await pumpRow(tester);
      await tester.tap(find.byKey(_idleSwitch));
      await flush(tester);
      expect(maintenance.autoInstallWhenIdle, isFalse);
      expect(tester.widget<Switch>(find.byKey(_idleSwitch)).value, isFalse);
      await maintenance.setAutoInstallWhenIdle(true);
      await flush(tester);
      expect(tester.widget<Switch>(find.byKey(_idleSwitch)).value, isTrue);
    });

    testWidgets('a save that fails is said so', (tester) async {
      final maintenance = await pumpRow(tester);
      maintenance.saveError = StateError('disk full');
      await tester.tap(find.byKey(_idleSwitch));
      await flush(tester);
      expect(
        find.text('Could not save this setting. It may revert the next time the app starts.'),
        findsOneWidget,
      );
      expect(tester.widget<Switch>(find.byKey(_idleSwitch)).value, isTrue);
      await tester.pumpAndSettle(const Duration(seconds: 4));
    });

    testWidgets('the switch for the scheduled check is still there', (tester) async {
      await pumpRow(tester);
      expect(find.byKey(const ValueKey('settings-auto-update-check')), findsOneWidget);
      expect(find.text('Check for updates automatically'), findsOneWidget);
    });
  });

  group('look and keyboard', () {
    testWidgets('reads in Chinese for every state', (tester) async {
      final maintenance = await pumpRow(tester, locale: const Locale('zh'));
      expect(find.text('当前已是最新版本'), findsOneWidget);
      expect(find.text('检查更新'), findsOneWidget);
      expect(find.text('空闲时自动更新'), findsOneWidget);

      Future<void> show(UpdateStatus status) async {
        maintenance.simulateUpdate(status);
        await flush(tester);
      }

      await show(
        const UpdateStatus(phase: UpdatePhase.downloading, version: '0.2.0', progress: 0.5),
      );
      expect(find.text('正在下载新版本 0.2.0'), findsOneWidget);
      expect(find.text('50%'), findsOneWidget);
      await show(readyWithSessions);
      expect(find.text('新版本 0.2.0 已就绪'), findsOneWidget);
      expect(find.text('更新说明'), findsOneWidget);
      expect(find.text('有 2 个会话进行中。点击后会等会话结束，再自动更新。'), findsOneWidget);
      expect(find.text('重启以更新'), findsOneWidget);
      await show(waitingUpdate);
      expect(find.text('会话结束后自动更新（2 个会话进行中）'), findsOneWidget);
      expect(find.text('取消更新'), findsOneWidget);
      expect(find.text('立即重启'), findsOneWidget);
      await show(const UpdateStatus(phase: UpdatePhase.installing, version: '0.2.0'));
      expect(find.text('正在安装更新…'), findsOneWidget);
      await show(
        const UpdateStatus(
          phase: UpdatePhase.failed,
          error: 'update artifact size or SHA-256 does not match the signed channel',
        ),
      );
      expect(find.text('下载的更新没有通过校验，因此没有安装。'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
    });

    testWidgets('every state fits a narrow dark window', (tester) async {
      final maintenance = await pumpRow(
        tester,
        size: const Size(360, 900),
        brightness: Brightness.dark,
        locale: const Locale('zh'),
      );
      for (final status in [
        const UpdateStatus(phase: UpdatePhase.downloading, version: '0.2.0', progress: 0.5),
        readyWithSessions,
        waitingUpdate,
        const UpdateStatus(phase: UpdatePhase.installing, version: '0.2.0'),
        const UpdateStatus(
          phase: UpdatePhase.failed,
          error: 'KdError(update: update download stalled)',
        ),
        const UpdateStatus(phase: UpdatePhase.idle),
      ]) {
        maintenance.simulateUpdate(status);
        await flush(tester);
        expect(tester.takeException(), isNull, reason: '${status.phase}');
        for (final button in _buttons().evaluate()) {
          final rect = tester.getRect(find.byWidget(button.widget));
          expect(rect.right, lessThanOrEqualTo(360), reason: '${status.phase}');
        }
      }
    });

    testWidgets('the one button is reached and pressed with the keyboard', (tester) async {
      final maintenance = await pumpRow(
        tester,
        status: const UpdateStatus(phase: UpdatePhase.ready, version: '0.2.0'),
      );
      // No notes, so the button is the first stop of the row.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await flush(tester);
      expect(maintenance.calls, ['restart']);
    });

    testWidgets('the status is announced to a screen reader when it changes', (tester) async {
      final handle = tester.ensureSemantics();
      final maintenance = await pumpRow(tester);
      maintenance.simulateUpdate(readyUpdate);
      await flush(tester);
      final node = tester.getSemantics(find.text('Version 0.2.0 is ready'));
      expect(node.flagsCollection.isLiveRegion, isTrue);
      handle.dispose();
    });
  });
}
