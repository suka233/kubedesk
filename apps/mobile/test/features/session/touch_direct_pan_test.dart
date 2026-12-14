import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_mobile/features/session/scroll_bar_controller.dart';
import 'package:kubedesk_mobile/features/session/touch_engine.dart';
import 'package:kubedesk_mobile/features/session/view_controller.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '_touch_support.dart';

Duration ms(int v) => Duration(milliseconds: v);

/// The direct mode: one finger moves the picture; a tap, two quick taps and a
/// long press click where they are and are shown at the finger; the scroll bar
/// is there as in the touchpad mode. The viewport is 400 x 400, the display
/// 800 x 800 (half a view pixel per remote pixel; the number of the zoomed
/// ones is said where it is used).
void main() {
  final engines = <TouchEngine>[];
  late RecordingSink sink;
  late RemoteViewController view;
  late List<TouchHaptic> haptics;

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

  TouchEngine direct() {
    final e = TouchEngine(
      view: view,
      sink: sink,
      mode: TouchMode.direct,
      config: plain,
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

  group('one finger slides', () {
    setUp(() => view.zoomBy(2, const Offset(200, 200))); // one view pixel per remote pixel

    testEngine('the picture goes with it, from where it touched, and nothing is sent', (
      tester,
    ) async {
      final e = direct()..pointerDown(1, const Offset(200, 200));
      e.pointerMove(1, const Offset(205, 200));
      expect(view.pan, Offset.zero, reason: 'within the slop it may still be a tap');
      e.pointerMove(1, const Offset(230, 190));
      expect(view.pan, const Offset(30, -10), reason: 'all the way from the touch');
      e.pointerMove(1, const Offset(250, 190));
      expect(view.pan, const Offset(50, -10));
      e.pointerUp(1);
      expect(view.pan, const Offset(50, -10));
      expect(sink.log, isEmpty);
      expect(e.isDragging, isFalse);
      expect(e.isTouching, isFalse);
      expect(haptics, isEmpty);
      expect(e.echo.value, isNull);
    });

    testEngine('goes past the edge of the picture until a quarter of the screen is left', (
      tester,
    ) async {
      final e = direct()..pointerDown(1, const Offset(100, 200));
      e.pointerMove(1, const Offset(350, 200));
      expect(view.pan.dx, 250, reason: 'past the edge, 200 pixels away');
      e.pointerMove(1, const Offset(700, 200));
      // 800 pixels of picture on a 400 pixel screen: 100 of them stay on it.
      expect(view.pan.dx, 500);
      e.pointerMove(1, const Offset(100, 200));
      // The finger came back all the way: so does the picture, from the limit.
      expect(view.pan.dx, -100);
      e.pointerUp(1);
      expect(view.pan.dx, -100, reason: 'it stays where it was left');
      expect(sink.log, isEmpty);
    });

    testEngine('does not turn into a long press, however long it lasts', (tester) async {
      final e = direct()..pointerDown(1, const Offset(200, 200));
      e.pointerMove(1, const Offset(230, 200));
      await tester.pump(ms(700));
      expect(sink.log, isEmpty);
      expect(haptics, isEmpty);
      e.pointerUp(1);
    });

    testEngine('a second finger makes it a pinch, which neither clicks nor right clicks', (
      tester,
    ) async {
      final e = direct()..pointerDown(1, const Offset(150, 200));
      e.pointerMove(1, const Offset(170, 200));
      e.pointerDown(2, const Offset(250, 200));
      e
        ..pointerMove(2, const Offset(290, 200))
        ..pointerMove(1, const Offset(150, 200));
      expect(view.zoom, greaterThan(2), reason: 'the fingers went apart');
      e
        ..pointerUp(1)
        ..pointerUp(2);
      expect(sink.log, isEmpty);
    });

    testEngine('two fingers that join a slide and lift at once do not right click', (
      tester,
    ) async {
      final e = direct()..pointerDown(1, const Offset(150, 200));
      e.pointerMove(1, const Offset(180, 200));
      e.pointerDown(2, const Offset(250, 200));
      await tester.pump(ms(50));
      e
        ..pointerUp(1)
        ..pointerUp(2);
      expect(sink.log, isEmpty);
      expect(e.echo.value, isNull);
    });

    testEngine('with two fingers the picture and the other computer still scroll', (
      tester,
    ) async {
      final e = direct()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerDown(2, const Offset(160, 100))
        ..pointerMove(1, const Offset(100, 130))
        ..pointerMove(2, const Offset(160, 130));
      // The zoomed picture goes first.
      expect(view.pan.dy, 30);
      expect(sink.log, isEmpty);
      e
        ..pointerUp(1)
        ..pointerUp(2);
    });
  });

  testEngine('with the whole picture on screen one finger moves it anywhere', (tester) async {
    final e = direct()..pointerDown(1, const Offset(100, 100));
    e.pointerMove(1, const Offset(160, 150));
    expect(view.pan, const Offset(60, 50));
    e.pointerMove(1, const Offset(-900, 900));
    // A quarter of the 400 pixel picture stays on the screen.
    expect(view.pan, const Offset(-300, 300));
    e.pointerUp(1);
    expect(view.isAdjusted, isTrue);
    expect(sink.log, isEmpty);
  });

  testEngine('a pinch keeps a picture that one finger moved where it is', (tester) async {
    final e = direct()..pointerDown(1, const Offset(200, 200));
    e
      ..pointerMove(1, const Offset(300, 200))
      ..pointerUp(1);
    expect(view.pan.dx, 100);
    // The fingers go apart around the middle of the moved picture.
    e
      ..pointerDown(1, const Offset(250, 200))
      ..pointerDown(2, const Offset(350, 200))
      ..pointerMove(1, const Offset(230, 200))
      ..pointerMove(2, const Offset(370, 200));
    expect(view.zoom, closeTo(1.4, 1e-9));
    expect(view.pan.dx, closeTo(100, 1e-9), reason: 'not pulled back towards the middle');
    e
      ..pointerUp(1)
      ..pointerUp(2);
    expect(sink.log, isEmpty);
  });

  group('a tap, two taps and a long press', () {
    testEngine('a tap clicks where the finger is, and is shown there', (tester) async {
      final e = direct()..pointerDown(1, const Offset(100, 50));
      await tester.pump(ms(70));
      e.pointerUp(1);
      expect(sink.log, ['move 200,100', 'left down', 'left up']);
      expect(e.echo.value?.kind, TouchEchoKind.tap);
      expect(e.echo.value?.at, const Offset(100, 50));
      expect(haptics, [TouchHaptic.tap]);
    });

    testEngine('a second tap soon after, close by, is shown as a double click', (tester) async {
      final e = direct()..pointerDown(1, const Offset(100, 50));
      await tester.pump(ms(60));
      e.pointerUp(1);
      await tester.pump(ms(120));
      e.pointerDown(1, const Offset(104, 52));
      await tester.pump(ms(60));
      e.pointerUp(1);
      expect(sink.log.where((l) => l == 'left down').length, 2);
      expect(e.echo.value?.kind, TouchEchoKind.doubleTap);
      expect(haptics, [TouchHaptic.tap, TouchHaptic.doubleTap]);
      // A third one starts afresh.
      await tester.pump(ms(120));
      e.pointerDown(1, const Offset(104, 52));
      await tester.pump(ms(60));
      e.pointerUp(1);
      expect(e.echo.value?.kind, TouchEchoKind.tap);
    });

    testEngine('a tap after the time, or far away, is a tap of its own', (tester) async {
      final e = direct()..pointerDown(1, const Offset(100, 50));
      await tester.pump(ms(60));
      e.pointerUp(1);
      await tester.pump(ms(600));
      e.pointerDown(1, const Offset(100, 50));
      await tester.pump(ms(60));
      e.pointerUp(1);
      expect(e.echo.value?.kind, TouchEchoKind.tap);
      await tester.pump(ms(100));
      e.pointerDown(1, const Offset(300, 250));
      await tester.pump(ms(60));
      e.pointerUp(1);
      expect(e.echo.value?.kind, TouchEchoKind.tap);
      expect(haptics, [TouchHaptic.tap, TouchHaptic.tap, TouchHaptic.tap]);
    });

    testEngine('a long press right clicks where the finger is, is shown, and buzzes once', (
      tester,
    ) async {
      final e = direct()..pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(400));
      expect(sink.log, isEmpty, reason: 'half a second, as before');
      expect(e.echo.value, isNull);
      await tester.pump(ms(120));
      expect(sink.log, ['move 200,200', 'right down', 'right up']);
      expect(e.echo.value?.kind, TouchEchoKind.longPress);
      expect(e.echo.value?.at, const Offset(100, 100));
      e.pointerUp(1);
      expect(haptics, [TouchHaptic.longPress]);
      expect(sink.log.length, 3, reason: 'lifting after it clicks nothing');
    });

    testEngine('a tap with two fingers right clicks between them, and is shown there', (
      tester,
    ) async {
      final e = direct()
        ..pointerDown(1, const Offset(100, 100))
        ..pointerDown(2, const Offset(140, 100));
      await tester.pump(ms(40));
      e
        ..pointerUp(1)
        ..pointerUp(2);
      expect(sink.log, ['move 240,200', 'right down', 'right up']);
      expect(e.echo.value?.kind, TouchEchoKind.rightClick);
      expect(e.echo.value?.at, const Offset(120, 100));
      expect(haptics, [TouchHaptic.rightClick]);
    });

    testEngine('a tap in the letterbox, and a tap that only watches, are not shown', (
      tester,
    ) async {
      view = newView(viewport: const Size(400, 800));
      final e = direct()..pointerDown(1, const Offset(100, 50));
      await tester.pump(ms(40));
      e.pointerUp(1);
      expect(e.echo.value, isNull);
      e.viewOnly = true;
      e.pointerDown(1, const Offset(100, 400));
      await tester.pump(ms(40));
      e.pointerUp(1);
      expect(e.echo.value, isNull);
      expect(sink.log, isEmpty);
    });

    testEngine('the touchpad mode shows nothing of the kind', (tester) async {
      final e = TouchEngine(
        view: view,
        sink: sink,
        config: plain,
        initialCursor: const Offset(400, 400),
      );
      engines.add(e);
      e.pointerDown(1, const Offset(100, 100));
      await tester.pump(ms(60));
      e.pointerUp(1);
      expect(sink.log, ['left down', 'left up']);
      expect(e.echo.value, isNull);
      expect(haptics, isEmpty);
    });
  });

  group('the scroll bar', () {
    testEngine('works as in the touchpad mode, at the pointer', (tester) async {
      final e = direct();
      e.scrollBar.tap(ScrollArrow.down);
      await tester.pump(ms(1000));
      // Nothing was tapped yet: the other computer's pointer is where the cursor
      // is (the middle) and the wheel goes there.
      expect(sink.log.first, 'move 400,400');
      expect(sink.log.where((l) => l.startsWith('scroll 0,') && l.endsWith('changed')), isNotEmpty);
      expect(sink.log.last, 'scroll 0,0 ended');
    });

    testEngine('scrolls what was tapped last', (tester) async {
      final e = direct()..pointerDown(1, const Offset(100, 50));
      await tester.pump(ms(60));
      e.pointerUp(1);
      sink.clear();
      e.scrollBar.tap(ScrollArrow.down);
      await tester.pump(ms(1000));
      expect(sink.log.any((l) => l.startsWith('move')), isFalse, reason: 'the pointer is there');
      expect(sink.log.any((l) => l.startsWith('scroll')), isTrue);
    });

    testEngine('scrolls the middle of the screen when the cursor was moved out of sight', (
      tester,
    ) async {
      view.zoomBy(2, const Offset(200, 200));
      final e = direct()..pointerDown(1, const Offset(10, 10));
      await tester.pump(ms(60));
      e.pointerUp(1);
      expect(e.cursor, const Offset(210, 210));
      view.panBy(const Offset(-200, -200));
      expect(view.toView(e.cursor).dx, lessThan(0));
      sink.clear();
      e.scrollBar.tap(ScrollArrow.down);
      await tester.pump(ms(1000));
      // The middle of the screen, (200, 200), over the picture that moved.
      expect(sink.log.first, 'move 600,600');
    });

    testEngine('is off while nothing may be sent', (tester) async {
      final e = direct()..viewOnly = true;
      e.scrollBar.tap(ScrollArrow.down);
      await tester.pump(ms(1000));
      expect(sink.log, isEmpty);
    });
  });
}
