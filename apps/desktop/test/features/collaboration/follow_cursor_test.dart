import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/collaboration/collaboration_live.dart';

import '_collab_harness.dart';

CollaborationPoint _at(int display, [double x = 0.5, double y = 0.5]) =>
    CollaborationPoint(displayId: display, x: x, y: y);

/// A room whose roster and operator's cursor come when the test says, one apart from the
/// other, as they do from a real computer: the roster says which display the operator is on,
/// the cursor stream where on it.
class _SplitRoom extends SpyCollaboration {
  _SplitRoom() : super(viewerName: 'Sam Rivera', platform: CollaborationPlatform.macos);

  final _snapshots = StreamController<CollaborationState>.broadcast();
  final _samples = StreamController<CollaborationPoint?>.broadcast();
  int? _display;
  CollaborationPoint? _latest;

  /// Somebody listens to the cursor.
  bool get listened => _samples.hasListener;

  @override
  CollaborationState get state {
    final base = super.state;
    return CollaborationState(
      supported: base.supported,
      participants: base.participants,
      selfId: base.selfId,
      mode: base.mode,
      holderId: base.holderId,
      since: base.since,
      requestingIds: base.requestingIds,
      holderDisplayId: _display,
      followOperator: base.followOperator,
      voiceActive: base.voiceActive,
    );
  }

  @override
  Stream<CollaborationState> get changes => _snapshots.stream;

  @override
  CollaborationPoint? get holderPosition => _latest;

  @override
  Stream<CollaborationPoint?> get holderPositions => _samples.stream;

  /// The roster is sent, naming [display] as the one the operator is on.
  void roster(int? display) {
    _display = display;
    _snapshots.add(state);
  }

  /// The cursor of the operator moves to [point], or goes.
  void sample(CollaborationPoint? point) {
    _latest = point;
    _samples.add(point);
  }
}

Future<(CollabSession, _SplitRoom)> _scene(WidgetTester tester, {int? display = 1}) async {
  final room = _SplitRoom();
  final s = CollabSession(room: room);
  final mia = room.simulateJoin('Mia Chen', platform: CollaborationPlatform.windows);
  room.simulateHolder(mia);
  room.roster(display);
  await pumpCollabPage(tester, session: s);
  return (s, room);
}

Future<void> _wait(WidgetTester tester, int milliseconds) async {
  await tester.pump(Duration(milliseconds: milliseconds));
  await tester.pump();
}

Future<void> _finish(WidgetTester tester) => tester.pump(const Duration(seconds: 6));

