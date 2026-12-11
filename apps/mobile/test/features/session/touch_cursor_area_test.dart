import 'dart:ui';

import 'package:flutter/painting.dart' show EdgeInsets;
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_mobile/features/session/touch_engine.dart';
import 'package:kubedesk_mobile/features/session/view_controller.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '_touch_support.dart';

const _frame = Duration(milliseconds: 16);

/// The cursor of the touchpad mode has to stay where it can be seen: not
/// under what lies over the picture (the toolbar), and with the whole of it on
/// the screen where the picture can move on to make room. The viewport is 400 x
/// 400, the display 800 x 800 zoomed to one view pixel per remote pixel (the
/// middle 400 x 400 of it is on screen, the picture may move 200 pixels each
/// way before the toolbar is counted).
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

  TouchEngine engine({Offset cursor = const Offset(400, 400)}) {
    final e = TouchEngine(
      view: view,
      sink: sink,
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

  group('under the toolbar', () {
    setUp(() => view.setInsets(covered: const EdgeInsets.only(bottom: 60), reach: EdgeInsets.zero));

    testEngine('the cursor is held above it, and the picture walks on to bring the rest', (
      tester,
    ) async {
      // View y 320: 20 above the free part of the screen, which ends at 340.
      final e = engine(cursor: const Offset(400, 520))
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 140));
      expect(view.toView(e.cursor).dy, lessThanOrEqualTo(336), reason: '4 pixels of margin');
      expect(view.toView(e.cursor).dy, greaterThan(300));
      await frames(tester, 150);
      // The bottom of the picture came out from under the toolbar...
      expect(view.picture.bottom, closeTo(340, 0.01));
      // ...and the cursor is at the bottom of the other screen, still on the free part;
      // the finger can take it the last few pixels.
      expect(e.cursor.dy, greaterThan(790));
      e.pointerMove(1, const Offset(100, 200));
      expect(e.cursor.dy, 799);
      expect(view.visible.contains(view.toView(e.cursor)), isTrue);
    });

    testEngine('without the toolbar the picture stops at the edge of the view', (tester) async {
      view.setInsets(covered: EdgeInsets.zero, reach: EdgeInsets.zero);
      engine(cursor: const Offset(400, 520))
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 200));
      await frames(tester, 150);
      expect(view.picture.bottom, closeTo(400, 0.01));
    });

    testEngine('a picture that fits the screen still gives way to it', (tester) async {
      // A phone on its side: the display fills the height of the screen.
      view = newView(viewport: const Size(400, 200))
        ..configure(viewport: const Size(400, 200), remote: const Size(800, 400))
        ..setInsets(covered: const EdgeInsets.only(bottom: 60), reach: EdgeInsets.zero);
      expect(view.picture.height, 200);
      expect(view.isZoomed, isFalse);
      final e = engine(cursor: const Offset(400, 350))
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 140));
      await frames(tester, 100);
      expect(view.pan.dy, closeTo(-60, 0.01));
      expect(view.visible.contains(view.toView(e.cursor)), isTrue);
    });

    testEngine('a picture smaller than the free part of the screen stays centred', (tester) async {
      // A phone upright: the display is a strip across the middle.
      view = newView(viewport: const Size(400, 800))
        ..configure(viewport: const Size(400, 800), remote: const Size(800, 400))
        ..setInsets(covered: const EdgeInsets.only(bottom: 60), reach: EdgeInsets.zero);
      engine(cursor: const Offset(400, 350))
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 140));
      await frames(tester, 30);
      expect(view.pan, Offset.zero);
    });

    testEngine('when the room changes under the cursor it is brought back', (tester) async {
      final e = engine(cursor: const Offset(400, 520));
      // The toolbar grows (the panel of keys opens): it takes the cursor's place.
      view.setInsets(covered: const EdgeInsets.only(bottom: 120), reach: EdgeInsets.zero);
      expect(view.visible.contains(view.toView(e.cursor)), isFalse);
      e.keepInView();
      expect(view.visible.contains(view.toView(e.cursor)), isTrue);
      expect(view.toView(e.cursor).dy, lessThanOrEqualTo(280 - 4));
    });
  });

  group('the whole cursor', () {
    testEngine('is kept on the screen, not only its tip', (tester) async {
      // An arrow reaches 14 to the right and 24 down from its tip.
      view.setInsets(covered: EdgeInsets.zero, reach: const EdgeInsets.only(right: 14, bottom: 24));
      final e = engine(cursor: const Offset(580, 580))
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(150, 150));
      final at = view.toView(e.cursor);
      expect(at.dx, lessThanOrEqualTo(400 - 14 - 4));
      expect(at.dy, lessThanOrEqualTo(400 - 24 - 4));
      await frames(tester, 200);
      // The picture came to its end, with the cursor kept clear of the edge.
      expect(view.picture.bottomRight, const Offset(400, 400));
      expect(view.toView(e.cursor).dx, lessThanOrEqualTo(400 - 14 - 4));
      // At the corner of the other screen the finger takes the tip as far as the
      // edge, like a real pointer there.
      e.pointerMove(1, const Offset(300, 300));
      expect(e.cursor, const Offset(799, 799));
      expect(view.cursorArea.contains(view.toView(e.cursor)), isFalse);
      expect(view.visible.contains(view.toView(e.cursor)), isTrue);
    });

    testEngine('starts the picture before the cursor is at the edge', (tester) async {
      view.setInsets(covered: EdgeInsets.zero, reach: const EdgeInsets.only(right: 20));
      // View x 345: outside the plain band (360 up) but inside the one that starts
      // 20 pixels earlier.
      engine(cursor: const Offset(545, 400))
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(110, 100));
      expect(view.pan, Offset.zero);
      await frames(tester, 6);
      expect(view.pan.dx, lessThan(0));
    });
  });

  group('after the room for the cursor changed', () {
    testEngine('the direct mode leaves the cursor where the last tap put it', (tester) async {
      final e = TouchEngine(view: view, sink: sink, mode: TouchMode.direct, config: plain);
      engines.add(e);
      e
        ..pointerDown(1, const Offset(100, 380))
        ..pointerUp(1);
      sink.clear();
      view.setInsets(covered: const EdgeInsets.only(bottom: 120), reach: EdgeInsets.zero);
      e.keepInView();
      expect(sink.log, isEmpty);
    });

    testEngine('a view that only watches does not move the cursor either', (tester) async {
      final e = engine(cursor: const Offset(400, 520))..viewOnly = true;
      view.setInsets(covered: const EdgeInsets.only(bottom: 120), reach: EdgeInsets.zero);
      e.keepInView();
      expect(sink.log, isEmpty);
    });
  });

  group('a cursor the other computer hides', () {
    testEngine('is shown again as soon as a finger moves it', (tester) async {
      final e = engine();
      expect(e.shownDespiteHidden, isFalse);
      e
        ..pointerDown(1, const Offset(100, 100))
        ..pointerMove(1, const Offset(100, 130));
      expect(e.shownDespiteHidden, isTrue);
      e.remoteCursorHidden();
      expect(e.shownDespiteHidden, isFalse);
      e.pointerMove(1, const Offset(100, 160));
      expect(e.shownDespiteHidden, isTrue);
    });
  });
}
