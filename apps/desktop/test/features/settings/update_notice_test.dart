import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/settings/maintenance_notice.dart';
import 'package:kubedesk_desktop/features/settings/update_notice_memory.dart';

import '../onboarding/_harness.dart';
import '_update_harness.dart';

const _restart = ValueKey('update-notice-restart');
const _cancel = ValueKey('update-notice-cancel');
const _restartNow = ValueKey('update-notice-restart-now');
const _close = ValueKey('update-notice-close');
const _notes = ValueKey('update-notice-notes');

void main() {
  setUp(() => UpdateNoticeMemory.instance.reset());
  tearDown(() => UpdateNoticeMemory.instance.reset());

  Future<RecordingMaintenance> pumpNotice(
    WidgetTester tester, {
    UpdateStatus? status,
    Size size = const Size(900, 500),
    Brightness brightness = Brightness.light,
    Locale locale = const Locale('en'),
  }) async {
    final maintenance = await installMaintenance();
    if (status != null) maintenance.simulateUpdate(status);
    setTestSize(tester, size);
    await tester.pumpWidget(
      harness(const MaintenanceNotice(), brightness: brightness, locale: locale),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    return maintenance;
  }

  Future<void> flush(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  bool shown() =>
      find.byType(FilledButton).evaluate().isNotEmpty ||
      find.byKey(_close).evaluate().isNotEmpty ||
      find.textContaining('Installing').evaluate().isNotEmpty;

  group('when it shows', () {
    testWidgets('not while nothing is ready, whatever else the updater is doing', (tester) async {
      final maintenance = await pumpNotice(tester);
      for (final status in const [
        UpdateStatus(phase: UpdatePhase.disabled),
        UpdateStatus(phase: UpdatePhase.idle),
        UpdateStatus(phase: UpdatePhase.checking),
        UpdateStatus(phase: UpdatePhase.available, version: '0.2.0'),
        UpdateStatus(phase: UpdatePhase.downloading, version: '0.2.0', progress: 0.5),
        UpdateStatus(phase: UpdatePhase.failed, version: '0.2.0', error: 'x'),
        // An install that nobody asked for on the bar shows nothing on it.
        UpdateStatus(phase: UpdatePhase.installing, version: '0.2.0'),
      ]) {
        maintenance.simulateUpdate(status);
        await flush(tester);
        expect(shown(), isFalse, reason: '${status.phase}');
        expect(find.textContaining('0.2.0'), findsNothing, reason: '${status.phase}');
      }
    });

    testWidgets('when the update is ready, with one main button and a way to close it', (
      tester,
    ) async {
      await pumpNotice(tester, status: readyUpdate);
      expect(find.text('Version 0.2.0 is ready'), findsOneWidget);
      expect(find.text('Restart to update'), findsOneWidget);
      expect(find.byType(FilledButton), findsOneWidget);
      expect(find.byKey(_close), findsOneWidget);
      expect(find.byKey(_notes), findsOneWidget);
      expect(find.textContaining('in progress'), findsNothing);
    });

    testWidgets('with sessions it says what the restart will do', (tester) async {
      await pumpNotice(tester, status: readyWithSessions);
      expect(
        find.text(
          '2 sessions are in progress. Restarting waits for them to end, then updates '
          'automatically.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('while the restart waits for sessions', (tester) async {
      await pumpNotice(tester, status: waitingUpdate);
      expect(find.text('Updates when sessions end (2 in progress)'), findsOneWidget);
      expect(find.byKey(_cancel), findsOneWidget);
      expect(find.byKey(_restartNow), findsOneWidget);
      expect(find.byKey(_restart), findsNothing);
      expect(find.byKey(_close), findsOneWidget);
    });

    testWidgets('and says nothing about notes that are not there', (tester) async {
      await pumpNotice(
        tester,
        status: const UpdateStatus(phase: UpdatePhase.ready, version: '0.2.0'),
      );
      expect(find.byKey(_notes), findsNothing);
      expect(find.byKey(const ValueKey('update-notice-summary')), findsNothing);
    });

    testWidgets('a line of the notes sits under the headline, with the way to all of them', (
      tester,
    ) async {
      await pumpNotice(tester, status: readyUpdate);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('update-notice-summary'))).data,
        'Faster reconnects · Smaller installer',
      );
      expect(find.text('What’s new'), findsOneWidget);
    });

    testWidgets('the summary leaves out the markup and the headings', (tester) async {
      await pumpNotice(tester, status: readyWithLongNotes);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('update-notice-summary'))).data,
        'Faster reconnects on unstable networks · Fixes a crash when a display is unplugged',
      );
    });

    testWidgets(
      'the summary shares the line of the headline when there is room, else goes under it',
      (
        tester,
      ) async {
        double rise(WidgetTester tester, String headline) =>
            tester.getTopLeft(find.byKey(const ValueKey('update-notice-summary'))).dy -
            tester.getTopLeft(find.text(headline)).dy;

        await pumpNotice(tester, status: readyUpdate, size: const Size(1200, 500));
        expect(rise(tester, 'Version 0.2.0 is ready'), lessThan(6));

        await pumpNotice(tester, status: readyUpdate, size: const Size(700, 500));
        expect(rise(tester, 'Version 0.2.0 is ready'), greaterThan(10));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('the summary stays on one line in a narrow window', (tester) async {
      await pumpNotice(tester, status: readyWithLongNotes, size: const Size(420, 500));
      final summary = tester.widget<Text>(find.byKey(const ValueKey('update-notice-summary')));
      expect(summary.maxLines, 1);
      expect(summary.overflow, TextOverflow.ellipsis);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the summary is there while the restart waits, too', (tester) async {
      await pumpNotice(tester, status: waitingUpdate);
      expect(find.byKey(const ValueKey('update-notice-summary')), findsOneWidget);
      expect(find.byKey(_notes), findsOneWidget);
    });

    testWidgets('the notes open in a dialog, rendered', (tester) async {
      await pumpNotice(tester, status: readyWithLongNotes);
      await tester.tap(find.byKey(_notes));
      await tester.pumpAndSettle();
      expect(find.text('What’s new in 0.2.0'), findsOneWidget);
      expect(find.text('Highlights'), findsOneWidget);
      expect(find.textContaining('Clipboard sync on Windows.'), findsOneWidget);
      expect(find.textContaining('##'), findsNothing);
    });
  });

  group('what it does', () {
    testWidgets('restarting from the bar goes through waiting and back with cancel', (
      tester,
    ) async {
      final maintenance = await pumpNotice(tester, status: readyWithSessions);
      await tester.tap(find.byKey(_restart));
      await flush(tester);
      expect(maintenance.calls, ['restart']);
      expect(find.text('Updates when sessions end (2 in progress)'), findsOneWidget);

      await tester.tap(find.byKey(_cancel));
      await flush(tester);
      expect(maintenance.calls, ['restart', 'cancel']);
      expect(find.text('Version 0.2.0 is ready'), findsOneWidget);
    });

    testWidgets('restart now asks first and then restarts at once', (tester) async {
      final maintenance = await pumpNotice(tester, status: waitingUpdate);
      await tester.tap(find.byKey(_restartNow));
      await tester.pumpAndSettle();
      expect(find.textContaining('This will disconnect 2 active sessions.'), findsOneWidget);
      await tester.tap(find.text('Cancel').last);
      await tester.pumpAndSettle();
      expect(maintenance.calls, isEmpty);

      await tester.tap(find.byKey(_restartNow));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('update-confirm-restart')));
      await flush(tester);
      expect(maintenance.calls, ['restart(force)']);
    });

    testWidgets('an install that follows a restart asked for here stays on the bar', (
      tester,
    ) async {
      await pumpNotice(tester, status: readyUpdate);
      await tester.tap(find.byKey(_restart));
      await flush(tester);
      expect(find.text('Installing the update…'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
      expect(find.byKey(_close), findsNothing);
    });

    testWidgets('a restart that fails says why in a toast', (tester) async {
      final maintenance = await pumpNotice(tester, status: readyUpdate);
      maintenance.restartError = StateError('the worker returned an error');
      maintenance.restartFailure = const UpdateStatus(
        phase: UpdatePhase.failed,
        errorKind: UpdateErrorKind.network,
      );
      await tester.tap(find.byKey(_restart));
      await flush(tester);
      expect(find.text('Couldn’t reach the update server'), findsOneWidget);
      await tester.pumpAndSettle(const Duration(seconds: 5));
    });
  });

  group('closing it', () {
    testWidgets('hides it, and it does not come back for the same version', (tester) async {
      final maintenance = await pumpNotice(tester, status: readyWithSessions);
      await tester.tap(find.byKey(_close));
      await flush(tester);
      expect(find.text('Version 0.2.0 is ready'), findsNothing);
      expect(UpdateNoticeMemory.instance.isClosed('0.2.0'), isTrue);

      // Whatever the update goes through next, it stays quiet.
      for (final status in [
        waitingUpdate,
        readyWithSessions,
        const UpdateStatus(phase: UpdatePhase.installing, version: '0.2.0'),
        readyUpdate,
      ]) {
        maintenance.simulateUpdate(status);
        await flush(tester);
        expect(shown(), isFalse, reason: '${status.phase}');
        expect(find.textContaining('0.2.0'), findsNothing, reason: '${status.phase}');
      }
    });

    testWidgets('a newer version shows it again', (tester) async {
      final maintenance = await pumpNotice(tester, status: readyUpdate);
      await tester.tap(find.byKey(_close));
      await flush(tester);
      maintenance.simulateUpdate(
        const UpdateStatus(phase: UpdatePhase.ready, version: '0.3.0', notes: 'More.'),
      );
      await flush(tester);
      expect(find.text('Version 0.3.0 is ready'), findsOneWidget);
    });

    testWidgets('one close hides it in every window', (tester) async {
      final maintenance = await installMaintenance();
      maintenance.simulateUpdate(readyUpdate);
      setTestSize(tester, const Size(900, 300));
      await tester.pumpWidget(
        harness(const Column(children: [MaintenanceNotice(), MaintenanceNotice()])),
      );
      await flush(tester);
      expect(find.text('Version 0.2.0 is ready'), findsNWidgets(2));
      await tester.tap(find.byKey(_close).first);
      await flush(tester);
      expect(find.text('Version 0.2.0 is ready'), findsNothing);
    });
  });

  group('look', () {
    testWidgets('reads in Chinese, dark', (tester) async {
      await pumpNotice(
        tester,
        status: readyWithSessions,
        brightness: Brightness.dark,
        locale: const Locale('zh'),
      );
      expect(find.text('新版本 0.2.0 已就绪'), findsOneWidget);
      expect(find.text('重启以更新'), findsOneWidget);
      expect(find.text('有 2 个会话进行中。点击后会等会话结束，再自动更新。'), findsOneWidget);
      expect(find.byTooltip('关闭'), findsOneWidget);
    });

    testWidgets('puts the actions under the words in a narrow window', (tester) async {
      final maintenance = await pumpNotice(
        tester,
        status: waitingUpdate,
        size: const Size(360, 500),
        locale: const Locale('zh'),
      );
      expect(tester.takeException(), isNull);
      for (final key in [_cancel, _restartNow, _close]) {
        final rect = tester.getRect(find.byKey(key));
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(360));
      }
      maintenance.simulateUpdate(readyWithSessions);
      await flush(tester);
      expect(tester.takeException(), isNull);
      expect(tester.getRect(find.byKey(_restart)).right, lessThanOrEqualTo(360));
      // Under the words, not beside them.
      expect(
        tester.getRect(find.byKey(_restart)).top,
        greaterThan(tester.getRect(find.text('新版本 0.2.0 已就绪')).bottom),
      );
    });

    testWidgets('the button is reached and pressed with the keyboard', (tester) async {
      final maintenance = await pumpNotice(
        tester,
        status: const UpdateStatus(phase: UpdatePhase.ready, version: '0.2.0'),
      );
      // No notes, so the button is the first stop.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await flush(tester);
      expect(maintenance.calls, ['restart']);
    });
  });
}
