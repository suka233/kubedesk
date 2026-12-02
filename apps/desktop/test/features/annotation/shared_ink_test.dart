import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/annotation/annotation_live.dart';
import 'package:kubedesk_desktop/features/annotation/shared_ink.dart';
import 'package:kubedesk_desktop/features/collaboration/collaboration_live.dart';
import 'package:kubedesk_desktop/features/collaboration/participant_style.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';

import '../collaboration/_collab_harness.dart';
import '../session/_harness.dart';
import '_annotation_fakes.dart';

// The first palette colours as they are drawn on the other computer's picture:
// the light fills, the same for every viewer.
const _blue = Color(0xFF2563EB);
const _orange = Color(0xFFBA5209);
const _green = Color(0xFF16803C);

final _shared = find.byKey(const ValueKey('shared-ink'));
final _clear = find.byKey(const ValueKey('annotate-clear'));
final _clearMine = find.byKey(const ValueKey('annotate-clear-mine'));
final _clearAll = find.byKey(const ValueKey('annotate-clear-all'));
final _button = find.byKey(const ValueKey('annotate-toolbar-button'));

/// Any name beside a mark.
final _anyTag = find.byWidgetPredicate((w) {
  final key = w.key;
  return key is ValueKey<String> && key.value.startsWith('ink-author-');
});

/// The layer of the finished marks of the other people.
RenderObject _settled(WidgetTester tester) => tester.renderObject(
  find.descendant(of: _shared, matching: find.byType(CustomPaint)).first,
);

AnnotationStyle _style(int colorIndex, {AnnotationTool tool = AnnotationTool.pen, int fade = 0}) =>
    AnnotationStyle(
      tool: tool,
      rgba: participantInkRgba(colorIndex),
      widthPx: 8,
      fadeAfter: Duration(seconds: fade),
    );

/// One stroke of [person], finished unless [finish] is false.
int _stroke(
  CollabSession s,
  int person,
  List<Offset> points, {
  bool finish = true,
  int fade = 0,
}) {
  final colour = s.mockCollaboration.state.byId(person)!.colorIndex;
  final id = s.mockSharedAnnotations.simulateStart(
    person,
    displayId: 1,
    style: _style(colour, fade: fade),
    point: AnnotationPoint(points.first.dx, points.first.dy),
  );
  s.mockSharedAnnotations.simulatePoints(person, id, [
    for (final p in points.skip(1)) AnnotationPoint(p.dx, p.dy),
  ]);
  if (finish) s.mockSharedAnnotations.simulateEnd(person, id);
  return id;
}

const _line = [Offset(0.2, 0.3), Offset(0.4, 0.35), Offset(0.6, 0.3)];

/// A session with [names] already in it, a test clock for the names beside the
/// marks, and its page drawn.
Future<(CollabSession, List<int>, TestClock)> _open(
  WidgetTester tester, {
  List<String> names = const ['Mia Chen', '林悦'],
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.light,
  void Function(CollabSession session, List<int> ids)? before,
  bool pageToo = true,
}) async {
  final clock = TestClock();
  final s = CollabSession();
  final ids = [for (final name in names) s.mockCollaboration.simulateJoin(name)];
  // What was there before the viewer came is on the board when they look at it.
  before?.call(s, ids);
  CollaborationLive.of(s, clock: clock.call);
  SharedInkLive.of(s, clock: clock.call);
  addTearDown(s.close);
  if (pageToo) {
    await pumpCollabPage(tester, session: s, clock: clock, locale: locale, brightness: brightness);
  }
  return (s, ids, clock);
}

/// Lets the notices and cards of the page run out, so that nothing is pending.
Future<void> _finish(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 40));
}

