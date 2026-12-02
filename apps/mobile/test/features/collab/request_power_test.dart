import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/session/session_assist.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';

import '../../support/harness.dart';
import '../../support/voice_follow_support.dart';

const zh = AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh);

Finder get request => find.byKey(const ValueKey('collab-request'));
Finder get waiting => find.byKey(const ValueKey('collab-waiting'));
Finder get cancel => find.byKey(const ValueKey('collab-cancel-request'));
Finder get toastCancel => find.byKey(const ValueKey('collab-toast-cancel'));
Finder get others => find.byKey(const ValueKey('collab-power-others'));
Finder get restartButton => find.widgetWithText(FilledButton, 'Restart');
Finder get changed => find.byKey(const ValueKey('collab-power-changed'));

Future<void> openList(WidgetTester tester) async {
  await tester.tap(pill);
  await later(tester, 500);
}

/// Opens the options sheet down to the power entries, and picks [action] ("Restart") there.
Future<void> pickPower(WidgetTester tester, String action, {String power = 'Power'}) async {
  await tester.tap(find.byTooltip(power == 'Power' ? 'More' : '更多'));
  await later(tester, 400);
  final row = find.text(power);
  await tester.dragUntilVisible(row, find.byType(ListView).first, const Offset(0, -120));
  await later(tester);
  await tester.tap(row);
  await later(tester, 400);
  await tester.tap(find.text(action));
  await later(tester, 400);
}

