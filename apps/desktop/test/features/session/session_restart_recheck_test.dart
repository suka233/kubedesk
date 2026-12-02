import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';

import '../collaboration/_collab_harness.dart';
import '_harness.dart';

const _changed = 'The number of people connected changed. Please confirm again';

/// A session that remembers the power calls of the ordinary way.
class _PowerSession extends CollabSession {
  _PowerSession({super.room});

  final List<(RemotePowerAction, bool)> powerCalls = [];

  @override
  Future<void> power(RemotePowerAction action, {bool reconnect = false}) {
    powerCalls.add((action, reconnect));
    return super.power(action, reconnect: reconnect);
  }
}

/// A computer that refuses the confirmed action with [error].
class _Refusing extends _PowerSession {
  _Refusing(KdError error) : super(room: _RefusingRoom(error));

  /// What was asked of the computer, in order.
  List<String> get asked => spy.log;
}

class _RefusingRoom extends SpyCollaboration {
  _RefusingRoom(this.error)
    : super(viewerName: 'Sam Rivera', platform: CollaborationPlatform.macos);

  final KdError error;

  @override
  Future<void> confirmPowerAction(
    CollaborationPowerConfirmation confirmation, {
    bool reconnect = false,
  }) async {
    log.add('confirm ${confirmation.action.name} ${confirmation.otherParticipants} refused');
    throw error;
  }
}

/// The session with [others] other people in it, the viewer operating.
_PowerSession _group(int others, {_PowerSession? session}) {
  final s = session ?? _PowerSession();
  for (var i = 0; i < others; i++) {
    s.mockCollaboration.simulateJoin('Person ${i + 1}');
  }
  if (others > 0) s.mockCollaboration.simulateHolder(s.selfId);
  return s;
}