void main() {
  group('the operator\'s cursor, as a stream of its own', () {
    testWidgets('moves the zoomed-in view with every sample and tells nobody else', (tester) async {
      final (s, room) = await _scene(tester);
      final live = CollaborationLive.of(s)!;
      var interface = 0;
      var following = 0;
      var views = 0;
      live.addListener(() => interface++);
      live.follow.addListener(() => following++);
      live.follow.targetChanges.addListener(() => views++);

      for (var i = 1; i <= 30; i++) {
        room.sample(_at(1, i / 30, 0.25));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(views, 30);
      expect(live.follow.target!.x, 1);
      expect(live.follow.target!.y, 0.25);
      // Nothing that is drawn from the roster was rebuilt for it, nor the state of following.
      expect(interface, 0);
      expect(following, 0);
      await _finish(tester);
    });

    testWidgets('starts from where the cursor already is', (tester) async {
      final room = _SplitRoom();
      final s = CollabSession(room: room);
      final mia = room.simulateJoin('Mia Chen');
      room
        ..simulateHolder(mia)
        ..roster(1)
        ..sample(_at(1, 0.3, 0.7));
      await pumpCollabPage(tester, session: s);
      final target = CollaborationLive.of(s)!.follow.target!;
      expect((target.displayId, target.x, target.y), (1, 0.3, 0.7));
      await _finish(tester);
    });

    testWidgets('takes the target away when the cursor goes', (tester) async {
      final (s, room) = await _scene(tester);
      final follow = CollaborationLive.of(s)!.follow;
      room.sample(_at(1, 0.4, 0.4));
      await tester.pump();
      expect(follow.target, isNotNull);
      var views = 0;
      follow.targetChanges.addListener(() => views++);
      room.sample(null);
      await tester.pump();
      expect(follow.target, isNull);
      expect(follow.cursor, isNull);
      expect(views, 1);
      await _finish(tester);
    });

    testWidgets('does not trust a sample from a display that the roster does not name', (
      tester,
    ) async {
      final (s, room) = await _scene(tester);
      final follow = CollaborationLive.of(s)!.follow;
      var views = 0;
      follow.targetChanges.addListener(() => views++);

      // The sample is of the display the operator is going to; the roster is not there yet.
      room.sample(_at(2, 0.2, 0.2));
      await tester.pump();
      expect(follow.target, isNull);
      expect(follow.cursor, isNull);
      expect(views, 0);

      // The roster says so: the sample that came first is what the view goes to.
      room.roster(2);
      await tester.pump();
      expect(follow.target!.displayId, 2);
      expect(views, 1);

      // And a sample that is late, of the display that was left, is not taken any more.
      room.sample(_at(1, 0.9, 0.9));
      await tester.pump();
      expect(follow.target, isNull);
      await _finish(tester);
    });

    testWidgets('is not followed while the operator is this viewer', (tester) async {
      final (s, room) = await _scene(tester);
      final follow = CollaborationLive.of(s)!.follow;
      room.sample(_at(1, 0.4, 0.4));
      await tester.pump();
      expect(follow.target, isNotNull);
      room.simulateHolder(s.selfId);
      room.roster(1);
      await tester.pump();
      expect(follow.target, isNull);
      expect(follow.cursor, isNull);
      await _finish(tester);
    });

    testWidgets('is the last operator\'s: it goes when somebody else takes over', (tester) async {
      final (s, room) = await _scene(tester);
      final follow = CollaborationLive.of(s)!.follow;
      final ben = room.simulateJoin('Ben Okafor', platform: CollaborationPlatform.web);
      room.sample(_at(1, 0.2, 0.2));
      await tester.pump();
      expect(follow.target, isNotNull);

      // Ben takes the mouse: Mia's cursor is nobody's now, though the display is the same.
      room.simulateHolder(ben);
      room.roster(1);
      await tester.pump();
      expect(follow.cursor, isNull);
      expect(follow.target, isNull);

      // His own samples are taken from there on.
      room.sample(_at(1, 0.7, 0.7));
      await tester.pump();
      expect(follow.target!.x, 0.7);
      await _finish(tester);
    });

    testWidgets('goes when the operator leaves', (tester) async {
      final (s, room) = await _scene(tester);
      final follow = CollaborationLive.of(s)!.follow;
      final mia = room.state.holderId!;
      room.sample(_at(1, 0.2, 0.2));
      await tester.pump();
      expect(follow.target, isNotNull);
      room.simulateLeave(mia);
      room.roster(null);
      await tester.pump();
      expect(follow.cursor, isNull);
      expect(follow.target, isNull);
      await _finish(tester);
    });

    testWidgets('goes when this viewer may no longer view, and is not taken while they may not', (
      tester,
    ) async {
      final (s, room) = await _scene(tester);
      final follow = CollaborationLive.of(s)!.follow;
      room.sample(_at(1, 0.2, 0.2));
      await tester.pump();
      expect(follow.target, isNotNull);
      var views = 0;
      follow.targetChanges.addListener(() => views++);

      s.simulatePermissions(s.grantedPermissions.difference({SessionPermission.view}));
      await tester.pump();
      expect(follow.cursor, isNull);
      expect(follow.target, isNull);
      expect(views, 1);

      // A sample that is still on its way is not kept.
      room.sample(_at(1, 0.4, 0.4));
      await tester.pump();
      expect(follow.target, isNull);

      // With the right back, the cursor is where the computer last had it.
      s.simulatePermissions({...s.grantedPermissions, SessionPermission.view});
      await tester.pump();
      expect(follow.target!.x, 0.4);
      await _finish(tester);
    });

    testWidgets('is let go of when the session ends', (tester) async {
      final (s, room) = await _scene(tester);
      expect(room.listened, isTrue);
      await s.close();
      await tester.pump();
      expect(room.listened, isFalse);
      await _finish(tester);
    });
  });

  group('the display that the picture goes to', () {
    testWidgets('is the one the roster names, whatever the cursor does', (tester) async {
      final (s, room) = await _scene(tester);
      room.sample(_at(1, 0.5, 0.5));
      await tester.pump();
      // A sample of another display, without the roster saying so, moves nothing.
      room.sample(_at(2, 0.5, 0.5));
      await tester.pump();
      await _wait(tester, 800);
      expect(s.activeDisplayId, 1);

      room.roster(2);
      await tester.pump();
      await _wait(tester, 350);
      expect(s.activeDisplayId, 1);
      await _wait(tester, 100);
      expect(s.activeDisplayId, 2);
      await _finish(tester);
    });

    testWidgets('is reached before any sample of the cursor came', (tester) async {
      final (s, _) = await _scene(tester, display: 2);
      await _wait(tester, 500);
      expect(s.activeDisplayId, 2);
      expect(CollaborationLive.of(s)!.follow.target, isNull);
      await _finish(tester);
    });

    testWidgets('does not wait for a cursor that only passes: the roster has to hold', (
      tester,
    ) async {
      final (s, room) = await _scene(tester);
      room.roster(2);
      await tester.pump();
      await _wait(tester, 300);
      room.roster(1);
      await tester.pump();
      await _wait(tester, 800);
      expect(s.activeDisplayId, 1);
      await _finish(tester);
    });
  });
}
