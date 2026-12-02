import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RendererBinding;
import 'package:flutter/services.dart' show SystemMouseCursor, SystemMouseCursors;
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/collaboration/collaboration_live.dart';
import 'package:kubedesk_desktop/features/collaboration/collaboration_overlay.dart';
import 'package:kubedesk_desktop/features/session/native_cursor.dart';
import 'package:kubedesk_desktop/features/session/remote_video_view.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';

import '../session/_harness.dart';
import '_collab_harness.dart';

CollaborationPoint _at(double x, double y, [int display = 1]) =>
    CollaborationPoint(displayId: display, x: x, y: y);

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

/// Moves the clock of the pointers and the frames together, in steps.
Future<void> _advance(WidgetTester tester, TestClock clock, Duration time) async {
  for (var left = time; left > Duration.zero;) {
    final step = left < const Duration(milliseconds: 100)
        ? left
        : const Duration(milliseconds: 100);
    clock.now += step;
    await tester.pump(step);
    left -= step;
  }
}

Finder _pointer(int id) => find.byKey(ValueKey('collab-pointer-$id'));

void main() {
  group('another person\'s pointer', () {
    testWidgets('is an arrow with the name, where that person points', (tester) async {
      final (s, ids) = _group(2);
      final clock = TestClock();
      await pumpCollabPage(tester, session: s, clock: clock);
      expect(_pointer(ids[0]), findsNothing);
      s.mockCollaboration.simulatePointer(ids[0], _at(0.5, 0.5));
      await settle(tester);
      expect(_pointer(ids[0]), findsOneWidget);
      expect(
        find.descendant(of: _pointer(ids[0]), matching: find.text('Mia Chen')),
        findsOneWidget,
      );
      // The middle of the picture: the picture is fitted into the window.
      final view = tester.getRect(find.byType(RemoteVideoView));
      expect(tester.getTopLeft(_pointer(ids[0])).dx, closeTo(view.center.dx, 2));
      expect(tester.getTopLeft(_pointer(ids[0])).dy, closeTo(view.center.dy, 2));
      // Another person has another one.
      s.mockCollaboration.simulatePointer(ids[1], _at(0.25, 0.25));
      await settle(tester);
      expect(_pointer(ids[1]), findsOneWidget);
      await _advance(tester, clock, const Duration(seconds: 5));
    });

    testWidgets('glides between the positions that arrive, and does not jump', (tester) async {
      final (s, ids) = _group(1);
      final clock = TestClock();
      await pumpCollabPage(tester, session: s, clock: clock);
      s.mockCollaboration.simulatePointer(ids[0], _at(0.2, 0.2));
      await _advance(tester, clock, const Duration(milliseconds: 100));
      final from = tester.getTopLeft(_pointer(ids[0]));
      s.mockCollaboration.simulatePointer(ids[0], _at(0.8, 0.8));
      await _advance(tester, clock, const Duration(milliseconds: 16));
      await _advance(tester, clock, const Duration(milliseconds: 16));
      final between = tester.getTopLeft(_pointer(ids[0]));
      expect(between.dx, greaterThan(from.dx));
      await _advance(tester, clock, const Duration(milliseconds: 500));
      final to = tester.getTopLeft(_pointer(ids[0]));
      // It got there, and on the way it was somewhere in between.
      expect(between.dx, lessThan(to.dx - 20));
      expect(to.dx - from.dx, closeTo(0.6 * 1100, 4));
      await _advance(tester, clock, const Duration(seconds: 5));
    });

    testWidgets('fades after three seconds without moving, and comes back when it moves', (
      tester,
    ) async {
      final (s, ids) = _group(1);
      final clock = TestClock();
      await pumpCollabPage(tester, session: s, clock: clock);
      s.mockCollaboration.simulatePointer(ids[0], _at(0.4, 0.4));
      await _advance(tester, clock, const Duration(milliseconds: 100));
      double opacity() => tester
          .widget<Opacity>(find.descendant(of: _pointer(ids[0]), matching: find.byType(Opacity)))
          .opacity;
      await _advance(tester, clock, const Duration(milliseconds: 2700));
      expect(opacity(), 1);
      await _advance(tester, clock, const Duration(milliseconds: 400));
      // The fade has begun.
      expect(opacity(), lessThan(1));
      expect(opacity(), greaterThan(0));
      await _advance(tester, clock, const Duration(milliseconds: 500));
      expect(_pointer(ids[0]), findsNothing);
      // A move brings it back at once.
      s.mockCollaboration.simulatePointer(ids[0], _at(0.5, 0.5));
      await _advance(tester, clock, const Duration(milliseconds: 100));
      expect(_pointer(ids[0]), findsOneWidget);
      expect(opacity(), 1);
      await _advance(tester, clock, const Duration(seconds: 5));
    });

    testWidgets('goes when the person leaves, or hides it', (tester) async {
      final (s, ids) = _group(2);
      final clock = TestClock();
      await pumpCollabPage(tester, session: s, clock: clock);
      s.mockCollaboration.simulatePointer(ids[0], _at(0.4, 0.4));
      s.mockCollaboration.simulatePointer(ids[1], _at(0.6, 0.4));
      await settle(tester);
      s.mockCollaboration.simulatePointer(ids[0], null);
      await settle(tester);
      expect(_pointer(ids[0]), findsNothing);
      expect(_pointer(ids[1]), findsOneWidget);
      s.mockCollaboration.simulateLeave(ids[1]);
      await settle(tester);
      expect(_pointer(ids[1]), findsNothing);
      await _advance(tester, clock, const Duration(seconds: 5));
    });

    testWidgets('on a display that is not shown is told about at the edge of the picture', (
      tester,
    ) async {
      final (s, ids) = _group(2);
      final clock = TestClock();
      await pumpCollabPage(tester, session: s, clock: clock);
      s.mockCollaboration.simulatePointer(ids[0], _at(0.5, 0.5, 2));
      s.mockCollaboration.simulatePointer(ids[1], _at(0.5, 0.5, 1));
      await settle(tester);
      // The one on the shown display is a pointer; the other is a note.
      expect(_pointer(ids[0]), findsNothing);
      expect(find.byKey(ValueKey('collab-edge-${ids[0]}')), findsOneWidget);
      expect(find.text('Mia Chen on display 2'), findsOneWidget);
      expect(find.byKey(ValueKey('collab-edge-${ids[1]}')), findsNothing);
      // Display 2 lies to the right of display 1: the note is on that side.
      final view = tester.getRect(find.byType(RemoteVideoView));
      expect(
        tester.getCenter(find.byKey(ValueKey('collab-edge-${ids[0]}'))).dx,
        greaterThan(view.center.dx),
      );
      await _advance(tester, clock, const Duration(seconds: 5));
    });

    testWidgets('is not drawn while one person is alone', (tester) async {
      final s = CollabSession();
      final clock = TestClock();
      await pumpCollabPage(tester, session: s, clock: clock);
      s.mockCollaboration.simulatePointer(0, _at(0.5, 0.5));
      await settle(tester);
      expect(find.byType(NameFlag), findsNothing);
    });
  });

  group('a signal', () {
    testWidgets('is two rings and the name where somebody clicked, and is gone after a moment', (
      tester,
    ) async {
      final (s, ids) = _group(2);
      final clock = TestClock();
      await pumpCollabPage(tester, session: s, clock: clock);
      s.mockCollaboration.simulateSignal(ids[0], _at(0.5, 0.5));
      await settle(tester);
      expect(find.byKey(const ValueKey('collab-ripple-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('ripple-rings')), findsOneWidget);
      await _advance(tester, clock, const Duration(milliseconds: 300));
      // The middle of it: the rings spread and the name is up.
      expect(find.text('Mia Chen'), findsOneWidget);
      expect(find.byKey(const ValueKey('collab-ripple-1')), findsOneWidget);
      await _advance(tester, clock, const Duration(milliseconds: 700));
      expect(find.byKey(const ValueKey('collab-ripple-1')), findsNothing);
      expect(find.text('Mia Chen'), findsNothing);
    });

    testWidgets('is a still ring that fades where the system asks for less motion', (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        disableAnimations: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final (s, ids) = _group(2);
      final clock = TestClock();
      await pumpCollabPage(tester, session: s, clock: clock);
      s.mockCollaboration.simulateSignal(ids[1], _at(0.3, 0.6));
      await settle(tester);
      expect(find.byKey(const ValueKey('ripple-still')), findsOneWidget);
      expect(find.byKey(const ValueKey('ripple-rings')), findsNothing);
      await _advance(tester, clock, const Duration(seconds: 1));
      expect(find.byKey(const ValueKey('collab-ripple-1')), findsNothing);
    });

    testWidgets('of this viewer\'s own click comes back with its name and colour', (tester) async {
      final (s, _) = _group(2);
      final clock = TestClock();
      await pumpCollabPage(tester, session: s, clock: clock);
      s.mockCollaboration.simulateSignal(s.selfId, _at(0.4, 0.4));
      await settle(tester);
      await _advance(tester, clock, const Duration(milliseconds: 300));
      expect(find.text('Sam Rivera'), findsOneWidget);
      await _advance(tester, clock, const Duration(seconds: 1));
    });

    testWidgets('on another display is not drawn here', (tester) async {
      final (s, ids) = _group(2);
      final clock = TestClock();
      await pumpCollabPage(tester, session: s, clock: clock);
      s.mockCollaboration.simulateSignal(ids[0], _at(0.5, 0.5, 2));
      await settle(tester);
      expect(find.byKey(const ValueKey('collab-ripple-1')), findsNothing);
    });

    testWidgets('says the name once: the pointer leaves it to the ripple while it lasts', (
      tester,
    ) async {
      final (s, ids) = _group(2);
      final clock = TestClock();
      await pumpCollabPage(tester, session: s, clock: clock);
      s.mockCollaboration.simulatePointer(ids[0], _at(0.5, 0.5));
      await _advance(tester, clock, const Duration(milliseconds: 100));
      expect(find.text('Mia Chen'), findsOneWidget);
      s.mockCollaboration.simulateSignal(ids[0], _at(0.5, 0.5));
      await _advance(tester, clock, const Duration(milliseconds: 100));
      await _advance(tester, clock, const Duration(milliseconds: 200));
      expect(find.text('Mia Chen'), findsOneWidget);
      expect(find.byKey(const ValueKey('collab-ripple-1')), findsOneWidget);
      await _advance(tester, clock, const Duration(milliseconds: 800));
      // The ripple is over; the pointer carries the name again.
      expect(find.byKey(const ValueKey('collab-ripple-1')), findsNothing);
      expect(find.text('Mia Chen'), findsOneWidget);
      await _advance(tester, clock, const Duration(seconds: 5));
    });
  });

  group('the name beside the real cursor', () {
    Finder tag(int id) => find.byKey(ValueKey('collab-cursor-tag-$id'));

    testWidgets('says whose it is while somebody else operates, and follows it', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0]);
      await pumpCollabPage(tester, session: s);
      expect(tag(ids[0]), findsOneWidget);
      expect(find.descendant(of: tag(ids[0]), matching: find.text('Mia Chen')), findsOneWidget);
      final before = tester.getTopLeft(tag(ids[0]));
      s.sendMouseMove(1500, 800);
      await settle(tester);
      final after = tester.getTopLeft(tag(ids[0]));
      expect(after.dx, greaterThan(before.dx));
      expect(after.dy, greaterThan(before.dy));
      // It hangs to the lower right of the cursor, clear of the tip.
      final view = tester.getRect(find.byType(RemoteVideoView));
      final scale = view.width / 1920;
      final tip = Offset(
        view.left + 1500 * scale,
        view.top + (view.height - 1080 * scale) / 2 + 800 * scale,
      );
      expect(after.dx, greaterThan(tip.dx));
      expect(after.dy, greaterThan(tip.dy));
    });

    testWidgets('names the person at the computer while they use it', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0]);
      await pumpCollabPage(tester, session: s);
      s.mockCollaboration.simulateLocalActivity(duration: const Duration(seconds: 10));
      await settle(tester);
      expect(
        find.descendant(of: find.byType(NameFlag), matching: find.text('This computer')),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 11));
    });

    testWidgets('is not drawn while this viewer operates, nor while nobody does', (tester) async {
      final (s, ids) = _group(2);
      await pumpCollabPage(tester, session: s);
      expect(find.byType(NameFlag), findsNothing);
      s.mockCollaboration.simulateHolder(s.selfId);
      await settle(tester);
      expect(find.byType(NameFlag), findsNothing);
      s.mockCollaboration.simulateHolder(ids[0]);
      await settle(tester);
      expect(tag(ids[0]), findsOneWidget);
    });

    testWidgets('is not drawn while one person is alone', (tester) async {
      final s = CollabSession();
      s.mockCollaboration.simulateHolder(s.selfId);
      await pumpCollabPage(tester, session: s);
      expect(find.byType(NameFlag), findsNothing);
    });
  });

  group('this viewer\'s own pointer', () {
    late CollabNativeCursor native;

    setUp(() {
      native = CollabNativeCursor();
      NativeCursor.instance = native;
    });
    tearDown(() => NativeCursor.instance = const TextureNativeCursor());

    const display = RemoteDisplay(
      id: 1,
      name: 'Display 1',
      width: 2000,
      height: 1000,
      scale: 2,
      primary: true,
    );
    const window = Size(1000, 500);

    Future<(CollabFake, List<int>)> open(
      WidgetTester tester, {
      required int others,
      bool follow = false,
    }) async {
      final s = CollabFake(displays: const [display])..cursorFollow = follow;
      final ids = [for (var i = 0; i < others; i++) s.room.simulateJoin('Person $i')];
      final arrow = await testImage(tester, 12, 20);
      s.emitCursor(
        RemoteCursor(shape: arrow, position: const Offset(100, 100), displayId: 1),
      );
      await pumpSession(
        tester,
        SessionPage(session: s),
        size: window,
        controls: FakeWindowControls(),
      );
      await tester.pump();
      return (s, ids);
    }

    Future<TestGesture> mouse(WidgetTester tester, Offset at) async {
      final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await g.addPointer(location: at);
      addTearDown(g.removePointer);
      await g.moveTo(at);
      await tester.pump();
      return g;
    }

    SystemMouseCursor? local() =>
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1) as SystemMouseCursor?;

    testWidgets('is hidden over the picture while it stands in for the remote cursor, as before', (
      tester,
    ) async {
      await open(tester, others: 0);
      await mouse(tester, const Offset(500, 250));
      expect(local(), SystemMouseCursors.none);
    });

    testWidgets('stays the system pointer while somebody else operates', (tester) async {
      final (s, ids) = await open(tester, others: 1);
      await mouse(tester, const Offset(500, 250));
      // Alone with one other: this viewer is not one of several yet.
      expect(ids, hasLength(1));
      s.room.simulateJoin('Person 9');
      await tester.pump();
      await tester.pump();
      s.room.simulateHolder(ids[0]);
      await tester.pump();
      await tester.pump();
      expect(local(), SystemMouseCursors.basic);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('is hidden again when this viewer takes control', (tester) async {
      final (s, ids) = await open(tester, others: 2);
      await mouse(tester, const Offset(500, 250));
      s.room.simulateHolder(ids[0]);
      await tester.pump();
      await tester.pump();
      expect(local(), SystemMouseCursors.basic);
      s.room.simulateHolder(s.selfId);
      await tester.pump();
      await tester.pump();
      expect(local(), SystemMouseCursors.none);
    });

    testWidgets('with cursor follow does not take the remote shape while it is not operating', (
      tester,
    ) async {
      final (s, ids) = await open(tester, others: 2, follow: true);
      s.room.simulateHolder(s.selfId);
      await tester.pump();
      await tester.pump();
      final g = await mouse(tester, const Offset(500, 250));
      expect(native.shown, 1);
      s.room.simulateHolder(ids[0]);
      await tester.pump();
      await tester.pump();
      // The shape is given back, and a move does not ask for it again.
      expect(native.restored, greaterThanOrEqualTo(1));
      final shown = native.shown;
      await g.moveTo(const Offset(520, 260));
      await g.moveTo(const Offset(540, 270));
      await tester.pump();
      expect(native.shown, shown);
      // Taking control brings the shape back.
      s.room.simulateHolder(s.selfId);
      await tester.pump();
      await tester.pump();
      expect(native.shown, shown + 1);
    });

    testWidgets('does not make the host\'s cursor, drawn where somebody else put it, vanish', (
      tester,
    ) async {
      final (s, ids) = await open(tester, others: 2, follow: true);
      s.room.simulateHolder(ids[0]);
      await tester.pump();
      await tester.pump();
      s.emitCursor(
        RemoteCursor(
          shape: await testImage(tester, 12, 20),
          position: const Offset(800, 400),
          displayId: 1,
          movedExternally: true,
        ),
      );
      await tester.pump();
      final g = await mouse(tester, const Offset(500, 250));
      await g.moveTo(const Offset(520, 260));
      await tester.pump(const Duration(milliseconds: 50));
      // A move that goes nowhere leaves the operator's cursor where it is drawn.
      final painter = tester.renderObject(
        find.byWidgetPredicate(
          (w) => w is CustomPaint && '${w.painter.runtimeType}' == '_CursorPainter',
        ),
      );
      expect(painter, paints..drawImageRect(destination: const Rect.fromLTRB(400, 200, 409, 215)));
    });
  });

  group('a picture that sends no input', () {
    const display = RemoteDisplay(
      id: 1,
      name: 'Display 1',
      width: 2000,
      height: 1000,
      scale: 2,
      primary: true,
    );
    const window = Size(1000, 500);

    Future<(CollabFake, TestClock)> open(WidgetTester tester, {bool viewOnly = true}) async {
      final s = CollabFake(displays: const [display]);
      s.room.simulateJoin('Mia Chen');
      s.room.simulateJoin('Ben Okafor');
      final clock = TestClock();
      CollaborationLive.of(s, clock: clock.call);
      if (viewOnly) await s.setViewOnly(true);
      await pumpSession(
        tester,
        SessionPage(session: s),
        size: window,
        controls: FakeWindowControls(),
      );
      await tester.pump();
      await tester.pump();
      return (s, clock);
    }

    Future<TestGesture> mouse(WidgetTester tester, Offset at) async {
      final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await g.addPointer(location: at);
      addTearDown(g.removePointer);
      await g.moveTo(at);
      await tester.pump();
      return g;
    }

    testWidgets(
      'still points: where the pointer is goes to the others, at most 30 times a second',
      (
        tester,
      ) async {
        final (s, clock) = await open(tester);
        final g = await mouse(tester, const Offset(250, 125));
        expect(s.spy.log, ['pointer 1 0.25,0.25']);
        // Quick moves are not all sent...
        await g.moveTo(const Offset(300, 150));
        await g.moveTo(const Offset(350, 175));
        await tester.pump();
        expect(s.spy.count('pointer'), 1);
        // ...the next one after a thirtieth of a second is.
        clock.now += const Duration(milliseconds: 40);
        await g.moveTo(const Offset(500, 250));
        await tester.pump();
        expect(s.spy.log.last, 'pointer 1 0.50,0.50');
        expect(s.spy.count('pointer'), 2);
        // Nothing goes to the other computer as input.
        expect(s.count('move'), 0);
      },
    );

    testWidgets('signals with a click, and hides the pointer when it leaves', (tester) async {
      final (s, _) = await open(tester);
      final g = await mouse(tester, const Offset(250, 125));
      await g.down(const Offset(250, 125));
      await g.up();
      await tester.pump();
      expect(s.spy.log, contains('signal 1 0.25,0.25'));
      await g.moveTo(const Offset(2000, 2000));
      await tester.pump();
      expect(s.spy.log.last, 'hide');
      expect(s.count('button'), 0);
    });

    testWidgets('does not do any of it while input goes to the other computer', (tester) async {
      final (s, _) = await open(tester, viewOnly: false);
      final g = await mouse(tester, const Offset(250, 125));
      await g.moveTo(const Offset(300, 150));
      await g.down(const Offset(300, 150));
      await g.up();
      await tester.pump();
      expect(s.spy.count('pointer'), 0);
      expect(s.spy.count('signal'), 0);
      expect(s.count('move'), greaterThan(0));
    });

    testWidgets('does not send a pointer while one person is alone', (tester) async {
      final s = CollabFake(displays: const [display]);
      await s.setViewOnly(true);
      await pumpSession(
        tester,
        SessionPage(session: s),
        size: window,
        controls: FakeWindowControls(),
      );
      await tester.pump();
      await mouse(tester, const Offset(250, 125));
      expect(s.spy.log, isEmpty);
    });
  });
}