void main() {
  setUp(resetSessionCoach);

  group('withdrawing a request for control', () {
    Future<SessionEnv> lockedByMira(WidgetTester tester, {AppSettings? settings}) => openGroup(
      tester,
      settings: settings ?? const AppSettings(serverAddress: kTestServer),
      prepare: (s, ids) => s.room.simulateHolder(ids['Mira'], locked: true),
    );

    testWidgets('asks the computer to withdraw it, and the waiting ends when the computer says', (
      tester,
    ) async {
      final env = await lockedByMira(tester);
      await openList(tester);
      await tester.tap(request);
      await later(tester);
      expect(waiting, findsOneWidget);
      expect(find.text('Waiting for Mira to approve…'), findsOneWidget);
      expect(env.room.state.requestingIds, [env.meId]);
      await tester.tap(cancel);
      await later(tester);
      expect(env.room.calls, ['cancel']);
      expect(env.room.state.requestingIds, isEmpty);
      expect(waiting, findsNothing);
      expect(request, findsOneWidget);
      await leavePage(tester);
    });

    testWidgets('does not pretend: the waiting stays while the computer still has the request', (
      tester,
    ) async {
      final env = await lockedByMira(tester);
      await openList(tester);
      await tester.tap(request);
      await later(tester);
      env.room.failCancel = true;
      await tester.tap(cancel);
      await later(tester);
      expect(env.room.calls, ['cancel']);
      expect(env.room.state.requestingIds, [env.meId]);
      expect(waiting, findsOneWidget);
      expect(cancel, findsOneWidget);
      // The failure is told, in the words of the other failures.
      expect(find.text('That did not work. Please try again.'), findsOneWidget);
      await leavePage(tester);
    });

    testWidgets('is also in the note that says it waits, at the top of the picture', (
      tester,
    ) async {
      final env = await lockedByMira(tester);
      env.room.simulateBlocked();
      await later(tester);
      await tester.tap(find.byKey(const ValueKey('collab-toast-request')));
      await later(tester);
      expect(find.text('Waiting for Mira to approve…'), findsOneWidget);
      expect(toastCancel, findsOneWidget);
      expect(tester.getSize(toastCancel).height, greaterThanOrEqualTo(44));
      await tester.tap(toastCancel);
      await later(tester);
      expect(env.room.calls, ['cancel']);
      expect(env.room.state.requestingIds, isEmpty);
      expect(toastCancel, findsNothing);
      await leavePage(tester);
    });

    testWidgets('waiting follows the computer alone: a refusal ends it without a withdrawal', (
      tester,
    ) async {
      final env = await lockedByMira(tester);
      await openList(tester);
      await tester.tap(request);
      await later(tester);
      env.room.simulateRejection(idOf(env.session, 'Mira'));
      await later(tester);
      expect(waiting, findsNothing);
      expect(env.room.calls, isEmpty);
      await leavePage(tester);
    });

    testWidgets('withdrawing twice is not an error', (tester) async {
      final env = await lockedByMira(tester);
      await openList(tester);
      await tester.tap(request);
      await later(tester);
      await tester.tap(cancel);
      await later(tester);
      await env.room.cancelRequest();
      await later(tester);
      expect(env.room.state.requestingIds, isEmpty);
      expect(find.text('That did not work. Please try again.'), findsNothing);
      await leavePage(tester);
    });

    testWidgets('says it in Chinese, and the button is as high as a finger', (tester) async {
      await lockedByMira(tester, settings: zh);
      await openList(tester);
      await tester.tap(request);
      await later(tester);
      expect(find.text('等待 Mira 同意…'), findsOneWidget);
      expect(find.text('取消请求'), findsOneWidget);
      expect(tester.getSize(cancel).height, greaterThanOrEqualTo(44));
      await leavePage(tester);
    });
  });

  group('restarting with several people connected', () {
    Future<SessionEnv> operating(
      WidgetTester tester, {
      int others = 2,
      AppSettings settings = const AppSettings(serverAddress: kTestServer),
    }) => openGroup(
      tester,
      others: others,
      settings: settings,
      prepare: (s, ids) => s.room.simulateHolder(s.meId),
    );

    testWidgets('asks how many it would disconnect, and then sends it back to the computer to '
        'check, with reconnecting', (tester) async {
      final env = await operating(tester);
      await pickPower(tester, 'Restart');
      expect(others, findsOneWidget);
      expect(find.text('This will disconnect 2 other people.'), findsOneWidget);
      expect(changed, findsNothing);
      // Reconnecting after the restart is ticked to begin with.
      await tester.tap(restartButton);
      await later(tester, 500);
      expect(env.room.calls, ['prepare restart', 'confirm restart 2 reconnect=true']);
      expect(env.session.powered, ['restart reconnect=true']);
      await leavePage(tester);
    });

    testWidgets('without reconnecting when the person unticks it', (tester) async {
      final env = await operating(tester);
      await pickPower(tester, 'Restart');
      await tester.tap(find.text('Reconnect automatically after restart'));
      await later(tester);
      await tester.tap(restartButton);
      await later(tester, 500);
      expect(env.room.calls, ['prepare restart', 'confirm restart 2 reconnect=false']);
      expect(env.session.powered, ['restart reconnect=false']);
      await leavePage(tester);
    });

    testWidgets('the other power actions go the same way, without reconnecting', (tester) async {
      final env = await operating(tester);
      await pickPower(tester, 'Sign out');
      await tester.tap(find.widgetWithText(FilledButton, 'Sign out'));
      await later(tester, 500);
      expect(env.room.calls, ['prepare logout', 'confirm logout 2 reconnect=false']);
      expect(env.session.powered, ['logout reconnect=false']);
      await leavePage(tester);
    });

    testWidgets('asks again, saying so, when the number of people changed meanwhile', (
      tester,
    ) async {
      final env = await operating(tester);
      env.room.joinBeforeConfirm.add(['Late']);
      await pickPower(tester, 'Restart');
      expect(find.text('This will disconnect 2 other people.'), findsOneWidget);
      await tester.tap(restartButton);
      await later(tester, 500);
      // Nothing was sent: the number the person agreed to was not the number there is.
      expect(env.session.powered, isEmpty);
      expect(changed, findsOneWidget);
      expect(
        find.text('The number of people connected changed. Please confirm again'),
        findsOneWidget,
      );
      // The new number, under the line that says so.
      expect(find.text('This will disconnect 3 other people.'), findsOneWidget);
      expect(
        tester.getTopLeft(changed).dy,
        lessThan(tester.getTopLeft(find.text('This will disconnect 3 other people.')).dy),
      );
      await tester.tap(restartButton);
      await later(tester, 500);
      expect(env.room.calls, [
        'prepare restart',
        'confirm restart 2 reconnect=true',
        'prepare restart',
        'confirm restart 3 reconnect=true',
      ]);
      expect(env.session.powered, ['restart reconnect=true']);
      await leavePage(tester);
    });

    testWidgets('goes by the code the computer gives, not by the words of its diagnostic', (
      tester,
    ) async {
      final env = await operating(tester);
      env.room.failConfirm.add(const KdError(KdErrorCode.confirmationChanged));
      await pickPower(tester, 'Restart');
      await tester.tap(restartButton);
      await later(tester, 500);
      expect(env.session.powered, isEmpty);
      expect(changed, findsOneWidget);
      await tester.tap(restartButton);
      await later(tester, 500);
      expect(env.room.calls, [
        'prepare restart',
        'confirm restart 2 reconnect=true',
        'prepare restart',
        'confirm restart 2 reconnect=true',
      ]);
      expect(env.session.powered, ['restart reconnect=true']);
      await leavePage(tester);
    });

    testWidgets('an old diagnostic without the code is a plain failure: nothing is asked again', (
      tester,
    ) async {
      final env = await operating(tester);
      env.room.failConfirm.add(
        const KdError('unavailable', 'The number of affected controllers changed'),
      );
      await pickPower(tester, 'Restart');
      await tester.tap(restartButton);
      await later(tester, 500);
      expect(changed, findsNothing);
      expect(env.session.powered, isEmpty);
      expect(env.room.calls, ['prepare restart', 'confirm restart 2 reconnect=true']);
      expect(find.text('That did not work. Please try again.'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await leavePage(tester);
    });

    testWidgets('keeps the choice about reconnecting for the second question', (tester) async {
      final env = await operating(tester);
      env.room.joinBeforeConfirm.add(['Late']);
      await pickPower(tester, 'Restart');
      await tester.tap(find.text('Reconnect automatically after restart'));
      await later(tester);
      await tester.tap(restartButton);
      await later(tester, 500);
      expect(changed, findsOneWidget);
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
      await tester.tap(restartButton);
      await later(tester, 500);
      expect(env.room.calls.last, 'confirm restart 3 reconnect=false');
      expect(env.session.powered, ['restart reconnect=false']);
      await leavePage(tester);
    });

    testWidgets('ends when the person cancels the second question', (tester) async {
      final env = await operating(tester);
      env.room.joinBeforeConfirm.add(['Late']);
      await pickPower(tester, 'Restart');
      await tester.tap(restartButton);
      await later(tester, 500);
      expect(changed, findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await later(tester, 500);
      expect(env.session.powered, isEmpty);
      expect(changed, findsNothing);
      expect(find.text('Restart request sent'), findsNothing);
      await leavePage(tester);
    });

    testWidgets('asks as often as the number changes', (tester) async {
      final env = await operating(tester);
      env.room.joinBeforeConfirm
        ..add(['Late'])
        ..add(['Later']);
      await pickPower(tester, 'Restart');
      await tester.tap(restartButton);
      await later(tester, 500);
      expect(find.text('This will disconnect 3 other people.'), findsOneWidget);
      await tester.tap(restartButton);
      await later(tester, 500);
      expect(find.text('This will disconnect 4 other people.'), findsOneWidget);
      await tester.tap(restartButton);
      await later(tester, 500);
      expect(env.session.powered, ['restart reconnect=true']);
      await leavePage(tester);
    });

    testWidgets('says the second question in Chinese', (tester) async {
      final env = await operating(tester, settings: zh);
      env.room.joinBeforeConfirm.add(['Late']);
      await pickPower(tester, '重启', power: '电源');
      await tester.tap(find.widgetWithText(FilledButton, '重启'));
      await later(tester, 500);
      expect(find.text('连接的人数有变化，请再确认一次'), findsOneWidget);
      expect(find.text('会断开其他 3 人'), findsOneWidget);
      await leavePage(tester);
    });

    testWidgets('fits a small phone with large text', (tester) async {
      final env = await openGroup(
        tester,
        size: kSmallPhone,
        textScale: 1.6,
        prepare: (s, ids) => s.room.simulateHolder(s.meId),
      );
      env.room.joinBeforeConfirm.add(['Late']);
      await pickPower(tester, 'Restart');
      await tester.ensureVisible(restartButton);
      await later(tester);
      await tester.tap(restartButton);
      await later(tester, 500);
      expect(changed, findsOneWidget);
      expect(tester.takeException(), isNull);
      await leavePage(tester);
    });
  });

  group('what counts as the number of people having changed', () {
    test('is the code of the error and nothing else', () {
      expect(isPowerCountChanged(const KdError(KdErrorCode.confirmationChanged)), isTrue);
      expect(
        isPowerCountChanged(const KdError(KdErrorCode.confirmationChanged, 'any words at all')),
        isTrue,
      );
      // The words the diagnostic once had are no longer the way to tell.
      expect(
        isPowerCountChanged(
          const KdError('unavailable', 'The number of affected controllers changed'),
        ),
        isFalse,
      );
      expect(isPowerCountChanged(const KdError(KdErrorCode.controlRequired)), isFalse);
      expect(isPowerCountChanged(const KdError(KdErrorCode.permissionDenied)), isFalse);
      expect(isPowerCountChanged(StateError('confirmation_changed')), isFalse);
    });
  });

  group('restarting alone', () {
    testWidgets('keeps the old way: no question to the computer, and no second question', (
      tester,
    ) async {
      final env = await openGroup(tester, others: 0);
      await pickPower(tester, 'Restart');
      expect(others, findsNothing);
      expect(changed, findsNothing);
      await tester.tap(find.widgetWithText(FilledButton, 'Restart'));
      await later(tester, 500);
      expect(env.room.calls, isEmpty);
      expect(env.session.powered, isEmpty);
      await leavePage(tester);
    });
  });
}
