import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_mobile/features/session/touch_engine.dart';
import 'package:kubedesk_mobile/features/session/view_controller.dart';

import '_touch_support.dart';

Duration ms(int v) => Duration(milliseconds: v);

const _frame = Duration(milliseconds: 16);

/// The gestures of the default (touchpad) mode on a 400 x 400 viewport that shows
/// an 800 x 800 display: half a view pixel per remote pixel, so numbers stay
/// round. The finger positions are view pixels, the log is remote pixels.
void main() {
  final engines = <TouchEngine>[];
  late RecordingSink sink;
  late RemoteViewController view;
  late List<TouchHaptic> haptics;

  /// Like testWidgets, and lets go of everything at the end so that no timer
  /// is left pending.
  void testEngine(String name, Future<void> Function(WidgetTester tester) body) {
    testWidgets(name, (tester) async {
      await body(tester);
      for (final e in engines) {
        e.cancelAll();
      }
    });
  }

  TouchEngine engine({Offset? cursor = const Offset(400, 400), MouseSink? through}) {
    final e = TouchEngine(
      view: view,
      sink: through ?? sink,
      config: plain,
      initialCursor: cursor,
      onHaptic: haptics.add,
    );
    engines.add(e);
    return e;
  }

  /// Where the two fingers are, for [twoDown] and [slideBy].
  var f1 = Offset.zero;
  var f2 = Offset.zero;

  TouchEngine twoDown({TouchEngine? on}) {
    f1 = const Offset(100, 100);
    f2 = const Offset(160, 100);
    return (on ?? engine())
      ..pointerDown(1, f1)
      ..pointerDown(2, f2);
  }

  /// Both fingers go [by], in small steps and one after the other, the way a
  /// screen reports them.
  void slideBy(TouchEngine e, Offset by, {int steps = 20}) {
    final a = f1;
    final b = f2;
    for (var i = 1; i <= steps; i++) {
      e
        ..pointerMove(1, a + by * (i / steps))
        ..pointerMove(2, b + by * (i / steps));
    }
    f1 = a + by;
    f2 = b + by;
  }

  setUp(() {
    sink = RecordingSink();
    view = newView();
    haptics = [];
    engines.clear();
  });

  group('long press', () {
    testEngine('brings up the magnifier after 0.35 seconds, with a buzz and nothing sent', (
      tester,
    ) async {
      final e = engine()..pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(340));
      expect(e.magnifier, isNull);
      expect(haptics, isEmpty);
      await tester.pump(ms(10));
      expect(haptics, [TouchHaptic.longPress]);
      final m = e.magnifier!;
      expect(m.stage, MagnifierStage.armed);
      expect(m.finger, const Offset(100, 100));
      // The cursor is where it was: the finger is not on it.
      expect(m.pointer, const Offset(200, 200));
      expect(sink.log, isEmpty);
      expect(e.isDragging, isFalse);
    });

    testEngine('lifting without having moved is a right click at the cursor', (tester) async {
      final e = engine()..pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(600));
      e.pointerUp(1);
      expect(sink.log, ['right down', 'right up']);
      expect(haptics, [TouchHaptic.longPress, TouchHaptic.rightClick]);
      expect(e.magnifier, isNull);
      expect(e.cursor, const Offset(400, 400));
      expect(e.isTouching, isFalse);
    });

    testEngine('a wobble of 8 pixels or less does not change that', (tester) async {
      final e = engine()..pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(400));
      e
        ..pointerMove(1, const Offset(104, 103))
        ..pointerMove(1, const Offset(100, 108))
        ..pointerMove(1, const Offset(96, 100));
      expect(sink.log, isEmpty);
      expect(e.magnifier!.stage, MagnifierStage.armed);
      e.pointerUp(1);
      expect(sink.log, ['right down', 'right up']);
    });

    testEngine('the left button goes down when the finger starts to move, not before', (
      tester,
    ) async {
      final e = engine()..pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(400));
      expect(sink.log, isEmpty);
      expect(e.isDragging, isFalse);
      e.pointerMove(1, const Offset(100, 109));
      // The distance since the touch (9 view pixels, 18 remote) counts, and the
      // button goes down at the cursor before it moves.
      expect(sink.log, ['left down', 'move 400,418']);
      expect(e.isDragging, isTrue);
      expect(e.magnifier!.stage, MagnifierStage.dragging);
    });

    testEngine('after that the cursor drags with the finger and lifting lets go', (tester) async {
      final e = engine()..pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(400));
      e
        ..pointerMove(1, const Offset(120, 100))
        ..pointerMove(1, const Offset(140, 110));
      expect(sink.log, ['left down', 'move 440,400', 'move 480,420']);
      e.pointerUp(1);
      expect(sink.log.last, 'left up');
      expect(sink.log.where((l) => l.startsWith('right')), isEmpty);
      expect(e.isDragging, isFalse);
      expect(e.magnifier, isNull);
      // A buzz for the long press and none for letting go.
      expect(haptics, [TouchHaptic.longPress]);
    });

    testEngine('the magnifier follows the cursor as it drags', (tester) async {
      final e = engine()..pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(400));
      e.pointerMove(1, const Offset(150, 100));
      final m = e.magnifier!;
      expect(m.finger, const Offset(150, 100));
      expect(m.pointer, view.toView(e.cursor));
      expect(m.pointer, const Offset(250, 200));
    });

    testEngine('listeners hear it come up, change and go', (tester) async {
      final e = engine();
      var calls = 0;
      e.addListener(() => calls++);
      e.pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(400));
      expect(calls, 1);
      e.pointerMove(1, const Offset(150, 100));
      expect(calls, greaterThan(1));
      final before = calls;
      e.pointerUp(1);
      expect(calls, greaterThan(before));
      expect(e.magnifier, isNull);
    });

    testEngine('a second finger is ignored, whether the button is held or not', (tester) async {
      final e = engine()..pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(400));
      e
        ..pointerDown(2, const Offset(300, 300))
        ..pointerMove(2, const Offset(350, 350))
        ..pointerUp(2);
      expect(sink.log, isEmpty);
      expect(e.magnifier!.stage, MagnifierStage.armed);
      e.pointerMove(1, const Offset(130, 100));
      e
        ..pointerDown(3, const Offset(300, 300))
        ..pointerUp(3);
      expect(sink.log, ['left down', 'move 460,400']);
      e.pointerUp(1);
      expect(sink.log.last, 'left up');
      expect(sink.log.where((l) => l.startsWith('right')), isEmpty);
    });

    testEngine('a finger that moves before the time is a stroke and never brings it up', (
      tester,
    ) async {
      final e = engine()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 140));
      await tester.pump(ms(1000));
      expect(e.magnifier, isNull);
      expect(sink.log, ['move 400,480']);
      expect(haptics, isEmpty);
    });

    testEngine('a system cancel while it is up neither clicks nor right clicks', (tester) async {
      final e = engine()..pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(400));
      e.pointerCancel(1);
      expect(sink.log, isEmpty);
      expect(e.magnifier, isNull);
      expect(e.isTouching, isFalse);
    });

    testEngine('a system cancel while the button is held lets go of it', (tester) async {
      final e = engine()..pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(400));
      e.pointerMove(1, const Offset(140, 100));
      e.pointerCancel(1);
      expect(sink.log.last, 'left up');
      expect(e.isDragging, isFalse);
      expect(e.magnifier, isNull);
    });

    testEngine('cancelAll (a mode change, focus lost) lets go of the button as well', (
      tester,
    ) async {
      final e = engine()..pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(400));
      e.pointerMove(1, const Offset(140, 100));
      e.cancelAll();
      expect(sink.log.last, 'left up');
      expect(e.magnifier, isNull);
      expect(e.isTouching, isFalse);
    });

    testEngine('with view only a long press does nothing', (tester) async {
      final e = engine()..viewOnly = true;
      e.pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(600));
      e.pointerUp(1);
      expect(sink.log, isEmpty);
      expect(haptics, isEmpty);
      expect(e.magnifier, isNull);
    });

    testEngine('exchanging the buttons: the lift is a left click, the held button the right', (
      tester,
    ) async {
      final swapped = SwappingMouseSink(sink, () => true);
      final e = engine(through: swapped)..pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(400));
      e.pointerUp(1);
      expect(sink.log, ['left down', 'left up']);
      sink.clear();
      e.pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(400));
      e
        ..pointerMove(1, const Offset(140, 100))
        ..pointerUp(1);
      expect(sink.log.where((l) => l.contains('down') || l.contains('up')), [
        'right down',
        'right up',
      ]);
    });

    testEngine('a tap after a long press is a plain click again', (tester) async {
      final e = engine()..pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(400));
      e.pointerUp(1);
      sink.clear();
      e.pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(80));
      e.pointerUp(1);
      expect(sink.log, ['left down', 'left up']);
    });
  });

  group('the cursor on the screen', () {
    testEngine('is where the finger put it the moment the finger moves', (tester) async {
      final e = engine();
      var heard = e.cursor;
      e.addListener(() => heard = e.cursor);
      e.pointerDown(1, const Offset(100, 100));
      e.pointerMove(1, const Offset(100, 130));
      // No round trip: it is there at once, and the listeners have been told.
      expect(e.cursor, const Offset(400, 460));
      expect(heard, const Offset(400, 460));
    });

    testEngine('is in the middle of the display until somebody says otherwise', (tester) async {
      final e = engine(cursor: null);
      expect(e.cursor, const Offset(400, 400));
      e.syncCursor(const Offset(120, 80));
      expect(e.cursor, const Offset(120, 80));
    });

    testEngine('a click the other computer has not been told where to make comes with a move', (
      tester,
    ) async {
      final e = engine(cursor: null)..pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(60));
      e.pointerUp(1);
      expect(sink.log, ['move 400,400', 'left down', 'left up']);
    });

    testEngine('is put at the other computer\'s pointer for a new picture, sending nothing', (
      tester,
    ) async {
      final e = engine()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 150))
        ..pointerUp(1);
      sink.clear();
      e.resetCursor(const Offset(30, 40));
      expect(e.cursor, const Offset(30, 40));
      expect(sink.log, isEmpty);
      e.resetCursor();
      expect(e.cursor, const Offset(400, 400));
    });
  });

  testWidgets('the cursor stays on the display when the display gets smaller', (tester) async {
    final e = engine(cursor: const Offset(790, 790));
    expect(e.cursor, const Offset(790, 790));
    view.configure(viewport: const Size(400, 400), remote: const Size(640, 480));
    expect(e.cursor, const Offset(639, 479));
    e.cancelAll();
  });

  group('the other computer moves its own pointer', () {
    Offset moved(TouchEngine e) => e.cursor;

    /// The user moves the cursor and lets go; the clock is at the lift.
    Future<TouchEngine> used(WidgetTester tester) async {
      final e = engine()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 130))
        ..pointerUp(1);
      sink.clear();
      return e;
    }

    testEngine('until a finger has moved the cursor a report is taken at once', (tester) async {
      final e = engine();
      e.syncCursor(const Offset(700, 100));
      expect(e.cursor, const Offset(700, 100));
      // Also an echo that is not marked as somebody else's move.
      e.syncCursor(const Offset(10, 20), external: true);
      expect(e.cursor, const Offset(10, 20));
      expect(sink.log, isEmpty);
    });

    testEngine('after that an echo is ignored: the phone is the one that knows', (tester) async {
      final e = await used(tester);
      final at = e.cursor;
      e.syncCursor(const Offset(10, 20));
      await tester.pump(ms(3000));
      expect(e.cursor, at);
      expect(e.isFollowing, isFalse);
    });

    testEngine('a move by somebody else waits until the phone was left alone for a second', (
      tester,
    ) async {
      final e = await used(tester);
      final at = e.cursor;
      e.syncCursor(const Offset(100, 100), external: true);
      await tester.pump(ms(500));
      expect(e.cursor, at);
      await tester.pump(ms(450));
      expect(e.cursor, at, reason: '950 ms after the lift');
      await tester.pump(ms(60));
      await tester.pump(_frame);
      expect(e.isFollowing, isTrue);
    });

    testEngine('then the cursor glides there, in steps, and nothing is sent', (tester) async {
      final e = await used(tester);
      final from = e.cursor;
      e.syncCursor(const Offset(100, 100), external: true);
      await tester.pump(ms(1100));
      final seen = <Offset>[];
      e.addListener(() => seen.add(e.cursor));
      for (var i = 0; i < 30; i++) {
        await tester.pump(_frame);
      }
      expect(e.cursor, const Offset(100, 100));
      expect(e.isFollowing, isFalse);
      expect(seen.length, greaterThan(5), reason: 'a glide, not a jump');
      // On the way it stays on the line between where it was and where it goes.
      for (final p in seen) {
        expect(p.dx, inInclusiveRange(100, from.dx));
        expect(p.dy, inInclusiveRange(100, from.dy));
      }
      expect(sink.log, isEmpty, reason: 'the other side is where it was told to be');
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testEngine('with the other side in step a tap clicks without stating the position again', (
      tester,
    ) async {
      final e = await used(tester);
      e.syncCursor(const Offset(100, 100), external: true);
      await tester.pump(ms(1100));
      for (var i = 0; i < 30; i++) {
        await tester.pump(_frame);
      }
      e.pointerDown(1, const Offset(200, 200));
      await tester.pump(ms(60));
      e.pointerUp(1);
      expect(sink.log, ['left down', 'left up']);
    });

    testEngine('a move that arrives while the phone is quiet already is followed at once', (
      tester,
    ) async {
      final e = await used(tester);
      await tester.pump(ms(1500));
      e.syncCursor(const Offset(100, 100), external: true);
      await tester.pump(_frame);
      expect(e.isFollowing, isTrue);
      for (var i = 0; i < 30; i++) {
        await tester.pump(_frame);
      }
      expect(e.cursor, const Offset(100, 100));
    });

    testEngine('a touch before the second is up keeps the user\'s cursor, and the other side '
        'is put there when it matters', (tester) async {
      final e = await used(tester);
      final mine = e.cursor;
      e.syncCursor(const Offset(100, 100), external: true);
      await tester.pump(ms(600));
      e.pointerDown(1, const Offset(200, 200));
      await tester.pump(ms(60));
      e.pointerUp(1);
      // A tap clicks where the phone's cursor is: the pointer of the other side
      // is brought there first.
      expect(sink.log, ['move ${mine.dx.round()},${mine.dy.round()}', 'left down', 'left up']);
      await tester.pump(ms(3000));
      expect(e.cursor, mine, reason: 'what the other side did was dropped');
    });

    testEngine('a finger on the screen holds it back for as long as it stays', (tester) async {
      final e = await used(tester);
      final mine = e.cursor;
      e.syncCursor(const Offset(100, 100), external: true);
      e.pointerDown(1, const Offset(200, 200));
      await tester.pump(ms(3000));
      expect(e.cursor, mine);
      e.pointerUp(1);
    });

    testEngine('the glide stops when a finger touches, wherever the cursor got to', (
      tester,
    ) async {
      final e = await used(tester);
      e.syncCursor(const Offset(100, 100), external: true);
      await tester.pump(ms(1100));
      for (var i = 0; i < 5; i++) {
        await tester.pump(_frame);
      }
      final partway = moved(e);
      expect(partway, isNot(const Offset(100, 100)));
      e.pointerDown(1, const Offset(200, 200));
      expect(e.isFollowing, isFalse);
      await tester.pump(ms(200));
      expect(e.cursor, partway);
      e.pointerUp(1);
      // The pointer of the other side is at the place it was told about last, so
      // the phone says where its cursor is before it clicks.
      expect(sink.log.first, startsWith('move '));
      expect(sink.log.sublist(1), ['left down', 'left up']);
    });

    testEngine('a second move on the way sets a new goal', (tester) async {
      final e = await used(tester);
      e.syncCursor(const Offset(100, 100), external: true);
      await tester.pump(ms(1100));
      for (var i = 0; i < 4; i++) {
        await tester.pump(_frame);
      }
      e.syncCursor(const Offset(700, 700), external: true);
      for (var i = 0; i < 40; i++) {
        await tester.pump(_frame);
      }
      expect(e.cursor, const Offset(700, 700));
    });

    testEngine('a zoomed-in picture goes along when the pointer lands out of sight', (
      tester,
    ) async {
      view.zoomBy(4, const Offset(200, 200)); // scale 2: a quarter is on screen
      final e = engine(cursor: const Offset(400, 400))
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 110))
        ..pointerUp(1);
      await tester.pump(ms(1100));
      e.syncCursor(const Offset(750, 750), external: true);
      for (var i = 0; i < 40; i++) {
        await tester.pump(_frame);
      }
      final at = view.toView(e.cursor);
      expect(at.dx, inInclusiveRange(0, 400));
      expect(at.dy, inInclusiveRange(0, 400));
    });

    testEngine('does not move a cursor that is already there', (tester) async {
      final e = await used(tester);
      e.syncCursor(e.cursor, external: true);
      await tester.pump(ms(1500));
      expect(e.isFollowing, isFalse);
    });
  });

  group('two fingers', () {
    testEngine('a tap fits the picture to the screen and sends nothing', (tester) async {
      view
        ..zoomBy(2, const Offset(200, 200), free: true)
        ..panBy(const Offset(120, 50), free: true);
      final e = engine()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerDown(2, const Offset(160, 100));
      await tester.pump(ms(90));
      e
        ..pointerUp(1)
        ..pointerUp(2);
      expect(view.zoom, 1);
      expect(view.pan, Offset.zero);
      expect(sink.log, isEmpty, reason: 'it is no right click any more');
      expect(haptics, isEmpty);
      expect(e.isTouching, isFalse);
    });

    testEngine('the fingers may land a little apart and wobble', (tester) async {
      view.zoomBy(2, const Offset(200, 200));
      final e = engine()..pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(40));
      e
        ..pointerDown(2, const Offset(160, 100))
        ..pointerMove(1, const Offset(103, 102))
        ..pointerMove(2, const Offset(157, 98));
      await tester.pump(ms(60));
      e
        ..pointerUp(2)
        ..pointerUp(1);
      expect(view.zoom, 1);
      expect(sink.log, isEmpty);
    });

    testEngine('a long two-finger touch is no tap', (tester) async {
      view.zoomBy(2, const Offset(200, 200));
      final e = engine()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerDown(2, const Offset(160, 100));
      await tester.pump(ms(700));
      e
        ..pointerUp(1)
        ..pointerUp(2);
      expect(view.zoom, 2);
    });

    testEngine('a single tap after a two-finger tap is a normal left click', (tester) async {
      final e = engine()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerDown(2, const Offset(160, 100));
      await tester.pump(_frame);
      e
        ..pointerUp(1)
        ..pointerUp(2)
        ..pointerDown(3, const Offset(100, 100));
      await tester.pump(_frame);
      e.pointerUp(3);
      expect(sink.log, ['left down', 'left up']);
    });

    testEngine('sliding together moves the picture, whichever way, and sends no input', (
      tester,
    ) async {
      final e = engine()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerDown(2, const Offset(160, 100))
        ..pointerMove(1, const Offset(100, 130))
        ..pointerMove(2, const Offset(160, 130));
      expect(view.pan, const Offset(0, 30));
      expect(sink.wheelTotal, Offset.zero);
      expect(sink.log.where((l) => l.startsWith('scroll')), isEmpty);
      e
        ..pointerUp(1)
        ..pointerUp(2);
      expect(view.zoom, 1, reason: 'a slide is no tap, so the picture stays where it was put');
      expect(view.pan, const Offset(0, 30));
    });

    testEngine('the picture goes anywhere, as long as a quarter of it stays on the screen', (
      tester,
    ) async {
      final e = twoDown(on: engine(cursor: null));
      slideBy(e, const Offset(0, 90));
      // Beyond the middle range (which for a whole picture is nothing at all).
      expect(view.pan.dx, closeTo(0, 1e-9));
      expect(view.pan.dy, closeTo(90, 1e-9));
      slideBy(e, const Offset(0, 400));
      // 400 x 400 view, 400 x 400 picture: at most 3/4 can leave.
      expect(view.pan.dy, closeTo(300, 1e-9));
      expect(view.picture.top, closeTo(300, 1e-9));
      slideBy(e, const Offset(0, -700));
      expect(view.pan.dy, closeTo(-300, 1e-9));
      expect(view.picture.bottom, closeTo(100, 1e-9));
      slideBy(e, const Offset(-600, 0));
      expect(view.pan.dx, closeTo(-300, 1e-9));
      expect(view.picture.right, closeTo(100, 1e-9));
      expect(view.zoom, 1);
    });

    testEngine('a zoomed-in picture can be pulled off its edges too', (tester) async {
      view.zoomBy(2, const Offset(200, 200)); // 800 x 800 on screen, the edge is at pan 200
      final e = twoDown(on: engine(cursor: null));
      slideBy(e, const Offset(0, 280));
      expect(view.pan.dy, closeTo(280, 1e-6));
      expect(view.picture.top, closeTo(280 + 200 - 400, 1e-6));
      slideBy(e, const Offset(0, -280));
      expect(view.pan.dy, closeTo(0, 1e-6));
      expect(view.zoom, 2);
    });

    testEngine('the cursor is held at the edge of the screen when the picture goes from under it', (
      tester,
    ) async {
      // The cursor is at the middle of the picture: view (200, 200).
      final e = twoDown();
      slideBy(e, const Offset(150, 0));
      expect(view.pan.dx, closeTo(150, 1e-6), reason: 'the cursor is still on the screen at 350');
      expect(sink.log, isEmpty);
      // The picture is dragged right by 250 in all: the cursor would be at x 450.
      slideBy(e, const Offset(100, 0));
      expect(view.pan.dx, closeTo(250, 1e-6));
      final at = view.toView(e.cursor);
      expect(at.dx, closeTo(396, 0.01), reason: '4 pixels in from the right edge');
      expect(at.dy, closeTo(200, 0.01));
      // The pointer of the other computer goes with it.
      expect(sink.log.last, startsWith('move '));
      expect(sink.log.last, 'move ${e.cursor.dx.round()},400');
      expect(e.cursor.dx, lessThan(400));
      // Pulled back, the cursor stays where it was left (it does not jump back).
      final held = e.cursor;
      slideBy(e, const Offset(-100, 0));
      expect(e.cursor, held);
    });

    testEngine('and held on the picture when the picture lies partly outside the screen', (
      tester,
    ) async {
      final e = twoDown();
      slideBy(e, const Offset(0, 280));
      // The picture's top edge is at 280, the cursor (middle of the picture) at 480:
      // it stays on the screen, 4 pixels from the bottom.
      final at = view.toView(e.cursor);
      expect(at.dy, closeTo(396, 0.01));
      expect(view.picture.contains(at), isTrue);
    });

    testEngine('the cursor at the very edge of the other screen is not pushed in', (tester) async {
      final e = engine(cursor: const Offset(799, 0))
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(120, 90));
      expect(e.cursor, const Offset(799, 0));
      expect(view.toView(e.cursor).dx, closeTo(399.5, 1e-9));
    });

    testEngine('a pinch zooms about the fingers, sends no input and is no tap', (tester) async {
      final e = engine(cursor: null)
        ..pointerDown(1, const Offset(150, 200))
        ..pointerDown(2, const Offset(250, 200))
        ..pointerMove(1, const Offset(100, 200))
        ..pointerMove(2, const Offset(300, 200));
      expect(view.zoom, closeTo(2, 0.0001));
      expect(sink.log, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      e
        ..pointerUp(1)
        ..pointerUp(2);
      expect(sink.log, isEmpty);
      expect(view.zoom, closeTo(2, 0.0001), reason: 'not fitted by the lift');
    });

    testEngine('with view only the fingers still move and zoom the picture', (tester) async {
      final e = engine()..viewOnly = true;
      e
        ..pointerDown(1, const Offset(150, 200))
        ..pointerDown(2, const Offset(250, 200))
        ..pointerMove(1, const Offset(100, 200))
        ..pointerMove(2, const Offset(300, 200));
      expect(view.zoom, closeTo(2, 0.0001));
      expect(sink.log, isEmpty);
    });

    testEngine('a third finger abandons the gesture', (tester) async {
      final e = engine()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerDown(2, const Offset(160, 100))
        ..pointerDown(3, const Offset(220, 100));
      await tester.pump(_frame);
      e
        ..pointerUp(3)
        ..pointerUp(2)
        ..pointerUp(1);
      expect(sink.log, isEmpty);
      expect(view.zoom, 1);
    });
  });

  group('with view only', () {
    testEngine('a tap sends nothing', (tester) async {
      final e = engine()..viewOnly = true;
      e.pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(80));
      e.pointerUp(1);
      expect(sink.log, isEmpty);
    });

    testEngine('one finger moves the zoomed picture and sends nothing', (tester) async {
      view.zoomBy(2, const Offset(200, 200));
      engine()
        ..viewOnly = true
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 140));
      expect(view.pan, const Offset(0, 40));
      expect(sink.log, isEmpty);
    });
  });
}
