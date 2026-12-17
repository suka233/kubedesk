import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/nearby/cast_view_page.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import '../session/_harness.dart' show FakeWindowControls;
import '_nearby_env.dart';

/// A session whose first picture is shown when the test says so.
class _SilentSession extends MockRemoteSession {
  _SilentSession()
    : super(
        options: const MockOptions.test(),
        sessionId: 'in-silent',
        peerId: 'studio-laptop',
        peerName: 'Studio Laptop',
        viewOnly: true,
      );

  final _pictures = StreamController<ui.Image>.broadcast();
  ui.Image? _shown;

  @override
  ui.Image? get latestFrame => _shown;

  @override
  Stream<ui.Image>? get frames => _pictures.stream;

  void show(ui.Image image) {
    _shown = image;
    _pictures.add(image);
  }

  @override
  Future<void> close() async {
    // Not waited for: the listeners hear it on a microtask of the test's own zone.
    unawaited(_pictures.close());
    await super.close();
  }
}

IncomingCast _incomingOf(RemoteSession session) {
  addTearDown(session.close);
  return IncomingCast(
    sessionId: 'in-silent',
    fromId: 'studio-laptop',
    fromName: 'Studio Laptop',
    sourceName: 'Main Display',
    controlAllowed: false,
    session: session,
  );
}

IncomingCast _incoming({bool control = false}) {
  final session = MockRemoteSession(
    options: const MockOptions.test(),
    sessionId: 'in-1',
    peerId: 'studio-laptop',
    peerName: 'Studio Laptop',
    viewOnly: !control,
  );
  addTearDown(session.close);
  return IncomingCast(
    sessionId: 'in-1',
    fromId: 'studio-laptop',
    fromName: 'Studio Laptop',
    sourceName: 'Main Display',
    controlAllowed: control,
    session: session,
  );
}

Future<FakeWindowControls> _pump(
  WidgetTester tester,
  IncomingCast cast, {
  Size size = const Size(1100, 700),
}) async {
  await NearbyEnv.create(tester);
  final controls = FakeWindowControls();
  await pumpNearby(
    tester,
    WindowScope(
      controls: controls,
      child: CastViewPage(cast: cast),
    ),
    size: size,
  );
  return controls;
}

/// How far the bar is above the top of the window: 0 when it is shown.
bool _barShown(WidgetTester tester) {
  final opacity = tester.widget<AnimatedOpacity>(
    find.ancestor(
      of: find.byKey(const ValueKey('cast-viewer-bar')),
      matching: find.byType(AnimatedOpacity),
    ),
  );
  return opacity.opacity == 1;
}

Future<TestGesture> _mouse(WidgetTester tester, Offset at) async {
  final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await gesture.addPointer(location: Offset.zero);
  addTearDown(gesture.removePointer);
  await gesture.moveTo(at);
  await tester.pump();
  return gesture;
}

