import 'dart:async';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/collab/collab_palette.dart';
import 'package:kubedesk_mobile/features/collab/collab_scene.dart';
import 'package:kubedesk_mobile/features/collab/session_collab.dart';

import '../../support/collab_room.dart';

Duration ms(int v) => Duration(milliseconds: v);

/// A room whose cursor samples come when the test says, apart from the roster, and which does
/// not repeat the old operator's cursor when control changes hands, as a real computer does not.
class _ScriptedCursorRoom extends MockSessionCollaboration {
  _ScriptedCursorRoom() : super(viewerName: 'Sam', platform: CollaborationPlatform.android);

  final _samples = StreamController<CollaborationPoint?>.broadcast();
  CollaborationPoint? _latest;

  @override
  CollaborationPoint? get holderPosition => _latest;

  @override
  Stream<CollaborationPoint?> get holderPositions => _samples.stream;

  void sample(CollaborationPoint? point) {
    _latest = point;
    _samples.add(point);
  }
}

/// A collaboration over a session of the test room.
({SessionCollab collab, CollabTestSession session, HandClock clock}) start({
  int others = 1,
  bool canInput = true,
}) {
  final clock = HandClock();
  final session = CollabTestSession(canInput: canInput);
  fillRoom(session, others: others);
  final collab = SessionCollab(session.collaboration!, clock: clock.read);
  _open.add(() {
    collab.dispose();
    session.room.dispose();
  });
  return (collab: collab, session: session, clock: clock);
}

final List<VoidCallback> _open = [];

/// Ends what [start] began. The timers of a widget test must be gone before its body returns.
void closeAll() {
  for (final close in _open) {
    close();
  }
  _open.clear();
}

/// A widget test (it steps the time of the timers) that cleans up after itself.
void testCollab(String name, Future<void> Function(WidgetTester tester) body) =>
    testWidgets(name, (tester) async {
      try {
        await body(tester);
      } finally {
        closeAll();
      }
    });

int idOf(CollabTestSession s, String name) =>
    s.room.state.participants.firstWhere((p) => p.displayName == name).id;

