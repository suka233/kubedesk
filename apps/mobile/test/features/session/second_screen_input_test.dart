import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/session/second_screen_input.dart';
import 'package:kubedesk_mobile/features/session/touch_engine.dart';
import 'package:kubedesk_mobile/features/session/view_controller.dart';

class _Mouse implements MouseSink {
  final events = <Object>[];

  @override
  void moveTo(Offset remote) => events.add(remote);

  @override
  void button(MouseButton button, bool down) => events.add((button, down));

  @override
  void wheel(double dx, double dy) => events.add(Offset(dx, dy));

  @override
  void scroll(double dx, double dy, {ScrollPhase? phase, MomentumPhase? momentum}) =>
      events.add((Offset(dx, dy), phase, momentum));
}

class _Pen implements SecondScreenPenAccess {
  final samples = <PenSample>[];

  @override
  bool get supportsPen => true;

  @override
  void sendPen(PenSample sample) => samples.add(sample);
}

SecondScreenInput _input(_Mouse mouse, {_Pen? pen}) {
  final input = SecondScreenInput(
    view: RemoteViewController(),
    mouse: mouse,
    platform: TargetPlatform.android,
    canSend: () => true,
    naturalScroll: () => true,
    moveCursor: (_) {},
    pen: pen,
  );
  input.configure(const Size(300, 400), const Size(600, 800));
  addTearDown(() {
    input.dispose();
    input.view.dispose();
  });
  return input;
}

void _down(SecondScreenInput input, Offset at, {int finger = 1, int ms = 0}) => input.pointerDown(
  PointerDownEvent(
    pointer: finger,
    position: at,
    timeStamp: Duration(milliseconds: ms),
  ),
);

void _move(SecondScreenInput input, Offset at, {int finger = 1, int ms = 30}) => input.pointerMove(
  PointerMoveEvent(
    pointer: finger,
    position: at,
    timeStamp: Duration(milliseconds: ms),
  ),
);

void _up(SecondScreenInput input, Offset at, {int finger = 1, int ms = 80}) => input.pointerUp(
  PointerUpEvent(
    pointer: finger,
    position: at,
    timeStamp: Duration(milliseconds: ms),
  ),
);

