import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/collaboration/collaboration_live.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/features/session/video_geometry.dart';

import '_collab_harness.dart';

const _pill = ValueKey('follow-pill');
const _pillResume = ValueKey('follow-pill-resume');

/// A point of display [display], as fractions of it. Display 1 is 1920 by 1080
/// pixels, display 2 is 1440 by 900; the window shows 1100 by 720 of them.
CollaborationPoint _at(double x, double y, [int display = 1]) =>
    CollaborationPoint(displayId: display, x: x, y: y);

/// A session with the viewer and two others, Mia operating at [start].
(CollabSession, int) _scene(CollaborationPoint start) {
  final s = CollabSession();
  final mia = s.mockCollaboration.simulateJoin('Mia Chen', platform: CollaborationPlatform.windows);
  s.mockCollaboration.simulateJoin('Ben Okafor', platform: CollaborationPlatform.macos);
  s.mockCollaboration
    ..simulateHolder(mia)
    ..simulateHolderPosition(start);
  return (s, mia);
}

/// Opens the page with the picture at its own size, so that it scrolls.
Future<CollabSession> _pump(
  WidgetTester tester,
  CollabSession s, {
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  SessionViewState.of(s).scaleMode = VideoScaleMode.original;
  await pumpCollabPage(tester, session: s, brightness: brightness, locale: locale);
  return s;
}

ScrollPosition _horizontal(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.right),
    )
    .position;

ScrollPosition _vertical(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down),
    )
    .position;

/// Moves the operator and lets [time] pass in frames of [frame].
Future<void> _move(
  WidgetTester tester,
  CollabSession s,
  CollaborationPoint to, {
  int time = 0,
  int frame = 16,
}) async {
  s.mockCollaboration.simulateHolderPosition(to);
  await tester.pump();
  await tester.pump();
  for (var passed = 0; passed < time; passed += frame) {
    await tester.pump(Duration(milliseconds: frame));
  }
}

Future<void> _finish(WidgetTester tester) => tester.pump(const Duration(seconds: 6));