Future<void> _pump(
  WidgetTester tester,
  CollabSession s, {
  Locale locale = const Locale('en'),
}) async {
  addTearDown(s.close);
  await pumpSession(
    tester,
    SessionPage(session: s),
    controls: FakeWindowControls(),
    size: const Size(1100, 720),
    locale: locale,
  );
  SessionViewState.of(s).toolbarPinned = true;
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _choose(WidgetTester tester, String power, String action) async {
  await tester.tap(
    find.descendant(
      of: find.byType(SessionToolbar),
      matching: find.byIcon(Icons.more_horiz_rounded),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text(power));
  await tester.pumpAndSettle();
  await tester.tap(find.text(action));
  await tester.pumpAndSettle();
}

Finder _inDialog(String text) =>
    find.descendant(of: find.byType(Dialog), matching: find.text(text));

Future<void> _confirm(WidgetTester tester, String label) async {
  await tester.tap(_inDialog(label));
  await tester.pumpAndSettle();
}

bool _reconnectTicked(WidgetTester tester) => tester.widget<Checkbox>(find.byType(Checkbox)).value!;

void main() {
  group('a restart that reconnects, with several people', () {
    testWidgets('is confirmed with the number of people, reconnecting', (tester) async {
      final s = _group(2);
      await _pump(tester, s);
      await _choose(tester, 'Remote power', 'Restart');
      expect(find.text('This disconnects 2 other people.'), findsOneWidget);
      expect(_reconnectTicked(tester), isTrue);
      await _confirm(tester, 'Restart');
      expect(s.spy.log, ['prepare restart', 'confirm restart 2 reconnect']);
      // The other way, which does not know of the people, is not used.
      expect(s.powerCalls, isEmpty);
      expect(SessionViewState.of(s).restartRequested, isTrue);
      expect(find.text(_changed), findsNothing);
    });

    testWidgets('without the reconnect box it is the same, without reconnecting', (tester) async {
      final s = _group(2);
      await _pump(tester, s);
      await _choose(tester, 'Remote power', 'Restart');
      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      await _confirm(tester, 'Restart');
      expect(s.spy.log, ['prepare restart', 'confirm restart 2']);
      expect(s.powerCalls, isEmpty);
      expect(SessionViewState.of(s).restartRequested, isFalse);
    });

    testWidgets('signing out reconnects to nothing', (tester) async {
      final s = _group(1);
      await _pump(tester, s);
      await _choose(tester, 'Remote power', 'Sign out');
      expect(find.byType(Checkbox), findsNothing);
      await _confirm(tester, 'Sign out');
      expect(s.spy.log, ['prepare logout', 'confirm logout 1']);
    });

    testWidgets('are asked again when somebody came meanwhile, with the new number', (
      tester,
    ) async {
      final s = _group(2);
      await _pump(tester, s);
      await _choose(tester, 'Remote power', 'Restart');
      expect(find.text('This disconnects 2 other people.'), findsOneWidget);
      expect(find.text(_changed), findsNothing);

      // Somebody comes while the dialog is up.
      s.mockCollaboration.simulateJoin('Late Comer');
      await tester.pump();
      await _confirm(tester, 'Restart');

      // The computer said no; it was asked again, and the dialog is back.
      expect(s.spy.log, ['prepare restart', 'confirm restart 2 reconnect', 'prepare restart']);
      expect(find.text(_changed), findsOneWidget);
      expect(find.text('This disconnects 3 other people.'), findsOneWidget);
      expect(find.text('This disconnects 2 other people.'), findsNothing);
      // It is no wait for a restart that was not sent.
      expect(SessionViewState.of(s).restartRequested, isFalse);
      // The note comes above the number.
      expect(
        tester.getRect(find.text(_changed)).bottom,
        lessThan(tester.getRect(find.text('This disconnects 3 other people.')).top),
      );

      await _confirm(tester, 'Restart');
      expect(s.spy.log, [
        'prepare restart',
        'confirm restart 2 reconnect',
        'prepare restart',
        'confirm restart 3 reconnect',
      ]);
      expect(SessionViewState.of(s).restartRequested, isTrue);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('That did not work. Try again.'), findsNothing);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('are asked again when somebody left, too', (tester) async {
      final s = _group(2);
      await _pump(tester, s);
      await _choose(tester, 'Remote power', 'Restart');
      s.mockCollaboration.simulateLeave(s.mockCollaboration.state.participants.last.id);
      await tester.pump();
      await _confirm(tester, 'Restart');
      expect(find.text(_changed), findsOneWidget);
      expect(find.text('This disconnects 1 other person.'), findsOneWidget);
      await _confirm(tester, 'Restart');
      expect(s.spy.log.last, 'confirm restart 1 reconnect');
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('keep the choice of the box through the second asking', (tester) async {
      final s = _group(2);
      await _pump(tester, s);
      await _choose(tester, 'Remote power', 'Restart');
      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      s.mockCollaboration.simulateJoin('Late Comer');
      await tester.pump();
      await _confirm(tester, 'Restart');
      expect(find.text(_changed), findsOneWidget);
      expect(_reconnectTicked(tester), isFalse);
      await _confirm(tester, 'Restart');
      expect(s.spy.log.last, 'confirm restart 3');
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('can be given up on at the second asking', (tester) async {
      final s = _group(2);
      await _pump(tester, s);
      await _choose(tester, 'Remote power', 'Restart');
      s.mockCollaboration.simulateJoin('Late Comer');
      await tester.pump();
      await _confirm(tester, 'Restart');
      expect(find.text(_changed), findsOneWidget);
      await _confirm(tester, 'Cancel');
      expect(find.byType(Dialog), findsNothing);
      expect(s.spy.log, ['prepare restart', 'confirm restart 2 reconnect', 'prepare restart']);
      expect(SessionViewState.of(s).restartRequested, isFalse);
      expect(find.text('That did not work. Try again.'), findsNothing);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('are asked once more as often as the people change', (tester) async {
      final s = _group(2);
      await _pump(tester, s);
      await _choose(tester, 'Remote power', 'Restart');
      s.mockCollaboration.simulateJoin('Late Comer');
      await tester.pump();
      await _confirm(tester, 'Restart');
      s.mockCollaboration.simulateJoin('Later Still');
      await tester.pump();
      await _confirm(tester, 'Restart');
      expect(find.text(_changed), findsOneWidget);
      expect(find.text('This disconnects 4 other people.'), findsOneWidget);
      await _confirm(tester, 'Restart');
      expect(s.spy.log.last, 'confirm restart 4 reconnect');
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('say it in Chinese', (tester) async {
      final s = _group(2);
      await _pump(tester, s, locale: const Locale('zh'));
      await _choose(tester, '远程电源', '重启');
      s.mockCollaboration.simulateJoin('Late Comer');
      await tester.pump();
      await _confirm(tester, '重启');
      expect(find.text('连接的人数有变化，请再确认一次'), findsOneWidget);
      expect(find.text('这会断开其他 3 人的连接。'), findsOneWidget);
      await _confirm(tester, '取消');
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('another refusal is a toast, not another asking', (tester) async {
      final s = _Refusing(const KdError(KdErrorCode.permissionDenied));
      _group(2, session: s);
      await _pump(tester, s);
      await _choose(tester, 'Remote power', 'Restart');
      await _confirm(tester, 'Restart');
      expect(find.text(_changed), findsNothing);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('The other side did not allow this.'), findsOneWidget);
      expect(s.asked, ['prepare restart', 'confirm restart 2 refused']);
      expect(SessionViewState.of(s).restartRequested, isFalse);
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('the words of an older computer are not taken for the people changing', (
      tester,
    ) async {
      final s = _Refusing(
        const KdError('unavailable', 'The number of affected controllers changed'),
      );
      _group(2, session: s);
      await _pump(tester, s);
      await _choose(tester, 'Remote power', 'Restart');
      await _confirm(tester, 'Restart');
      // Only the error code of the people changing asks again.
      expect(find.text(_changed), findsNothing);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('That did not work. Try again.'), findsOneWidget);
      expect(s.asked.where((e) => e.startsWith('prepare')), hasLength(1));
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('an unavailable that is not about the people is a toast too', (tester) async {
      final s = _Refusing(const KdError('unavailable', 'No such desktop'));
      _group(2, session: s);
      await _pump(tester, s);
      await _choose(tester, 'Remote power', 'Restart');
      await _confirm(tester, 'Restart');
      expect(find.text(_changed), findsNothing);
      expect(find.text('That did not work. Try again.'), findsOneWidget);
      expect(s.asked.where((e) => e.startsWith('prepare')), hasLength(1));
      await tester.pump(const Duration(seconds: 6));
    });
  });

  group('with one person', () {
    testWidgets('a restart that reconnects is what it was: nothing is asked first', (
      tester,
    ) async {
      final s = _group(0);
      // The wait for the restart goes on, so that what the view says can be seen.
      final gate = Completer<void>();
      s.mockRestartGate = gate.future;
      await _pump(tester, s);
      await _choose(tester, 'Remote power', 'Restart');
      expect(find.text(_changed), findsNothing);
      expect(find.textContaining('This disconnects'), findsNothing);
      // The wait behind the restart never settles, so the frames are by hand.
      await tester.tap(_inDialog('Restart'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(s.spy.log, isEmpty);
      expect(s.powerCalls, [(RemotePowerAction.restart, true)]);
      expect(SessionViewState.of(s).restartRequested, isTrue);
      gate.complete();
      await tester.pump(const Duration(seconds: 6));
    });

    testWidgets('one who is alone again after the others left asks nothing either', (
      tester,
    ) async {
      final s = _group(1);
      await _pump(tester, s);
      s.mockCollaboration.simulateLeave(s.mockCollaboration.state.participants.last.id);
      await tester.pump(const Duration(seconds: 5));
      await _choose(tester, 'Remote power', 'Restart');
      await _confirm(tester, 'Restart');
      expect(s.spy.log, isEmpty);
      expect(s.powerCalls, [(RemotePowerAction.restart, true)]);
      await tester.pump(const Duration(seconds: 6));
    });
  });
}