void main() {
  testWidgets('tap, drag and long press map directly to mouse input', (tester) async {
    final mouse = _Mouse();
    final input = _input(mouse);
    const start = Offset(60, 110);
    _down(input, start);
    _up(input, start);
    expect(mouse.events, [
      const Offset(120, 220),
      (MouseButton.left, true),
      (MouseButton.left, false),
    ]);

    mouse.events.clear();
    _down(input, start);
    _move(input, const Offset(100, 150));
    _up(input, const Offset(125, 150));
    expect(mouse.events, [
      const Offset(120, 220),
      (MouseButton.left, true),
      const Offset(200, 300),
      const Offset(250, 300),
      (MouseButton.left, false),
    ]);

    mouse.events.clear();
    _down(input, start);
    await tester.pump(kLongPressTimeout);
    _up(input, start);
    expect(mouse.events, [
      const Offset(120, 220),
      (MouseButton.right, true),
      (MouseButton.right, false),
    ]);
  });

  testWidgets('two-finger tap sends a right click and three fingers are ignored', (tester) async {
    final mouse = _Mouse();
    final input = _input(mouse);
    const first = Offset(60, 110);
    const second = Offset(100, 110);
    _down(input, first);
    _down(input, second, finger: 2);
    _up(input, second, finger: 2);
    _up(input, first);
    expect(mouse.events, [
      const Offset(160, 220),
      (MouseButton.right, true),
      (MouseButton.right, false),
    ]);

    mouse.events.clear();
    _down(input, first);
    _down(input, second, finger: 2);
    _down(input, const Offset(200, 120), finger: 3);
    _move(input, const Offset(200, 200));
    _up(input, second, finger: 2);
    _up(input, first);
    _up(input, const Offset(200, 120), finger: 3);
    expect(mouse.events, isEmpty);
  });

  testWidgets('two-finger scroll sends phases, a fling and a clean interruption', (tester) async {
    final mouse = _Mouse();
    final input = _input(mouse);
    _down(input, const Offset(50, 100));
    _down(input, const Offset(100, 100), finger: 2);
    for (final ms in [10, 20, 30, 40, 50]) {
      _move(input, Offset(50, 100.0 + ms * 2), ms: ms);
      _move(input, Offset(100, 100.0 + ms * 2), finger: 2, ms: ms);
    }
    _up(input, const Offset(50, 200), ms: 55);
    _up(input, const Offset(100, 200), finger: 2, ms: 55);
    expect(mouse.events.first, const Offset(150, 200));
    expect(mouse.events[1], (Offset.zero, ScrollPhase.began, null));
    expect(mouse.events.last, (Offset.zero, ScrollPhase.ended, null));
    final started = mouse.events.length;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final (delta, phase, momentum) =
        mouse.events[started] as (Offset, ScrollPhase?, MomentumPhase?);
    expect(delta.dy, lessThan(0));
    expect(phase, isNull);
    expect(momentum, MomentumPhase.began);
    _down(input, const Offset(80, 80));
    expect(mouse.events.last, (Offset.zero, null, MomentumPhase.ended));
    input.cancelAll();
  });

  testWidgets('mapping uses the fitted picture across rotation and zoom', (tester) async {
    final mouse = _Mouse();
    final input = _input(mouse);
    input.configure(const Size(300, 500), const Size(1200, 1600));
    _down(input, const Offset(150, 20));
    _up(input, const Offset(150, 20));
    expect(mouse.events, isEmpty);
    _down(input, const Offset(150, 75));
    _up(input, const Offset(150, 75));
    expect(mouse.events.first, const Offset(600, 100));
    mouse.events.clear();

    input.configure(const Size(450, 300), const Size(1600, 1200));
    _down(input, const Offset(125, 70));
    _up(input, const Offset(125, 70));
    expect(mouse.events.first, const Offset(400, 280));
    mouse.events.clear();
    input.view.zoomBy(2, const Offset(225, 150));
    _down(input, const Offset(125, 70));
    _up(input, const Offset(125, 70));
    expect(mouse.events.first, const Offset(600, 440));
  });

  testWidgets('native pen forwards pressure, tilt, hover and cancellation', (tester) async {
    final mouse = _Mouse();
    final pen = _Pen();
    final input = _input(mouse, pen: pen);
    input.penHover(const Offset(90, 95), tilt: math.pi / 4, orientation: math.pi / 2);
    input.pointerDown(
      const PointerDownEvent(
        pointer: 7,
        kind: PointerDeviceKind.stylus,
        position: Offset(100, 110),
        pressure: 0.4,
        pressureMin: 0.2,
        pressureMax: 1,
        tilt: math.pi / 4,
        orientation: math.pi / 2,
      ),
    );
    input.pointerCancel(const PointerCancelEvent(pointer: 7, kind: PointerDeviceKind.stylus));
    expect(pen.samples.map((sample) => sample.phase), [
      PenPhase.hover,
      PenPhase.down,
      PenPhase.cancel,
    ]);
    expect(pen.samples[1].position, const Offset(200, 220));
    expect(pen.samples[1].pressure, closeTo(0.25, 1e-6));
    expect((pen.samples[1].tiltX, pen.samples[1].tiltY), (45, 0));
    expect(mouse.events, isEmpty);
  });

  testWidgets('pen fallback and a physical mouse use the regular mouse input', (tester) async {
    final mouse = _Mouse();
    final input = _input(mouse);
    input.pointerDown(
      const PointerDownEvent(pointer: 7, kind: PointerDeviceKind.stylus, position: Offset(30, 40)),
    );
    input.pointerMove(
      const PointerMoveEvent(pointer: 7, kind: PointerDeviceKind.stylus, position: Offset(35, 50)),
    );
    input.pointerUp(
      const PointerUpEvent(pointer: 7, kind: PointerDeviceKind.stylus, position: Offset(35, 50)),
    );
    expect(mouse.events, [
      const Offset(60, 80),
      (MouseButton.left, true),
      const Offset(70, 100),
      const Offset(70, 100),
      (MouseButton.left, false),
    ]);
    mouse.events.clear();
    input.pointerDown(
      const PointerDownEvent(
        pointer: 9,
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
        position: Offset(50, 50),
      ),
    );
    input.pointerUp(
      const PointerUpEvent(pointer: 9, kind: PointerDeviceKind.mouse, position: Offset(50, 50)),
    );
    expect(mouse.events, [
      const Offset(100, 100),
      (MouseButton.right, true),
      const Offset(100, 100),
      (MouseButton.right, false),
    ]);
  });
}
