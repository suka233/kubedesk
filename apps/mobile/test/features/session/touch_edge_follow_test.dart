import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_mobile/features/session/touch_engine.dart';
import 'package:kubedesk_mobile/features/session/view_controller.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '_touch_support.dart';

const _frame = Duration(milliseconds: 16);

/// A zoomed-in picture walks on by itself while the cursor that a finger steers
/// is near the edge of the view. The viewport is 400 x 400, the display
/// 800 x 800, zoomed to one view pixel per remote pixel: the middle 400 x 400 of
/// it is on screen and the picture may move 200 pixels each way. Near the edge
/// (the last 40 pixels) it moves at up to 600 pixels a second, in proportion to
/// how close to the edge the cursor is.
void main() {
  final engines = <TouchEngine>[];
  late RecordingSink sink;
  late RemoteViewController view;

  void testEngine(String name, Future<void> Function(WidgetTester tester) body) {
    testWidgets(name, (tester) async {
      try {
        await body(tester);
      } finally {
        for (final e in engines) {
          e.cancelAll();
        }
      }
    });
  }

  TouchEngine engine({
    TouchMode mode = TouchMode.touchpad,
    Offset cursor = const Offset(400, 400),
  }) {
    final e = TouchEngine(
      view: view,
      sink: sink,
      mode: mode,
      config: plain,
      initialCursor: cursor,
    );
    engines.add(e);
    return e;
  }

  Future<void> frames(WidgetTester tester, int n) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(_frame);
    }
  }

  setUp(() {
    sink = RecordingSink();
    view = newView()..zoomBy(2, const Offset(200, 200));
    engines.clear();
  });

  group('the cursor moved with a finger', () {
    /// A stroke that leaves the cursor at remote (590, 400): view x 390, 30 / 40
    /// into the right band.
    TouchEngine push({Offset cursor = const Offset(570, 400)}) => engine(cursor: cursor)
      ..pointerDown(1, const Offset(100, 100))
      ..pointerMove(1, const Offset(120, 100));

    testEngine('walks the picture on while the cursor stays near the edge', (tester) async {
      final e = push();
      expect(e.cursor, const Offset(590, 400));
      expect(view.toView(e.cursor).dx, 390);
      await frames(tester, 10);
      // The first frame only starts the clock: nine moves of 30 / 40 * 600 * 0.016.
      expect(view.pan.dx, closeTo(-0.75 * 600 * 0.016 * 9, 0.01));
      expect(view.pan.dy, 0);
      // The cursor stays where it is on the screen, so the remote one goes with the
      // picture, and the other side hears about it.
      expect(view.toView(e.cursor).dx, closeTo(390, 0.01));
      expect(e.cursor.dx, greaterThan(630));
      expect(sink.log.last, startsWith('move 6'));
    });

    testEngine('starts 40 pixels from the edge, not before', (tester) async {
      // View x 359 is just outside the band; 361 just inside it.
      final out = push(cursor: const Offset(539, 400));
      expect(view.toView(out.cursor).dx, 359);
      await frames(tester, 6);
      expect(view.pan, Offset.zero);
      out.cancelAll();
      final inside = push(cursor: const Offset(541, 400));
      expect(view.toView(inside.cursor).dx, 361);
      await frames(tester, 6);
      expect(view.pan.dx, lessThan(0));
    });

    testEngine('goes faster the closer the cursor is to the edge', (tester) async {
      final slow = push(cursor: const Offset(500, 400)); // view 320 + ... after the stroke 340
      slow.pointerMove(1, const Offset(150, 100)); // view 370: a quarter in
      await frames(tester, 21);
      final shallow = view.pan.dx;
      slow.cancelAll();
      view.panBy(const Offset(500, 0));
      view.panBy(const Offset(-200, 0)); // back to the middle
      expect(view.pan.dx, 0);
      final fast = push(cursor: const Offset(578, 400)); // view 398 after the stroke
      await frames(tester, 21);
      expect(view.pan.dx.abs(), greaterThan(shallow.abs() * 2));
      fast.cancelAll();
    });

    testEngine('stops at the edge of the picture, which is the edge of the other screen', (
      tester,
    ) async {
      final e = push();
      await frames(tester, 120);
      expect(view.pan.dx, -200);
      expect(e.cursor.dx, closeTo(790, 0.01));
      expect(tester.binding.hasScheduledFrame, isFalse, reason: 'it costs no more frames');
      final sent = sink.log.length;
      await frames(tester, 20);
      expect(sink.log.length, sent);
      // The finger can take it the last few pixels, and no further.
      e.pointerMove(1, const Offset(180, 100));
      expect(e.cursor.dx, 799);
      expect(view.toView(e.cursor).dx, lessThanOrEqualTo(400));
    });

    testEngine('stops when the finger moves the cursor away from the edge', (tester) async {
      final e = push();
      await frames(tester, 6);
      e.pointerMove(1, const Offset(0, 100));
      final pan = view.pan;
      await frames(tester, 10);
      expect(view.pan, pan);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testEngine('walks the other way at the top and the left', (tester) async {
      // Remote (200, 230) is view (0, 30) with the picture centred: 10 / 40 into the top band.
      final e = engine(cursor: const Offset(230, 210))
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(80, 90));
      // After the stroke: remote (210, 190), view (10, -10): off the top, held back
      // on the screen by 4 pixels first.
      expect(view.toView(e.cursor).dx, inInclusiveRange(0, 400));
      expect(view.toView(e.cursor).dy, inInclusiveRange(0, 400));
      await frames(tester, 20);
      expect(view.pan.dx, greaterThan(0));
      expect(view.pan.dy, greaterThan(0));
    });

    testEngine('does nothing while the cursor is clear of the edges', (tester) async {
      final e = engine()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(130, 100));
      await frames(tester, 10);
      expect(view.pan, Offset.zero);
      expect(e.cursor.dx, 430);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testEngine('does nothing while the picture is whole on the screen', (tester) async {
      view.reset();
      engine(cursor: const Offset(780, 400))
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(110, 100));
      await frames(tester, 10);
      expect(view.pan, Offset.zero);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testEngine('stops when the finger lifts', (tester) async {
      final e = push();
      await frames(tester, 4);
      e.pointerUp(1);
      final pan = view.pan;
      await frames(tester, 10);
      expect(view.pan, pan);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testEngine('a stroke faster than the picture still leaves the cursor on the screen', (
      tester,
    ) async {
      final e = engine()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(150, 100))
        ..pointerMove(1, const Offset(400, 100));
      final at = view.toView(e.cursor);
      expect(at.dx, inInclusiveRange(0, 400));
      expect(at.dy, inInclusiveRange(0, 400));
    });

    testEngine('a picture pulled off its usual place is walked back in, never further out', (
      tester,
    ) async {
      // The picture was pulled 250 to the right with two fingers (the usual range
      // is 200 either way), so its left edge is at view x 50.
      view.panBy(const Offset(250, 0), free: true);
      expect(view.pan.dx, 250);
      final e = engine(cursor: const Offset(330, 400))
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(110, 100));
      expect(view.toView(e.cursor).dx, 390);
      var last = view.pan.dx;
      for (var i = 0; i < 40; i++) {
        await tester.pump(_frame);
        expect(view.pan.dx, lessThanOrEqualTo(last), reason: 'frame $i');
        last = view.pan.dx;
      }
      expect(view.pan.dx, lessThan(250));
      expect(view.pan.dx, greaterThanOrEqualTo(-200));
      expect(view.toView(e.cursor).dx, closeTo(390, 0.01));
    });
  });

  group('the cursor that drags', () {
    testEngine('keeps walking while the button is held, and lifting lets go there', (
      tester,
    ) async {
      final e = engine(cursor: const Offset(570, 400))..pointerDown(1, const Offset(100, 100));
      await tester.pump(const Duration(milliseconds: 400));
      e.pointerMove(1, const Offset(120, 100));
      expect(e.isDragging, isTrue);
      await frames(tester, 10);
      expect(view.pan.dx, lessThan(-20));
      final end = e.cursor;
      e.pointerUp(1);
      expect(sink.log.last, 'left up');
      expect(end.dx, greaterThan(620));
      await frames(tester, 5);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testEngine('does not walk while the long press is only waiting', (tester) async {
      final e = engine(cursor: const Offset(595, 400))..pointerDown(1, const Offset(100, 100));
      await tester.pump(const Duration(milliseconds: 400));
      await frames(tester, 10);
      expect(view.pan, Offset.zero);
      e.pointerUp(1);
    });
  });

  group('direct tap', () {
    testEngine('does not walk the picture', (tester) async {
      engine(mode: TouchMode.direct)
        ..pointerDown(1, const Offset(395, 200))
        ..pointerMove(1, const Offset(398, 200));
      await frames(tester, 10);
      expect(view.pan, Offset.zero);
    });
  });
}
