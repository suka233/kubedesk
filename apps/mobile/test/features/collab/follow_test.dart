import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/collab/session_collab.dart';
import 'package:kubedesk_mobile/features/collab/session_follow.dart';
import 'package:kubedesk_mobile/features/session/session_live.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/session/session_toolbar.dart';
import 'package:kubedesk_mobile/features/session/touch_engine.dart';
import 'package:kubedesk_mobile/features/session/view_controller.dart';

import '../../support/collab_room.dart';
import '../../support/harness.dart';
import '../../support/voice_follow_support.dart';
import '../session/_touch_support.dart';

const zh = AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh);

Duration ms(int v) => Duration(milliseconds: v);

/// Lets [millis] pass one frame (16 ms) at a time, as a running app does: a picture that glides
/// is moved a little by each of them.
Future<void> frames(WidgetTester tester, int millis) async {
  for (var left = millis; left > 0; left -= 16) {
    await tester.pump(ms(16));
  }
}

Finder get row => find.byKey(const ValueKey('follow-row'));
Finder get capsule => find.byKey(const ValueKey('follow-paused-pill'));
Finder get resumeInRow => find.byKey(const ValueKey('follow-resume'));
Finder get resumeInCapsule => find.byKey(const ValueKey('follow-resume-pill'));

CollaborationPoint at(int display, double x, double y) =>
    CollaborationPoint(displayId: display, x: x, y: y);

/// A session that holds `selectDisplay` back until the test lets it go.
class SlowSession extends SpySession {
  Completer<void>? gate;
  final List<int> asked = [];

  @override
  Future<void> selectDisplay(int displayId) async {
    asked.add(displayId);
    await gate?.future;
    return super.selectDisplay(displayId);
  }
}

/// A session whose display cannot be switched.
class StuckSession extends SpySession {
  @override
  Future<void> selectDisplay(int displayId) async =>
      throw const KdError('unavailable', 'The display is gone');
}

/// What follows the operator, without a page: the session, its room and the picture, with the
/// finger-driven pieces in their real form.
class Rig {
  Rig(
    this.session, {
    required bool zoomed,
    void Function(SpySession s, Map<String, int> ids)? prepare,
  }) {
    ids = fillRoom(session);
    prepare?.call(session, ids);
    collab = SessionCollab.of(session)!;
    live = SessionLive(session);
    view = RemoteViewController()..configure(viewport: const Size(400, 800), remote: remote);
    if (zoomed) view.setZoom(4);
    engine = TouchEngine(view: view, sink: RecordingSink(), config: plain);
    follow = SessionFollow(
      collab: collab,
      session: session,
      live: live,
      view: view,
      engine: engine,
      followsHere: () => !inWorkspace,
    );
  }

  static const remote = Size(1920, 1080);

  final SpySession session;
  late final Map<String, int> ids;
  late final SessionCollab collab;
  late final SessionLive live;
  late final RemoteViewController view;
  late final TouchEngine engine;
  late final SessionFollow follow;
  bool inWorkspace = false;

  SpyRoom get room => session.spy;
  int get mira => ids['Mira']!;
  int get jun => ids['Jun']!;

  /// Where a remote point lies on the screen of the phone.
  Offset onScreen(double x, double y) =>
      view.toView(Offset(x * (remote.width - 1), y * (remote.height - 1)));

  /// Whether the cursor at ([x], [y]) is in the middle [share] of the view on each axis.
  bool inMiddle(double x, double y, double share) {
    final p = onScreen(x, y);
    final margin = (1 - share) / 2;
    return p.dx >= 400 * margin &&
        p.dx <= 400 * (1 - margin) &&
        p.dy >= 800 * margin &&
        p.dy <= 800 * (1 - margin);
  }

  /// Ends everything the rig started, so that no timer is left running at the end of a test.
  void dispose() {
    follow.dispose();
    engine.dispose();
    view.dispose();
    live.dispose();
    collab.dispose();
    unawaited(session.close());
  }
}

/// A test of [Rig]: the rig is made before and taken down after, with its timers.
void rigTest(
  String description,
  Future<void> Function(WidgetTester tester, Rig rig) body, {
  SpySession? session,
  bool zoomed = true,
  void Function(SpySession s, Map<String, int> ids)? prepare,
}) {
  testWidgets(description, (tester) async {
    final rig = Rig(session ?? SpySession(), zoomed: zoomed, prepare: prepare);
    try {
      await body(tester, rig);
    } finally {
      rig.dispose();
      await tester.pump(const Duration(seconds: 10));
    }
  });
}

