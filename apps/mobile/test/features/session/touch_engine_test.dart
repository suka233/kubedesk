import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_mobile/features/session/scroll_bar_controller.dart';
import 'package:kubedesk_mobile/features/session/touch_engine.dart';
import 'package:kubedesk_mobile/features/session/view_controller.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '_touch_support.dart';

const _tick = Duration(milliseconds: 16);

/// The basics of one finger in the touchpad mode, and the direct mode. A 400 x 400
/// viewport shows an 800 x 800 display (half a view pixel per remote pixel, so
/// numbers stay round). The finger positions are view pixels, the log is remote
/// pixels.
void main() {
  final engines = <TouchEngine>[];

  /// Like testWidgets, and lets go of every finger at the end so that no
  /// long-press timer is left pending.
  void testEngine(String name, Future<void> Function(WidgetTester tester) body) {
    testWidgets(name, (tester) async {
      await body(tester);
      for (final e in engines) {
        e.cancelAll();
      }
    });
  }

  late RecordingSink sink;
  late RemoteViewController view;
  late List<TouchHaptic> haptics;

  TouchEngine touchpad({
    TouchConfig config = plain,
    double speed = 1,
    Offset? cursor = const Offset(400, 400),
  }) {
    final e = TouchEngine(
      view: view,
      sink: sink,
      config: config,
      speed: speed,
      initialCursor: cursor,
      onHaptic: haptics.add,
    );
    engines.add(e);
    return e;
  }

  TouchEngine direct({bool natural = true}) {
    final e = TouchEngine(
      view: view,
      sink: sink,
      mode: TouchMode.direct,
      config: plain,
      naturalScroll: natural,
      onHaptic: haptics.add,
    );
    engines.add(e);
    return e;
  }

  setUp(() {
    sink = RecordingSink();
    view = newView();
    haptics = [];
    engines.clear();
  });

  group('touchpad: one finger', () {
    testEngine('a tap is a left click at the cursor and does not move it', (tester) async {
      final e = touchpad()..pointerDown(1, const Offset(100, 100));
      await tester.pump(const Duration(milliseconds: 80));
      e.pointerUp(1);
      expect(sink.log, ['left down', 'left up']);
      expect(e.cursor, const Offset(400, 400));
      expect(e.isTouching, isFalse);
    });

    testEngine('a finger that moves 8 pixels or less is still tapping', (tester) async {
      final e = touchpad()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(104, 103))
        ..pointerMove(1, const Offset(108, 100));
      await tester.pump(const Duration(milliseconds: 100));
      e.pointerUp(1);
      expect(sink.log, ['left down', 'left up']);
    });

    testEngine('a finger that moves further than 8 pixels is not', (tester) async {
      final e = touchpad()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 108.5));
      expect(sink.log, ['move 400,417']);
      await tester.pump(const Duration(milliseconds: 100));
      e.pointerUp(1);
      expect(sink.log, ['move 400,417'], reason: 'lifting after a stroke does not click');
    });

    testEngine('two quick taps are two clicks on the same point: a double click', (tester) async {
      final e = touchpad();
      for (var i = 0; i < 2; i++) {
        e.pointerDown(1, Offset(100.0 + 3 * i, 100));
        await tester.pump(const Duration(milliseconds: 60));
        e.pointerUp(1);
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(sink.log, ['left down', 'left up', 'left down', 'left up']);
      expect(e.cursor, const Offset(400, 400));
    });

    testEngine('a press just below the long-press time is still a click', (tester) async {
      final e = touchpad()..pointerDown(1, const Offset(100, 100));
      await tester.pump(const Duration(milliseconds: 340));
      e.pointerUp(1);
      expect(sink.log, ['left down', 'left up']);
      expect(haptics, isEmpty);
      expect(e.magnifier, isNull);
    });

    testEngine('a stroke moves the cursor relatively, scaled to remote pixels', (tester) async {
      final e = touchpad()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 130));
      // Total travel since the touch, not only the part after the slop:
      // 30 view pixels / 0.5 = 60 remote pixels.
      expect(sink.log, ['move 400,460']);
      e.pointerMove(1, const Offset(110, 130));
      expect(sink.log.last, 'move 420,460');
      expect(e.cursor, const Offset(420, 460));
    });

    testEngine('lifting after a stroke does not click', (tester) async {
      touchpad()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 150))
        ..pointerUp(1);
      await tester.pump(const Duration(seconds: 1));
      expect(sink.log.where((l) => l.contains('down') || l.contains('up')), isEmpty);
    });

    testEngine('the cursor speed scales the travel', (tester) async {
      final slow = touchpad(speed: 0.5)
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 130));
      expect(sink.log.single, 'move 400,430');
      slow.cancelAll();
      sink.clear();
      touchpad(speed: 2)
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 130));
      expect(sink.log.single, 'move 400,520');
    });

    testEngine('a fast stroke goes further than a slow one', (tester) async {
      const accel = TouchConfig(gain: 1, acceleration: 1, accelerationRange: 20);
      // A slow stroke (1 px per event) is not boosted ...
      final slow = touchpad(config: accel)
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 111))
        ..cancelAll();
      sink.clear();
      // ... a 20 px per event stroke is doubled.
      final quick = touchpad(config: accel)
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 121));
      expect(quick.cursor.dy - 400, closeTo(2 * 21 / 0.5, 0.001));
      expect(slow.cursor.dy, greaterThan(400));
      expect(slow.cursor.dy - 400, lessThan(quick.cursor.dy - 400));
    });

    testEngine('the boost is the same however often the screen reports the finger', (
      tester,
    ) async {
      const accel = TouchConfig(gain: 1, acceleration: 1, accelerationRange: 20);
      // The same finger speed (1 pixel per millisecond): at 60 and at 120 reports per second.
      double travelled(int stepMs, double step) {
        view = newView();
        final e = touchpad(config: accel, cursor: const Offset(400, 400));
        var at = const Offset(100, 100);
        var t = Duration.zero;
        e.pointerDown(1, at, t);
        // The first move passes the slop and counts as a whole; the ones after are timed.
        at += const Offset(0, 20);
        t += Duration(milliseconds: stepMs);
        e.pointerMove(1, at, t);
        final from = e.cursor.dy;
        for (var i = 0; i < 4; i++) {
          at += Offset(0, step);
          t += Duration(milliseconds: stepMs);
          e.pointerMove(1, at, t);
        }
        final result = (e.cursor.dy - from) / (4 * step);
        e.cancelAll();
        return result;
      }

      expect(travelled(16, 16), closeTo(travelled(8, 8), 0.001));
      expect(travelled(16, 16), greaterThan(travelled(16, 2)));
    });

    testEngine('the cursor stays inside the remote display', (tester) async {
      final e = touchpad(cursor: const Offset(790, 10))
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(300, 0));
      expect(e.cursor, const Offset(799, 0));
    });

    testEngine('a second finger while the cursor moves is ignored', (tester) async {
      final e = touchpad()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 130));
      sink.clear();
      e
        ..pointerDown(2, const Offset(160, 140))
        ..pointerMove(2, const Offset(200, 200))
        ..pointerMove(1, const Offset(110, 130))
        ..pointerUp(2);
      await tester.pump(_tick);
      expect(sink.log, ['move 420,460']);
      e.pointerUp(1);
      expect(sink.log, ['move 420,460']);
      expect(view.zoom, 1);
    });

    testEngine('with a picture that is not there yet a tap sends nothing', (tester) async {
      view = RemoteViewController()..configure(viewport: const Size(400, 400), remote: Size.zero);
      final e = touchpad()..pointerDown(1, const Offset(100, 100));
      await tester.pump(_tick);
      e.pointerUp(1);
      expect(sink.log, isEmpty);
    });
  });

  group('direct tap', () {
    testEngine('a tap clicks where the finger is', (tester) async {
      final e = direct()..pointerDown(1, const Offset(100, 50));
      await tester.pump(const Duration(milliseconds: 70));
      e.pointerUp(1);
      expect(sink.log, ['move 200,100', 'left down', 'left up']);
      expect(e.cursor, const Offset(200, 100));
    });

    testEngine('a tap in the letterbox does nothing', (tester) async {
      view = newView(viewport: const Size(400, 800)); // picture is 400 x 400 in the middle
      final e = direct()..pointerDown(1, const Offset(100, 50));
      await tester.pump(_tick);
      e.pointerUp(1);
      expect(sink.log, isEmpty);
      e.pointerDown(1, const Offset(100, 400));
      await tester.pump(_tick);
      e.pointerUp(1);
      expect(sink.log, ['move 200,400', 'left down', 'left up']);
    });

    testEngine('a stroke drags: press at the start, follow the finger, release at the end', (
      tester,
    ) async {
      final e = direct()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 120));
      expect(sink.log, ['move 200,200', 'left down', 'move 200,240']);
      e.pointerMove(1, const Offset(150, 120));
      expect(sink.log.last, 'move 300,240');
      e.pointerUp(1);
      expect(sink.log.sublist(sink.log.length - 2), ['move 300,240', 'left up']);
    });

    testEngine('a stroke that starts outside the picture does not press anything', (tester) async {
      view = newView(viewport: const Size(400, 800));
      direct()
        ..pointerDown(1, const Offset(100, 50))
        ..pointerMove(1, const Offset(100, 200));
      expect(sink.log, isEmpty);
    });

    testEngine('a long press is a right click at the finger and the drag after it is ignored', (
      tester,
    ) async {
      final e = direct()..pointerDown(1, const Offset(100, 100));
      await tester.pump(const Duration(milliseconds: 400));
      expect(sink.log, isEmpty, reason: 'direct mode waits half a second');
      await tester.pump(const Duration(milliseconds: 100));
      expect(sink.log, ['move 200,200', 'right down', 'right up']);
      expect(haptics, [TouchHaptic.longPress]);
      expect(e.magnifier, isNull, reason: 'there is no magnifier in direct mode');
      e
        ..pointerMove(1, const Offset(200, 200))
        ..pointerUp(1);
      expect(sink.log.length, 3);
    });

    testEngine('a two-finger tap right-clicks between the fingers', (tester) async {
      final e = direct()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerDown(2, const Offset(140, 100));
      await tester.pump(_tick);
      e
        ..pointerUp(1)
        ..pointerUp(2);
      expect(sink.log, ['move 240,200', 'right down', 'right up']);
      expect(view.zoom, 1, reason: 'it does not fit the picture there');
    });

    testEngine('a drag does not break when the finger leaves the picture', (tester) async {
      final e = direct()
        ..pointerDown(1, const Offset(300, 300))
        ..pointerMove(1, const Offset(300, 340))
        ..pointerMove(1, const Offset(500, 500));
      expect(sink.log.last, 'move 799,799');
      e.pointerUp(1);
      expect(sink.log.last, 'left up');
    });

    testEngine('has no scroll bar to use', (tester) async {
      final e = direct();
      e.scrollBar.tap(ScrollArrow.down);
      await tester.pump(const Duration(seconds: 1));
      expect(sink.log, isEmpty);
    });
  });

  group('direct tap: two fingers', () {
    testEngine('parallel movement scrolls and never clicks', (tester) async {
      final e = direct()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerDown(2, const Offset(160, 100))
        ..pointerMove(1, const Offset(100, 130))
        ..pointerMove(2, const Offset(160, 130));
      // Natural scrolling: fingers down moves the content down, the view up:
      // 30 view px / 0.5 = 60 remote px, negative wheel direction.
      expect(sink.wheelTotal, const Offset(0, -60));
      e
        ..pointerMove(1, const Offset(100, 140))
        ..pointerMove(2, const Offset(160, 140));
      expect(sink.wheelTotal, const Offset(0, -80));
      e
        ..pointerUp(1)
        ..pointerUp(2);
      expect(sink.log.every((l) => l.startsWith('wheel')), isTrue);
    });

    testEngine('classic scrolling reverses the direction', (tester) async {
      direct(natural: false)
        ..pointerDown(1, const Offset(100, 100))
        ..pointerDown(2, const Offset(160, 100))
        ..pointerMove(1, const Offset(100, 130))
        ..pointerMove(2, const Offset(160, 130));
      expect(sink.wheelTotal, const Offset(0, 60));
    });

    testEngine('horizontal scrolling uses dx', (tester) async {
      direct()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerDown(2, const Offset(160, 100))
        ..pointerMove(1, const Offset(80, 100))
        ..pointerMove(2, const Offset(140, 100));
      expect(sink.wheelTotal, const Offset(40, 0));
    });

    testEngine('scrolling is measured in remote pixels at the current zoom', (tester) async {
      view
        ..zoomBy(2, const Offset(200, 200)) // scale 1 now
        ..panBy(const Offset(0, 1000)); // up against the top edge
      direct()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerDown(2, const Offset(160, 100))
        ..pointerMove(1, const Offset(100, 130))
        ..pointerMove(2, const Offset(160, 130));
      expect(sink.wheelTotal, const Offset(0, -30));
    });

    testEngine('wobble below the slop neither scrolls nor zooms', (tester) async {
      direct()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerDown(2, const Offset(160, 100))
        ..pointerMove(1, const Offset(103, 103))
        ..pointerMove(2, const Offset(163, 103));
      expect(sink.log, isEmpty);
      expect(view.zoom, 1);
    });

    testEngine('a pinch zooms the picture and sends no input at all', (tester) async {
      final e = direct()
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
      expect(sink.log, isEmpty, reason: 'releasing after a pinch is no click either');
    });

    testEngine('a pinch can be made with some drift in the fingers', (tester) async {
      direct()
        ..pointerDown(1, const Offset(150, 200))
        ..pointerDown(2, const Offset(250, 200))
        ..pointerMove(1, const Offset(110, 210))
        ..pointerMove(2, const Offset(300, 215));
      expect(view.zoom, greaterThan(1.5));
      expect(sink.log, isEmpty);
    });

    testEngine('pinching out can be reversed and stops at fit', (tester) async {
      final e = direct()
        ..pointerDown(1, const Offset(150, 200))
        ..pointerDown(2, const Offset(250, 200))
        ..pointerMove(1, const Offset(100, 200))
        ..pointerMove(2, const Offset(300, 200));
      expect(view.zoom, closeTo(2, 0.0001));
      e
        ..pointerMove(1, const Offset(190, 200))
        ..pointerMove(2, const Offset(210, 200));
      expect(view.zoom, 1);
    });

    testEngine('the pinch stays centred on the fingers', (tester) async {
      final point = view.toRemote(const Offset(100, 100));
      direct()
        ..pointerDown(1, const Offset(80, 100))
        ..pointerDown(2, const Offset(120, 100))
        ..pointerMove(1, const Offset(60, 100))
        ..pointerMove(2, const Offset(140, 100));
      expect(view.zoom, closeTo(2, 0.0001));
      final still = view.toView(point);
      expect(still.dx, closeTo(100, 0.5));
      expect(still.dy, closeTo(100, 0.5));
    });

    testEngine('after a scroll, the remaining finger does nothing', (tester) async {
      final e = direct()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerDown(2, const Offset(160, 100))
        ..pointerMove(1, const Offset(100, 130))
        ..pointerMove(2, const Offset(160, 130))
        ..pointerUp(1);
      sink.clear();
      e.pointerMove(2, const Offset(260, 330));
      await tester.pump(const Duration(seconds: 1));
      e.pointerUp(2);
      expect(sink.log, isEmpty);
      // The next touch starts normally.
      e.pointerDown(3, const Offset(10, 10));
      await tester.pump(_tick);
      e.pointerUp(3);
      expect(sink.log, ['move 20,20', 'left down', 'left up']);
    });

    testEngine('a third finger abandons the gesture without clicking', (tester) async {
      final e = direct()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerDown(2, const Offset(160, 100))
        ..pointerDown(3, const Offset(220, 100));
      await tester.pump(_tick);
      e
        ..pointerUp(3)
        ..pointerUp(2)
        ..pointerUp(1);
      expect(sink.log, isEmpty);
    });

    testEngine('a long two-finger touch is no click', (tester) async {
      final e = direct()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerDown(2, const Offset(160, 100));
      await tester.pump(const Duration(milliseconds: 700));
      e
        ..pointerUp(1)
        ..pointerUp(2);
      expect(sink.log, isEmpty);
    });

    testEngine('lifting one finger of a pair only clicks once', (tester) async {
      final e = direct()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerDown(2, const Offset(160, 100));
      await tester.pump(_tick);
      e.pointerUp(1);
      await tester.pump(_tick);
      e.pointerUp(2);
      expect(sink.log.where((l) => l.startsWith('right')), ['right down', 'right up']);
    });
  });

  group('direct tap: two fingers on a zoomed-in picture', () {
    /// Both fingers slide by [by], one event each, from two places 60 apart.
    void slide(TouchEngine e, Offset by) {
      const a = Offset(100, 100);
      const b = Offset(160, 100);
      e
        ..pointerDown(1, a)
        ..pointerDown(2, b)
        ..pointerMove(1, a + by)
        ..pointerMove(2, b + by);
    }

    // 800 x 800 display in a 400 x 400 view; at zoom 2 the picture is twice the
    // view, so it can move 200 either way.
    void zoomIn() => view.zoomBy(2, const Offset(200, 200));

    testEngine('move the picture and send nothing while it can still go that way', (
      tester,
    ) async {
      zoomIn();
      final e = direct();
      slide(e, const Offset(0, 30));
      // Natural scrolling: the picture follows the fingers.
      expect(view.pan, const Offset(0, 30));
      expect(sink.log, isEmpty);
      e
        ..pointerMove(1, const Offset(100, 150))
        ..pointerMove(2, const Offset(160, 150));
      expect(view.pan, const Offset(0, 50));
      expect(sink.log, isEmpty);
      e
        ..pointerUp(1)
        ..pointerUp(2);
      expect(sink.log, isEmpty, reason: 'a drag is no tap either');
    });

    testEngine('scroll the other computer with what is left once the picture reached its edge', (
      tester,
    ) async {
      zoomIn();
      view.panBy(const Offset(0, 190)); // 10 short of the top edge
      slide(direct(), const Offset(0, 30));
      expect(view.pan, const Offset(0, 200));
      // 20 of the 30 finger pixels are left, at 1 view pixel per remote pixel.
      expect(sink.wheelTotal, const Offset(0, -20));
    });

    testEngine('and send everything while the picture is already at that edge', (tester) async {
      zoomIn();
      view.panBy(const Offset(0, 1000));
      final e = direct();
      slide(e, const Offset(0, 30));
      expect(view.pan, const Offset(0, 200));
      expect(sink.wheelTotal, const Offset(0, -30));
      e
        ..pointerMove(1, const Offset(100, 150))
        ..pointerMove(2, const Offset(160, 150));
      expect(sink.wheelTotal, const Offset(0, -50));
    });

    testEngine('go back to moving the picture when the fingers turn around', (tester) async {
      zoomIn();
      view.panBy(const Offset(0, 1000));
      final e = direct();
      slide(e, const Offset(0, 30));
      sink.clear();
      e
        ..pointerMove(1, const Offset(100, 110))
        ..pointerMove(2, const Offset(160, 110));
      // 20 back up the way they came: the picture leaves its edge, no wheel.
      expect(view.pan, const Offset(0, 180));
      expect(sink.log, isEmpty);
    });

    testEngine('treat each axis on its own', (tester) async {
      // A wide display in a square view: zoomed in it is wider than the view
      // and exactly as tall, so only sideways is there room to move.
      view = RemoteViewController()
        ..configure(viewport: const Size(400, 400), remote: const Size(1600, 800))
        ..zoomBy(2, const Offset(200, 200));
      slide(direct(), const Offset(30, 30));
      expect(view.pan, const Offset(30, 0));
      // 30 view pixels at 0.5 view pixels per remote pixel: 60 remote pixels.
      expect(sink.wheelTotal, const Offset(0, -60));
    });

    testEngine('go against the fingers when scrolling is not natural', (tester) async {
      zoomIn();
      final e = direct(natural: false);
      slide(e, const Offset(0, 30));
      expect(view.pan, const Offset(0, -30));
      expect(sink.log, isEmpty);
      e.cancelAll();

      // At the bottom edge the rest scrolls the way classic scrolling does.
      view.panBy(const Offset(0, -1000));
      sink.clear();
      slide(direct(natural: false), const Offset(0, 30));
      expect(view.pan, const Offset(0, -200));
      expect(sink.wheelTotal, const Offset(0, 30));
    });

    testEngine('leave a whole picture to scrolling', (tester) async {
      slide(direct(), const Offset(0, 30));
      expect(view.pan, Offset.zero);
      expect(sink.wheelTotal, const Offset(0, -60));
    });
  });

  group('zoomed view', () {
    testEngine('cursor travel is relative to what is on screen at the current zoom', (
      tester,
    ) async {
      view.zoomBy(2, const Offset(200, 200)); // scale 1
      touchpad()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 130));
      expect(sink.log.single, 'move 400,430');
    });
  });

  group('mode', () {
    testEngine('switching mode drops a held button', (tester) async {
      final e = touchpad()..pointerDown(1, const Offset(100, 100));
      await tester.pump(const Duration(milliseconds: 400));
      e.pointerMove(1, const Offset(130, 100));
      expect(e.isDragging, isTrue);
      e.mode = TouchMode.direct;
      expect(sink.log.last, 'left up');
      expect(e.isDragging, isFalse);
      expect(e.mode, TouchMode.direct);
    });

    testEngine('disposing releases everything', (tester) async {
      final e = touchpad()..pointerDown(1, const Offset(100, 100));
      await tester.pump(const Duration(milliseconds: 400));
      e.pointerMove(1, const Offset(130, 100));
      e.dispose();
      expect(sink.log.last, 'left up');
    });

    testEngine('a second mode change does not get in the way of the first', (tester) async {
      final e = touchpad();
      e.mode = TouchMode.direct;
      e.mode = TouchMode.touchpad;
      e.pointerDown(1, const Offset(100, 100));
      await tester.pump(_tick);
      e.pointerUp(1);
      expect(sink.log, ['left down', 'left up']);
    });
  });
}