void main() {
  group('the picture at its own size', () {
    testWidgets('glides to bring the cursor back when it nears the edge', (tester) async {
      final (s, _) = _scene(_at(0.2, 0.3));
      await _pump(tester, s);
      final h = _horizontal(tester);
      expect(h.maxScrollExtent, 820);
      expect(h.pixels, 0);

      // 1727 pixels in: the cursor would be at the edge of what is shown.
      await _move(tester, s, _at(0.9, 0.3));
      await tester.pump(const Duration(milliseconds: 16));
      const goal = 1727 - 1100 * 0.85;
      var last = h.pixels;
      final seen = <double>[];
      for (var i = 0; i < 80; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        // Steady steps, not a jump, and never backwards.
        expect(h.pixels, greaterThanOrEqualTo(last));
        expect(h.pixels - last, lessThan(goal / 4));
        last = h.pixels;
        seen.add(h.pixels);
      }
      expect(seen.first, greaterThan(0));
      expect(seen.first, lessThan(goal / 2));
      expect(h.pixels, closeTo(goal, 1));
      await _finish(tester);
    });

    testWidgets('closes the way with a time constant of about 150 milliseconds', (tester) async {
      final (s, _) = _scene(_at(0.2, 0.3));
      await _pump(tester, s);
      final h = _horizontal(tester);
      await _move(tester, s, _at(0.9, 0.3));
      // The first frame only starts the clock.
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 16));
      const goal = 1727 - 1100 * 0.85;
      final start = h.pixels;
      await tester.pump(const Duration(milliseconds: 150));
      // After one time constant what is left is a third.
      final left = (goal - h.pixels) / (goal - start);
      expect(left, closeTo(math.exp(-1), 0.04));
      await _finish(tester);
    });

    testWidgets('moves the same way on a slow screen and a fast one', (tester) async {
      Future<double> after(int frame) async {
        final (s, _) = _scene(_at(0.2, 0.3));
        await _pump(tester, s);
        await _move(tester, s, _at(0.9, 0.3));
        // The frame of the move started the clock; then 300 milliseconds pass.
        for (var passed = 0; passed < 300; passed += frame) {
          await tester.pump(Duration(milliseconds: frame));
        }
        final at = _horizontal(tester).pixels;
        await _finish(tester);
        await tester.pumpWidget(const SizedBox());
        return at;
      }

      const goal = 1727 - 1100 * 0.85;
      final expected = goal * (1 - math.exp(-0.3 / 0.15));
      expect(await after(10), closeTo(expected, 3));
      expect(await after(50), closeTo(expected, 3));
    });

    testWidgets('leaves the view alone while the cursor is in the middle of it', (tester) async {
      final (s, _) = _scene(_at(0.2, 0.3));
      await _pump(tester, s);
      final h = _horizontal(tester);
      final v = _vertical(tester);
      // x between 15 % and 85 % of 1100 pixels, y between 15 % and 85 % of 720.
      for (final p in [_at(0.3, 0.3), _at(0.4, 0.4), _at(0.45, 0.5), _at(0.2, 0.2)]) {
        await _move(tester, s, p, time: 300);
        expect(h.pixels, 0, reason: '$p.x');
        expect(v.pixels, 0, reason: '$p.y');
      }
      await _finish(tester);
    });

    testWidgets('and follows down as well as across', (tester) async {
      final (s, _) = _scene(_at(0.2, 0.3));
      await _pump(tester, s);
      expect(_vertical(tester).maxScrollExtent, 360);
      await _move(tester, s, _at(0.2, 0.8), time: 1500);
      // 863 pixels down, kept 15 % from the foot of 720.
      expect(_vertical(tester).pixels, closeTo(863 - 720 * 0.85, 1));
      expect(_horizontal(tester).pixels, 0);
      await _finish(tester);
    });

    testWidgets('does not take its own moves for the viewer\'s', (tester) async {
      final (s, _) = _scene(_at(0.2, 0.3));
      await _pump(tester, s);
      await _move(tester, s, _at(0.9, 0.9), time: 1500);
      expect(_horizontal(tester).pixels, greaterThan(0));
      expect(CollaborationLive.of(s)!.follow.paused, isFalse);
      await _move(tester, s, _at(0.05, 0.05), time: 1500);
      expect(_horizontal(tester).pixels, 0);
      expect(CollaborationLive.of(s)!.follow.paused, isFalse);
      await _finish(tester);
    });

    testWidgets('stops when the viewer drags a scrollbar, and says so', (tester) async {
      final (s, _) = _scene(_at(0.2, 0.3));
      await _pump(tester, s);
      final follow = CollaborationLive.of(s)!.follow;
      final h = _horizontal(tester);
      // What a scrollbar does to the position.
      h.jumpTo(300);
      await tester.pump();
      expect(follow.paused, isTrue);
      // The cursor is still in view: nothing to offer yet.
      expect(find.byKey(_pill), findsNothing);

      await _move(tester, s, _at(0.9, 0.9), time: 600);
      expect(h.pixels, 300);
      expect(follow.paused, isTrue);
      // Now it is out of view, and resuming brings it back.
      expect(find.byKey(_pill), findsOneWidget);
      expect(find.text('Paused following Mia Chen'), findsOneWidget);

      await tester.tap(find.byKey(_pillResume));
      await tester.pump();
      await tester.pump();
      expect(follow.paused, isFalse);
      await tester.pump(const Duration(milliseconds: 1200));
      expect(h.pixels, closeTo(1727 - 1100 * 0.85, 1));
      expect(find.byKey(_pill), findsNothing);
      await _finish(tester);
    });

    testWidgets('stops when the viewer rests the pointer at the edge', (tester) async {
      final (s, _) = _scene(_at(0.2, 0.3));
      await _pump(tester, s);
      final follow = CollaborationLive.of(s)!.follow;
      final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await g.addPointer(location: const Offset(500, 300));
      addTearDown(g.removePointer);
      await g.moveTo(const Offset(1098, 300));
      await tester.pump(const Duration(milliseconds: 200));
      expect(_horizontal(tester).pixels, greaterThan(0));
      expect(follow.paused, isTrue);
      await g.moveTo(const Offset(500, 300));
      await tester.pump(const Duration(milliseconds: 100));
      await _finish(tester);
    });

    testWidgets('offers to resume only while the cursor is out of sight', (tester) async {
      final (s, _) = _scene(_at(0.5, 0.5));
      await _pump(tester, s);
      _horizontal(tester).jumpTo(200);
      await tester.pump();
      await tester.pump();
      // 960 pixels: in the window of 200 to 1300.
      expect(find.byKey(_pill), findsNothing);
      await _move(tester, s, _at(0.05, 0.5), time: 100);
      expect(find.byKey(_pill), findsOneWidget);
      // Back in sight: the offer goes.
      await _move(tester, s, _at(0.4, 0.5), time: 500);
      expect(find.byKey(_pill), findsNothing);
      await _finish(tester);
    });

    testWidgets('does not follow while the viewer operates, or while nobody does', (tester) async {
      final (s, mia) = _scene(_at(0.2, 0.3));
      await _pump(tester, s);
      final h = _horizontal(tester);
      s.mockCollaboration.simulateHolder(s.selfId);
      await _move(tester, s, _at(0.9, 0.9), time: 600);
      expect(h.pixels, 0);
      s.mockCollaboration.simulateHolder(null);
      await _move(tester, s, _at(0.8, 0.8), time: 600);
      expect(h.pixels, 0);
      s.mockCollaboration.simulateHolder(mia);
      await _move(tester, s, _at(0.9, 0.9), time: 1500);
      expect(h.pixels, greaterThan(0));
      await _finish(tester);
    });

    testWidgets('does not follow with following off', (tester) async {
      final (s, _) = _scene(_at(0.2, 0.3));
      await _pump(tester, s);
      await s.sessionCollaboration.setFollowOperator(false);
      await _move(tester, s, _at(0.9, 0.9), time: 600);
      expect(_horizontal(tester).pixels, 0);
      await _finish(tester);
    });

    testWidgets('after following to another display, starts at the cursor there', (tester) async {
      final (s, _) = _scene(_at(0.2, 0.3));
      await _pump(tester, s);
      await _move(tester, s, _at(0.9, 0.5, 2), time: 500);
      expect(s.activeDisplayId, 2);
      // The 1440 by 900 display, the cursor at 1295 by 450: out to the right the
      // view starts at the far end, and down it was in sight already.
      expect(_horizontal(tester).maxScrollExtent, 340);
      expect(_horizontal(tester).pixels, 340);
      expect(_vertical(tester).pixels, 0);
      expect(CollaborationLive.of(s)!.follow.paused, isFalse);
      await _finish(tester);
    });

    testWidgets('has nothing to move while the picture is fitted into the window', (tester) async {
      final (s, _) = _scene(_at(0.2, 0.3));
      SessionViewState.of(s).scaleMode = VideoScaleMode.fit;
      await pumpCollabPage(tester, session: s);
      await _move(tester, s, _at(0.9, 0.9), time: 600);
      expect(find.byType(Scrollbar), findsNothing);
      expect(CollaborationLive.of(s)!.follow.paused, isFalse);
      expect(find.byKey(_pill), findsNothing);
      await _finish(tester);
    });

    testWidgets('with reduced motion goes to the cursor once, not with every sample', (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        disableAnimations: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final (s, _) = _scene(_at(0.2, 0.3));
      await _pump(tester, s);
      final h = _horizontal(tester);
      var moves = 0;
      h.addListener(() => moves++);

      // Past the edge: there it goes, at once, with no frames in between.
      await _move(tester, s, _at(0.9, 0.3));
      expect(h.pixels, 820);
      expect(moves, 1);
      // Wandering about in the middle moves nothing, and so does staying.
      for (final x in [0.88, 0.86, 0.89, 0.9, 0.87]) {
        await _move(tester, s, _at(x, 0.3));
      }
      expect(moves, 1);
      await tester.pump(const Duration(seconds: 1));
      expect(moves, 1);
      // Going back past the other edge moves it once more.
      await _move(tester, s, _at(0.1, 0.3));
      expect(h.pixels, 0);
      expect(moves, 2);
      await _finish(tester);
    });

    testWidgets('looks the same in the dark and in Chinese', (tester) async {
      final (s, _) = _scene(_at(0.5, 0.5));
      await _pump(tester, s, brightness: Brightness.dark, locale: const Locale('zh'));
      _horizontal(tester).jumpTo(200);
      await tester.pump();
      await _move(tester, s, _at(0.05, 0.5), time: 100);
      expect(find.text('已暂停跟随 Mia Chen'), findsOneWidget);
      expect(find.text('恢复跟随'), findsOneWidget);
      await _finish(tester);
    });
  });
}