void main() {
  tearDown(closeAll);

  group('who is there', () {
    test('a single controller has no collaboration to show', () {
      final clock = HandClock();
      final session = CollabTestSession();
      final collab = SessionCollab(session.collaboration!, clock: clock.read);
      addTearDown(collab.dispose);
      expect(collab.peerCount, 1);
      expect(collab.multi, isFalse);
      expect(collab.roster, isEmpty);
      expect(collab.restrictsShared, isFalse);
      expect(collab.pointsOnly, isFalse);
    });

    test('the user at the computer does not make it several', () {
      final r = start(others: 0);
      expect(r.session.room.state.participants.length, 2); // this phone and the local user
      expect(r.collab.multi, isFalse);
    });

    test('a second controller makes it several; agents count too', () {
      final r = start();
      expect(r.collab.multi, isTrue);
      final agentOnly = CollabTestSession();
      agentOnly.room.simulateJoin('Bot', kind: CollaborationParticipantKind.agent);
      final collab = SessionCollab(agentOnly.collaboration!, clock: r.clock.read);
      addTearDown(collab.dispose);
      expect(collab.multi, isTrue);
    });

    test('an unsupported peer shows nothing', () {
      final r = start();
      r.session.room.simulateSupport(false);
      return Future<void>.delayed(Duration.zero, () {
        expect(r.collab.multi, isFalse);
        expect(r.collab.roster, isEmpty);
      });
    });

    test('the roster puts this phone first, then who operates, then the rest by arrival', () async {
      final r = start(others: 3);
      final jun = idOf(r.session, 'Jun');
      r.session.room.simulateHolder(jun);
      await Future<void>.delayed(Duration.zero);
      expect(
        [for (final p in r.collab.roster) p.displayName],
        ['Sam', 'Jun', 'Mira', 'Dev laptop'],
      );
    });

    test('the user at the computer is listed only while they operate', () async {
      final r = start();
      await Future<void>.delayed(Duration.zero);
      expect(r.collab.roster.any((p) => p.kind == CollaborationParticipantKind.local), isFalse);
      r.session.room.simulateLocalActivity(duration: const Duration(seconds: 30));
      await Future<void>.delayed(Duration.zero);
      expect(r.collab.roster.last.kind, CollaborationParticipantKind.local);
      expect(r.collab.control, CollabControl.local);
    });
  });

  group('control', () {
    test('each state of the mouse', () async {
      final r = start(others: 2);
      final room = r.session.room;
      final mira = idOf(r.session, 'Mira');
      await Future<void>.delayed(Duration.zero);
      expect(r.collab.control, CollabControl.idle);
      room.simulateHolder(r.session.meId);
      await Future<void>.delayed(Duration.zero);
      expect(r.collab.control, CollabControl.mine);
      expect(r.collab.mineLocked, isFalse);
      expect(r.collab.pointsOnly, isFalse);
      room.simulateHolder(r.session.meId, locked: true);
      await Future<void>.delayed(Duration.zero);
      expect(r.collab.mineLocked, isTrue);
      room.simulateHolder(mira);
      await Future<void>.delayed(Duration.zero);
      expect(r.collab.control, CollabControl.theirs);
      expect(r.collab.pointsOnly, isTrue);
      expect(r.collab.restrictsShared, isTrue);
      room.simulateHolder(mira, locked: true);
      await Future<void>.delayed(Duration.zero);
      expect(r.collab.control, CollabControl.theirsLocked);
    });

    test('the commands reach the other side', () async {
      final r = start(others: 2);
      final room = r.session.room;
      final mira = idOf(r.session, 'Mira');
      room.simulateHolder(mira, locked: true);
      await r.collab.requestControl();
      await Future<void>.delayed(Duration.zero);
      expect(room.state.requestingIds, [r.session.meId]);
      expect(r.collab.iAmRequesting, isTrue);
      room.simulateHolder(r.session.meId);
      await Future<void>.delayed(Duration.zero);
      await r.collab.setLocked(true);
      expect(room.state.mode, CollaborationMode.locked);
      await r.collab.setLocked(false);
      expect(room.state.mode, CollaborationMode.automatic);
      room.simulateControlRequest(mira);
      await Future<void>.delayed(Duration.zero);
      await r.collab.answer(mira, accept: true);
      expect(room.state.holderId, mira);
      room.simulateHolder(r.session.meId);
      await Future<void>.delayed(Duration.zero);
      await r.collab.giveBack();
      expect(room.state.holderId, isNull);
    });

    test('a command that fails leaves a note and the buttons usable again', () async {
      final r = start();
      // Giving back control that this phone does not hold is refused.
      await r.collab.giveBack();
      await Future<void>.delayed(Duration.zero);
      expect(r.collab.toasts.map((t) => t.kind), [CollabToastKind.failed]);
      expect(r.collab.busy, isFalse);
    });
  });

  group('requests for control', () {
    testCollab('are listed while this phone holds control and go after thirty seconds', (
      tester,
    ) async {
      final r = start(others: 2);
      final room = r.session.room;
      final jun = idOf(r.session, 'Jun');
      room.simulateHolder(r.session.meId, locked: true);
      room.simulateControlRequest(jun);
      await tester.pump(ms(1));
      expect(r.collab.requests.map((p) => p.displayName), ['Jun']);
      await tester.pump(const Duration(seconds: 29));
      expect(r.collab.requests, hasLength(1));
      await tester.pump(const Duration(seconds: 2));
      expect(r.collab.requests, isEmpty);
      // Still pending on the other side, still not shown again.
      expect(room.state.requestingIds, [jun]);
    });

    testCollab('go when the person who asked withdraws, with the thirty seconds they had', (
      tester,
    ) async {
      final r = start(others: 2);
      final room = r.session.room;
      final jun = idOf(r.session, 'Jun');
      room.simulateHolder(r.session.meId, locked: true);
      room.simulateControlRequest(jun);
      await tester.pump(ms(1));
      expect(r.collab.requests.map((p) => p.displayName), ['Jun']);
      await tester.pump(const Duration(seconds: 25));
      room.simulateCancelControlRequest(jun);
      await tester.pump(ms(1));
      expect(r.collab.requests, isEmpty);
      expect(room.state.requestingIds, isEmpty);
      // Asking again is a new request: it is shown in full, and not ended by the old timer.
      room.simulateControlRequest(jun);
      await tester.pump(ms(1));
      await tester.pump(const Duration(seconds: 10));
      expect(r.collab.requests.map((p) => p.displayName), ['Jun']);
      await tester.pump(const Duration(seconds: 21));
      expect(r.collab.requests, isEmpty);
    });

    testCollab('are not shown to somebody who does not hold control', (tester) async {
      final r = start(others: 2);
      final room = r.session.room;
      room.simulateHolder(idOf(r.session, 'Mira'));
      room.simulateControlRequest(idOf(r.session, 'Jun'));
      await tester.pump(ms(1));
      expect(r.collab.requests, isEmpty);
    });
  });

  group('the cursor of the operator', () {
    CollaborationPoint at(int display, double x, double y) =>
        CollaborationPoint(displayId: display, x: x, y: y);

    test('is the one the computer last reported when the session starts', () {
      final session = CollabTestSession();
      final ids = fillRoom(session);
      session.room
        ..simulateHolder(ids['Mira'])
        ..simulateHolderPosition(at(2, 0.3, 0.4));
      final collab = SessionCollab(session.collaboration!, clock: HandClock().read);
      addTearDown(collab.dispose);
      expect(collab.target.value!.displayId, 2);
      expect(collab.target.value!.x, 0.3);
      expect(collab.state.followTargetDisplayId, 2);
    });

    test('moves with each sample, and the roster is not told of it', () async {
      final r = start(others: 2);
      final room = r.session.room;
      room.simulateHolder(idOf(r.session, 'Mira'));
      room.simulateHolderPosition(at(1, 0.1, 0.5));
      await Future<void>.delayed(Duration.zero);
      var told = 0;
      var moved = 0;
      r.collab.addListener(() => told++);
      r.collab.target.addListener(() => moved++);
      for (final x in [0.2, 0.3, 0.4, 0.5]) {
        room.simulateHolderPosition(at(1, x, 0.5));
        await Future<void>.delayed(Duration.zero);
        expect(r.collab.target.value!.x, x);
      }
      expect(moved, 4);
      expect(told, 0);
      expect(r.collab.state.followTargetDisplayId, 1);
    });

    test('going to another display is told once, by the snapshot', () async {
      final r = start(others: 2);
      final room = r.session.room;
      room.simulateHolder(idOf(r.session, 'Mira'));
      room.simulateHolderPosition(at(1, 0.1, 0.5));
      await Future<void>.delayed(Duration.zero);
      var told = 0;
      r.collab.addListener(() => told++);
      room.simulateHolderPosition(at(2, 0.1, 0.5));
      await Future<void>.delayed(Duration.zero);
      expect(told, 1);
      expect(r.collab.state.followTargetDisplayId, 2);
      expect(r.collab.target.value!.displayId, 2);
      room.simulateHolderPosition(at(2, 0.9, 0.5));
      await Future<void>.delayed(Duration.zero);
      expect(told, 1);
    });

    test(
      'is gone when nobody operates, when the operator leaves, and without collaboration',
      () async {
        final r = start(others: 2);
        final room = r.session.room;
        final mira = idOf(r.session, 'Mira');
        room.simulateHolder(mira);
        room.simulateHolderPosition(at(1, 0.4, 0.4));
        await Future<void>.delayed(Duration.zero);
        expect(r.collab.target.value, isNotNull);
        // Control is given back: there is nobody whose cursor it could be.
        room.simulateHolder(null);
        await Future<void>.delayed(Duration.zero);
        expect(r.collab.target.value, isNull);
        // Somebody operates again, and then leaves.
        room.simulateHolder(mira);
        await Future<void>.delayed(Duration.zero);
        expect(r.collab.target.value, isNotNull);
        room.simulateLeave(mira);
        await Future<void>.delayed(Duration.zero);
        expect(r.collab.target.value, isNull);
        // The computer stops offering collaboration to this phone.
        room.simulateHolder(idOf(r.session, 'Jun'));
        await Future<void>.delayed(Duration.zero);
        expect(r.collab.target.value, isNotNull);
        room.simulateSupport(false);
        await Future<void>.delayed(Duration.zero);
        expect(r.collab.target.value, isNull);
      },
    );

    test('is the last operator\'s: it goes when somebody else takes over', () async {
      final room = _ScriptedCursorRoom();
      final session = CollabTestSession(room: room);
      addTearDown(session.close);
      final ids = fillRoom(session);
      final collab = SessionCollab.of(session, clock: HandClock().read)!;
      addTearDown(collab.dispose);
      room
        ..simulateHolder(ids['Mira'])
        ..sample(at(1, 0.2, 0.2));
      await Future<void>.delayed(Duration.zero);
      expect(collab.target.value!.x, 0.2);

      // Jun takes the mouse: Mira's cursor is nobody's now, on whatever display it was.
      room.simulateHolder(ids['Jun']);
      await Future<void>.delayed(Duration.zero);
      expect(collab.target.value, isNull);

      // His own samples are taken from there on.
      room.sample(at(1, 0.7, 0.7));
      await Future<void>.delayed(Duration.zero);
      expect(collab.target.value!.x, 0.7);
    });

    test('goes when this phone may no longer view, and is not kept while it may not', () async {
      final room = _ScriptedCursorRoom();
      final session = CollabTestSession(room: room);
      addTearDown(session.close);
      final ids = fillRoom(session);
      final collab = SessionCollab.of(session, clock: HandClock().read)!;
      addTearDown(collab.dispose);
      room
        ..simulateHolder(ids['Mira'])
        ..sample(at(1, 0.2, 0.2));
      await Future<void>.delayed(Duration.zero);
      expect(collab.target.value, isNotNull);

      session.simulatePermissions(session.grantedPermissions.difference({SessionPermission.view}));
      await Future<void>.delayed(Duration.zero);
      expect(collab.target.value, isNull);

      // A sample that is still on its way is not kept.
      room.sample(at(1, 0.4, 0.4));
      await Future<void>.delayed(Duration.zero);
      expect(collab.target.value, isNull);

      // With the right back, the cursor is where the computer last had it.
      session.simulatePermissions({...session.grantedPermissions, SessionPermission.view});
      await Future<void>.delayed(Duration.zero);
      expect(collab.target.value!.x, 0.4);
    });

    test('starts without a cursor when this phone may not view when the session begins', () {
      final room = _ScriptedCursorRoom();
      final session = CollabTestSession(room: room);
      addTearDown(session.close);
      final ids = fillRoom(session);
      room
        ..simulateHolder(ids['Mira'])
        ..sample(at(1, 0.2, 0.2));
      session.simulatePermissions(session.grantedPermissions.difference({SessionPermission.view}));
      final collab = SessionCollab.of(session, clock: HandClock().read)!;
      addTearDown(collab.dispose);
      expect(collab.target.value, isNull);
    });

    test('is not listened to any more once the object is gone', () async {
      final session = CollabTestSession();
      final ids = fillRoom(session);
      session.room.simulateHolder(ids['Mira']);
      final collab = SessionCollab(session.collaboration!, clock: HandClock().read);
      collab.dispose();
      // A sample that reached a closed notifier would be an error of the test run.
      session.room.simulateHolderPosition(at(1, 0.5, 0.5));
      session.room.simulateHolderPosition(null);
      await Future<void>.delayed(Duration.zero);
    });
  });

  group('the microphone of this phone', () {
    test('a change of whom the mute belongs to is told, though the microphone stays off', () async {
      final r = start();
      final room = r.session.room;
      final me = r.session.meId;
      room
        ..simulateVoiceJoin(idOf(r.session, 'Mira'))
        ..simulateVoiceJoin(me)
        ..simulateVoiceMute(me, true, byHost: true);
      await Future<void>.delayed(Duration.zero);
      expect(r.collab.self!.voiceMuted, isTrue);
      expect(r.collab.self!.voiceMutedByHost, isTrue);
      var told = 0;
      r.collab.addListener(() => told++);
      // The microphone is off before and after; only the one who muted it changed.
      room.simulateVoiceMute(me, true);
      await Future<void>.delayed(Duration.zero);
      expect(told, 1);
      expect(r.collab.self!.voiceMuted, isTrue);
      expect(r.collab.self!.voiceMutedByHost, isFalse);
    });
  });

  group('notes', () {
    testCollab('arrivals that come together are one note naming the first', (tester) async {
      final r = start();
      r.session.room
        ..simulateJoin('Ana')
        ..simulateJoin('Kit')
        ..simulateJoin('Noor');
      await tester.pump(ms(100));
      expect(r.collab.toasts, isEmpty);
      await tester.pump(ms(600));
      expect(r.collab.toasts, hasLength(1));
      final toast = r.collab.toasts.single;
      expect(toast.kind, CollabToastKind.joined);
      expect(toast.people.map((p) => p.displayName), ['Ana', 'Kit', 'Noor']);
      await tester.pump(const Duration(seconds: 4));
      expect(r.collab.toasts, isEmpty);
    });

    testCollab('a departure is told, and one and the same moment merges with arrivals apart', (
      tester,
    ) async {
      final r = start(others: 2);
      final kit = r.session.room.simulateJoin('Kit');
      await tester.pump(ms(700));
      r.session.room
        ..simulateLeave(kit)
        ..simulateJoin('Ana');
      await tester.pump(ms(700));
      expect(
        r.collab.toasts.map((t) => t.kind),
        containsAll([CollabToastKind.left, CollabToastKind.joined]),
      );
    });

    testCollab('this phone joining, and the user at the computer, are not announced', (
      tester,
    ) async {
      final r = start();
      r.session.room.simulateJoin('Ana', kind: CollaborationParticipantKind.local);
      await tester.pump(ms(900));
      expect(r.collab.toasts, isEmpty);
    });

    testCollab('a held-back click is told once for a while, per operator and lock', (
      tester,
    ) async {
      final r = start(others: 2);
      final room = r.session.room;
      room.simulateHolder(idOf(r.session, 'Mira'));
      var buzzed = 0;
      r.collab.onBlocked = () => buzzed++;
      await tester.pump(ms(1));
      for (var i = 0; i < 5; i++) {
        room.simulateBlocked();
        r.clock.advance(ms(300));
        await tester.pump(ms(300));
      }
      expect(r.collab.toasts.where((t) => t.kind == CollabToastKind.blocked), hasLength(1));
      expect(buzzed, 1);
      // Another kind of block is a new fact.
      room.simulateHolder(idOf(r.session, 'Mira'), locked: true);
      await tester.pump(ms(1));
      room.simulateBlocked();
      await tester.pump(ms(1));
      final blocked = r.collab.toasts.where((t) => t.kind == CollabToastKind.blocked).toList();
      expect(blocked, hasLength(1));
      expect(blocked.single.locked, isTrue);
      // Once it has been quiet for a while, the same block is told again.
      r.clock.advance(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 7));
      room.simulateBlocked();
      await tester.pump(ms(1));
      expect(r.collab.toasts.where((t) => t.kind == CollabToastKind.blocked), hasLength(1));
      expect(buzzed, 3);
    });

    testCollab('the note about somebody operating goes when this phone takes over', (
      tester,
    ) async {
      final r = start(others: 2);
      final room = r.session.room;
      room.simulateHolder(idOf(r.session, 'Mira'));
      room.simulateBlocked();
      await tester.pump(ms(1));
      expect(r.collab.toasts, hasLength(1));
      room.simulateHolder(r.session.meId);
      await tester.pump(ms(1));
      expect(r.collab.toasts, isEmpty);
    });

    testCollab('a refused request and what others did to the computer are told', (tester) async {
      final r = start(others: 2);
      final room = r.session.room;
      final mira = idOf(r.session, 'Mira');
      room.simulateHolder(mira, locked: true);
      await r.collab.requestControl();
      room.simulateRejection(mira);
      room.simulateSharedAction(idOf(r.session, 'Jun'), CollaborationSharedAction.restart);
      await tester.pump(ms(1));
      expect(
        r.collab.toasts.map((t) => t.kind),
        containsAll([CollabToastKind.rejected, CollabToastKind.shared]),
      );
      // What this phone did itself is not told back to it.
      room.simulateSharedAction(r.session.meId, CollaborationSharedAction.lockScreen);
      await tester.pump(ms(1));
      expect(r.collab.toasts.where((t) => t.kind == CollabToastKind.shared), hasLength(1));
    });

    testCollab('at most three notes at once', (tester) async {
      final r = start(others: 2);
      final room = r.session.room;
      for (final action in [
        CollaborationSharedAction.lockScreen,
        CollaborationSharedAction.logout,
        CollaborationSharedAction.restart,
        CollaborationSharedAction.matchWindow,
      ]) {
        room.simulateSharedAction(idOf(r.session, 'Mira'), action);
        await tester.pump(ms(1));
      }
      expect(r.collab.toasts, hasLength(3));
      expect(r.collab.toasts.first.action, CollaborationSharedAction.logout);
    });
  });

  group('pointers and indications', () {
    CollaborationPointer at(int id, double x, double y, {int display = 1}) =>
        CollaborationPointer(id, CollaborationPoint(displayId: display, x: x, y: y));

    test('a pointer glides toward the last report and fades when idle', () {
      final clock = HandClock();
      final scene = CollabScene(clock.read)..movePointer(at(2, 0.2, 0.2));
      final track = scene.tracks.single;
      expect(track.shown, const Offset(0.2, 0.2));
      scene.movePointer(at(2, 0.8, 0.8));
      expect(track.shown, const Offset(0.2, 0.2));
      clock.advance(ms(16));
      scene.advance();
      expect(track.shown.dx, inExclusiveRange(0.2, 0.8));
      for (var i = 0; i < 20; i++) {
        clock.advance(ms(16));
        scene.advance();
      }
      expect(track.shown.dx, closeTo(0.8, 0.01));
      expect(track.alphaAt(clock.now), 1);
      // 336 ms went by since the last sample: three seconds of quiet are not up yet.
      clock.advance(ms(2664));
      expect(track.alphaAt(clock.now), 1);
      clock.advance(ms(350));
      expect(track.alphaAt(clock.now), closeTo(0.5, 0.01));
      clock.advance(ms(400));
      scene.advance();
      expect(scene.tracks, isEmpty);
      expect(scene.animating, isFalse);
    });

    test('without smoothing a pointer jumps', () {
      final clock = HandClock();
      final scene = CollabScene(clock.read)
        ..smooth = false
        ..movePointer(at(2, 0.1, 0.1))
        ..movePointer(at(2, 0.9, 0.9));
      clock.advance(ms(16));
      scene.advance();
      expect(scene.tracks.single.shown, const Offset(0.9, 0.9));
    });

    test('hiding a pointer fades it at once, and a new sample shows it again', () {
      final clock = HandClock();
      final scene = CollabScene(clock.read)..movePointer(at(2, 0.5, 0.5));
      scene.movePointer(const CollaborationPointer(2, null));
      clock.advance(ms(90));
      expect(scene.tracks.single.alphaAt(clock.now), closeTo(0.5, 0.01));
      scene.movePointer(at(2, 0.3, 0.3));
      expect(scene.tracks.single.alphaAt(clock.now), 1);
      expect(scene.tracks.single.shown, const Offset(0.3, 0.3));
    });

    test('samples are kept on the display; a jump to another display does not glide', () {
      final clock = HandClock();
      final scene = CollabScene(clock.read)
        ..movePointer(at(2, 0.1, 0.1))
        ..movePointer(at(2, 0.9, 0.9, display: 2));
      expect(scene.tracks.single.displayId, 2);
      expect(scene.tracks.single.shown, const Offset(0.9, 0.9));
    });

    test('samples outside the display are held to it', () {
      final scene = CollabScene(HandClock().read)..movePointer(at(2, 1.4, -0.3));
      expect(scene.tracks.single.target, const Offset(1, 0));
    });

    test('an indication lives about a second; at most eight at a time', () {
      final clock = HandClock();
      final scene = CollabScene(clock.read);
      for (var i = 0; i < 10; i++) {
        scene.addSignal(at(2, 0.1 * i, 0.5));
      }
      expect(scene.ripples, hasLength(CollabScene.maxRipples));
      clock.advance(ms(1200));
      scene.advance();
      expect(scene.ripples, isEmpty);
    });

    test('whoever left takes their pointer and indications with them', () {
      final scene = CollabScene(HandClock().read)
        ..movePointer(at(2, 0.1, 0.1))
        ..movePointer(at(3, 0.1, 0.1))
        ..addSignal(at(3, 0.5, 0.5))
        ..retain({2});
      expect(scene.tracks.map((t) => t.participantId), [2]);
      expect(scene.ripples, isEmpty);
    });

    testCollab('the streams of the session feed the scene', (tester) async {
      final r = start(others: 2);
      final room = r.session.room;
      room.simulatePointer(
        idOf(r.session, 'Mira'),
        const CollaborationPoint(displayId: 1, x: .4, y: .6),
      );
      room.simulateSignal(
        idOf(r.session, 'Jun'),
        const CollaborationPoint(displayId: 1, x: .5, y: .5),
      );
      await tester.pump(ms(1));
      expect(r.collab.scene.tracks, hasLength(1));
      expect(r.collab.scene.ripples, hasLength(1));
      room.simulateLeave(idOf(r.session, 'Mira'));
      await tester.pump(ms(1));
      expect(r.collab.scene.tracks, isEmpty);
    });
  });

  group('colours', () {
    CollaborationParticipant person(CollaborationParticipantKind kind, int colorIndex) =>
        CollaborationParticipant(
          id: 3,
          displayName: 'Mira',
          platform: CollaborationPlatform.macos,
          colorIndex: colorIndex,
          kind: kind,
          canInput: true,
        );

    test('a person takes the colour of the shared palette, with readable letters on it', () {
      for (final brightness in Brightness.values) {
        for (var index = 0; index < ParticipantPalette.size; index++) {
          final look = ParticipantLook.of(
            person(CollaborationParticipantKind.remote, index),
            brightness,
          );
          expect(look.fill, ParticipantPalette.solid(index, brightness));
          expect(look.on, ParticipantPalette.onColor(look.fill));
        }
      }
    });

    test('the person at the computer is the slate, and colour indexes wrap round after eight', () {
      final local = ParticipantLook.of(
        person(CollaborationParticipantKind.local, 2),
        Brightness.dark,
      );
      expect(local.fill, ParticipantPalette.localDark);
      expect(
        ParticipantLook.of(person(CollaborationParticipantKind.remote, 11), Brightness.light).fill,
        ParticipantPalette.light[3],
      );
    });
  });
}
