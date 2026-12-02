import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/collab/collab_sheet.dart';
import 'package:kubedesk_mobile/features/host/host_controllers_card.dart';
import 'package:kubedesk_mobile/features/session/remote_surface.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../../support/collab_room.dart';
import '../../support/harness.dart';

Duration ms(int v) => Duration(milliseconds: v);

/// An animation starts its clock at the second frame after a change.
Future<void> later(WidgetTester tester, [int millis = 300]) async {
  await tester.pump();
  await tester.pump(ms(16));
  await tester.pump(ms(millis));
}

Future<CollabTestSession> openSession(
  WidgetTester tester, {
  int others = 2,
  bool canInput = true,
  TouchMode mode = TouchMode.touchpad,
  Size size = kPhone,
  double textScale = 1,
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
  void Function(CollabTestSession s, Map<String, int> ids)? prepare,
}) async {
  skipSessionCoach();
  final prefs = MobilePrefs();
  await prefs.setTouchMode(mode);
  final session = CollabTestSession(canInput: canInput);
  final ids = fillRoom(session, others: others);
  prepare?.call(session, ids);
  await pumpMobileApp(
    tester,
    SessionPage(session: session),
    prefs: prefs,
    size: size,
    textScale: textScale,
    settings: settings,
  );
  return session;
}

int idOf(CollabTestSession s, String name) =>
    s.room.state.participants.firstWhere((p) => p.displayName == name).id;

Finder get pill => find.byKey(const ValueKey('collab-pill'));

Future<void> leave(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 10));
}