void main() {
  testWidgets('shows who casts what, and that the picture can only be watched', (tester) async {
    await _pump(tester, _incoming());
    expect(find.text('Studio Laptop · Main Display'), findsOneWidget);
    expect(find.text('View only'), findsOneWidget);
    expect(find.text('Stop receiving'), findsOneWidget);
    expect(_barShown(tester), isTrue);
  });

  testWidgets('says it waits for the picture until the first frame is there', (tester) async {
    final silent = _SilentSession();
    final cast = _incomingOf(silent);
    await _pump(tester, cast);
    expect(find.text('Waiting for the picture…'), findsOneWidget);

    silent.show(await tester.runAsync(() => createTestImage(width: 4, height: 4)) as ui.Image);
    expect(await tester.runAsync(() => cast.firstFrame), isTrue);
    await tester.pump();
    expect(find.text('Waiting for the picture…'), findsNothing);
  });

  testWidgets('a cast that ends before its first picture says so, not that it waits', (
    tester,
  ) async {
    final silent = _SilentSession();
    await _pump(tester, _incomingOf(silent));
    expect(find.text('Waiting for the picture…'), findsOneWidget);
    await tester.runAsync(silent.close);
    await tester.pump();
    await tester.pump();
    expect(find.text('Waiting for the picture…'), findsNothing);
    expect(find.text('The cast has ended'), findsOneWidget);
  });

  testWidgets('says when the picture can be operated', (tester) async {
    await _pump(tester, _incoming(control: true));
    expect(find.text('You can operate this screen'), findsOneWidget);
    expect(find.text('View only'), findsNothing);
  });

  testWidgets('the bar goes away by itself, and comes back when the pointer moves', (
    tester,
  ) async {
    await _pump(tester, _incoming());
    await tester.pump(const Duration(seconds: 4));
    expect(_barShown(tester), isFalse);

    await _mouse(tester, const Offset(500, 400));
    await tester.pump(const Duration(milliseconds: 300));
    expect(_barShown(tester), isTrue);
    await tester.pump(const Duration(seconds: 4));
    expect(_barShown(tester), isFalse);
  });

  testWidgets('while the picture can be operated only the top edge brings the bar back', (
    tester,
  ) async {
    await _pump(tester, _incoming(control: true));
    await tester.pump(const Duration(seconds: 4));
    expect(_barShown(tester), isFalse);

    final gesture = await _mouse(tester, const Offset(500, 400));
    await gesture.moveTo(const Offset(520, 420));
    await tester.pump(const Duration(milliseconds: 300));
    expect(_barShown(tester), isFalse);

    await gesture.moveTo(const Offset(520, 20));
    await tester.pump(const Duration(milliseconds: 300));
    expect(_barShown(tester), isTrue);
  });

  testWidgets('a picture that can be operated has a mark for the bar that is out of sight', (
    tester,
  ) async {
    await _pump(tester, _incoming(control: true));
    await tester.pump(const Duration(seconds: 4));
    expect(_barShown(tester), isFalse);
    expect(find.byKey(const ValueKey('cast-viewer-handle')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cast-viewer-handle')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(_barShown(tester), isTrue);
  });

  testWidgets('a picture that can only be watched has no such mark', (tester) async {
    await _pump(tester, _incoming());
    expect(find.byKey(const ValueKey('cast-viewer-handle')), findsNothing);
  });

  testWidgets('the bar stays while the pointer is on it', (tester) async {
    await _pump(tester, _incoming());
    final gesture = await _mouse(
      tester,
      tester.getCenter(find.byKey(const ValueKey('cast-viewer-bar'))),
    );
    await tester.pump(const Duration(seconds: 6));
    expect(_barShown(tester), isTrue);
    await gesture.moveTo(const Offset(100, 600));
    await tester.pump(const Duration(seconds: 4));
    expect(_barShown(tester), isFalse);
  });

  testWidgets('Stop receiving ends the cast', (tester) async {
    final cast = _incoming();
    await _pump(tester, cast);
    await tester.tap(find.byKey(const ValueKey('cast-viewer-stop')));
    await tester.pump();
    await tester.pump();
    expect(cast.session.currentState.isClosed, isTrue);
  });

  testWidgets('the button leaves full screen, and enters it again', (tester) async {
    final cast = _incoming();
    final controls = await _pump(tester, cast);
    controls.fullscreenValue.value = true;
    await tester.pump();
    expect(find.byTooltip('Exit full screen'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cast-viewer-fullscreen')));
    await tester.pump();
    expect(controls.fullscreenValue.value, isFalse);
    expect(find.byTooltip('Full screen'), findsOneWidget);
  });

  testWidgets('says when the cast has ended', (tester) async {
    final cast = _incoming();
    await _pump(tester, cast);
    await cast.stop();
    await tester.pump();
    await tester.pump();
    expect(find.text('The cast has ended'), findsOneWidget);
  });

  testWidgets('fits a small window', (tester) async {
    await _pump(tester, _incoming(control: true), size: const Size(420, 300));
    expect(tester.takeException(), isNull);
  });
}