void main() {
  group('the marks of several people', () {
    testWidgets('are drawn in the colour each of them has', (tester) async {
      final (s, ids, _) = await _open(tester);
      _stroke(s, ids[0], _line);
      _stroke(s, ids[1], [const Offset(0.2, 0.6), const Offset(0.7, 0.62)]);
      await settle(tester);
      expect(
        _settled(tester),
        paints
          ..path(color: _orange)
          ..path(color: _green),
      );
    });

    testWidgets('are the same colour in the dark theme', (tester) async {
      final (s, ids, _) = await _open(tester, brightness: Brightness.dark);
      _stroke(s, ids[0], _line);
      await settle(tester);
      // The marks lie on the other computer's picture, not on this app's surface.
      expect(_settled(tester), paints..path(color: _orange));
    });

    testWidgets('a mark of the viewer is drawn by the viewer, not a second time', (tester) async {
      final (s, _, _) = await _open(tester);
      final mine = AnnotationLive.of(s)!..enter();
      mine
        ..beginStroke(const Offset(0.2, 0.3))
        ..extendStroke(const Offset(0.4, 0.35))
        ..endStroke();
      await tester.pump(const Duration(milliseconds: 100));
      // The mock sends it back as the computer does; it is not kept twice.
      expect(s.mockSharedAnnotations.snapshot, hasLength(1));
      expect(SharedInkLive.of(s)!.board.settled, isEmpty);
      expect(mine.board.settled, hasLength(1));
      expect(SharedInkLive.of(s)!.authors, isEmpty);
    });

    testWidgets('a mark that is being drawn grows, and the shapes keep their two ends', (
      tester,
    ) async {
      final (s, ids, _) = await _open(tester);
      final id = s.mockSharedAnnotations.simulateStart(
        ids[0],
        displayId: 1,
        style: _style(1, tool: AnnotationTool.rectangle),
        point: const AnnotationPoint(0.2, 0.2),
      );
      final board = SharedInkLive.of(s)!.board;
      await settle(tester);
      expect(board.lives, hasLength(1));
      for (var i = 1; i <= 5; i++) {
        s.mockSharedAnnotations.simulatePoints(ids[0], id, [AnnotationPoint(0.2 + i * 0.05, 0.4)]);
      }
      await settle(tester);
      expect(board.lives.single.points, hasLength(2));
      expect(board.lives.single.points.last.dx, closeTo(0.45, 1e-9));
      s.mockSharedAnnotations.simulateEnd(ids[0], id);
      await settle(tester);
      expect(board.lives, isEmpty);
      expect(board.settled, hasLength(1));
    });

    testWidgets('go when the computer says so: erased, or cleared by their owner', (tester) async {
      final (s, ids, _) = await _open(tester);
      final a = _stroke(s, ids[0], _line);
      _stroke(s, ids[1], _line);
      final board = SharedInkLive.of(s)!.board;
      await settle(tester);
      expect(board.settled, hasLength(2));
      s.mockSharedAnnotations.apply(SharedAnnotationRemoved(ids[0], [a]));
      await settle(tester);
      expect(board.settled.map((e) => e.participantId), [ids[1]]);
      s.mockSharedAnnotations.simulateClear(ids[1], all: false);
      await settle(tester);
      expect(board.settled, isEmpty);
    });

    testWidgets('fade after their delay, as the other computer fades them', (tester) async {
      final (s, ids, clock) = await _open(tester);
      final board = SharedInkLive.of(s)!.board;
      _stroke(s, ids[0], _line, fade: 2);
      await settle(tester);
      expect(board.opacityOf(board.settled.single), 1);
      clock.now += const Duration(milliseconds: 2200);
      await tester.pump(const Duration(milliseconds: 16));
      expect(board.opacityOf(board.settled.single), closeTo(0.5, 1e-6));
      clock.now += const Duration(milliseconds: 500);
      await tester.pump(const Duration(milliseconds: 16));
      expect(board.settled, isEmpty);
    });
  });

  group('a viewer who joins late', () {
    testWidgets('has the marks in the first frame, with no name beside them', (tester) async {
      final (s, ids, _) = await _open(
        tester,
        pageToo: false,
        before: (s, ids) {
          _stroke(s, ids[0], _line);
          _stroke(s, ids[1], [const Offset(0.2, 0.6), const Offset(0.7, 0.62)]);
          // One was still being drawn when this viewer came.
          _stroke(s, ids[1], [const Offset(0.3, 0.7), const Offset(0.4, 0.75)], finish: false);
        },
      );
      await pumpSession(
        tester,
        SessionPage(session: s),
        controls: FakeWindowControls(),
        size: const Size(1100, 720),
      );
      // The very first frame: nothing waits for a second one.
      expect(
        _settled(tester),
        paints
          ..path(color: _orange)
          ..path(color: _green),
      );
      expect(SharedInkLive.of(s)!.board.lives, hasLength(1));
      expect(_anyTag, findsNothing);
      expect(ids, hasLength(2));
    });

    testWidgets('has what is on the board at once, also in another window of the session', (
      tester,
    ) async {
      final (s, ids, _) = await _open(
        tester,
        pageToo: false,
        before: (s, ids) => _stroke(s, ids[0], _line),
      );
      await pumpSession(
        tester,
        SessionPage(session: s, displayId: 1),
        controls: FakeWindowControls(),
        size: const Size(900, 600),
      );
      expect(_settled(tester), paints..path(color: _orange));
      expect(ids, isNotEmpty);
    });

    testWidgets('a mark that is later told to come back with the display is not drawn wrongly', (
      tester,
    ) async {
      // The displays are not known yet: the mark waits instead of being drawn
      // where it does not belong, and appears once its display is there.
      final board = SharedInkBoard();
      board.start(
        SharedAnnotationStroke(
          strokeId: 1,
          participantId: 5,
          displayId: 1,
          style: _style(1),
          points: const [AnnotationPoint(0.1, 0.1), AnnotationPoint(0.5, 0.5)],
          endedAt: DateTime.now(),
        ),
      );
      expect(board.settled, isEmpty);
      expect(board.hasInk, isTrue);
      board.bindDisplays(const [RemoteDisplay(id: 1, name: 'D', width: 1920, height: 1080)]);
      expect(board.settled, hasLength(1));
      // And a display that is gone takes its marks with it.
      board.bindDisplays(const [RemoteDisplay(id: 2, name: 'E', width: 1920, height: 1080)]);
      expect(board.settled, isEmpty);
    });
  });

  group('the name of whoever draws', () {
    Finder tag(int id) => find.byKey(ValueKey('ink-author-$id'));

    testWidgets('is beside the mark while it is drawn and goes after it is done', (tester) async {
      final (s, ids, clock) = await _open(tester);
      final id = _stroke(s, ids[0], _line, finish: false);
      await settle(tester);
      expect(tag(ids[0]), findsOneWidget);
      expect(find.descendant(of: tag(ids[0]), matching: find.text('Mia Chen')), findsOneWidget);
      // It follows the tip of the mark.
      final before = tester.getTopLeft(tag(ids[0]));
      s.mockSharedAnnotations.simulatePoints(ids[0], id, [const AnnotationPoint(0.8, 0.6)]);
      await settle(tester);
      expect(tester.getTopLeft(tag(ids[0])).dx, greaterThan(before.dx));

      // Time passes, the mark is still being drawn: the name stays.
      clock.now += const Duration(seconds: 5);
      await tester.pump(const Duration(seconds: 5));
      expect(tag(ids[0]), findsOneWidget);

      s.mockSharedAnnotations.simulateEnd(ids[0], id);
      await settle(tester);
      clock.now += const Duration(milliseconds: 1100);
      await tester.pump(const Duration(milliseconds: 1100));
      expect(tag(ids[0]), findsOneWidget);
      expect(_opacityOf(tester, tag(ids[0])), 1);

      // Then it fades.
      clock.now += const Duration(milliseconds: 300);
      await tester.pump(const Duration(milliseconds: 300));
      expect(_opacityOf(tester, tag(ids[0])), inExclusiveRange(0, 1));
      clock.now += const Duration(milliseconds: 400);
      await tester.pump(const Duration(milliseconds: 400));
      expect(tag(ids[0]), findsNothing);
      // The mark itself stays.
      expect(SharedInkLive.of(s)!.board.settled, hasLength(1));
    });

    testWidgets('each person who draws has one, in their colour', (tester) async {
      final (s, ids, _) = await _open(tester);
      _stroke(s, ids[0], _line, finish: false);
      _stroke(s, ids[1], [const Offset(0.2, 0.6), const Offset(0.4, 0.62)], finish: false);
      await settle(tester);
      expect(tag(ids[0]), findsOneWidget);
      expect(tag(ids[1]), findsOneWidget);
      expect(find.text('林悦'), findsOneWidget);
      final flag = tester.widget<DecoratedBox>(
        find.descendant(of: tag(ids[0]), matching: find.byType(DecoratedBox)).first,
      );
      final fill = (flag.decoration as BoxDecoration).color!;
      expect(fill.withValues(alpha: 1), _orange);
    });

    testWidgets('the viewer\'s own marks have none', (tester) async {
      final (s, _, _) = await _open(tester);
      final mine = AnnotationLive.of(s)!..enter();
      mine
        ..beginStroke(const Offset(0.2, 0.3))
        ..extendStroke(const Offset(0.4, 0.35));
      await settle(tester);
      expect(_anyTag, findsNothing);
      mine.endStroke();
    });

    testWidgets('with less motion it goes at once and does not fade', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        disableAnimations: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final (s, ids, clock) = await _open(tester);
      final id = _stroke(s, ids[0], _line, finish: false);
      s.mockSharedAnnotations.simulateEnd(ids[0], id);
      await settle(tester);
      clock.now += const Duration(milliseconds: 1100);
      await tester.pump(const Duration(milliseconds: 1100));
      expect(_opacityOf(tester, tag(ids[0])), 1);
      clock.now += const Duration(milliseconds: 200);
      await tester.pump(const Duration(milliseconds: 200));
      expect(tag(ids[0]), findsNothing);
    });

    testWidgets('is not read out, and takes no mouse', (tester) async {
      final handle = tester.ensureSemantics();
      final (s, ids, _) = await _open(tester);
      _stroke(s, ids[0], _line, finish: false);
      await settle(tester);
      expect(find.bySemanticsLabel('Mia Chen'), findsNothing);
      expect(
        find.ancestor(of: tag(ids[0]), matching: find.byType(IgnorePointer)),
        findsWidgets,
      );
      handle.dispose();
    });

    testWidgets('stays inside the picture near its edge', (tester) async {
      final (s, ids, _) = await _open(tester);
      _stroke(s, ids[0], [const Offset(0.9, 0.9), const Offset(0.995, 0.99)], finish: false);
      await settle(tester);
      final rect = tester.getRect(tag(ids[0]));
      final view = tester.view.physicalSize / tester.view.devicePixelRatio;
      expect(rect.right, lessThanOrEqualTo(view.width));
      expect(rect.bottom, lessThanOrEqualTo(view.height));
    });
  });

  group('somebody clears', () {
    testWidgets('everything: the marks go and a note says who, if there was something to lose', (
      tester,
    ) async {
      final (s, ids, _) = await _open(tester);
      _stroke(s, ids[1], _line);
      final live = CollaborationLive.of(s)!;
      s.mockSharedAnnotations.simulateClear(ids[0], all: true);
      await settle(tester);
      expect(SharedInkLive.of(s)!.board.hasInk, isFalse);
      expect(live.toasts.single.kind, CollabToastKind.inkCleared);
      expect(find.text('Mia Chen cleared all ink'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      // Nothing on the board: there is no news.
      s.mockSharedAnnotations.simulateClear(ids[0], all: true);
      await settle(tester);
      expect(live.toasts, isEmpty);
      await _finish(tester);
    });

    testWidgets('only their own: the others stay, and nothing is said', (tester) async {
      final (s, ids, _) = await _open(tester);
      _stroke(s, ids[0], _line);
      _stroke(s, ids[1], _line);
      s.mockSharedAnnotations.simulateClear(ids[0], all: false);
      await settle(tester);
      expect(SharedInkLive.of(s)!.board.settled.map((e) => e.participantId), [ids[1]]);
      expect(CollaborationLive.of(s)!.toasts, isEmpty);
    });

    testWidgets('everything: what the viewer drew goes too, and they can go on', (tester) async {
      final (s, ids, _) = await _open(tester);
      final mine = AnnotationLive.of(s)!..enter();
      mine
        ..beginStroke(const Offset(0.2, 0.3))
        ..extendStroke(const Offset(0.4, 0.35))
        ..endStroke();
      await tester.pump(const Duration(milliseconds: 50));
      expect(mine.board.hasInk, isTrue);
      s.mockSharedAnnotations.simulateClear(ids[0], all: true);
      await settle(tester);
      expect(mine.board.hasInk, isFalse);
      expect(mine.active, isTrue);
      expect(mine.notice, isNull);
      expect(find.text('Mia Chen cleared all ink'), findsOneWidget);
      await _finish(tester);
    });

    testWidgets('the person at the computer is named "This computer"', (tester) async {
      final (s, _, _) = await _open(tester);
      // Nothing of others' is on the board, but what the viewer drew is lost, so
      // they are told.
      final mine = AnnotationLive.of(s)!..enter();
      mine
        ..beginStroke(const Offset(0.2, 0.3))
        ..extendStroke(const Offset(0.4, 0.35))
        ..endStroke();
      s.mockSharedAnnotations.simulateClear(0, all: true);
      await settle(tester);
      expect(find.text('This computer cleared all ink'), findsOneWidget);
      await _finish(tester);
    });
  });

  group('the colour of the viewer\'s own marks', () {
    testWidgets('is the one the viewer has among the people, until they choose another', (
      tester,
    ) async {
      final (s, _, _) = await _open(tester);
      final live = AnnotationLive.of(s)!;
      expect(live.hasMine, isTrue);
      expect(live.color, AnnotationColor.mine);
      expect(live.rgbaOf(live.color), 0x2563EBFF);
      expect(live.colorValue, _blue);
      live.enter();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(const ValueKey('annotate-color-mine')), findsOneWidget);
      final display = live.currentDisplay!;
      expect(live.styleFor(display).rgba, 0x2563EBFF);
      // The sixth person is told apart from the first by the palette, as others see it.
      live.setColor(AnnotationColor.red);
      expect(live.styleFor(display).rgba, 0xFF3B30FF);
      live.setColor(AnnotationColor.mine);
      expect(live.styleFor(display).rgba, 0x2563EBFF);
    });

    testWidgets('a mark is sent in it', (tester) async {
      final (s, ids, _) = await _open(tester);
      final live = AnnotationLive.of(s)!..enter();
      live
        ..beginStroke(const Offset(0.2, 0.3))
        ..extendStroke(const Offset(0.4, 0.35))
        ..endStroke();
      await tester.pump(const Duration(milliseconds: 100));
      expect(s.mockSharedAnnotations.snapshot.single.style.rgba, 0x2563EBFF);
      expect(ids, isNotEmpty);
    });

    testWidgets('is not on offer where nobody is told apart', (tester) async {
      final s = FakeAnnotationSession(
        displays: const [RemoteDisplay(id: 1, name: 'D', width: 2000, height: 1000)],
      );
      final live = AnnotationLive.of(s)!;
      expect(live.hasMine, isFalse);
      expect(live.color, AnnotationColor.red);
    });
  });

  group('clearing from the bar', () {
    Future<void> openMenu(WidgetTester tester) async {
      await tester.tap(_button);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(_clear);
      await tester.pump(const Duration(milliseconds: 350));
    }

    bool enabled(WidgetTester tester, Finder item) =>
        tester.widget<MenuItemButton>(item).onPressed != null;

    testWidgets('somebody else operates: all is greyed out and says why, mine is open', (
      tester,
    ) async {
      final (s, ids, _) = await _open(tester);
      s.mockCollaboration.simulateHolder(ids[0]);
      await settle(tester);
      await openMenu(tester);
      expect(enabled(tester, _clearMine), isTrue);
      expect(enabled(tester, _clearAll), isFalse);
      expect(
        find.text('Only Mia Chen, who is operating, and this computer can clear all ink'),
        findsOneWidget,
      );
      // Pressing it does nothing.
      _stroke(s, ids[1], _line);
      await tester.tap(_clearAll, warnIfMissed: false);
      await settle(tester);
      expect(s.mockSharedAnnotations.snapshot, hasLength(1));
    });

    testWidgets('nobody operates, several are connected: it says control comes first', (
      tester,
    ) async {
      await _open(tester);
      await settle(tester);
      await openMenu(tester);
      expect(enabled(tester, _clearAll), isFalse);
      expect(find.text('Nobody is operating. Take control to clear all ink'), findsOneWidget);
    });

    testWidgets('the person at the computer is using it: only it may clear all', (tester) async {
      final (s, _, _) = await _open(tester);
      s.mockCollaboration.simulateLocalActivity(duration: const Duration(minutes: 1));
      await settle(tester);
      await openMenu(tester);
      expect(enabled(tester, _clearAll), isFalse);
      expect(find.text('This computer is in use. Only it can clear all ink'), findsOneWidget);
      await tester.pump(const Duration(minutes: 2));
    });

    testWidgets('the one who operates may clear all, and that is everybody\'s marks', (
      tester,
    ) async {
      final (s, ids, _) = await _open(tester);
      s.mockCollaboration.simulateHolder(s.selfId);
      _stroke(s, ids[0], _line);
      _stroke(s, ids[1], _line);
      await settle(tester);
      await openMenu(tester);
      expect(enabled(tester, _clearAll), isTrue);
      expect(find.text("Removes everyone's ink, including other people's"), findsOneWidget);
      await tester.tap(_clearAll);
      await tester.pump(const Duration(milliseconds: 350));
      expect(s.mockSharedAnnotations.snapshot, isEmpty);
      expect(SharedInkLive.of(s)!.board.hasInk, isFalse);
    });

    testWidgets('mine takes away only what the viewer drew', (tester) async {
      final (s, ids, _) = await _open(tester);
      s.mockCollaboration.simulateHolder(ids[0]);
      final mine = AnnotationLive.of(s)!;
      await tester.tap(_button);
      await tester.pump(const Duration(milliseconds: 350));
      mine
        ..beginStroke(const Offset(0.2, 0.3))
        ..extendStroke(const Offset(0.4, 0.35))
        ..endStroke();
      _stroke(s, ids[0], _line);
      await tester.pump(const Duration(milliseconds: 100));
      expect(s.mockSharedAnnotations.snapshot, hasLength(2));
      await tester.tap(_clear);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(_clearMine);
      await tester.pump(const Duration(milliseconds: 350));
      expect(mine.board.hasInk, isFalse);
      expect(s.mockSharedAnnotations.snapshot.map((e) => e.participantId), [ids[0]]);
      expect(SharedInkLive.of(s)!.board.settled, hasLength(1));
      // The viewer is still annotating, and was not told anything went wrong.
      expect(mine.active, isTrue);
      expect(mine.notice, isNull);
    });

    testWidgets('alone with nobody operating, clear all takes control first and then clears', (
      tester,
    ) async {
      final (s, _, _) = await _open(tester, names: const []);
      expect(s.spy.log, isEmpty);
      await openMenu(tester);
      expect(enabled(tester, _clearAll), isTrue);
      await tester.tap(_clearAll);
      await tester.pump(const Duration(milliseconds: 350));
      expect(s.spy.log, contains('request'));
      expect(AnnotationLive.of(s)!.notice, isNull);
    });

    testWidgets('where the whiteboard is not shared it is one button, as it always was', (
      tester,
    ) async {
      final s = FakeAnnotationSession(
        displays: const [RemoteDisplay(id: 1, name: 'D', width: 2000, height: 1000)],
      );
      await pumpSession(
        tester,
        SessionPage(session: s),
        controls: FakeWindowControls(),
        size: const Size(1000, 500),
      );
      await tester.tap(_button);
      await tester.pump(const Duration(milliseconds: 350));
      expect(_clear, findsOneWidget);
      await tester.tap(_clear);
      await tester.pump(const Duration(milliseconds: 350));
      // It clears at once: there is nothing to choose between.
      expect(_clearMine, findsNothing);
      expect(s.sent, contains('clear'));
    });

    testWidgets('a clear that is refused says who may clear', (tester) async {
      final s = FakeAnnotationSession(
        displays: const [RemoteDisplay(id: 1, name: 'D', width: 2000, height: 1000)],
      );
      final live = AnnotationLive.of(s)!..enter();
      s.failWith = const KdError('control_required', 'Only the operator can clear');
      await live.clear();
      expect(live.notice, AnnotationNoticeKind.clearDenied);
    });

    testWidgets('reads in Chinese too', (tester) async {
      final (s, ids, _) = await _open(tester, locale: const Locale('zh'));
      s.mockCollaboration.simulateHolder(ids[0]);
      await settle(tester);
      await openMenu(tester);
      expect(find.text('清空我的笔迹'), findsOneWidget);
      expect(find.text('清空全部笔迹'), findsOneWidget);
      expect(find.text('只有操作者 Mia Chen 和本机可以清空全部'), findsOneWidget);
    });
  });
}

double _opacityOf(WidgetTester tester, Finder tag) =>
    tester.widget<Opacity>(find.descendant(of: tag, matching: find.byType(Opacity)).first).opacity;