void main() {
  group('one controller', () {
    testWidgets('shows nothing of collaboration', (tester) async {
      await openSession(tester, others: 0);
      expect(pill, findsNothing);
      expect(find.byKey(const ValueKey('collab-toast-blocked')), findsNothing);
      await leave(tester);
    });

    testWidgets('does not touch the cursor or the power entry', (tester) async {
      final s = await openSession(tester, others: 0);
      final surface = tester.widget<RemoteSurface>(find.byType(RemoteSurface));
      expect(surface.engine.independentPointer, isFalse);
      s.room.simulateBlocked(); // nobody holds control: nothing to tell
      await later(tester);
      expect(find.byKey(const ValueKey('collab-toast-blocked')), findsNothing);
      await leave(tester);
    });
  });

  group('the bar', () {
    testWidgets('says who operates when it is somebody else', (tester) async {
      await openSession(tester, prepare: (s, ids) => s.room.simulateHolder(ids['Mira']));
      expect(pill, findsOneWidget);
      expect(find.text('Mira is operating'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('says who locked control', (tester) async {
      await openSession(
        tester,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira'], locked: true),
      );
      expect(find.text('Mira locked control'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('says when the user at the computer is operating', (tester) async {
      final s = await openSession(tester);
      s.room.simulateLocalActivity(duration: const Duration(seconds: 30));
      await later(tester);
      expect(find.text('Someone at the computer is using it'), findsOneWidget);
      await leave(tester);
      s.room.dispose();
    });

    testWidgets('is quiet while this phone operates, and tells nothing when nobody does', (
      tester,
    ) async {
      final s = await openSession(tester);
      expect(find.textContaining('operating'), findsNothing);
      s.room.simulateHolder(s.meId);
      await later(tester);
      expect(find.textContaining('operating'), findsNothing);
      expect(find.textContaining('locked'), findsNothing);
      expect(pill, findsOneWidget);
      await leave(tester);
    });

    testWidgets('follows the people who come and go', (tester) async {
      final s = await openSession(tester, others: 1);
      expect(pill, findsOneWidget);
      s.room.simulateLeave(idOf(s, 'Mira'));
      await later(tester);
      expect(pill, findsNothing);
      await leave(tester);
    });

    testWidgets('is at least as high as a finger', (tester) async {
      await openSession(tester, size: kSmallPhone);
      expect(tester.getSize(pill).height, greaterThanOrEqualTo(44));
      await leave(tester);
    });

    testWidgets('says all this in Chinese', (tester) async {
      await openSession(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
      );
      expect(find.text('Mira 正在操作'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('survives large text on a small phone, bar and list', (tester) async {
      await openSession(
        tester,
        others: 5,
        size: kSmallPhone,
        textScale: 1.6,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira'], locked: true),
      );
      expect(pill, findsOneWidget);
      await tester.tap(pill);
      await later(tester, 500);
      expect(find.byKey(const ValueKey('collab-request')), findsOneWidget);
      await leave(tester);
    });

    testWidgets('shows five avatars and the rest as a number', (tester) async {
      await openSession(tester, others: 7);
      expect(find.text('+3'), findsOneWidget);
      await leave(tester);
    });
  });

  group('the list', () {
    Future<CollabTestSession> openList(
      WidgetTester tester, {
      void Function(CollabTestSession s, Map<String, int> ids)? prepare,
      bool canInput = true,
      int others = 2,
    }) async {
      final s = await openSession(tester, prepare: prepare, canInput: canInput, others: others);
      await tester.tap(pill);
      await later(tester, 500);
      return s;
    }

    testWidgets('is opened by the bar and titled with the number of people', (tester) async {
      await openList(tester);
      // The title is the name, a drawn dot and the count, each on its own.
      expect(find.text('Collaboration'), findsOneWidget);
      expect(find.text('3 people'), findsOneWidget);
      expect(find.bySemanticsLabel('Collaboration · 3 people'), findsOneWidget);
      expect(find.text('Sam'), findsOneWidget);
      expect(find.text('You'), findsWidgets);
      expect(find.text('Mira'), findsOneWidget);
      expect(find.text('macOS'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('gives each person the role they have', (tester) async {
      final s = await openList(
        tester,
        prepare: (s, ids) {
          s.room.simulateHolder(ids['Mira'], locked: true);
        },
      );
      expect(find.byKey(ValueKey('collab-role-${idOf(s, 'Mira')}')), findsOneWidget);
      expect(find.text('Control locked'), findsOneWidget);
      expect(find.text('Viewing'), findsNWidgets(2));
      await leave(tester);
    });

    testWidgets('lists a person who cannot input as view only', (tester) async {
      final s = await openSession(tester, others: 1);
      s.room.simulateJoin('Eve', canInput: false);
      await later(tester);
      await tester.tap(pill);
      await later(tester, 500);
      expect(find.text('View only'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('while this phone operates: lock, unlock and give back', (tester) async {
      final s = await openList(tester, prepare: (s, ids) => s.room.simulateHolder(s.meId));
      expect(
        find.text('You are operating. Others can point, but cannot click until you hand over.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('collab-lock')));
      await later(tester);
      expect(s.room.state.mode, CollaborationMode.locked);
      expect(find.text('Unlock my control'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('collab-lock')));
      await later(tester);
      expect(s.room.state.mode, CollaborationMode.automatic);
      await tester.tap(find.byKey(const ValueKey('collab-give-back')));
      await later(tester);
      expect(s.room.state.holderId, isNull);
      // Nobody holds it now: the sheet offers to take it.
      expect(find.byKey(const ValueKey('collab-take')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('collab-take')));
      await later(tester);
      expect(s.room.state.holderId, s.meId);
      await leave(tester);
    });

    testWidgets('while somebody else operates without a lock: how to take over', (tester) async {
      await openList(tester, prepare: (s, ids) => s.room.simulateHolder(ids['Mira']));
      expect(find.text('Once they stop, tap the screen to take over.'), findsOneWidget);
      expect(find.byKey(const ValueKey('collab-request')), findsNothing);
      await leave(tester);
    });

    testWidgets('while somebody locked control: ask, then wait', (tester) async {
      final s = await openList(
        tester,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira'], locked: true),
      );
      expect(find.text('Mira locked control. Ask to take it over.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('collab-request')));
      await tester.pump();
      await tester.pump(ms(50));
      expect(s.room.state.requestingIds, [s.meId]);
      expect(find.byKey(const ValueKey('collab-waiting')), findsOneWidget);
      expect(find.text('Waiting for Mira to approve…'), findsOneWidget);
      expect(find.byKey(const ValueKey('collab-request')), findsNothing);
      await leave(tester);
    });

    testWidgets('while the user at the computer operates: remote input waits', (tester) async {
      final s = await openSession(tester);
      s.room.simulateLocalActivity(duration: const Duration(seconds: 30));
      await later(tester);
      await tester.tap(pill);
      await later(tester, 500);
      expect(
        find.text('Someone at the computer is using it. Your input resumes once they stop.'),
        findsOneWidget,
      );
      expect(find.text('At the computer'), findsWidgets);
      await leave(tester);
      s.room.dispose();
    });

    testWidgets('while nobody operates', (tester) async {
      await openList(tester);
      expect(find.text('Nobody is operating. Tap the screen to start.'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('for a viewer who cannot input: no buttons', (tester) async {
      await openList(
        tester,
        canInput: false,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
      );
      expect(find.text('You can only view this computer.'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
      await leave(tester);
    });

    testWidgets('lets this phone answer a request from the list', (tester) async {
      final s = await openList(
        tester,
        prepare: (s, ids) {
          s.room.simulateHolder(s.meId, locked: true);
          s.room.simulateControlRequest(ids['Jun']!);
        },
      );
      final jun = idOf(s, 'Jun');
      expect(find.byKey(ValueKey('collab-allow-$jun')), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('collab-decline-$jun')));
      await later(tester);
      expect(s.room.state.requestingIds, isEmpty);
      expect(s.room.state.holderId, s.meId);
      await leave(tester);
    });

    testWidgets('takes the answer buttons away when the person who asked withdraws', (
      tester,
    ) async {
      final s = await openList(
        tester,
        prepare: (s, ids) {
          s.room.simulateHolder(s.meId, locked: true);
          s.room
            ..simulateControlRequest(ids['Jun']!)
            ..simulateControlRequest(ids['Mira']!);
        },
      );
      final jun = idOf(s, 'Jun');
      final mira = idOf(s, 'Mira');
      expect(find.byKey(ValueKey('collab-allow-$jun')), findsOneWidget);
      expect(find.byKey(ValueKey('collab-allow-$mira')), findsOneWidget);
      s.room.simulateCancelControlRequest(jun);
      await later(tester);
      expect(find.byKey(ValueKey('collab-allow-$jun')), findsNothing);
      expect(find.byKey(ValueKey('collab-decline-$jun')), findsNothing);
      expect(find.byKey(ValueKey('collab-allow-$mira')), findsOneWidget);
      expect(s.room.state.requestingIds, [mira]);
      expect(s.room.state.holderId, s.meId);
      await leave(tester);
    });

    testWidgets('its buttons are at least 44 points high', (tester) async {
      await openList(tester, prepare: (s, ids) => s.room.simulateHolder(s.meId));
      for (final key in ['collab-lock', 'collab-give-back']) {
        expect(tester.getSize(find.byKey(ValueKey(key))).height, greaterThanOrEqualTo(44));
      }
      await leave(tester);
    });

    testWidgets('fits a small phone in landscape: the list scrolls, the buttons stay', (
      tester,
    ) async {
      await openSession(
        tester,
        others: 6,
        size: const Size(640, 320),
        prepare: (s, ids) => s.room.simulateHolder(s.meId),
      );
      await tester.tap(pill);
      await later(tester, 500);
      expect(tester.takeException(), isNull);
      final footer = tester.getRect(find.byKey(const ValueKey('collab-lock')));
      expect(footer.bottom, lessThanOrEqualTo(320));
      expect(footer.top, greaterThan(0));
      await leave(tester);
    });

    testWidgets('keeps up when somebody leaves while it is open', (tester) async {
      final s = await openList(tester);
      s.room.simulateLeave(idOf(s, 'Jun'));
      await later(tester);
      expect(find.text('2 people'), findsOneWidget);
      s.room.simulateLeave(idOf(s, 'Mira'));
      await later(tester);
      expect(find.byType(CollabSheetBody), findsOneWidget);
      expect(tester.takeException(), isNull);
      await leave(tester);
    });
  });

  group('notes on the picture', () {
    testWidgets('a click held back says who operates, once', (tester) async {
      final s = await openSession(
        tester,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
      );
      for (var i = 0; i < 4; i++) {
        s.room.simulateBlocked();
        await tester.pump(ms(200));
      }
      await later(tester);
      expect(find.text('Mira is operating · tap again once they stop'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('a locked block has a button that asks for control', (tester) async {
      final s = await openSession(
        tester,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira'], locked: true),
      );
      s.room.simulateBlocked();
      await later(tester);
      expect(find.text('Mira locked control'), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('collab-toast-request')));
      await later(tester);
      expect(s.room.state.requestingIds, [s.meId]);
      // While it waits the note says so and offers nothing more.
      expect(find.text('Waiting for Mira to approve…'), findsWidgets);
      expect(find.byKey(const ValueKey('collab-toast-request')), findsNothing);
      await leave(tester);
    });

    testWidgets('a request for control from another person: allow', (tester) async {
      final s = await openSession(
        tester,
        prepare: (s, ids) => s.room.simulateHolder(s.meId, locked: true),
      );
      final jun = idOf(s, 'Jun');
      s.room.simulateControlRequest(jun);
      await later(tester);
      expect(find.text('Jun wants control'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('collab-card-allow')));
      await later(tester);
      expect(s.room.state.holderId, jun);
      expect(find.text('Jun wants control'), findsNothing);
      await leave(tester);
    });

    testWidgets('a request for control from another person: decline, and it goes away alone', (
      tester,
    ) async {
      final s = await openSession(
        tester,
        prepare: (s, ids) => s.room.simulateHolder(s.meId, locked: true),
      );
      s.room.simulateControlRequest(idOf(s, 'Jun'));
      await later(tester);
      await tester.tap(find.byKey(const ValueKey('collab-card-decline')));
      await later(tester);
      expect(s.room.state.requestingIds, isEmpty);
      expect(s.room.state.holderId, s.meId);
      s.room.simulateControlRequest(idOf(s, 'Mira'));
      await later(tester);
      expect(find.text('Mira wants control'), findsOneWidget);
      await tester.pump(const Duration(seconds: 31));
      expect(find.text('Mira wants control'), findsNothing);
      await leave(tester);
    });

    testWidgets('a request for control that the person withdraws takes its card away', (
      tester,
    ) async {
      final s = await openSession(
        tester,
        prepare: (s, ids) => s.room.simulateHolder(s.meId, locked: true),
      );
      final jun = idOf(s, 'Jun');
      s.room.simulateControlRequest(jun);
      await later(tester);
      s.room.simulateControlRequest(idOf(s, 'Mira'));
      await later(tester);
      expect(find.text('Jun wants control'), findsOneWidget);
      expect(find.text('Mira wants control'), findsOneWidget);
      // Jun changes their mind: only their card goes, and nothing was answered.
      s.room.simulateCancelControlRequest(jun);
      await later(tester);
      expect(find.text('Jun wants control'), findsNothing);
      expect(find.text('Mira wants control'), findsOneWidget);
      expect(s.room.state.holderId, s.meId);
      // The last card goes the same way, and the cards are not left behind for the timer.
      s.room.simulateCancelControlRequest(idOf(s, 'Mira'));
      await later(tester);
      expect(find.byKey(const ValueKey('collab-card-allow')), findsNothing);
      await tester.pump(const Duration(seconds: 31));
      expect(tester.takeException(), isNull);
      await leave(tester);
    });

    testWidgets('people coming together make one note, and it goes after a few seconds', (
      tester,
    ) async {
      final s = await openSession(tester, others: 1);
      s.room
        ..simulateJoin('Ana')
        ..simulateJoin('Kit');
      await later(tester, 700);
      expect(find.text('Ana and Kit joined'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await later(tester);
      expect(find.text('Ana and Kit joined'), findsNothing);
      await leave(tester);
    });

    testWidgets('what somebody else did to the computer is told', (tester) async {
      final s = await openSession(tester);
      s.room.simulateSharedAction(idOf(s, 'Jun'), CollaborationSharedAction.restart);
      await later(tester);
      expect(find.text('Jun restarted the computer'), findsOneWidget);
      await leave(tester);
    });
  });

  group('touch', () {
    testWidgets('the cursor is the phone\'s own pointer while somebody else holds the mouse', (
      tester,
    ) async {
      final s = await openSession(tester, prepare: (s, ids) => s.room.simulateHolder(ids['Mira']));
      final engine = tester.widget<RemoteSurface>(find.byType(RemoteSurface)).engine;
      expect(engine.independentPointer, isTrue);
      engine.resetCursor(const Offset(400, 300));
      // The computer's own pointer moves (its holder uses it): this phone's pointer stays.
      s.sendMouseMove(1500, 900);
      await tester.pump(ms(50));
      expect(engine.cursor, const Offset(400, 300));
      // A finger moves the phone's pointer.
      final g = await tester.startGesture(const Offset(195, 600));
      await g.moveBy(const Offset(0, 40));
      await g.up();
      await tester.pump();
      expect(engine.cursor.dy, greaterThan(300));
      await leave(tester);
    });

    testWidgets('the cursor is the computer\'s again once this phone holds the mouse', (
      tester,
    ) async {
      final s = await openSession(tester, prepare: (s, ids) => s.room.simulateHolder(ids['Mira']));
      final engine = tester.widget<RemoteSurface>(find.byType(RemoteSurface)).engine;
      expect(engine.independentPointer, isTrue);
      s.room.simulateHolder(s.meId);
      await later(tester);
      expect(engine.independentPointer, isFalse);
      s.room.simulateHolder(idOf(s, 'Jun'));
      await later(tester);
      expect(engine.independentPointer, isTrue);
      await leave(tester);
    });

    testWidgets('a tap is still a click: the other computer decides what it does', (tester) async {
      final s = await openSession(tester, prepare: (s, ids) => s.room.simulateHolder(ids['Mira']));
      final g = await tester.startGesture(const Offset(195, 422));
      await tester.pump(ms(60));
      await g.up();
      await tester.pump();
      expect(s.debugInputLog.where((l) => l.startsWith('button')), [
        'button left down',
        'button left up',
      ]);
      await leave(tester);
    });

    testWidgets('in the direct mode the touched place is the pointer', (tester) async {
      final s = await openSession(
        tester,
        mode: TouchMode.direct,
        prepare: (s, ids) => s.room.simulateHolder(ids['Mira']),
      );
      final engine = tester.widget<RemoteSurface>(find.byType(RemoteSurface)).engine;
      final g = await tester.startGesture(const Offset(100, 400));
      await tester.pump(ms(60));
      await g.up();
      await tester.pump();
      // The click went to the place that was touched, whatever the phone's pointer was before.
      expect(s.debugMousePosition.dx, lessThan(960));
      expect(engine.cursor, s.debugMousePosition);
      await leave(tester);
    });

    testWidgets('while input cannot be sent the cursor is not made independent', (tester) async {
      final s = await openSession(tester, prepare: (s, ids) => s.room.simulateHolder(ids['Mira']));
      final engine = tester.widget<RemoteSurface>(find.byType(RemoteSurface)).engine;
      expect(engine.independentPointer, isTrue);
      // View only: nothing is sent, so there is no pointer of this phone to show; the cursor
      // follows the computer's own, as it always did.
      await s.setViewOnly(true);
      await later(tester);
      expect(engine.independentPointer, isFalse);
      await s.setViewOnly(false);
      await later(tester);
      expect(engine.independentPointer, isTrue);
      await leave(tester);
    });
  });

  group('what changes the computer for everybody', () {
    Future<void> openOptions(WidgetTester tester) async {
      await tester.tap(find.byTooltip('More'));
      await later(tester, 400);
      final power = find.text('Power');
      await tester.dragUntilVisible(power, find.byType(ListView).first, const Offset(0, -120));
      await later(tester, 300);
    }

    testWidgets('are the operator\'s: the power row is dimmed and says why', (tester) async {
      await openSession(tester, prepare: (s, ids) => s.room.simulateHolder(ids['Mira']));
      await openOptions(tester);
      expect(
        find.text('While several people are connected, the person operating uses this.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Power'), warnIfMissed: false);
      await later(tester);
      expect(find.text('Lock screen'), findsNothing);
      await leave(tester);
    });

    testWidgets('are free while this phone operates, and a restart says how many it drops', (
      tester,
    ) async {
      final s = await openSession(tester, prepare: (s, ids) => s.room.simulateHolder(s.meId));
      await openOptions(tester);
      expect(
        find.text('While several people are connected, the person operating uses this.'),
        findsNothing,
      );
      await tester.tap(find.text('Power'));
      await later(tester, 400);
      await tester.tap(find.text('Restart'));
      await later(tester, 400);
      expect(find.byKey(const ValueKey('collab-power-others')), findsOneWidget);
      expect(find.text('This will disconnect 2 other people.'), findsOneWidget);
      await leave(tester);
      s.room.dispose();
    });

    testWidgets('a single controller sees the old question without a count', (tester) async {
      await openSession(tester, others: 0);
      await openOptions(tester);
      await tester.tap(find.text('Power'));
      await later(tester, 400);
      await tester.tap(find.text('Restart'));
      await later(tester, 400);
      expect(find.byKey(const ValueKey('collab-power-others')), findsNothing);
      await leave(tester);
    });
  });

  group('the phone as the controlled computer', () {
    Future<MockKubeDeskClient> openHost(WidgetTester tester) async {
      late MockKubeDeskClient client;
      client = await pumpMobileApp(tester, const _HostCard());
      return client;
    }

    testWidgets('lists nothing for a single controller', (tester) async {
      final client = await openHost(tester);
      client.mockHostCollaboration.room.simulateJoin('Mira');
      await later(tester);
      expect(find.byKey(const ValueKey('host-controllers-0')), findsNothing);
    });

    testWidgets('lists who controls, with hand over, take back and unlock', (tester) async {
      final client = await openHost(tester);
      final room = client.mockHostCollaboration.room;
      final mira = room.simulateJoin('Mira', platform: CollaborationPlatform.macos);
      final jun = room.simulateJoin('Jun', platform: CollaborationPlatform.windows);
      room.simulateHolder(mira, locked: true);
      await later(tester);
      expect(find.text('People connected'), findsOneWidget);
      expect(find.text('Mira locked control'), findsOneWidget);
      // Control is handed over, and the lock that was there goes with it.
      await tester.tap(find.byKey(ValueKey('host-transfer-$jun')));
      await later(tester);
      expect(room.state.holderId, jun);
      expect(room.state.mode, CollaborationMode.automatic);
      room.simulateHolder(jun, locked: true);
      await later(tester);
      await tester.tap(find.byKey(ValueKey('host-unlock-$jun')));
      await later(tester);
      expect(room.state.mode, CollaborationMode.automatic);
      expect(room.state.holderId, jun);
      await tester.tap(find.byKey(ValueKey('host-reclaim-$jun')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(room.state.holderId, isNull);
      await later(tester);
      expect(find.text('Nobody is operating'), findsOneWidget);
      // Nobody is the holder, so each one can be handed the control.
      expect(find.byKey(ValueKey('host-transfer-$mira')), findsOneWidget);
    });

    testWidgets('does not offer to hand control to somebody who can only view', (tester) async {
      final client = await openHost(tester);
      final room = client.mockHostCollaboration.room;
      room.simulateJoin('Mira');
      final eve = room.simulateJoin('Eve', canInput: false);
      await later(tester);
      expect(find.byKey(ValueKey('host-transfer-$eve')), findsNothing);
    });
  });
}

class _HostCard extends StatelessWidget {
  const _HostCard();

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: SingleChildScrollView(child: HostControllersCard()));
}
