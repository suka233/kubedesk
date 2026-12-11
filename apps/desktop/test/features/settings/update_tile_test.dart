import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/settings/maintenance_settings.dart';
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
const _preview = ValueKey('settings-update-notes-preview');
const _proxy = ValueKey('settings-update-proxy');
const _detailsToggle = ValueKey('settings-update-details-toggle');
const _details = ValueKey('settings-update-details');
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
    });

    testWidgets('shows a saved check on first render and names the day', (tester) async {
      final maintenance = await pumpRow(
        tester,
        status: UpdateStatus(
          phase: UpdatePhase.idle,
          lastCheckedAt: DateTime(2026, 12, 10, 14, 36).toUtc(),
        ),
      );
      expect(maintenance.calls, isEmpty);
      // The clock of the test is on the 11th, so this was yesterday.
      // (The space before PM is a narrow no-break space.)
      expect(find.textContaining(RegExp(r'Last checked yesterday at 2:36\sPM')), findsOneWidget);
    });

    testWidgets('names today in Chinese, and an older day by its date', (tester) async {
      final maintenance = await pumpRow(
        tester,
        locale: const Locale('zh'),
        status: UpdateStatus(
          phase: UpdatePhase.idle,
          lastCheckedAt: DateTime(2026, 12, 11, 14, 32).toUtc(),
        ),
      );
      expect(find.textContaining('当前版本 0.1.0 · 上次检查：今天 14:32'), findsOneWidget);
      maintenance.simulateUpdate(
        UpdateStatus(
          phase: UpdatePhase.idle,
          lastCheckedAt: DateTime(2026, 12, 8, 9, 5).toUtc(),
        ),
      );
      await flush(tester);
      expect(find.textContaining('上次检查：12月8日 09:05'), findsOneWidget);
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
      // The restart is the only main button; the notes are a quiet panel under the lines.
      expect(_mainButtons(), findsOneWidget);
      expect(find.byKey(_restart), findsOneWidget);
      expect(find.text('Restart to update'), findsOneWidget);
      expect(find.textContaining('sessions are in progress'), findsNothing);
      expect(find.byKey(_preview), findsOneWidget);
      expect(find.text('In this update'), findsOneWidget);
      // Short notes are all there is to see, so there is nothing to open.
      expect(find.text('Faster reconnects.'), findsOneWidget);
      expect(find.text('Smaller installer.'), findsOneWidget);
      expect(find.byKey(_notes), findsNothing);
    });

    testWidgets('shows the first entries of longer notes and opens all of them', (tester) async {
      await pumpRow(tester, status: readyWithLongNotes);
      expect(find.byKey(_preview), findsOneWidget);
      expect(find.text('Highlights'), findsOneWidget);
      expect(find.textContaining('Faster reconnects'), findsOneWidget);
      expect(find.textContaining('Fixes a crash'), findsOneWidget);
      expect(find.textContaining('Smaller installer'), findsOneWidget);
      // The fourth entry and what follows wait behind "View all".
      expect(find.textContaining('Read more in the'), findsNothing);
      expect(find.text('Fixes'), findsNothing);
      expect(find.textContaining('Clipboard sync'), findsNothing);

      await tester.tap(find.byKey(_notes));
      await tester.pumpAndSettle();
      expect(find.text('What’s new in 0.2.0'), findsOneWidget);
      expect(find.textContaining('Read more in the'), findsOneWidget);
      expect(find.text('Fixes'), findsOneWidget);
      expect(find.textContaining('Clipboard sync'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('update-notes-close')));
      await tester.pumpAndSettle();
      expect(find.text('What’s new in 0.2.0'), findsNothing);
    });

    testWidgets('the notes are read as notes: no markup shows', (tester) async {
      await pumpRow(tester, status: readyWithLongNotes);
      expect(find.textContaining('##'), findsNothing);
      expect(find.textContaining('**'), findsNothing);
    });

    testWidgets('has no panel for notes that there are none of', (tester) async {
      final maintenance = await pumpRow(
        tester,
        status: const UpdateStatus(phase: UpdatePhase.ready, version: '0.2.0'),
      );
      expect(find.byKey(_preview), findsNothing);
      expect(find.byKey(_notes), findsNothing);
      expect(find.text('In this update'), findsNothing);
      // Notes that are only white space are none either.
      maintenance.simulateUpdate(
        const UpdateStatus(phase: UpdatePhase.ready, version: '0.2.0', notes: ' \n \n'),
      );
      await flush(tester);
      expect(find.byKey(_preview), findsNothing);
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
      expect(find.text('Something went wrong while updating'), findsOneWidget);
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
      expect(find.byKey(_preview), findsOneWidget);
      expect(find.text('Faster reconnects.'), findsOneWidget);
    });

    testWidgets('shows the notes with "View all" here too', (tester) async {
      await pumpRow(tester, status: waitingWithLongNotes);
      expect(find.byKey(_preview), findsOneWidget);
      expect(find.byKey(_notes), findsOneWidget);
      await tester.tap(find.byKey(_notes));
      await tester.pumpAndSettle();
      expect(find.textContaining('Clipboard sync'), findsOneWidget);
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

    testWidgets('a failure says what happened and what to try, with the updater’s words folded', (
      tester,
    ) async {
      final maintenance = await pumpRow(
        tester,
        status: const UpdateStatus(
          phase: UpdatePhase.failed,
          version: '0.2.0',
          error: 'update download stalled',
          errorKind: UpdateErrorKind.network,
        ),
      );
      expect(find.text('Couldn’t reach the update server'), findsOneWidget);
      expect(
        find.text(
          'Check that this computer is online. If you use a proxy, make sure its settings are '
          'right.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('KdError'), findsNothing);
      // The updater’s words are one tap away, not on the screen.
      expect(find.text('Technical details'), findsOneWidget);
      expect(find.byKey(_details), findsNothing);
      expect(find.text('update download stalled'), findsNothing);
      await tester.tap(find.byKey(_detailsToggle));
      await flush(tester);
      expect(find.byKey(_details), findsOneWidget);
      expect(find.text('update download stalled'), findsOneWidget);
      await tester.tap(find.byKey(_detailsToggle));
      await flush(tester);
      expect(find.byKey(_details), findsNothing);

      await tester.tap(find.byKey(_retry));
      await flush(tester);
      expect(maintenance.calls, ['check']);
      expect(find.text('You’re up to date'), findsOneWidget);
    });

    testWidgets('a network failure offers the proxy settings, and nothing else does', (
      tester,
    ) async {
      final maintenance = await pumpRow(
        tester,
        status: const UpdateStatus(
          phase: UpdatePhase.failed,
          error: 'x',
          errorKind: UpdateErrorKind.network,
        ),
      );
      expect(find.byKey(_proxy), findsOneWidget);
      expect(find.text('Proxy settings'), findsOneWidget);
      await tester.tap(find.byKey(_proxy));
      await tester.pumpAndSettle();
      // The same dialog as the proxy row of the server section.
      expect(find.byKey(const ValueKey('settings-proxy-kind')), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      for (final kind in [
        UpdateErrorKind.verification,
        UpdateErrorKind.disk,
        UpdateErrorKind.denied,
        UpdateErrorKind.serviceUnavailable,
        UpdateErrorKind.other,
        null,
      ]) {
        maintenance.simulateUpdate(
          UpdateStatus(phase: UpdatePhase.failed, error: 'x', errorKind: kind),
        );
        await flush(tester);
        expect(find.byKey(_proxy), findsNothing, reason: '$kind');
        expect(find.byKey(_retry), findsOneWidget, reason: '$kind');
      }
    });

    testWidgets('every kind of failure has its own sentence and advice', (tester) async {
      final maintenance = await pumpRow(tester);
      for (final (kind, message, advice) in [
        (
          UpdateErrorKind.verification,
          'The downloaded update didn’t pass verification, so it wasn’t installed',
          'The file may be incomplete or was changed on the way. Trying again downloads it '
              'afresh. If it keeps happening, try another network.',
        ),
        (
          UpdateErrorKind.disk,
          'Couldn’t save the update to disk',
          'Make sure the disk has free space and isn’t read-only, then try again.',
        ),
        (
          UpdateErrorKind.denied,
          'The installation was cancelled or isn’t allowed',
          'If the system asked for permission, choose Allow, then try again.',
        ),
        (
          UpdateErrorKind.serviceUnavailable,
          'The background update service isn’t responding',
          'Try again in a moment. If it keeps happening, restart the app and try again.',
        ),
        (
          UpdateErrorKind.other,
          'Something went wrong while updating',
          'Try again in a moment. If it keeps happening, please send us the technical details.',
        ),
      ]) {
        maintenance.simulateUpdate(
          UpdateStatus(phase: UpdatePhase.failed, error: 'diagnostic', errorKind: kind),
        );
        await flush(tester);
        expect(find.text(message), findsOneWidget, reason: '$kind');
        expect(find.text(advice), findsOneWidget, reason: '$kind');
      }
    });

    testWidgets('the details of one failure do not stay open for the next', (tester) async {
      final maintenance = await pumpRow(
        tester,
        status: const UpdateStatus(
          phase: UpdatePhase.failed,
          error: 'first diagnostic',
          errorKind: UpdateErrorKind.disk,
        ),
      );
      await tester.tap(find.byKey(_detailsToggle));
      await flush(tester);
      expect(find.text('first diagnostic'), findsOneWidget);
      maintenance.simulateUpdate(
        const UpdateStatus(
          phase: UpdatePhase.failed,
          error: 'second diagnostic',
          errorKind: UpdateErrorKind.disk,
        ),
      );
      await flush(tester);
      expect(find.text('second diagnostic'), findsNothing);
      expect(find.byKey(_details), findsNothing);
    });

    testWidgets('a failure the app cannot tell is still a plain sentence', (tester) async {
      await pumpRow(
        tester,
        status: const UpdateStatus(phase: UpdatePhase.failed, error: 'oops'),
      );
      expect(find.text('Something went wrong while updating'), findsOneWidget);
      expect(find.textContaining('Try again in a moment'), findsOneWidget);
    });

    testWidgets('a failure without any words has no technical details', (tester) async {
      await pumpRow(tester, status: const UpdateStatus(phase: UpdatePhase.failed));
      expect(find.text('Something went wrong while updating'), findsOneWidget);
      expect(find.byKey(_detailsToggle), findsNothing);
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
      expect(find.text('本次更新内容'), findsOneWidget);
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
          errorKind: UpdateErrorKind.verification,
        ),
      );
      expect(find.text('下载的更新没有通过校验，因此没有安装'), findsOneWidget);
      expect(find.text('技术细节'), findsOneWidget);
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
          error: 'update download stalled',
          errorKind: UpdateErrorKind.network,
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
