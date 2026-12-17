import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/home/home_gate.dart';
import 'package:kubedesk_mobile/shell/screen_awake.dart';

import '../../support/cast_fakes.dart';
import '../../support/harness.dart';
import '../../support/presentation_calls.dart';
import '../../support/second_screen_fakes.dart';

// The second screen page is the one the tablet's input is built into: what a finger, a stylus and a
// mouse do there is told in the tests of `SecondScreenInput`; these tell that the page wires it up.

const _tablet = Size(1180, 820);

final _view = find.byKey(const ValueKey('second-screen-view'));

Future<(FakeSecondScreen, MockRemoteSession, SecondScreenSession)> _open(
  WidgetTester tester, {
  bool pen = false,
  Size size = _tablet,
}) async {
  final api = FakeSecondScreen();
  addTearDown(api.dispose);
  await pumpMobileApp(
    tester,
    Builder(builder: (_) => HomeGate(secondScreens: api)),
    size: size,
    createClient: (options) => FakeSecondScreenClient(api, options: options),
  );
  recordPresentation();
  final screen = api.connect(pen: pen);
  await tester.pumpAndSettle();
  expect(_view, findsOneWidget);
  // Pictures come in with frames; the display of the session is what the finger is mapped to.
  return (api, screen.session! as MockRemoteSession, screen);
}

/// The middle of the page, where the picture is.
Offset _middle(WidgetTester tester) => tester.getCenter(_view);

List<String> _log(MockRemoteSession s) => s.debugInputLog;

