import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/collaboration/collaboration_panel.dart';
import 'package:kubedesk_desktop/features/collaboration/participant_avatar.dart';

import '_collab_harness.dart';

const _button = ValueKey('collab-button');

/// A session with [count] others in it before the page opens, so that nobody
/// is announced as having joined. Returns their IDs.
(CollabSession, List<int>) _group(int count) {
  final s = CollabSession();
  final ids = [
    for (var i = 0; i < count; i++)
      s.mockCollaboration.simulateJoin(
        const [
          'Mia Chen',
          'Ben Okafor',
          'Ada Lin',
          'Noah Fischer',
          'Eva Kowalski',
          'Ravi Patel',
          'Tom Ruiz',
        ][i],
        platform: CollaborationPlatform.windows,
      ),
  ];
  return (s, ids);
}

Future<void> _openPanel(WidgetTester tester) async {
  await tester.tap(find.byKey(_button));
  await tester.pumpAndSettle();
}

String _status(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('collab-status'))).data!;

void main() {
  group('with one person', () {
    testWidgets('nothing of collaboration is on the screen', (tester) async {
      final s = await pumpCollabPage(tester);
      expect(find.byKey(_button), findsNothing);
      expect(find.byType(ParticipantStack), findsNothing);
      expect(find.byType(ParticipantAvatar), findsNothing);
      expect(find.byKey(const ValueKey('collab-status')), findsNothing);
      // The person at the computer is not somebody who makes it several.
      s.mockCollaboration.simulateHolder(s.selfId);
      await settle(tester);
      expect(find.byKey(_button), findsNothing);
    });

    testWidgets('and still nothing after the others have left again', (tester) async {
      final s = await pumpCollabPage(tester);
      final mia = s.mockCollaboration.simulateJoin('Mia Chen');
      await settle(tester);
      expect(find.byKey(_button), findsOneWidget);
      s.mockCollaboration.simulateLeave(mia);
      await settle(tester);
      expect(find.byKey(_button), findsNothing);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('a session of a computer without the feature has nothing either', (tester) async {
      final s = CollabSession();
      s.mockCollaboration.simulateJoin('Mia Chen');
      s.mockCollaboration.simulateSupport(false);
      await pumpCollabPage(tester, session: s);
      expect(find.byKey(_button), findsNothing);
    });
  });

  group('the avatars in the toolbar', () {
    testWidgets('appear with the second person, this viewer first, and the button is named', (
      tester,
    ) async {
      final (s, ids) = _group(1);
      await pumpCollabPage(tester, session: s);
      expect(find.byKey(_button), findsOneWidget);
      expect(find.byType(ParticipantAvatar), findsNWidgets(2));
      final me = tester.getTopLeft(find.byKey(ValueKey('participant-avatar-${s.selfId}')));
      final mia = tester.getTopLeft(find.byKey(ValueKey('participant-avatar-${ids[0]}')));
      expect(me.dx, lessThan(mia.dx));
      final node = tester.getSemantics(find.byKey(_button));
      expect(
        node.label,
        'Participants: Collaboration · 2 people. You are the first avatar',
      );
      expect(node.flagsCollection.isButton, isTrue);
    });

    testWidgets('show at most five of eight, and the rest as a number', (tester) async {
      final (s, ids) = _group(7);
      // The last to come is the one who operates.
      s.mockCollaboration.simulateHolder(ids.last);
      await pumpCollabPage(tester, session: s);
      expect(find.byType(ParticipantAvatar), findsNWidgets(5));
      expect(find.text('+3'), findsOneWidget);
      // Whoever operates is among them, with the ring.
      final avatar = tester.widget<ParticipantAvatar>(
        find.byKey(ValueKey('participant-avatar-${ids.last}')),
      );
      expect(avatar.operating, isTrue);
      // And this viewer is the first.
      expect(
        tester.getTopLeft(find.byKey(ValueKey('participant-avatar-${s.selfId}'))).dx,
        lessThan(tester.getTopLeft(find.byKey(ValueKey('participant-avatar-${ids.last}'))).dx),
      );
    });

    testWidgets('mark the one who operates with a ring, and nobody while nobody does', (
      tester,
    ) async {
      final (s, ids) = _group(2);
      await pumpCollabPage(tester, session: s);
      bool ringed(int id) => tester
          .widget<ParticipantAvatar>(find.byKey(ValueKey('participant-avatar-$id')))
          .operating;
      expect([s.selfId, ...ids].where(ringed), isEmpty);
      s.mockCollaboration.simulateHolder(ids[1]);
      await settle(tester);
      expect([s.selfId, ...ids].where(ringed), [ids[1]]);
    });
  });

  group('the label next to them', () {
    testWidgets('says who operates, in their colour', (tester) async {
      final (s, ids) = _group(2);
      await pumpCollabPage(tester, session: s);
      expect(find.byKey(const ValueKey('collab-status')), findsNothing);
      s.mockCollaboration.simulateHolder(ids[0]);
      await tester.pumpAndSettle();
      expect(_status(tester), 'Mia Chen is operating');
    });

    testWidgets('says that control is locked, with a lock', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0], locked: true);
      await pumpCollabPage(tester, session: s);
      await tester.pumpAndSettle();
      expect(_status(tester), 'Mia Chen locked control');
      expect(
        find.descendant(of: find.byKey(_button), matching: find.byIcon(Icons.lock_rounded)),
        findsOneWidget,
      );
    });

    testWidgets('says that the person at the computer is using it', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0]);
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration.simulateLocalActivity(duration: const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(_status(tester), 'This computer is in use');
      await tester.pump(const Duration(seconds: 11));
      await tester.pumpAndSettle();
      expect(_status(tester), 'Mia Chen is operating');
    });

    testWidgets('is quiet while this viewer operates: no label, a lock only when it is locked', (
      tester,
    ) async {
      final (s, _) = _group(2);
      s.mockCollaboration.simulateHolder(s.selfId);
      await pumpCollabPage(tester, session: s);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('collab-status')), findsNothing);
      expect(
        find.descendant(of: find.byKey(_button), matching: find.byIcon(Icons.lock_rounded)),
        findsNothing,
      );
      s.mockCollaboration.simulateHolder(s.selfId, locked: true);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('collab-status')), findsNothing);
      expect(
        find.descendant(of: find.byKey(_button), matching: find.byIcon(Icons.lock_rounded)),
        findsOneWidget,
      );
    });

    testWidgets('reads in Chinese', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0]);
      await pumpCollabPage(tester, session: s, locale: const Locale('zh'));
      await tester.pumpAndSettle();
      expect(_status(tester), 'Mia Chen 正在操作');
    });
  });

  group('the roster', () {
    testWidgets('has the title, a row for everybody, "you" on this viewer and the platforms', (
      tester,
    ) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0]);
      await pumpCollabPage(tester, session: s);
      await _openPanel(tester);
      expect(find.text('Collaboration'), findsOneWidget);
      expect(find.text('3 people'), findsOneWidget);
      expect(find.byKey(ValueKey('collab-row-${s.selfId}')), findsOneWidget);
      expect(find.byKey(ValueKey('collab-row-${ids[0]}')), findsOneWidget);
      expect(find.byKey(ValueKey('collab-row-${ids[1]}')), findsOneWidget);
      expect(find.byKey(const ValueKey('collab-you-tag')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(ValueKey('collab-row-${s.selfId}')),
          matching: find.byKey(const ValueKey('collab-you-tag')),
        ),
        findsOneWidget,
      );
      // Order: this viewer, the one who operates, the rest.
      double top(int id) => tester.getTopLeft(find.byKey(ValueKey('collab-row-$id'))).dy;
      expect(top(s.selfId), lessThan(top(ids[0])));
      expect(top(ids[0]), lessThan(top(ids[1])));
      expect(find.text('Operating'), findsOneWidget);
      expect(find.text('Viewing'), findsNWidgets(2));
      expect(find.byIcon(Icons.window_rounded), findsNWidgets(2));
      expect(find.byIcon(Icons.laptop_mac_rounded), findsOneWidget);
    });

    testWidgets('lists the person at the computer only while they operate', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0]);
      await pumpCollabPage(tester, session: s);
      await _openPanel(tester);
      expect(find.byKey(const ValueKey('collab-row-0')), findsNothing);
      s.mockCollaboration.simulateLocalActivity(duration: const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('collab-row-0')), findsOneWidget);
      expect(find.text('This computer · operating'), findsOneWidget);
      // The title counts the people connected, not the one at the computer.
      expect(find.text('Collaboration'), findsOneWidget);
      expect(find.text('3 people'), findsOneWidget);
      await tester.pump(const Duration(seconds: 11));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('collab-row-0')), findsNothing);
    });

    testWidgets('shows an agent as one', (tester) async {
      final (s, _) = _group(1);
      s.mockCollaboration.simulateJoin('Helper', kind: CollaborationParticipantKind.agent);
      await pumpCollabPage(tester, session: s);
      await _openPanel(tester);
      expect(find.text('Agent'), findsOneWidget);
      expect(find.byIcon(Icons.smart_toy_outlined), findsOneWidget);
    });

    testWidgets('opens from the keyboard and its buttons can be reached', (tester) async {
      final (s, _) = _group(1);
      s.mockCollaboration.simulateHolder(s.selfId);
      await pumpCollabPage(tester, session: s);
      bool onButton() {
        var found = false;
        FocusManager.instance.primaryFocus?.context?.visitAncestorElements((a) {
          if (a.widget.key == _button) found = true;
          return !found;
        });
        return found;
      }

      // Focus travels through the toolbar until it rests on the button.
      final toolbar = FocusScope.of(tester.element(find.byKey(_button)));
      for (var i = 0; i < 40 && !onButton(); i++) {
        toolbar.nextFocus();
        await tester.pump();
      }
      expect(onButton(), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('collab-title')), findsOneWidget);
      // The keyboard is on the first button of the panel, and Enter presses it.
      final lock = find.byKey(const ValueKey('collab-lock'));
      expect(lock, findsOneWidget);
      final focused = FocusManager.instance.primaryFocus!.context!;
      expect(find.descendant(of: lock, matching: find.byWidget(focused.widget)), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(s.spy.log, contains('lock true'));
    });
  });

  group('what the panel offers', () {
    testWidgets('while this viewer operates: lock and give back, each calling its action', (
      tester,
    ) async {
      final (s, _) = _group(2);
      s.mockCollaboration.simulateHolder(s.selfId);
      await pumpCollabPage(tester, session: s);
      await _openPanel(tester);
      expect(find.text('You are operating. Others can take over once you pause.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('collab-lock')));
      await tester.pumpAndSettle();
      expect(s.spy.log, ['lock true']);
      expect(s.mockCollaboration.state.mode, CollaborationMode.locked);
      // Now it offers to unlock.
      expect(find.byKey(const ValueKey('collab-lock')), findsNothing);
      expect(find.text('Your control is locked. Others can only ask you for it.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('collab-unlock')));
      await tester.pumpAndSettle();
      expect(s.spy.log, ['lock true', 'lock false']);
      expect(s.mockCollaboration.state.mode, CollaborationMode.automatic);
      await tester.tap(find.byKey(const ValueKey('collab-give-back')));
      await tester.pumpAndSettle();
      expect(s.spy.log.last, 'giveBack');
      expect(s.mockCollaboration.state.holderId, isNull);
    });

    testWidgets('while somebody operates without a lock: one sentence, no button', (
      tester,
    ) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0]);
      await pumpCollabPage(tester, session: s);
      await _openPanel(tester);
      expect(find.text('Once they pause, click the picture to take over.'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
      expect(find.byType(OutlinedButton), findsNothing);
    });

    testWidgets('says it in Chinese', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0]);
      await pumpCollabPage(tester, session: s, locale: const Locale('zh'));
      await _openPanel(tester);
      expect(find.text('对方停手后，点击画面即可接手。'), findsOneWidget);
      expect(find.text('协作'), findsOneWidget);
      expect(find.text('3 人'), findsOneWidget);
    });

    testWidgets('while control is locked: ask for it, then wait, with a way to stop waiting', (
      tester,
    ) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0], locked: true);
      await pumpCollabPage(tester, session: s);
      await _openPanel(tester);
      expect(
        find.text('Mia Chen locked control. They have to agree before you can operate.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('collab-request')));
      await tester.pumpAndSettle();
      expect(s.spy.log, ['request']);
      expect(find.text('Waiting for Mia Chen to agree…'), findsOneWidget);
      expect(find.byKey(const ValueKey('collab-request')), findsNothing);
      // The roster shows who is asking.
      expect(find.text('Asking for control'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('collab-cancel-request')));
      await tester.pumpAndSettle();
      // It asks the computer to take the request back, and stops waiting.
      expect(s.spy.log.last, 'cancel');
      expect(find.text('Waiting for Mia Chen to agree…'), findsNothing);
      expect(find.byKey(const ValueKey('collab-request')), findsOneWidget);
    });

    testWidgets('after a refusal it offers to ask again', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0], locked: true);
      await pumpCollabPage(tester, session: s);
      await _openPanel(tester);
      await tester.tap(find.byKey(const ValueKey('collab-request')));
      await tester.pumpAndSettle();
      s.mockCollaboration.simulateRejection(ids[0]);
      await settle(tester);
      expect(find.byKey(const ValueKey('collab-request')), findsOneWidget);
      expect(find.text('Mia Chen declined your request'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('while the person at the computer operates: an explanation, no button', (
      tester,
    ) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0]);
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration.simulateLocalActivity(duration: const Duration(seconds: 10));
      await tester.pumpAndSettle();
      await _openPanel(tester);
      expect(
        find.text(
          'The person at this computer is using it. Remote control is paused and resumes once they stop.',
        ),
        findsOneWidget,
      );
      expect(find.byType(FilledButton), findsNothing);
      expect(find.byType(OutlinedButton), findsNothing);
      await tester.pump(const Duration(seconds: 11));
    });

    testWidgets('while nobody operates: take control', (tester) async {
      final (s, _) = _group(2);
      await pumpCollabPage(tester, session: s);
      await _openPanel(tester);
      expect(find.text('Nobody is operating right now.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('collab-take')));
      await tester.pumpAndSettle();
      expect(s.spy.log, ['request']);
      expect(s.mockCollaboration.state.holderId, s.selfId);
    });

    testWidgets('for a viewer who may not operate: it says so and offers nothing', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateInputPermission(false);
      s.mockCollaboration.simulateHolder(ids[0], locked: true);
      await pumpCollabPage(tester, session: s);
      await _openPanel(tester);
      expect(find.text('You can watch and point, but not operate.'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
    });

    testWidgets('lets the holder answer the requests in the roster', (tester) async {
      final (s, ids) = _group(3);
      s.mockCollaboration.simulateHolder(s.selfId, locked: true);
      s.mockCollaboration.simulateControlRequest(ids[1]);
      s.mockCollaboration.simulateControlRequest(ids[2]);
      await pumpCollabPage(tester, session: s);
      await _openPanel(tester);
      expect(find.byKey(ValueKey('collab-allow-${ids[1]}')), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('collab-decline-${ids[1]}')));
      await tester.pumpAndSettle();
      expect(s.spy.log, ['answer ${ids[1]} false']);
      expect(find.byKey(ValueKey('collab-allow-${ids[1]}')), findsNothing);
      await tester.tap(find.byKey(ValueKey('collab-allow-${ids[2]}')));
      await tester.pumpAndSettle();
      expect(s.spy.log.last, 'answer ${ids[2]} true');
      expect(s.mockCollaboration.state.holderId, ids[2]);
      expect(find.byType(CollaborationPanel), findsOneWidget);
      await tester.pump(const Duration(seconds: 40));
    });
  });
}
