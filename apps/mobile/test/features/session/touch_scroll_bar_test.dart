import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_mobile/features/session/scroll_bar_controller.dart';
import 'package:kubedesk_mobile/features/session/touch_engine.dart';
import 'package:kubedesk_mobile/features/session/view_controller.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '_touch_support.dart';

Duration ms(int v) => Duration(milliseconds: v);

const _frame = Duration(milliseconds: 16);

/// What the scroll bar sends, on a 400 x 400 viewport that shows an 800 x 800
/// display (half a view pixel per remote pixel). A drag of the bar moves the
/// content `barGain` (2) times as far as a finger would on the picture itself, so
/// one finger pixel is 2 / 0.5 = 4 remote pixels.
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
    Offset? cursor = const Offset(400, 400),
    TouchMode mode = TouchMode.touchpad,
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

  setUp(() {
    sink = RecordingSink();
    view = newView();
    engines.clear();
  });

  /// The distance each `scroll` line carries on its y axis.
  List<double> ys(Iterable<String> lines) => [
    for (final l in lines) double.parse(l.split(' ')[1].split(',')[1]),
  ];

  List<String> phases() => [
    for (final l in sink.log.where((l) => l.startsWith('scroll'))) l.split(' ')[2],
  ];

  group('dragging the bar', () {
    testEngine('a drag is phased: began, changed, ended; the view goes the way the finger does', (
      tester,
    ) async {
      final bar = engine().scrollBar;
      bar
        ..dragStart(const Offset(12, 100))
        ..dragMove(const Offset(12, 110))
        ..dragMove(const Offset(12, 120))
        ..dragEnd();
      expect(sink.log, [
        'scroll 0,0 began',
        // The 10 pixels it took to start count: 10 * 4.
        'scroll 0,40 changed',
        'scroll 0,40 changed',
        'scroll 0,0 ended',
      ]);
    });

    testEngine('a finger going up scrolls the other way', (tester) async {
      final bar = engine().scrollBar;
      bar
        ..dragStart(const Offset(12, 300))
        ..dragMove(const Offset(12, 290))
        ..dragEnd();
      expect(ys(sink.log.where((l) => l.endsWith('changed'))), [-40]);
    });

    testEngine('touching without moving sends nothing at all', (tester) async {
      final bar = engine().scrollBar;
      bar
        ..dragStart(const Offset(12, 100))
        ..dragMove(const Offset(12, 102))
        ..dragEnd();
      expect(sink.log, isEmpty);
    });

    testEngine('the distance is in remote pixels, so it follows the zoom', (tester) async {
      view.zoomBy(2, const Offset(200, 200)); // one view pixel per remote pixel
      final bar = engine().scrollBar;
      bar
        ..dragStart(const Offset(12, 100))
        ..dragMove(const Offset(12, 110))
        ..dragEnd();
      expect(ys(sink.log.where((l) => l.endsWith('changed'))), [20]);
    });

    testEngine('a drag that starts along one axis stays on it', (tester) async {
      final bar = engine().scrollBar;
      bar
        ..dragStart(const Offset(12, 100))
        ..dragMove(const Offset(14, 130))
        ..dragMove(const Offset(30, 150))
        ..dragEnd();
      final moves = sink.log.where((l) => l.endsWith('changed')).toList();
      expect(moves.every((l) => l.startsWith('scroll 0,')), isTrue, reason: moves.join('\n'));
    });

    testEngine('a sideways drag scrolls sideways', (tester) async {
      final bar = engine().scrollBar;
      bar
        ..dragStart(const Offset(12, 100))
        ..dragMove(const Offset(0, 102))
        ..dragMove(const Offset(-20, 104))
        ..dragEnd();
      final moves = sink.log.where((l) => l.endsWith('changed')).toList();
      expect(moves, ['scroll -48,0 changed', 'scroll -80,0 changed']);
    });

    testEngine('a diagonal drag scrolls both ways', (tester) async {
      final bar = engine().scrollBar;
      bar
        ..dragStart(const Offset(12, 100))
        ..dragMove(const Offset(22, 110))
        ..dragEnd();
      expect(sink.log[1], 'scroll 40,40 changed');
    });

    testEngine('does not move the cursor or click', (tester) async {
      final e = engine();
      e.scrollBar
        ..dragStart(const Offset(12, 100))
        ..dragMove(const Offset(12, 160))
        ..dragEnd();
      expect(e.cursor, const Offset(400, 400));
      expect(sink.log.any((l) => l.startsWith('left') || l.startsWith('right')), isFalse);
      expect(sink.log.any((l) => l.startsWith('move')), isFalse);
    });

    testEngine('is sent where the cursor is: the other side\'s pointer is put there first', (
      tester,
    ) async {
      final e = engine(cursor: null);
      e.scrollBar
        ..dragStart(const Offset(12, 100))
        ..dragMove(const Offset(12, 120))
        ..dragEnd();
      expect(sink.log.first, 'move 400,400');
      expect(sink.log[1], 'scroll 0,0 began');
      // Once it is there it is not said again.
      sink.clear();
      e.scrollBar
        ..dragStart(const Offset(12, 100))
        ..dragMove(const Offset(12, 120))
        ..dragEnd();
      expect(sink.log.first, 'scroll 0,0 began');
    });

    testEngine('with view only nothing is sent', (tester) async {
      final e = engine()..viewOnly = true;
      e.scrollBar
        ..dragStart(const Offset(12, 100))
        ..dragMove(const Offset(12, 160))
        ..dragEnd()
        ..tap(ScrollArrow.down)
        ..arrowDown(ScrollArrow.down);
      await tester.pump(ms(1000));
      e.scrollBar.arrowUp();
      expect(sink.log, isEmpty);
    });

    testEngine('a system cancel ends it as cancelled and glides no further', (tester) async {
      final bar = engine().scrollBar;
      bar
        ..dragStart(const Offset(12, 100), Duration.zero)
        ..dragMove(const Offset(12, 120), _frame)
        ..dragMove(const Offset(12, 150), _frame * 2)
        ..dragCancel();
      expect(phases().last, 'cancelled');
      await tester.pump(const Duration(seconds: 1));
      expect(sink.log.any((l) => l.contains('glide')), isFalse);
      expect(bar.active, isFalse);
    });

    testEngine('cancelAll in the middle of a drag cancels it', (tester) async {
      final e = engine();
      e.scrollBar
        ..dragStart(const Offset(12, 100))
        ..dragMove(const Offset(12, 120));
      e.cancelAll();
      expect(phases().last, 'cancelled');
      expect(e.scrollBar.active, isFalse);
    });
  });

  group('the glide after a flick', () {
    /// 10 px every 16 ms downwards: 625 px/s.
    const flick = Offset(0, 10);
    const speed = 625.0;

    /// A finger down at [from] on the bar, moving [flick] every frame, [steps] times.
    Duration stroke(ScrollBarController bar, {int steps = 6, Offset step = flick}) {
      var t = Duration.zero;
      var at = const Offset(12, 100);
      bar.dragStart(at, t);
      for (var i = 0; i < steps; i++) {
        t += _frame;
        at += step;
        bar.dragMove(at, t);
      }
      return t;
    }

    Future<void> glideOut(WidgetTester tester, ScrollBarController bar) async {
      for (var i = 0; i < 300 && bar.isGliding; i++) {
        await tester.pump(_frame);
      }
    }

    testEngine('a fast lift glides on frame by frame and stops by itself', (tester) async {
      final bar = engine().scrollBar;
      final t = stroke(bar);
      bar.dragEnd(t + ms(8));
      expect(sink.log.last, 'scroll 0,0 ended');
      expect(bar.isGliding, isTrue);
      sink.clear();

      await tester.pump(_frame);
      expect(sink.log.single, startsWith('scroll 0,'));
      expect(sink.log.single, endsWith(' glide-began'));
      await glideOut(tester, bar);
      expect(bar.isGliding, isFalse);
      expect(sink.log.last, 'scroll 0,0 glide-ended');

      final steps = ys(sink.log.where((l) => l.contains('glide-') && !l.contains('ended')));
      expect(steps.length, greaterThan(20));
      // The view goes on the way the finger went (down), each step smaller than
      // the one before.
      expect(steps.every((d) => d > 0), isTrue);
      for (var i = 1; i < steps.length; i++) {
        expect(steps[i], lessThanOrEqualTo(steps[i - 1] + 0.01), reason: 'step $i');
      }
      // The whole glide: the finger's speed / ln(10) of view pixels until the
      // speed is down to the stop speed, four times that in remote pixels.
      final total = steps.reduce((a, b) => a + b);
      expect(total, closeTo(4 * (speed - plain.momentumStopVelocity) / math.ln10, 60));
      final count = sink.log.length;
      await tester.pump(const Duration(seconds: 1));
      expect(sink.log.length, count, reason: 'nothing more after it ended');
    });

    testEngine('the glide is sent with the glide phases only, never as a gesture', (tester) async {
      final bar = engine().scrollBar;
      final t = stroke(bar);
      bar.dragEnd(t + ms(8));
      sink.clear();
      await glideOut(tester, bar);
      expect(sink.log.every((l) => l.contains('glide-')), isTrue, reason: sink.log.join('\n'));
      expect(sink.log.where((l) => l.endsWith('glide-began')).length, 1);
      expect(sink.log.where((l) => l.endsWith('glide-ended')).length, 1);
    });

    testEngine('a flick up glides up', (tester) async {
      final bar = engine().scrollBar;
      final t = stroke(bar, step: const Offset(0, -10));
      bar.dragEnd(t + ms(8));
      sink.clear();
      await tester.pump(_frame);
      expect(ys(sink.log), [lessThan(0)]);
    });

    testEngine('a slow lift does not glide', (tester) async {
      final bar = engine().scrollBar;
      // 2 px every 16 ms = 125 px/s, under the flick speed.
      final t = stroke(bar, steps: 20, step: const Offset(0, 2));
      bar.dragEnd(t + ms(8));
      expect(bar.isGliding, isFalse);
      await tester.pump(const Duration(seconds: 1));
      expect(sink.log.last, 'scroll 0,0 ended');
    });

    testEngine('a finger that rests before it lifts does not glide', (tester) async {
      final bar = engine().scrollBar;
      final t = stroke(bar);
      bar.dragEnd(t + ms(200));
      expect(bar.isGliding, isFalse);
      expect(sink.log.last, 'scroll 0,0 ended');
    });

    testEngine('a flick without times (no clock) does not glide', (tester) async {
      final bar = engine().scrollBar;
      bar
        ..dragStart(const Offset(12, 100))
        ..dragMove(const Offset(12, 150))
        ..dragEnd();
      expect(bar.isGliding, isFalse);
    });

    testEngine('a touch of the bar during the glide stops it', (tester) async {
      final bar = engine().scrollBar;
      final t = stroke(bar);
      bar.dragEnd(t + ms(8));
      await tester.pump(_frame * 4);
      sink.clear();
      bar.dragStart(const Offset(12, 200), t + ms(100));
      expect(sink.log, ['scroll 0,0 glide-ended']);
      expect(bar.isGliding, isFalse);
      await tester.pump(const Duration(seconds: 1));
      expect(sink.log.length, 1);
      bar.dragEnd();
    });

    testEngine('a touch of the picture during the glide stops it, and is no click', (
      tester,
    ) async {
      final e = engine();
      final t = stroke(e.scrollBar);
      e.scrollBar.dragEnd(t + ms(8));
      await tester.pump(_frame * 4);
      sink.clear();
      e.pointerDown(1, const Offset(100, 100));
      expect(sink.log, ['scroll 0,0 glide-ended']);
      await tester.pump(ms(60));
      e.pointerUp(1);
      await tester.pump(ms(500));
      expect(sink.log.where((l) => l.startsWith('left') || l.startsWith('right')), isEmpty);
      // The next tap clicks as usual.
      sink.clear();
      e.pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(60));
      e.pointerUp(1);
      expect(sink.log, ['left down', 'left up']);
    });

    testEngine('a touch before the first glide frame stops it without a stray glide end', (
      tester,
    ) async {
      final bar = engine().scrollBar;
      final t = stroke(bar);
      bar.dragEnd(t + ms(8));
      sink.clear();
      bar.dragStart(const Offset(12, 100));
      expect(sink.log, isEmpty);
      bar.dragEnd();
    });

    testEngine('cancelAll ends the glide', (tester) async {
      final e = engine();
      final t = stroke(e.scrollBar);
      e.scrollBar.dragEnd(t + ms(8));
      await tester.pump(_frame * 3);
      e.cancelAll();
      expect(sink.log.last, 'scroll 0,0 glide-ended');
      expect(e.scrollBar.isGliding, isFalse);
      await tester.pump(const Duration(seconds: 1));
      expect(sink.log.last, 'scroll 0,0 glide-ended');
    });
  });

  group('the arrows', () {
    testEngine('a tap scrolls about three lines, smoothly: phases and steps', (tester) async {
      final bar = engine().scrollBar;
      bar
        ..arrowDown(ScrollArrow.down)
        ..arrowUp();
      expect(sink.log, ['scroll 0,0 began']);
      await tester.pump(const Duration(milliseconds: 500));
      expect(phases().first, 'began');
      expect(phases().last, 'ended');
      expect(phases().where((p) => p == 'changed').length, greaterThan(4), reason: 'in steps');
      final steps = ys(sink.log.where((l) => l.endsWith('changed')));
      // Three lines of 40 remote pixels, down.
      expect(steps.reduce((a, b) => a + b), closeTo(120, 1e-6));
      expect(steps.every((d) => d > 0), isTrue);
      // Easing out: the steps get smaller.
      expect(steps.last, lessThan(steps.first));
      expect(bar.active, isFalse);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testEngine('the up arrow scrolls up by as much', (tester) async {
      final bar = engine().scrollBar;
      bar
        ..arrowDown(ScrollArrow.up)
        ..arrowUp();
      await tester.pump(const Duration(milliseconds: 500));
      final steps = ys(sink.log.where((l) => l.endsWith('changed')));
      expect(steps.reduce((a, b) => a + b), closeTo(-120, 1e-6));
    });

    testEngine('taps that come while one is under way add to it', (tester) async {
      final bar = engine().scrollBar;
      bar
        ..arrowDown(ScrollArrow.down)
        ..arrowUp();
      await tester.pump(_frame * 2);
      bar
        ..arrowDown(ScrollArrow.down)
        ..arrowUp();
      await tester.pump(const Duration(milliseconds: 800));
      expect(phases().where((p) => p == 'began').length, 1);
      expect(phases().where((p) => p == 'ended').length, 1);
      final steps = ys(sink.log.where((l) => l.endsWith('changed')));
      expect(steps.reduce((a, b) => a + b), closeTo(240, 1e-6));
    });

    testEngine('is sent where the cursor is', (tester) async {
      final e = engine(cursor: null);
      e.scrollBar
        ..arrowDown(ScrollArrow.down)
        ..arrowUp();
      expect(sink.log.take(2), ['move 400,400', 'scroll 0,0 began']);
      await tester.pump(const Duration(milliseconds: 500));
    });

    testEngine('held for 0.4 seconds it scrolls on, faster and faster, until it is let go', (
      tester,
    ) async {
      final bar = engine().scrollBar;
      bar.arrowDown(ScrollArrow.down);
      await tester.pump(ms(390));
      expect(sink.log, isEmpty, reason: 'not yet: it may still be a tap');
      await tester.pump(ms(20));
      expect(phases().first, 'began');
      expect(bar.isHolding, isTrue);
      await tester.pump(ms(2800));
      final steps = ys(sink.log.where((l) => l.endsWith('changed')));
      // About 16 ms per step at 480 pixels a second to start with ...
      expect(steps.first, closeTo(480 * 0.016, 1.0));
      // ... and 3600 at the top.
      expect(steps.last, closeTo(3600 * 0.016, 0.01));
      for (var i = 1; i < steps.length; i++) {
        expect(steps[i], greaterThanOrEqualTo(steps[i - 1]), reason: 'step $i');
      }
      bar.arrowUp();
      expect(sink.log.last, 'scroll 0,0 ended');
      final count = sink.log.length;
      await tester.pump(const Duration(seconds: 1));
      expect(sink.log.length, count);
      expect(bar.active, isFalse);
      // No tap step on top of it.
      expect(phases().where((p) => p == 'began').length, 1);
    });

    testEngine('the up arrow held scrolls up', (tester) async {
      final bar = engine().scrollBar;
      bar.arrowDown(ScrollArrow.up);
      await tester.pump(ms(700));
      bar.arrowUp();
      expect(ys(sink.log.where((l) => l.endsWith('changed'))).every((d) => d < 0), isTrue);
    });

    testEngine('let go before 0.4 seconds it is a tap', (tester) async {
      final bar = engine().scrollBar;
      bar.arrowDown(ScrollArrow.down);
      await tester.pump(ms(300));
      bar.arrowUp();
      await tester.pump(const Duration(milliseconds: 700));
      final steps = ys(sink.log.where((l) => l.endsWith('changed')));
      expect(steps.reduce((a, b) => a + b), closeTo(120, 1e-6));
      expect(bar.isHolding, isFalse);
    });

    testEngine('a system cancel of a held arrow ends it as cancelled', (tester) async {
      final bar = engine().scrollBar;
      bar.arrowDown(ScrollArrow.down);
      await tester.pump(ms(600));
      bar.arrowCancel();
      expect(sink.log.last, 'scroll 0,0 cancelled');
      final count = sink.log.length;
      await tester.pump(const Duration(seconds: 1));
      expect(sink.log.length, count);
    });

    testEngine('cancelAll stops a held arrow', (tester) async {
      final e = engine();
      e.scrollBar.arrowDown(ScrollArrow.down);
      await tester.pump(ms(600));
      e.cancelAll();
      expect(sink.log.last, 'scroll 0,0 cancelled');
      expect(e.scrollBar.active, isFalse);
    });

    testEngine('in direct mode the arrows work as well', (tester) async {
      final e = engine(mode: TouchMode.direct);
      e.scrollBar
        ..arrowDown(ScrollArrow.down)
        ..arrowUp();
      await tester.pump(const Duration(seconds: 1));
      expect(sink.log.first, 'scroll 0,0 began');
      expect(sink.log.last, 'scroll 0,0 ended');
      expect(
        ys(sink.log.where((l) => l.endsWith('changed'))).reduce((a, b) => a + b),
        closeTo(120, 1e-6),
      );
    });
  });

  group('and the other computer moving its pointer', () {
    testEngine('its move waits for the end of a scroll, and for a second after it', (tester) async {
      final e = engine()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 130))
        ..pointerUp(1);
      await tester.pump(ms(1100));
      final held = e.cursor;
      e.scrollBar.arrowDown(ScrollArrow.down);
      await tester.pump(ms(600));
      e.syncCursor(const Offset(50, 50), external: true);
      await tester.pump(ms(3000));
      expect(e.cursor, held, reason: 'an arrow is held down');
      e.scrollBar.arrowUp();
      await tester.pump(ms(900));
      expect(e.cursor, held, reason: 'the scroll ended less than a second ago');
      await tester.pump(ms(200));
      for (var i = 0; i < 30; i++) {
        await tester.pump(_frame);
      }
      expect(e.cursor, const Offset(50, 50));
    });

    testEngine('a drag of the bar drops it: the phone\'s cursor wins', (tester) async {
      final e = engine()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 130))
        ..pointerUp(1);
      await tester.pump(ms(1100));
      final mine = e.cursor;
      sink.clear();
      e.syncCursor(const Offset(50, 50), external: true);
      await tester.pump(_frame);
      e.scrollBar
        ..dragStart(const Offset(12, 100))
        ..dragMove(const Offset(12, 150))
        ..dragEnd();
      // The other side's pointer is brought back to the cursor before the scroll.
      expect(sink.log.where((l) => l.startsWith('move') || l.startsWith('scroll')).take(2), [
        'move ${mine.dx.round()},${mine.dy.round()}',
        'scroll 0,0 began',
      ]);
      await tester.pump(ms(3000));
      expect(e.cursor, mine);
    });
  });
}