void main() {
  testWidgets('a tap with a finger is a click of the left button where it landed', (tester) async {
    final (_, session, _) = await _open(tester);
    final at = _middle(tester);
    final tap = await tester.startGesture(at, kind: PointerDeviceKind.touch);
    await tap.up();
    await tester.pump(const Duration(milliseconds: 50));
    expect(_log(session).where((e) => e.startsWith('button left')), [
      'button left down',
      'button left up',
    ]);
  });

  testWidgets('a finger that moves far drags with the left button held', (tester) async {
    final (_, session, _) = await _open(tester);
    final at = _middle(tester);
    final drag = await tester.startGesture(at, kind: PointerDeviceKind.touch);
    await drag.moveBy(const Offset(40, 0));
    await tester.pump(const Duration(milliseconds: 30));
    await drag.moveBy(const Offset(40, 0));
    await drag.up();
    await tester.pump(const Duration(milliseconds: 50));
    final log = _log(session);
    expect(log.where((e) => e.startsWith('button left')), ['button left down', 'button left up']);
    expect(log.where((e) => e.startsWith('move')).length, greaterThanOrEqualTo(2));
  });

  testWidgets('a long press is a click of the right button', (tester) async {
    final (_, session, _) = await _open(tester);
    final press = await tester.startGesture(_middle(tester), kind: PointerDeviceKind.touch);
    await tester.pump(const Duration(milliseconds: 700));
    await press.up();
    await tester.pump(const Duration(milliseconds: 50));
    expect(_log(session).where((e) => e.startsWith('button right')), [
      'button right down',
      'button right up',
    ]);
  });

  testWidgets('two fingers that move together scroll, and two that tap click the right button', (
    tester,
  ) async {
    final (_, session, _) = await _open(tester);
    final at = _middle(tester);
    final a = await tester.startGesture(at, pointer: 1, kind: PointerDeviceKind.touch);
    final b = await tester.startGesture(
      at + const Offset(40, 0),
      pointer: 2,
      kind: PointerDeviceKind.touch,
    );
    for (var i = 0; i < 4; i++) {
      await a.moveBy(const Offset(0, -30));
      await b.moveBy(const Offset(0, -30));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    await tester.pump(const Duration(milliseconds: 50));
    expect(session.debugScrollEvents, isNotEmpty);
    expect(session.debugScrollEvents.any((e) => e.dy != 0), isTrue);
    await tester.pumpAndSettle();

    final c = await tester.startGesture(at, pointer: 3, kind: PointerDeviceKind.touch);
    final d = await tester.startGesture(
      at + const Offset(40, 0),
      pointer: 4,
      kind: PointerDeviceKind.touch,
    );
    await c.up();
    await d.up();
    await tester.pump(const Duration(milliseconds: 50));
    expect(_log(session).where((e) => e.startsWith('button right')), [
      'button right down',
      'button right up',
    ]);
  });

  testWidgets('a stylus sends pressure and tilt where the computer takes a pen', (tester) async {
    final (_, session, _) = await _open(tester, pen: true);
    final pen = await tester.startGesture(_middle(tester), kind: PointerDeviceKind.stylus);
    await pen.moveBy(const Offset(20, 10));
    await pen.up();
    await tester.pump(const Duration(milliseconds: 50));
    final pens = _log(session).where((e) => e.startsWith('pen ')).toList();
    expect(pens.first, startsWith('pen down'));
    expect(pens.any((e) => e.startsWith('pen move')), isTrue);
    expect(pens.last, startsWith('pen up'));
    // The pen is not also a mouse.
    expect(_log(session).where((e) => e.startsWith('button')), isEmpty);
  });

  testWidgets('a stylus is a mouse where the computer takes no pen', (tester) async {
    final (_, session, _) = await _open(tester);
    final pen = await tester.startGesture(_middle(tester), kind: PointerDeviceKind.stylus);
    await pen.up();
    await tester.pump(const Duration(milliseconds: 50));
    expect(_log(session).where((e) => e.startsWith('pen ')), isEmpty);
    expect(_log(session).where((e) => e.startsWith('button left')), [
      'button left down',
      'button left up',
    ]);
  });

  testWidgets('a mouse works the screen with its buttons', (tester) async {
    final (_, session, _) = await _open(tester);
    final mouse = await tester.startGesture(
      _middle(tester),
      kind: PointerDeviceKind.mouse,
      buttons: kPrimaryMouseButton,
    );
    await mouse.up();
    await tester.pump(const Duration(milliseconds: 50));
    expect(_log(session).where((e) => e.startsWith('button left')), [
      'button left down',
      'button left up',
    ]);
  });

  testWidgets('while the link is coming back a finger sends nothing, and again when it is back', (
    tester,
  ) async {
    final (api, session, screen) = await _open(tester);
    api.setPhase(screen.id, SecondScreenPhase.reconnecting);
    await tester.pump();
    await tester.pump();
    final blocked = await tester.startGesture(_middle(tester), kind: PointerDeviceKind.touch);
    await blocked.up();
    await tester.pump(const Duration(milliseconds: 50));
    expect(_log(session).where((e) => e.startsWith('button')), isEmpty);

    api.setPhase(screen.id, SecondScreenPhase.live);
    await tester.pump();
    await tester.pump();
    final tap = await tester.startGesture(_middle(tester), kind: PointerDeviceKind.touch);
    await tap.up();
    await tester.pump(const Duration(milliseconds: 50));
    expect(_log(session).where((e) => e.startsWith('button left')), [
      'button left down',
      'button left up',
    ]);
  });

  testWidgets('a finger that is down when the link goes lets go of what it held', (tester) async {
    final (api, session, screen) = await _open(tester);
    final drag = await tester.startGesture(_middle(tester), kind: PointerDeviceKind.touch);
    await drag.moveBy(const Offset(60, 0));
    await tester.pump(const Duration(milliseconds: 30));
    expect(_log(session).where((e) => e == 'button left down'), isNotEmpty);
    api.setPhase(screen.id, SecondScreenPhase.reconnecting);
    await tester.pump();
    await tester.pump();
    // The button that was held is let go: it must not stay down on the other computer.
    expect(_log(session).where((e) => e == 'button left up'), isNotEmpty);
    await drag.up();
  });

  testWidgets('a turn of the screen reports the new size, and low latency stays on', (
    tester,
  ) async {
    final presentation = recordPresentation();
    final api = FakeSecondScreen();
    addTearDown(api.dispose);
    await pumpMobileApp(
      tester,
      Builder(builder: (_) => HomeGate(secondScreens: api)),
      size: _tablet,
      createClient: (options) => FakeSecondScreenClient(api, options: options),
    );
    api.connect();
    await tester.pumpAndSettle();
    expect(presentation.calls.last, (lowLatency: true, keepAwake: true));
    final before = presentation.calls.length;

    // The tablet is turned.
    tester.view.physicalSize = Size(_tablet.height, _tablet.width);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(presentation.calls.length, greaterThan(before));
    expect(presentation.calls.last, (lowLatency: true, keepAwake: true));
  });

  testWidgets('a cast and a second screen at once keep the screen on until both are over', (
    tester,
  ) async {
    final presentation = recordPresentation();
    final second = FakeSecondScreen();
    final casts = FakeCast();
    addTearDown(second.dispose);
    await pumpMobileApp(
      tester,
      Builder(
        builder: (_) => HomeGate(casts: casts, secondScreens: second),
      ),
      size: _tablet,
      createClient: (options) => FakeSecondScreenClient(second, options: options),
    );

    final session = MockRemoteSession(
      options: const MockOptions.test(),
      sessionId: 'in-1',
      peerId: 'studio-laptop',
      peerName: 'Studio Laptop',
    );
    addTearDown(session.close);
    await casts.setReceiving(true);
    casts.publish(
      current: IncomingCast(
        sessionId: 'in-1',
        fromId: 'studio-laptop',
        fromName: 'Studio Laptop',
        sourceName: 'Main Display',
        controlAllowed: false,
        session: session,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cast-view-page')), findsOneWidget);
    expect(presentation.calls.last, (lowLatency: true, keepAwake: true));

    final screen = second.connect();
    await tester.pumpAndSettle();
    expect(_view, findsOneWidget);
    expect(presentation.calls.last, (lowLatency: true, keepAwake: true));
    expect(ScreenAwake.holders, 2);

    // One going does not let the screen go, nor the display leave its fast mode.
    second.remove(screen.id);
    await tester.pumpAndSettle();
    expect(_view, findsNothing);
    expect(find.byKey(const ValueKey('cast-view-page')), findsOneWidget);
    expect(presentation.calls.last, (lowLatency: true, keepAwake: true));
    expect(ScreenAwake.holders, 1);

    // The last one going puts the window back as it was, with a single request.
    await casts.setReceiving(false);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cast-view-page')), findsNothing);
    expect(presentation.calls.last, (lowLatency: false, keepAwake: false));
    expect(ScreenAwake.holders, 0);
    expect(presentation.calls.where((call) => !call.lowLatency && !call.keepAwake), hasLength(1));
  });
}
