import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_mobile/features/session/touch_engine.dart';
import 'package:kubedesk_mobile/features/session/view_controller.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '_touch_support.dart';

/// While somebody else holds the mouse of the other computer, the cursor of the phone is its own
/// pointer: what the finger does is sent as before (the other computer turns it into a pointer for
/// the others), and what the other computer says about its own pointer does not move it.
void main() {
  late RecordingSink sink;
  late RemoteViewController view;
  late TouchEngine engine;

  setUp(() {
    sink = RecordingSink();
    view = newView();
    engine = TouchEngine(
      view: view,
      sink: sink,
      config: plain,
      initialCursor: const Offset(400, 400),
    );
    addTearDown(engine.dispose);
  });

  test(
    'reports of the other computer\'s pointer are ignored, before and after a finger moved it',
    () {
      engine.independentPointer = true;
      engine.syncCursor(const Offset(100, 100), external: true);
      expect(engine.cursor, const Offset(400, 400));
      engine
        ..pointerDown(1, const Offset(200, 200))
        ..pointerMove(1, const Offset(220, 200))
        ..pointerUp(1);
      final placed = engine.cursor;
      engine.syncCursor(const Offset(100, 100), external: true);
      expect(engine.cursor, placed);
      expect(engine.isFollowing, isFalse);
    },
  );

  test('a finger still moves the cursor and sends it', () {
    engine.independentPointer = true;
    engine
      ..pointerDown(1, const Offset(200, 200))
      ..pointerMove(1, const Offset(220, 200))
      ..pointerUp(1);
    // 20 pixels of the finger are 40 remote pixels at half a view pixel per remote pixel.
    expect(engine.cursor, const Offset(440, 400));
    expect(sink.log, ['move 440,400']);
  });

  test('a tap is a click at the pointer', () {
    engine.independentPointer = true;
    engine
      ..pointerDown(1, const Offset(200, 200))
      ..pointerUp(1);
    expect(sink.log, ['left down', 'left up']);
    expect(engine.cursor, const Offset(400, 400));
  });

  test('a glide toward the other computer\'s pointer that was under way is dropped', () {
    engine
      ..pointerDown(1, const Offset(200, 200))
      ..pointerMove(1, const Offset(210, 200))
      ..pointerUp(1);
    engine.syncCursor(const Offset(100, 100), external: true);
    engine.independentPointer = true;
    expect(engine.isFollowing, isFalse);
    expect(engine.cursor, const Offset(420, 400));
  });

  test('turning it off lets the reports in again', () {
    engine.independentPointer = true;
    engine.independentPointer = false;
    engine.syncCursor(const Offset(100, 100));
    expect(engine.cursor, const Offset(100, 100));
  });

  test('says when it changes, and when a finger comes and goes', () {
    var notified = 0;
    engine.addListener(() => notified++);
    engine.independentPointer = true;
    expect(notified, 1);
    engine.independentPointer = true;
    expect(notified, 1);
    engine.pointerDown(1, const Offset(200, 200));
    expect(notified, 2);
    engine.pointerUp(1);
    expect(notified, greaterThan(2));
  });

  test('works the same in the direct mode: the touched place is the pointer', () {
    engine.mode = TouchMode.direct;
    engine.independentPointer = true;
    engine
      ..pointerDown(1, const Offset(100, 100))
      ..pointerUp(1);
    expect(engine.cursor, const Offset(200, 200));
    expect(sink.log, ['move 200,200', 'left down', 'left up']);
  });
}