void main() {
  setUp(resetSessionCoach);

  group('the display', () {
    rigTest('goes to the display the operator is on once the cursor has stayed 400 ms', (
      tester,
      rig,
    ) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.room.simulateHolderPosition(at(2, 0.5, 0.5));
      await tester.pump(ms(399));
      expect(rig.session.activeDisplayId, 1);
      await tester.pump(ms(2));
      await tester.pump();
      expect(rig.session.activeDisplayId, 2);
      expect(rig.live.currentDisplay!.id, 2);
    });

    rigTest('does not go for a cursor that only sweeps across the other display', (
      tester,
      rig,
    ) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.room.simulateHolderPosition(at(2, 0.5, 0.5));
      await tester.pump(ms(300));
      rig.room.simulateHolderPosition(at(1, 0.5, 0.5));
      await tester.pump(ms(300));
      rig.room.simulateHolderPosition(at(2, 0.4, 0.5));
      await tester.pump(ms(300));
      rig.room.simulateHolderPosition(at(1, 0.4, 0.5));
      await tester.pump(ms(1000));
      expect(rig.session.activeDisplayId, 1);
      expect(rig.collab.toasts, isEmpty);
    });

    rigTest('tells which operator it followed, and which display it went to', (tester, rig) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.room.simulateHolderPosition(at(2, 0.5, 0.5));
      await tester.pump(ms(450));
      final note = rig.collab.toasts.single;
      expect(note.kind, CollabToastKind.followSwitched);
      expect(note.person!.displayName, 'Mira');
      expect(note.count, 2);
      // Another operator, on the first display again: the note names them and the number.
      rig.room.simulateHolder(rig.jun);
      await tester.pump();
      rig.room.simulateHolderPosition(at(1, 0.5, 0.5));
      await tester.pump(ms(450));
      expect(rig.session.activeDisplayId, 1);
      final next = rig.collab.toasts.last;
      expect(next.person!.displayName, 'Jun');
      expect(next.count, 1);
      // The notes go by themselves after three seconds.
      await tester.pump(const Duration(seconds: 4));
      expect(rig.collab.toasts, isEmpty);
    });

    rigTest(
      'goes when the operator is already elsewhere as the session starts',
      (tester, rig) async {
        await tester.pump(ms(450));
        expect(rig.session.activeDisplayId, 2);
        expect(rig.collab.toasts.single.count, 2);
      },
      prepare: (s, ids) => s.room
        ..simulateHolder(ids['Mira'])
        ..simulateHolderPosition(at(2, 0.2, 0.2)),
    );

    rigTest('follows the person at the computer too', (tester, rig) async {
      rig.room.simulateLocalActivity(duration: const Duration(seconds: 30));
      await tester.pump();
      rig.room.simulateHolderPosition(at(2, 0.5, 0.5));
      await tester.pump(ms(450));
      expect(rig.session.activeDisplayId, 2);
      expect(rig.collab.toasts.single.person!.kind, CollaborationParticipantKind.local);
      rig.room.dispose();
    });

    rigTest(
      'goes by the display the snapshot names, not by the samples of the cursor',
      (
        tester,
        rig,
      ) async {
        rig.room.simulateHolder(rig.mira);
        await tester.pump();
        rig.room.simulateHolderPosition(at(2, 0.5, 0.5));
        await tester.pump(ms(399));
        expect(rig.session.activeDisplayId, 1);
        expect(rig.collab.state.followTargetDisplayId, 2);
        await tester.pump(ms(2));
        await tester.pump();
        expect(rig.session.activeDisplayId, 2);
        // No sample ever arrived: the display did not need one.
        expect(rig.collab.target.value, isNull);
      },
      prepare: (s, ids) => s.spy.silentCursor = true,
    );

    rigTest('waits for the snapshot to name another display, and not for the samples that follow', (
      tester,
      rig,
    ) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      // Still on the first display, for as long as it likes: no timer is running for a switch.
      for (final x in [0.1, 0.2, 0.3, 0.4]) {
        rig.room.simulateHolderPosition(at(1, x, 0.5));
        await tester.pump(ms(200));
      }
      expect(rig.session.activeDisplayId, 1);
      expect(rig.follow.paused, isFalse);
      expect(rig.collab.toasts, isEmpty);
    });

    rigTest('does nothing while this phone operates, or nobody does', (tester, rig) async {
      rig.room.simulateHolder(rig.collab.selfId);
      await tester.pump();
      rig.room.simulateHolderPosition(at(2, 0.5, 0.5));
      await tester.pump(ms(900));
      expect(rig.session.activeDisplayId, 1);
      rig.room.simulateHolder(null);
      await tester.pump(ms(900));
      expect(rig.session.activeDisplayId, 1);
    });

    rigTest('does nothing with following off, and goes again when it is turned on', (
      tester,
      rig,
    ) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      await rig.follow.setPreference(false);
      rig.room.simulateHolderPosition(at(2, 0.5, 0.5));
      await tester.pump(ms(900));
      expect(rig.session.activeDisplayId, 1);
      expect(rig.room.calls, ['follow false']);
      await rig.follow.setPreference(true);
      await tester.pump();
      // Turning it on does not wait: the person asked for it.
      expect(rig.session.activeDisplayId, 2);
    });

    final slow = SlowSession();
    rigTest('goes only once at a time, and the next change waits for it', (tester, rig) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      slow.gate = Completer<void>();
      rig.room.simulateHolderPosition(at(2, 0.5, 0.5));
      await tester.pump(ms(450));
      expect(slow.asked, [2]);
      // While the switch is under way, the operator goes back and forth: nothing more is asked.
      rig.room.simulateHolderPosition(at(1, 0.5, 0.5));
      await tester.pump(ms(900));
      expect(slow.asked, [2]);
      slow.gate!.complete();
      await tester.pump();
      // After it, the operator is on the first display and the picture is on the second: it goes back.
      await tester.pump(ms(450));
      expect(slow.asked, [2, 1]);
    }, session: slow);

    rigTest('does not go to a display it does not know', (tester, rig) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.room.simulateHolderPosition(at(99, 0.5, 0.5));
      await tester.pump(ms(900));
      expect(rig.session.activeDisplayId, 1);
    });

    rigTest('stays where it is when the display cannot be switched', (tester, rig) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.room.simulateHolderPosition(at(2, 0.5, 0.5));
      await tester.pump(ms(450));
      expect(rig.session.activeDisplayId, 1);
      expect(rig.collab.toasts, isEmpty);
    }, session: StuckSession());

    rigTest('does not follow in the window workspace, where positions are not a display\'s', (
      tester,
      rig,
    ) async {
      rig.inWorkspace = true;
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.room.simulateHolderPosition(at(2, 0.5, 0.5));
      await tester.pump(ms(900));
      expect(rig.session.activeDisplayId, 1);
    });
  });

  group('the zoomed-in picture', () {
    rigTest('stays still while the cursor is in the comfortable part of the view', (
      tester,
      rig,
    ) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      final before = rig.view.pan;
      for (final x in [0.5, 0.52, 0.48, 0.55]) {
        rig.room.simulateHolderPosition(at(1, x, 0.5));
        await tester.pump(ms(100));
      }
      expect(rig.view.pan, before);
      expect(rig.follow.paused, isFalse);
    });

    rigTest('glides to the cursor that left it, a part of the way each moment', (
      tester,
      rig,
    ) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      expect(rig.inMiddle(0.75, 0.5, 0.7), isFalse);
      final start = rig.view.pan;
      rig.room.simulateHolderPosition(at(1, 0.75, 0.5));
      await tester.pump();
      await frames(tester, 32);
      final early = rig.view.pan;
      expect(early.dx, lessThan(start.dx), reason: 'it has begun to move');
      await frames(tester, 100);
      final later = rig.view.pan;
      expect(later.dx, lessThan(early.dx), reason: 'and it goes on');
      // It did not jump all the way at once: it closes a share of what is left each moment.
      await frames(tester, 2000);
      final end = rig.view.pan;
      expect(end.dx, lessThan(later.dx));
      expect(start.dx - early.dx, lessThan((start.dx - end.dx) * 0.3));
      expect(rig.inMiddle(0.75, 0.5, 0.7), isTrue);
      // What it did itself is not the person's doing.
      expect(rig.follow.paused, isFalse);
    });

    rigTest('stops when the cursor is back in the zone, and the frames stop with it', (
      tester,
      rig,
    ) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.room.simulateHolderPosition(at(1, 0.75, 0.5));
      await tester.pump();
      await frames(tester, 2500);
      final rest = rig.view.pan;
      await frames(tester, 500);
      expect(rig.view.pan, rest);
      // Nothing keeps asking for frames.
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    rigTest('follows the cursor to the left as well, and back and forth', (tester, rig) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.room.simulateHolderPosition(at(1, 0.9, 0.5));
      await tester.pump();
      await frames(tester, 2500);
      expect(rig.inMiddle(0.9, 0.5, 0.7), isTrue);
      rig.room.simulateHolderPosition(at(1, 0.1, 0.5));
      await tester.pump();
      await frames(tester, 2500);
      expect(rig.inMiddle(0.1, 0.5, 0.7), isTrue);
      expect(rig.follow.paused, isFalse);
    });

    rigTest('does not move the picture where it fits the view', (tester, rig) async {
      // Not zoomed in: the whole picture is in view, there is nothing to bring the cursor to.
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.room.simulateHolderPosition(at(1, 0.9, 0.9));
      await tester.pump(ms(900));
      expect(rig.view.pan, Offset.zero);
    }, zoomed: false);

    rigTest('with fewer animations moves once, to put the cursor in the middle', (
      tester,
      rig,
    ) async {
      rig.follow.reduceMotion = true;
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      var moves = 0;
      rig.view.addListener(() => moves++);
      rig.room.simulateHolderPosition(at(1, 0.75, 0.5));
      await tester.pump();
      expect(moves, 1);
      expect(rig.inMiddle(0.75, 0.5, 0.2), isTrue);
      // The cursor goes on a little inside the view: the picture does not follow every sample.
      for (final x in [0.76, 0.77, 0.78, 0.79]) {
        rig.room.simulateHolderPosition(at(1, x, 0.5));
        await tester.pump(ms(50));
      }
      expect(moves, 1);
      // Out of the zone again: once more.
      rig.room.simulateHolderPosition(at(1, 0.95, 0.5));
      await tester.pump();
      expect(moves, 2);
      expect(rig.follow.paused, isFalse);
    });

    rigTest('is left alone while a finger is on the picture, and goes on when it lifts', (
      tester,
      rig,
    ) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.engine.pointerDown(1, const Offset(200, 400));
      final before = rig.view.pan;
      rig.room.simulateHolderPosition(at(1, 0.75, 0.5));
      await tester.pump(ms(600));
      expect(rig.view.pan, before);
      expect(rig.follow.paused, isFalse, reason: 'a finger that does not move the picture');
      rig.engine.pointerUp(1);
      await tester.pump();
      await frames(tester, 2000);
      expect(rig.inMiddle(0.75, 0.5, 0.7), isTrue);
    });

    rigTest('puts the cursor in view on the new display, now that the picture is laid out afresh', (
      tester,
      rig,
    ) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.room.simulateHolderPosition(at(2, 0.9, 0.5));
      await tester.pump(ms(450));
      expect(rig.session.activeDisplayId, 2);
      // A display of the same size keeps the zoom, and the cursor is brought into view at once.
      await tester.pump();
      expect(rig.follow.paused, isFalse);
      expect(rig.inMiddle(0.9, 0.5, 0.4), isTrue);
    });

    rigTest('a display of another size is laid out afresh, and there is nothing left to follow', (
      tester,
      rig,
    ) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.room.simulateHolderPosition(at(2, 0.9, 0.5));
      await tester.pump(ms(450));
      rig.view.configure(viewport: const Size(400, 800), remote: const Size(1440, 900));
      await tester.pump();
      await frames(tester, 1000);
      expect(rig.view.zoom, 1);
      expect(rig.follow.paused, isFalse);
    });
  });

  group('the cursor of the operator', () {
    rigTest('is not a reason to rebuild anything: the roster and the follower hear nothing', (
      tester,
      rig,
    ) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.room.simulateHolderPosition(at(1, 0.5, 0.5));
      await tester.pump();
      var roster = 0;
      var follower = 0;
      var cursor = 0;
      rig.collab.addListener(() => roster++);
      rig.follow.addListener(() => follower++);
      rig.collab.target.addListener(() => cursor++);
      // A second of samples at the rate the computer sends them.
      for (var i = 0; i < 30; i++) {
        rig.room.simulateHolderPosition(at(1, 0.5 + 0.005 * (i + 1), 0.5));
        await tester.pump(ms(33));
      }
      expect(cursor, 30);
      expect(roster, 0);
      expect(follower, 0);
      expect(rig.collab.target.value!.x, closeTo(0.65, 1e-9));
    });

    rigTest('is forgotten when nobody operates: the picture stops where it is', (
      tester,
      rig,
    ) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.room.simulateHolderPosition(at(1, 0.75, 0.5));
      await tester.pump();
      await frames(tester, 100);
      final underway = rig.view.pan;
      rig.room.simulateHolder(null);
      await tester.pump();
      expect(rig.collab.target.value, isNull);
      await frames(tester, 1500);
      expect(rig.view.pan, underway);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    rigTest('is forgotten when the operator leaves, and the picture does not go after it', (
      tester,
      rig,
    ) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.room.simulateHolderPosition(at(2, 0.5, 0.5));
      await tester.pump(ms(200));
      rig.room.simulateLeave(rig.mira);
      await tester.pump();
      expect(rig.collab.target.value, isNull);
      await tester.pump(ms(1000));
      expect(rig.session.activeDisplayId, 1);
      expect(rig.collab.toasts.where((t) => t.kind == CollabToastKind.followSwitched), isEmpty);
    });

    rigTest('is forgotten when the computer stops offering collaboration', (tester, rig) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.room.simulateHolderPosition(at(2, 0.5, 0.5));
      await tester.pump(ms(200));
      rig.room.simulateSupport(false);
      await tester.pump();
      expect(rig.collab.target.value, isNull);
      await tester.pump(ms(1000));
      expect(rig.session.activeDisplayId, 1);
    });

    rigTest('is not followed while this phone operates: the picture stays', (tester, rig) async {
      rig.room.simulateHolder(rig.collab.selfId);
      await tester.pump();
      final before = rig.view.pan;
      rig.room.simulateHolderPosition(at(1, 0.9, 0.5));
      await tester.pump(ms(100));
      // The sample is the cursor of this phone's own operating, and it is there to read.
      expect(rig.collab.target.value, isNotNull);
      await frames(tester, 1500);
      expect(rig.view.pan, before);
      expect(rig.follow.status, FollowStatus.mine);
    });
  });

  group('pausing', () {
    rigTest('the person moves the zoomed picture: following pauses and the picture stays', (
      tester,
      rig,
    ) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      expect(rig.follow.status, FollowStatus.other);
      rig.view.panBy(const Offset(-30, 0));
      expect(rig.follow.paused, isTrue);
      expect(rig.follow.status, FollowStatus.paused);
      final stay = rig.view.pan;
      rig.room.simulateHolderPosition(at(1, 0.9, 0.5));
      await tester.pump(ms(1500));
      expect(rig.view.pan, stay);
    });

    rigTest('the person zooms: following pauses too', (tester, rig) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.view.zoomBy(1.3, const Offset(200, 400));
      expect(rig.follow.paused, isTrue);
    });

    rigTest('the person picks a display: following pauses, and the operator moving does not '
        'take the picture along', (tester, rig) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.follow.noteManualDisplay();
      expect(rig.follow.paused, isTrue);
      rig.room.simulateHolderPosition(at(2, 0.5, 0.5));
      await tester.pump(ms(1500));
      expect(rig.session.activeDisplayId, 1);
      expect(rig.collab.toasts, isEmpty);
    });

    rigTest('changes to a picture that is not zoomed in are not the person\'s', (
      tester,
      rig,
    ) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.view.reset();
      expect(rig.follow.paused, isFalse);
    });

    rigTest('nothing pauses where there is nobody to follow', (tester, rig) async {
      rig.view.panBy(const Offset(-30, 0));
      rig.follow.noteManualDisplay();
      expect(rig.follow.paused, isFalse);
      // Somebody starts to operate afterwards: the picture follows them.
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.room.simulateHolderPosition(at(2, 0.5, 0.5));
      await tester.pump(ms(450));
      expect(rig.session.activeDisplayId, 2);
    });

    rigTest('nothing pauses with following off', (tester, rig) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      await rig.follow.setPreference(false);
      rig.view.panBy(const Offset(-30, 0));
      rig.follow.noteManualDisplay();
      expect(rig.follow.paused, isFalse);
      expect(rig.follow.status, FollowStatus.off);
    });

    rigTest('resuming goes to the operator\'s display at once', (tester, rig) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.follow.noteManualDisplay();
      rig.room.simulateHolderPosition(at(2, 0.5, 0.5));
      await tester.pump(ms(100));
      expect(rig.follow.needsResume, isTrue);
      rig.follow.resume();
      await tester.pump();
      expect(rig.session.activeDisplayId, 2);
      expect(rig.follow.paused, isFalse);
      expect(rig.follow.needsResume, isFalse);
    });

    rigTest('resuming brings the cursor that is out of view into it', (tester, rig) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.view.panBy(const Offset(-30, 0));
      rig.room.simulateHolderPosition(at(1, 0.9, 0.5));
      await tester.pump(ms(100));
      expect(rig.follow.needsResume, isTrue);
      rig.follow.resume();
      await tester.pump();
      await frames(tester, 2500);
      expect(rig.inMiddle(0.9, 0.5, 0.7), isTrue);
      expect(rig.follow.paused, isFalse);
    });

    rigTest('there is nothing to resume to while the cursor is in view on the same display', (
      tester,
      rig,
    ) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.room.simulateHolderPosition(at(1, 0.5, 0.5));
      rig.view.panBy(const Offset(-5, 0));
      expect(rig.follow.paused, isTrue);
      expect(rig.follow.needsResume, isFalse);
      // The cursor leaves the view: now it is worth offering.
      rig.room.simulateHolderPosition(at(1, 0.95, 0.5));
      await tester.pump(ms(100));
      expect(rig.follow.needsResume, isTrue);
    });

    rigTest('turning following off and on again ends a pause', (tester, rig) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.follow.noteManualDisplay();
      expect(rig.follow.paused, isTrue);
      await rig.follow.setPreference(false);
      await rig.follow.setPreference(true);
      expect(rig.follow.paused, isFalse);
    });

    rigTest('the pause ends when nobody operates, and when this phone does', (tester, rig) async {
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      rig.follow.noteManualDisplay();
      rig.room.simulateHolder(null);
      await tester.pump();
      expect(rig.follow.paused, isFalse);
      expect(rig.follow.status, FollowStatus.nobody);
      // It does not come back with the next operator.
      rig.room.simulateHolder(rig.jun);
      await tester.pump();
      expect(rig.follow.status, FollowStatus.other);
      rig.follow.noteManualDisplay();
      rig.room.simulateHolder(rig.collab.selfId);
      await tester.pump();
      expect(rig.follow.paused, isFalse);
      expect(rig.follow.status, FollowStatus.mine);
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      expect(rig.follow.status, FollowStatus.other);
    });
  });

  group('what the row says', () {
    rigTest('follows the situation', (tester, rig) async {
      expect(rig.follow.preference, isTrue);
      expect(rig.follow.status, FollowStatus.nobody);
      rig.room.simulateHolder(rig.mira);
      await tester.pump();
      expect(rig.follow.status, FollowStatus.other);
      expect(rig.follow.leader!.displayName, 'Mira');
      rig.room.simulateHolder(rig.collab.selfId);
      await tester.pump();
      expect(rig.follow.status, FollowStatus.mine);
      rig.room.simulateLocalActivity(duration: const Duration(seconds: 30));
      await tester.pump();
      expect(rig.follow.status, FollowStatus.local);
      rig.room.dispose();
    });
  });

  group('on the page', () {
    Future<void> openList(WidgetTester tester) async {
      await tester.tap(pill);
      await later(tester, 500);
    }

    Future<void> closeList(WidgetTester tester) async {
      await tester.tapAt(const Offset(195, 20));
      await later(tester, 500);
    }

    /// Picks a display in the options sheet, as the person does, and closes the sheet.
    Future<void> pickDisplay(WidgetTester tester, String name, {String row = 'Display'}) async {
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await later(tester, 500);
      await tester.tap(find.text(row).first);
      await later(tester, 500);
      await tester.tap(find.textContaining(name));
      await later(tester, 500);
      await tester.tapAt(const Offset(195, 20));
      await later(tester, 500);
    }

    testWidgets('has no row and no capsule for a single controller', (tester) async {
      await openGroup(tester, others: 0);
      expect(pill, findsNothing);
      expect(row, findsNothing);
      expect(capsule, findsNothing);
      await leavePage(tester);
    });

    testWidgets('is a switch in the list that is on to begin with, with what it does just now', (
      tester,
    ) async {
      final env = await openGroup(tester);
      await openList(tester);
      expect(find.text('Follow the operator'), findsOneWidget);
      expect(tester.widget<Switch>(find.byKey(const ValueKey('follow-switch'))).value, isTrue);
      expect(find.text('The view stays put while no one is operating'), findsOneWidget);
      env.room.simulateHolder(idOf(env.session, 'Mira'));
      await later(tester);
      expect(find.text('Following Mira'), findsOneWidget);
      env.room.simulateHolder(env.meId);
      await later(tester);
      expect(
        find.text('You are operating, so you are not following anyone'),
        findsOneWidget,
      );
      env.room.simulateLocalActivity(duration: const Duration(seconds: 30));
      await later(tester);
      expect(find.text('Following this computer'), findsOneWidget);
      await leavePage(tester);
    });

    testWidgets('turns following off and on, and says what off means', (tester) async {
      final env = await openGroup(tester);
      env.room.simulateHolder(idOf(env.session, 'Mira'));
      await openList(tester);
      await tester.tap(row);
      await later(tester);
      expect(env.room.calls, ['follow false']);
      expect(env.room.state.followOperator, isFalse);
      expect(tester.widget<Switch>(find.byKey(const ValueKey('follow-switch'))).value, isFalse);
      expect(find.text('With this off, the view never switches by itself'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('follow-switch')));
      await later(tester);
      expect(env.room.calls, ['follow false', 'follow true']);
      expect(find.text('Following Mira'), findsOneWidget);
      await leavePage(tester);
    });

    testWidgets('is one switch for the screen reader, with the state as its value', (
      tester,
    ) async {
      final env = await openGroup(tester);
      env.room.simulateHolder(idOf(env.session, 'Mira'));
      final handle = tester.ensureSemantics();
      await openList(tester);
      await tester.pump();
      final node = tester.getSemantics(find.bySemanticsLabel('Follow the operator'));
      final data = node.getSemanticsData();
      expect(data.value, 'Following Mira');
      expect(data.flagsCollection.isToggled, ui.Tristate.isTrue);
      handle.dispose();
      await leavePage(tester);
    });

    testWidgets('says what it did: the picture fades in and a note names who it followed', (
      tester,
    ) async {
      final env = await openGroup(tester);
      env.room.simulateHolder(idOf(env.session, 'Mira'));
      env.room.simulateHolderPosition(at(2, 0.5, 0.5));
      await tester.pump(ms(450));
      await tester.pump();
      expect(env.session.activeDisplayId, 2);
      expect(find.text('Following Mira to display 2'), findsOneWidget);
      final veil = find.descendant(
        of: find.byKey(const ValueKey('follow-veil-1')),
        matching: find.byType(ColoredBox),
      );
      expect(veil, findsOneWidget);
      await tester.pump(ms(250));
      expect(veil, findsNothing);
      await tester.pump(const Duration(seconds: 4));
      expect(find.text('Following Mira to display 2'), findsNothing);
      await leavePage(tester);
    });

    testWidgets('a sample of the cursor rebuilds none of the parts that show the room', (
      tester,
    ) async {
      final env = await openGroup(tester);
      env.room.simulateHolder(idOf(env.session, 'Mira'));
      env.room.simulateHolderPosition(at(1, 0.5, 0.5));
      await later(tester);
      final shown = {
        'CollabPill': 0,
        'CollabNotes': 0,
        'SessionToolbar': 0,
        'VoiceNotice': 0,
      };
      final before = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        final name = element.widget.runtimeType.toString();
        if (shown.containsKey(name)) shown[name] = shown[name]! + 1;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = before);
      for (var i = 0; i < 20; i++) {
        env.room.simulateHolderPosition(at(1, 0.5 + 0.01 * i, 0.5));
        await tester.pump(ms(33));
      }
      expect(shown, {'CollabPill': 0, 'CollabNotes': 0, 'SessionToolbar': 0, 'VoiceNotice': 0});
      // A change that is news still rebuilds them: the check can see a rebuild.
      env.room.simulateHolder(idOf(env.session, 'Jun'));
      await later(tester);
      expect(shown['CollabPill'], greaterThan(0));
      debugOnRebuildDirtyWidget = before;
      await leavePage(tester);
    });

    testWidgets('with fewer animations switches without the fade', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        disableAnimations: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final env = await openGroup(tester);
      env.room.simulateHolder(idOf(env.session, 'Mira'));
      env.room.simulateHolderPosition(at(2, 0.5, 0.5));
      await tester.pump(ms(450));
      await tester.pump();
      expect(env.session.activeDisplayId, 2);
      expect(find.text('Following Mira to display 2'), findsOneWidget);
      expect(find.byKey(const ValueKey('follow-veil-1')), findsNothing);
      await leavePage(tester);
    });

    testWidgets('a display picked by hand pauses it: the capsule offers to resume', (
      tester,
    ) async {
      final env = await openGroup(tester);
      env.room.simulateHolder(idOf(env.session, 'Mira'));
      await later(tester);
      expect(capsule, findsNothing);
      await pickDisplay(tester, 'Display 2');
      expect(env.session.activeDisplayId, 2);
      // The operator is on the first display: resuming would change what is seen.
      env.room.simulateHolderPosition(at(1, 0.5, 0.5));
      await tester.pump(ms(900));
      await later(tester);
      expect(env.session.activeDisplayId, 2);
      expect(capsule, findsOneWidget);
      expect(find.text('Paused following Mira'), findsOneWidget);
      expect(find.text('Resume following'), findsOneWidget);
      // The pill above the picture says nothing wrong, and the capsule is above the toolbar.
      final toolbar = tester.getRect(find.byType(SessionToolbar));
      expect(tester.getRect(capsule).bottom, lessThanOrEqualTo(toolbar.top));
      expect(tester.getSize(resumeInCapsule).height, greaterThanOrEqualTo(44));
      await tester.tap(resumeInCapsule);
      await tester.pump();
      await later(tester);
      expect(env.session.activeDisplayId, 1);
      expect(capsule, findsNothing);
      await leavePage(tester);
    });

    testWidgets('the list has the resume button too, and it works', (tester) async {
      final env = await openGroup(tester);
      env.room.simulateHolder(idOf(env.session, 'Mira'));
      await pickDisplay(tester, 'Display 2');
      env.room.simulateHolderPosition(at(1, 0.5, 0.5));
      await tester.pump(ms(900));
      await openList(tester);
      expect(find.text('Paused because you moved the view yourself'), findsOneWidget);
      expect(resumeInRow, findsOneWidget);
      expect(find.text('Resume'), findsOneWidget);
      await tester.tap(resumeInRow);
      await later(tester);
      expect(env.session.activeDisplayId, 1);
      expect(resumeInRow, findsNothing);
      expect(find.text('Following Mira'), findsOneWidget);
      await leavePage(tester);
    });

    testWidgets('has no capsule where resuming would change nothing, nor with following off', (
      tester,
    ) async {
      final env = await openGroup(tester);
      env.room.simulateHolder(idOf(env.session, 'Mira'));
      env.room.simulateHolderPosition(at(2, 0.5, 0.5));
      await tester.pump(ms(450));
      await pickDisplay(tester, 'Display 1');
      // Back on the first display by hand: the operator is on the second, so there is something to resume to...
      await tester.pump(ms(900));
      await later(tester);
      expect(capsule, findsOneWidget);
      // ...and with following off there is nothing to resume at all.
      await openList(tester);
      await tester.tap(row);
      await later(tester);
      await closeList(tester);
      expect(capsule, findsNothing);
      await leavePage(tester);
    });

    testWidgets('says the same in Chinese', (tester) async {
      final env = await openGroup(tester, settings: zh);
      env.room.simulateHolder(idOf(env.session, 'Mira'));
      env.room.simulateHolderPosition(at(2, 0.5, 0.5));
      await tester.pump(ms(450));
      await tester.pump();
      expect(find.text('跟随 Mira 到显示器 2'), findsOneWidget);
      await pickDisplay(tester, 'Display 1', row: '显示器');
      env.room.simulateHolderPosition(at(2, 0.4, 0.5));
      await tester.pump(ms(900));
      await later(tester);
      expect(find.text('已暂停跟随 Mira'), findsOneWidget);
      expect(find.text('恢复跟随'), findsOneWidget);
      await openList(tester);
      expect(find.text('跟随操作者'), findsOneWidget);
      expect(find.text('已暂停，你手动调整了画面'), findsOneWidget);
      expect(find.text('恢复'), findsOneWidget);
      await leavePage(tester);
    });

    testWidgets('fits a small phone with large text, the row paused and the capsule up', (
      tester,
    ) async {
      final env = await openGroup(tester, size: kSmallPhone, textScale: 1.6);
      env.room.simulateHolder(idOf(env.session, 'Mira'));
      await tester.pump(ms(300));
      await pickDisplay(tester, 'Display 2');
      env.room.simulateHolderPosition(at(1, 0.5, 0.5));
      await tester.pump(ms(900));
      await later(tester);
      expect(capsule, findsOneWidget);
      expect(tester.takeException(), isNull);
      await openList(tester);
      expect(resumeInRow, findsOneWidget);
      expect(tester.takeException(), isNull);
      await leavePage(tester);
    });
  });
}
