import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/collaboration/collaboration_live.dart';
import 'package:kubedesk_desktop/features/collaboration/collaboration_notices.dart';

import '_collab_harness.dart';

/// A group of [count] others in the session before the page opens.
(CollabSession, List<int>) _group(int count) {
  final s = CollabSession();
  final ids = [
    for (var i = 0; i < count; i++)
      s.mockCollaboration.simulateJoin(
        const ['Mia Chen', 'Ben Okafor', 'Ada Lin'][i],
        platform: CollaborationPlatform.windows,
      ),
  ];
  return (s, ids);
}

CollaborationPoint _at(double x, double y) => CollaborationPoint(displayId: 1, x: x, y: y);

Future<void> _wait(WidgetTester tester, Duration time) async {
  await tester.pump();
  await tester.pump(time);
}

void main() {
  group('people coming and going', () {
    testWidgets('are told with one short notice, which goes by itself after three seconds', (
      tester,
    ) async {
      final (s, _) = _group(1);
      await pumpCollabPage(tester, session: s);
      expect(find.byType(CollaborationToasts), findsOneWidget);
      s.mockCollaboration.simulateJoin('Ada Lin', platform: CollaborationPlatform.android);
      await _wait(tester, const Duration(milliseconds: 900));
      expect(find.text('Ada Lin joined'), findsOneWidget);
      await _wait(tester, const Duration(seconds: 2));
      expect(find.text('Ada Lin joined'), findsOneWidget);
      await _wait(tester, const Duration(milliseconds: 1500));
      expect(find.text('Ada Lin joined'), findsNothing);
    });

    testWidgets('who come together are told together', (tester) async {
      final (s, _) = _group(1);
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration
        ..simulateJoin('Ada Lin')
        ..simulateJoin('Noah Fischer');
      await _wait(tester, const Duration(milliseconds: 900));
      expect(find.text('Ada Lin and Noah Fischer joined'), findsOneWidget);
      expect(find.textContaining('joined'), findsOneWidget);
      await _wait(tester, const Duration(seconds: 5));
    });

    testWidgets('three at once: two names and a number', (tester) async {
      final (s, _) = _group(1);
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration
        ..simulateJoin('Ada Lin')
        ..simulateJoin('Noah Fischer')
        ..simulateJoin('Eva Kowalski');
      await _wait(tester, const Duration(milliseconds: 900));
      expect(find.text('Ada Lin, Noah Fischer and 1 other joined'), findsOneWidget);
      await _wait(tester, const Duration(seconds: 5));
    });

    testWidgets('read in Chinese', (tester) async {
      final (s, _) = _group(1);
      await pumpCollabPage(tester, session: s, locale: const Locale('zh'));
      s.mockCollaboration
        ..simulateJoin('Ada Lin')
        ..simulateJoin('Noah Fischer');
      await _wait(tester, const Duration(milliseconds: 900));
      expect(find.text('Ada Lin、Noah Fischer 加入了'), findsOneWidget);
      await _wait(tester, const Duration(seconds: 5));
    });

    testWidgets('who leave are told too, apart from those who came', (tester) async {
      final (s, ids) = _group(2);
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration
        ..simulateJoin('Ada Lin')
        ..simulateLeave(ids[0]);
      await _wait(tester, const Duration(milliseconds: 900));
      expect(find.text('Ada Lin joined'), findsOneWidget);
      expect(find.text('Mia Chen left'), findsOneWidget);
      await _wait(tester, const Duration(seconds: 5));
    });

    testWidgets('who came and went within the same moment are not told at all', (tester) async {
      final (s, _) = _group(1);
      await pumpCollabPage(tester, session: s);
      final ada = s.mockCollaboration.simulateJoin('Ada Lin');
      s.mockCollaboration.simulateLeave(ada);
      await _wait(tester, const Duration(milliseconds: 900));
      expect(find.textContaining('Ada Lin'), findsNothing);
      await _wait(tester, const Duration(seconds: 5));
    });

    testWidgets('are told as a third kind of thing: an agent counts', (tester) async {
      final (s, _) = _group(1);
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration.simulateJoin('Helper', kind: CollaborationParticipantKind.agent);
      await _wait(tester, const Duration(milliseconds: 900));
      expect(find.text('Helper joined'), findsOneWidget);
      await _wait(tester, const Duration(seconds: 5));
    });

    testWidgets('only the last few notices are up at once', (tester) async {
      final (s, ids) = _group(2);
      await pumpCollabPage(tester, session: s);
      for (final action in [
        CollaborationSharedAction.matchWindow,
        CollaborationSharedAction.virtualDisplay,
        CollaborationSharedAction.lockScreen,
        CollaborationSharedAction.restart,
      ]) {
        s.mockCollaboration.simulateSharedAction(ids[0], action);
        await settle(tester);
      }
      expect(find.byType(CollaborationToasts), findsOneWidget);
      expect(CollaborationLive.of(s)!.toasts, hasLength(3));
      await _wait(tester, const Duration(seconds: 5));
    });
  });

  group('what somebody did to the whole computer', () {
    testWidgets('is told with their name, for every action', (tester) async {
      final (s, ids) = _group(2);
      await pumpCollabPage(tester, session: s);
      final texts = {
        CollaborationSharedAction.matchWindow: 'Mia Chen changed window matching',
        CollaborationSharedAction.virtualDisplay: 'Mia Chen changed the virtual displays',
        CollaborationSharedAction.switchDirection: 'Mia Chen swapped the control direction',
        CollaborationSharedAction.lockScreen: 'Mia Chen locked the screen',
        CollaborationSharedAction.logout: 'Mia Chen signed the computer out',
        CollaborationSharedAction.restart: 'Mia Chen restarted the computer',
      };
      for (final MapEntry(:key, :value) in texts.entries) {
        s.mockCollaboration.simulateSharedAction(ids[0], key);
        await settle(tester);
        expect(find.text(value), findsOneWidget, reason: '$key');
        await _wait(tester, const Duration(seconds: 4));
      }
    });

    testWidgets('is not told to the one who did it', (tester) async {
      final (s, _) = _group(2);
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration.simulateSharedAction(s.selfId, CollaborationSharedAction.restart);
      await settle(tester);
      expect(CollaborationLive.of(s)!.toasts, isEmpty);
    });
  });

  group('a click that went nowhere', () {
    testWidgets('says who operates and what to do, once, however often it happens', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0]);
      await pumpCollabPage(tester, session: s);
      for (var i = 0; i < 12; i++) {
        s.mockCollaboration.simulateBlocked();
        await settle(tester);
      }
      expect(find.byType(ControlBlockedHint), findsOneWidget);
      expect(
        find.text('Mia Chen is operating · click after they pause to take over'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('collab-blocked-request')), findsNothing);
      await _wait(tester, const Duration(seconds: 10));
    });

    testWidgets('stays as long as it is repeated, and goes five seconds after the last', (
      tester,
    ) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0]);
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration.simulateBlocked();
      await settle(tester);
      final first = CollaborationLive.of(s)!.hint;
      await _wait(tester, const Duration(seconds: 4));
      s.mockCollaboration.simulateBlocked();
      await settle(tester);
      // The same notice, still up: not a new one.
      expect(identical(CollaborationLive.of(s)!.hint, first), isTrue);
      await _wait(tester, const Duration(seconds: 4));
      expect(find.byType(ControlBlockedHint), findsOneWidget);
      await _wait(tester, const Duration(milliseconds: 1500));
      await tester.pumpAndSettle();
      expect(find.byType(ControlBlockedHint), findsNothing);
    });

    testWidgets('says that control is locked, with a button to ask for it', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0], locked: true);
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration.simulateBlocked();
      await settle(tester);
      expect(find.text('Mia Chen locked control'), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('collab-blocked-request')));
      await settle(tester);
      expect(s.spy.log, ['request']);
      // Once asked, it says so instead of offering again.
      s.mockCollaboration.simulateBlocked();
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(find.byKey(const ValueKey('collab-blocked-request')), findsNothing);
      expect(find.text('Request sent'), findsOneWidget);
      await _wait(tester, const Duration(seconds: 10));
    });

    testWidgets('says that it is the person at the computer', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0]);
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration.simulateLocalActivity(duration: const Duration(seconds: 3));
      await settle(tester);
      s.mockCollaboration.simulateBlocked(by: 0);
      await settle(tester);
      expect(
        find.text('This computer is in use · click after they pause to take over'),
        findsOneWidget,
      );
      await _wait(tester, const Duration(seconds: 10));
    });

    testWidgets('reads in Chinese', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0]);
      await pumpCollabPage(tester, session: s, locale: const Locale('zh'));
      s.mockCollaboration.simulateBlocked();
      await settle(tester);
      expect(find.text('Mia Chen 正在操作，停手后点击即可接手'), findsOneWidget);
      await _wait(tester, const Duration(seconds: 10));
    });

    testWidgets('goes away when this viewer takes control, and is not made while it operates', (
      tester,
    ) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0]);
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration.simulateBlocked();
      await settle(tester);
      expect(find.byType(ControlBlockedHint), findsOneWidget);
      s.mockCollaboration.simulateHolder(s.selfId);
      await tester.pumpAndSettle();
      expect(find.byType(ControlBlockedHint), findsNothing);
      s.mockCollaboration.simulateBlocked();
      await settle(tester);
      expect(CollaborationLive.of(s)!.hint, isNull);
    });

    testWidgets('is not shown while one person is alone', (tester) async {
      final s = CollabSession();
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration.simulateBlocked(by: 0);
      s.mockCollaboration.simulateSignal(s.selfId, _at(0.5, 0.5));
      await settle(tester);
      expect(find.byType(ControlBlockedHint), findsNothing);
      await tester.pump(const Duration(seconds: 2));
    });
  });

  group('a request for control', () {
    testWidgets('comes as a card with the name, and Allow gives the control away', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(s.selfId, locked: true);
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration.simulateControlRequest(ids[1]);
      await settle(tester);
      expect(find.text('Ben Okafor requests control'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('collab-request-allow-${ids[1]}')));
      await tester.pumpAndSettle();
      expect(s.spy.log, ['answer ${ids[1]} true']);
      expect(s.mockCollaboration.state.holderId, ids[1]);
      expect(find.byType(ControlRequestCards), findsOneWidget);
      expect(find.text('Ben Okafor requests control'), findsNothing);
    });

    testWidgets('slides in and is all there afterwards: drawn, not only built', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(s.selfId, locked: true);
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration.simulateControlRequest(ids[1]);
      await settle(tester);
      final title = find.text('Ben Okafor requests control');
      double opacity() => tester
          .widget<Opacity>(find.ancestor(of: title, matching: find.byType(Opacity)).first)
          .opacity;
      // It starts clear and comes in within the time of a slide.
      expect(opacity(), lessThan(1));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 300));
      expect(opacity(), 1);
      expect(
        tester.getSize(find.byKey(ValueKey('collab-request-${ids[1]}'))).height,
        greaterThan(40),
      );
      await tester.pump(const Duration(seconds: 40));
    });

    testWidgets('and Decline keeps it', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(s.selfId, locked: true);
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration.simulateControlRequest(ids[0]);
      await settle(tester);
      await tester.tap(find.byKey(ValueKey('collab-request-decline-${ids[0]}')));
      await tester.pumpAndSettle();
      expect(s.spy.log, ['answer ${ids[0]} false']);
      expect(s.mockCollaboration.state.holderId, s.selfId);
      expect(s.mockCollaboration.state.requestingIds, isEmpty);
      expect(find.text('Mia Chen requests control'), findsNothing);
    });

    testWidgets('goes after thirty seconds, but the request stays in the roster', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(s.selfId, locked: true);
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration.simulateControlRequest(ids[0]);
      await settle(tester);
      expect(find.text('Mia Chen requests control'), findsOneWidget);
      await tester.pump(const Duration(seconds: 29));
      expect(find.text('Mia Chen requests control'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(find.text('Mia Chen requests control'), findsNothing);
      expect(s.mockCollaboration.state.requestingIds, [ids[0]]);
      // It can still be answered from the roster.
      await tester.tap(find.byKey(const ValueKey('collab-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(ValueKey('collab-allow-${ids[0]}')), findsOneWidget);
    });

    testWidgets('has a card for each person who asks, and they go when control changes hands', (
      tester,
    ) async {
      final (s, ids) = _group(3);
      s.mockCollaboration.simulateHolder(s.selfId, locked: true);
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration
        ..simulateControlRequest(ids[0])
        ..simulateControlRequest(ids[1]);
      await settle(tester);
      expect(find.byKey(ValueKey('collab-request-${ids[0]}')), findsOneWidget);
      expect(find.byKey(ValueKey('collab-request-${ids[1]}')), findsOneWidget);
      s.mockCollaboration.simulateHolder(ids[2]);
      await tester.pumpAndSettle();
      expect(find.byType(ControlRequestCards), findsOneWidget);
      expect(find.textContaining('requests control'), findsNothing);
      await tester.pump(const Duration(seconds: 40));
    });

    testWidgets('goes from the holder\'s side when the one who asked takes it back', (
      tester,
    ) async {
      final (s, ids) = _group(3);
      s.mockCollaboration.simulateHolder(s.selfId, locked: true);
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration
        ..simulateControlRequest(ids[0])
        ..simulateControlRequest(ids[1]);
      await settle(tester);
      expect(find.byKey(ValueKey('collab-request-${ids[0]}')), findsOneWidget);
      expect(find.byKey(ValueKey('collab-request-${ids[1]}')), findsOneWidget);

      // Mia changes her mind: her card goes, Ben's stays, and nothing was answered.
      s.mockCollaboration.simulateCancelControlRequest(ids[0]);
      await _wait(tester, const Duration(milliseconds: 400));
      expect(find.byKey(ValueKey('collab-request-${ids[0]}')), findsNothing);
      expect(find.text('Mia Chen requests control'), findsNothing);
      expect(find.byKey(ValueKey('collab-request-${ids[1]}')), findsOneWidget);
      expect(s.mockCollaboration.state.requestingIds, [ids[1]]);
      expect(s.spy.log, isEmpty);
      expect(s.mockCollaboration.state.holderId, s.selfId);

      // The last one goes too; the cards are gone and the roster says nobody waits.
      s.mockCollaboration.simulateCancelControlRequest(ids[1]);
      await _wait(tester, const Duration(milliseconds: 400));
      expect(find.textContaining('requests control'), findsNothing);
      expect(s.mockCollaboration.state.requestingIds, isEmpty);

      // The same person can ask again, and the card comes back.
      s.mockCollaboration.simulateControlRequest(ids[0]);
      await settle(tester);
      expect(find.byKey(ValueKey('collab-request-${ids[0]}')), findsOneWidget);
      await tester.pump(const Duration(seconds: 40));
    });

    testWidgets('is not a card for somebody who cannot answer it', (tester) async {
      final (s, ids) = _group(3);
      s.mockCollaboration.simulateHolder(ids[0], locked: true);
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration.simulateControlRequest(ids[1]);
      await settle(tester);
      expect(find.textContaining('requests control'), findsNothing);
    });

    testWidgets('reads in Chinese', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(s.selfId, locked: true);
      await pumpCollabPage(tester, session: s, locale: const Locale('zh'));
      s.mockCollaboration.simulateControlRequest(ids[0]);
      await settle(tester);
      expect(find.text('Mia Chen 请求控制'), findsOneWidget);
      expect(find.text('同意'), findsOneWidget);
      expect(find.text('拒绝'), findsOneWidget);
      await tester.pump(const Duration(seconds: 40));
    });
  });
}
