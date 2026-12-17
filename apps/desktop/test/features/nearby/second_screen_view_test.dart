import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/nearby/second_screen_view_page.dart';

import '_nearby_env.dart';
import '_second_fakes.dart';

Future<(FakeSecondScreen, SecondScreenSession)> _pump(
  WidgetTester tester, {
  Size size = const Size(1100, 700),
}) async {
  final fake = FakeSecondScreen();
  await NearbyEnv.create(tester, second: fake);
  fake.becomeSecondScreen(const ConnectRequest(peerId: 'studio-mac'));
  final screen = fake.connect(name: 'Studio Mac');
  await pumpNearby(tester, SecondScreenViewPage(screen: screen), size: size);
  await flush(tester);
  return (fake, screen);
}

void main() {
  testWidgets('shows the picture with only a faint way out', (tester) async {
    await _pump(tester);
    expect(find.byKey(const ValueKey('second-viewer-exit')), findsOneWidget);
    expect(find.text('Leave second screen'), findsNothing);
    expect(find.byKey(const ValueKey('second-viewer-reconnecting')), findsNothing);
    expect(find.byKey(const ValueKey('second-viewer-ended')), findsNothing);
  });

  testWidgets('the way out says what it is for when the pointer comes near', (tester) async {
    await _pump(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byKey(const ValueKey('second-viewer-exit'))));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Leave second screen'), findsOneWidget);
  });

  testWidgets('the way out ends the second screen', (tester) async {
    final (fake, _) = await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('second-viewer-exit')));
    await flush(tester);
    expect(fake.current, isEmpty);
  });

  testWidgets('a veil says the link is coming back, and goes when it is', (tester) async {
    final (fake, screen) = await _pump(tester);
    fake.setPhase(screen.id, SecondScreenPhase.reconnecting);
    await flush(tester);
    expect(find.byKey(const ValueKey('second-viewer-reconnecting')), findsOneWidget);
    expect(find.text('Reconnecting to Studio Mac…'), findsOneWidget);

    fake.setPhase(screen.id, SecondScreenPhase.live);
    await flush(tester);
    expect(find.byKey(const ValueKey('second-viewer-reconnecting')), findsNothing);
  });

  testWidgets('says when the second screen is over', (tester) async {
    final (fake, screen) = await _pump(tester);
    fake.setPhase(screen.id, SecondScreenPhase.ended);
    await flush(tester);
    expect(find.byKey(const ValueKey('second-viewer-ended')), findsOneWidget);
    expect(find.text('The second screen has ended'), findsOneWidget);
  });

  testWidgets('fits a small window', (tester) async {
    final (fake, screen) = await _pump(tester, size: const Size(420, 300));
    fake.setPhase(screen.id, SecondScreenPhase.reconnecting);
    await flush(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the workspace opens it as a window of its own that is a second screen', (
    tester,
  ) async {
    final fake = FakeSecondScreen();
    final env = await NearbyEnv.create(tester, second: fake);
    fake.becomeSecondScreen(const ConnectRequest(peerId: 'studio-mac'));
    final screen = fake.connect(name: 'Studio Mac');
    final opened = await env.workspace.openSecondScreen(screen);
    expect(opened, isNotNull);
    final tab = opened!.tab;
    expect(tab.secondScreen?.id, screen.id);
    expect(tab.cast, isNull);
    expect(opened.window.isMain, isFalse);
    expect(opened.window.immersive, isTrue);
    expect(env.host.calls, contains('fullscreen:${opened.window.viewId}:true'));
  });
}
