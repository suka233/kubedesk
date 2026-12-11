import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_mobile/features/session/scroll_bar_controller.dart';
import 'package:kubedesk_mobile/features/session/scroll_stick_controller.dart';
import 'package:kubedesk_mobile/features/session/touch_engine.dart';
import 'package:kubedesk_mobile/features/session/view_controller.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '_touch_support.dart';

const _frame = Duration(milliseconds: 16);

/// What the scroll stick sends. The finger goes down at (200, 200); the radius is 44,
/// the dead zone 8: past that a slide scrolls at 100 remote pixels a second at first
/// and at 3000 at the rim, along `100 + 2900 * share ^ 2.5` (share = how far into
/// the 36 pixels between dead zone and rim).
void main() {
  late RecordingSink sink;
  late ScrollStickController stick;
  late int begun;
  late int ended;
  late int lines;
  var enabled = true;

  setUp(() {
    sink = RecordingSink();
    begun = ended = lines = 0;
    enabled = true;
    stick = ScrollStickController(
      sink: sink,
      config: plain,
      enabled: () => enabled,
      onBegin: () => begun++,
      onEnd: () => ended++,
      onLine: () => lines++,
    );
  });

  tearDown(() => stick.dispose());

  const origin = Offset(200, 200);

  Future<void> frames(WidgetTester tester, int n) async {
    for (var i = 0; i < n; i++) {
      await tester.pump(_frame);
    }
  }

  /// The moves the stick sent, as (dx, dy) in remote pixels, one per frame.
  List<Offset> steps() => [
    for (final l in sink.log.where((l) => l.endsWith('changed')))
      () {
        final xy = l.split(' ')[1].split(',');
        return Offset(double.parse(xy[0]), double.parse(xy[1]));
      }(),
  ];

  Offset total() => steps().fold(Offset.zero, (a, b) => a + b);

  List<String> phases() => [
    for (final l in sink.log.where((l) => l.startsWith('scroll'))) l.split(' ')[2],
  ];

  group('the four directions', () {
    for (final (name, finger, sign) in const [
      ('up', Offset(0, -30), Offset(0, -1)),
      ('down', Offset(0, 30), Offset(0, 1)),
      ('left', Offset(-30, 0), Offset(-1, 0)),
      ('right', Offset(30, 0), Offset(1, 0)),
    ]) {
      testWidgets('$name scrolls that way and only that way', (tester) async {
        expect(stick.press(origin), isTrue);
        stick.move(origin + finger);
        await frames(tester, 20);
        final t = total();
        expect(t.dx.sign, sign.dx);
        expect(t.dy.sign, sign.dy);
        // The view goes the way the finger does, as with the scroll bar.
        expect(t.distance, greaterThan(200));
        stick.release();
      });
    }

    testWidgets('a diagonal slide scrolls both ways at once', (tester) async {
      stick.press(origin);
      stick.move(origin + const Offset(-25, 25));
      await frames(tester, 20);
      final t = total();
      expect(t.dx, lessThan(0));
      expect(t.dy, greaterThan(0));
      expect(t.dx.abs(), closeTo(t.dy.abs(), 0.2), reason: '45 degrees: the same on both');
      // Both go in every step, not by turns.
      expect(steps().every((s) => s.dx != 0 && s.dy != 0), isTrue);
      stick.release();
    });

    testWidgets('a slide that is mostly along one axis keeps to it', (tester) async {
      stick.press(origin);
      stick.move(origin + const Offset(8, -36)); // a quarter turn off the vertical, no more
      await frames(tester, 10);
      expect(total().dx, 0);
      expect(total().dy, lessThan(0));
      // Nearer the diagonal it takes both.
      stick.move(origin + const Offset(24, -36));
      await frames(tester, 10);
      expect(total().dx, greaterThan(0));
      stick.release();
    });
  });

  group('the speed', () {
    testWidgets('is nothing in the dead zone, and a crawl just past it', (tester) async {
      stick.press(origin);
      stick.move(origin + const Offset(0, 8));
      await frames(tester, 20);
      expect(sink.log, isEmpty, reason: 'nothing is sent, not even the start of a run');
      expect(begun, 0);
      stick.move(origin + const Offset(0, 9));
      await frames(tester, 10);
      // About 100 pixels a second: 1.6 pixels a frame.
      expect(steps().first.dy, closeTo(1.6, 0.3));
      expect(stick.velocity.dy, closeTo(100, 15));
      stick.release();
    });

    testWidgets('grows with every pixel further, to the rim and no more', (tester) async {
      stick.press(origin);
      var last = 0.0;
      for (var d = 9.0; d <= 44; d += 5) {
        stick.move(origin + Offset(0, d));
        expect(stick.velocity.dy, greaterThan(last), reason: 'at $d');
        last = stick.velocity.dy;
      }
      stick.move(origin + const Offset(0, 44));
      expect(stick.velocity.dy, closeTo(3000, 1e-6));
      expect(stick.push, 1);
      // The finger goes on, the stick does not: the knob stays at the rim.
      stick.move(origin + const Offset(0, 300));
      expect(stick.velocity.dy, closeTo(3000, 1e-6));
      expect(stick.deflection, const Offset(0, 44));
      stick.release();
    });

    testWidgets('is fine at the start: a slight slide is far below half the top speed', (
      tester,
    ) async {
      stick.press(origin);
      stick.move(origin + const Offset(0, 18)); // 10 of the 36 pixels
      expect(stick.velocity.dy, lessThan(300));
      stick.move(origin + const Offset(0, 26)); // half way
      expect(stick.velocity.dy, inInclusiveRange(400, 800));
      stick.release();
    });

    testWidgets('the same deflection is the same speed in any direction', (tester) async {
      stick.press(origin);
      stick.move(origin + const Offset(0, 30));
      final down = stick.velocity.dy;
      stick.move(origin + const Offset(30, 0));
      expect(stick.velocity.dx, closeTo(down, 1e-6));
      stick.move(origin + const Offset(-30, 0));
      expect(stick.velocity.dx, closeTo(-down, 1e-6));
      stick.release();
    });

    testWidgets('the distance a frame goes follows the speed', (tester) async {
      stick.press(origin);
      stick.move(origin + const Offset(0, 44));
      await frames(tester, 10);
      // 3000 a second, a frame is 16 milliseconds.
      expect(steps().last.dy, closeTo(48, 1e-6));
      expect(total().dy, closeTo(480, 1e-6));
      stick.release();
    });
  });

  group('near the bottom of the screen', () {
    testWidgets('has less room to go down, and the rim is that much nearer', (tester) async {
      stick.press(origin, roomBelow: 38);
      expect(stick.downReach, 32, reason: 'the room less 6 pixels');
      stick.move(origin + const Offset(0, 32));
      expect(stick.push, 1);
      expect(stick.velocity.dy, closeTo(3000, 1e-6));
      expect(stick.deflection, const Offset(0, 32));
      stick.move(origin + const Offset(0, 200));
      expect(stick.deflection, const Offset(0, 32), reason: 'held to the rim there');
      // Up is as it was.
      stick.move(origin + const Offset(0, -44));
      expect(stick.velocity.dy, closeTo(-3000, 1e-6));
      stick.release();
    });

    testWidgets('the level is the deflection as if there were the whole radius down', (
      tester,
    ) async {
      stick.press(origin, roomBelow: 38);
      stick.move(origin + const Offset(0, 32));
      expect(stick.deflection, const Offset(0, 32));
      expect(stick.level, const Offset(0, 44), reason: 'the rim, what an indicator shows');
      stick.move(origin + const Offset(0, 20));
      expect(stick.level.dy, greaterThan(20));
      expect(stick.level.dy, lessThan(44));
      stick.move(origin + const Offset(-30, -10));
      expect(stick.level, stick.deflection, reason: 'up and sideways are as they are');
      stick.release();
      expect(stick.level, Offset.zero);
    });

    testWidgets('the speed still grows with every pixel, and the dead zone is the same', (
      tester,
    ) async {
      stick.press(origin, roomBelow: 38);
      stick.move(origin + const Offset(0, 8));
      expect(stick.velocity, Offset.zero);
      var last = 0.0;
      for (var d = 9.0; d <= 32; d += 4) {
        stick.move(origin + Offset(0, d));
        expect(stick.velocity.dy, greaterThan(last), reason: 'at $d');
        last = stick.velocity.dy;
      }
      stick.release();
    });

    testWidgets('never has less than a little more than the dead zone', (tester) async {
      stick.press(origin, roomBelow: 3);
      expect(stick.downReach, 20);
      stick.release();
      stick.press(origin);
      expect(stick.downReach, 44, reason: 'room enough: the radius');
      stick.release();
    });
  });

  group('the run', () {
    testWidgets('begins when the finger leaves the dead zone and ends when it lifts', (
      tester,
    ) async {
      stick.press(origin);
      await frames(tester, 3);
      expect(sink.log, isEmpty);
      stick.move(origin + const Offset(0, 20));
      await frames(tester, 3);
      expect(phases(), ['began', 'changed', 'changed', 'changed']);
      expect(begun, 1);
      stick.release();
      expect(phases().last, 'ended');
      expect(sink.log.last, 'scroll 0,0 ended');
      expect(ended, 1);
      expect(stick.pressed, isFalse);
      expect(stick.scrolling, isFalse);
    });

    testWidgets('lifting stops it at once: not a pixel more', (tester) async {
      stick.press(origin);
      stick.move(origin + const Offset(0, 44));
      await frames(tester, 5);
      stick.release();
      final sent = sink.log.length;
      await frames(tester, 30);
      expect(sink.log.length, sent);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('coming back to the middle ends the run, going out again starts one', (
      tester,
    ) async {
      stick.press(origin);
      stick.move(origin + const Offset(0, 30));
      await frames(tester, 3);
      stick.move(origin + const Offset(0, 2));
      await frames(tester, 3);
      expect(phases().last, 'ended');
      final quiet = sink.log.length;
      await frames(tester, 10);
      expect(sink.log.length, quiet, reason: 'nothing while it rests');
      stick.move(origin + const Offset(-30, 0));
      await frames(tester, 3);
      expect(phases().where((p) => p == 'began'), hasLength(2));
      expect(begun, 2);
      stick.release();
      expect(phases().where((p) => p == 'ended'), hasLength(2));
      expect(ended, 2);
    });

    testWidgets('a touch that never leaves the dead zone sends nothing at all', (tester) async {
      stick.press(origin);
      stick.move(origin + const Offset(3, 3));
      await frames(tester, 10);
      stick.release();
      expect(sink.log, isEmpty);
      expect(begun, 0);
      expect(ended, 0);
    });

    testWidgets('is cancelled, not ended, when the system takes the finger back', (tester) async {
      stick.press(origin);
      stick.move(origin + const Offset(0, 30));
      await frames(tester, 3);
      stick.cancel();
      expect(sink.log.last, 'scroll 0,0 cancelled');
      expect(stick.pressed, isFalse);
      await frames(tester, 5);
      expect(sink.log.last, 'scroll 0,0 cancelled');
    });

    testWidgets('takes no finger while nothing may be sent, and lets go when that starts', (
      tester,
    ) async {
      enabled = false;
      expect(stick.press(origin), isFalse);
      expect(stick.pressed, isFalse);
      enabled = true;
      stick.press(origin);
      stick.move(origin + const Offset(0, 30));
      await frames(tester, 3);
      enabled = false; // view only was switched on
      await frames(tester, 1);
      expect(sink.log.last, 'scroll 0,0 cancelled');
      expect(stick.pressed, isFalse);
    });

    testWidgets('a second finger is not taken while one is on it', (tester) async {
      expect(stick.press(origin), isTrue);
      expect(stick.press(const Offset(10, 10)), isFalse);
      expect(stick.origin, origin);
      stick.release();
    });
  });

  group('a tap on the finger', () {
    testWidgets('comes for each line gone through, spaced out when it goes fast', (tester) async {
      stick.press(origin);
      stick.move(origin + const Offset(0, 14)); // about 100 a second: a line in 0.4 s
      await frames(tester, 70); // a bit over a second
      expect(lines, inInclusiveRange(2, 3));
      stick.move(origin + const Offset(0, 44)); // 3000 a second: 75 lines a second
      final before = lines;
      await frames(tester, 100); // 1.6 s, 120 lines
      expect(lines - before, inInclusiveRange(15, 21), reason: 'one every 80 ms, not every frame');
      stick.release();
    });

    testWidgets('does not come for a slide in the dead zone or a lift before the first line', (
      tester,
    ) async {
      stick.press(origin);
      stick.move(origin + const Offset(0, 6));
      await frames(tester, 30);
      stick.move(origin + const Offset(0, 14));
      await frames(tester, 10); // 0.16 s: 16 pixels, no whole line yet
      stick.release();
      expect(lines, 0);
    });

    testWidgets('counts from the start of each run', (tester) async {
      stick.press(origin);
      stick.move(origin + const Offset(0, 14));
      await frames(tester, 15); // 32 pixels
      stick.move(origin);
      await frames(tester, 2);
      stick.move(origin + const Offset(0, 14));
      await frames(tester, 15); // 32 pixels again: still no line in this run
      expect(lines, 0);
      stick.release();
    });
  });

  group('for a screen reader', () {
    testWidgets('a nudge is one line in a run of its own', (tester) async {
      stick.nudge(const Offset(0, 1));
      expect(sink.log, ['scroll 0,0 began', 'scroll 0,40 changed', 'scroll 0,0 ended']);
      expect(begun, 1);
      expect(ended, 1);
      sink.clear();
      stick.nudge(const Offset(-1, 0));
      expect(sink.log[1], 'scroll -40,0 changed');
    });

    testWidgets('is not sent while a finger is on the stick, nor where nothing may be sent', (
      tester,
    ) async {
      stick.press(origin);
      stick.nudge(const Offset(0, 1));
      expect(sink.log, isEmpty);
      stick.release();
      enabled = false;
      stick.nudge(const Offset(0, 1));
      expect(sink.log, isEmpty);
    });
  });

  group('with the scroll bar, in the engine', () {
    late TouchEngine engine;
    late RemoteViewController view;
    late List<TouchHaptic> haptics;

    setUp(() {
      view = newView();
      haptics = [];
      engine = TouchEngine(
        view: view,
        sink: sink,
        config: plain,
        initialCursor: const Offset(400, 400),
        onHaptic: haptics.add,
      );
    });

    tearDown(() => engine.dispose());

    /// Like testWidgets, and lets go of everything at the end so that no timer is left.
    void engineTest(String name, Future<void> Function(WidgetTester tester) body) {
      testWidgets(name, (tester) async {
        try {
          await body(tester);
        } finally {
          engine.cancelAll();
        }
      });
    }

    engineTest('the one with a finger on it has the wheel, the other is not heard', (
      tester,
    ) async {
      engine.scrollStick.press(origin);
      engine.scrollStick.move(origin + const Offset(0, 30));
      await frames(tester, 3);
      sink.clear();
      // The bar is not heard while the stick is held...
      engine.scrollBar
        ..dragStart(const Offset(12, 100))
        ..dragMove(const Offset(12, 160))
        ..dragEnd();
      engine.scrollBar.tap(ScrollArrow.down);
      await frames(tester, 40);
      expect(sink.log.where((l) => l.contains('began')), isEmpty);
      expect(engine.scrollBar.active, isFalse);
      engine.scrollStick.release();
      sink.clear();
      // ...and the stick is not heard while the bar is.
      engine.scrollBar.dragStart(const Offset(12, 100));
      expect(engine.scrollBar.holdsFinger, isTrue);
      expect(engine.scrollStick.press(origin), isFalse);
      engine.scrollBar.dragEnd();
      expect(engine.scrollStick.press(origin), isTrue);
      engine.scrollStick.release();
    });

    engineTest('after the bar was let go the stick has it, and a glide of the bar stops', (
      tester,
    ) async {
      final bar = engine.scrollBar;
      bar.dragStart(const Offset(12, 100), Duration.zero);
      for (var i = 1; i <= 6; i++) {
        bar.dragMove(Offset(12, 100.0 + 14 * i), _frame * i);
      }
      bar.dragEnd(_frame * 6 + const Duration(milliseconds: 8));
      expect(bar.isGliding, isTrue);
      engine.scrollStick.press(origin);
      engine.scrollStick.move(origin + const Offset(0, 30));
      await frames(tester, 2);
      expect(bar.isGliding, isFalse, reason: 'the bar stopped when the stick started');
      expect(sink.log.where((l) => l.contains('glide-ended')), hasLength(1));
      engine.scrollStick.release();
    });

    engineTest('puts the pointer at the cursor first, and taps the finger for each line', (
      tester,
    ) async {
      // The other computer's pointer is somewhere else than the cursor.
      engine.resetCursor();
      engine.scrollStick.press(origin);
      engine.scrollStick.move(origin + const Offset(0, 14));
      await frames(tester, 40);
      expect(sink.log.first, 'move 400,400');
      expect(sink.log[1], 'scroll 0,0 began');
      expect(haptics, contains(TouchHaptic.scrollLine));
      engine.scrollStick.release();
    });

    engineTest('works in the direct mode, at the middle of the screen when the cursor is lost', (
      tester,
    ) async {
      final direct = TouchEngine(
        view: view..zoomBy(2, const Offset(200, 200)),
        sink: sink,
        mode: TouchMode.direct,
        config: plain,
      );
      direct
        ..pointerDown(1, const Offset(10, 10))
        ..pointerUp(1);
      view.panBy(const Offset(-200, -200));
      sink.clear();
      direct.scrollStick.press(origin);
      direct.scrollStick.move(origin + const Offset(30, 0));
      await frames(tester, 3);
      expect(sink.log.first, 'move 600,600');
      expect(steps().first.dx, greaterThan(0));
      direct.scrollStick.release();
      direct.cancelAll();
      direct.dispose();
    });

    engineTest('is let go with everything else, and is no finger on the screen', (tester) async {
      engine.scrollStick.press(origin);
      engine.scrollStick.move(origin + const Offset(0, 30));
      await frames(tester, 2);
      expect(engine.isTouching, isFalse);
      engine.cancelAll();
      expect(sink.log.last, 'scroll 0,0 cancelled');
      engine.viewOnly = true;
      expect(engine.scrollStick.press(origin), isFalse);
    });
  });
}
