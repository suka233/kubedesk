import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/remote_surface.dart';
import 'package:kubedesk_mobile/features/session/scroll_bar.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/session/session_toolbar.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../../support/harness.dart';

Duration ms(int v) => Duration(milliseconds: v);

/// The centre of the picture on a 390 x 844 phone: remote (960, 540).
const _centre = Offset(195, 422);

/// Any ring that is on the picture.
final _echo = find.byWidgetPredicate(
  (w) =>
      w.key is ValueKey<String> &&
      const {
        'touch-echo-tap',
        'touch-echo-doubleTap',
        'touch-echo-longPress',
        'touch-echo-rightClick',
      }.contains((w.key! as ValueKey<String>).value),
);

Future<MockRemoteSession> _pump(
  WidgetTester tester, {
  TouchMode mode = TouchMode.direct,
  Size size = kPhone,
}) async {
  final prefs = MobilePrefs();
  await prefs.setTouchMode(mode);
  skipSessionCoach();
  final session = MockRemoteSession(
    options: const MockOptions.test(platform: DevicePlatform.android),
    sessionId: 's1',
    peerId: 'office-pc',
    peerName: 'Office PC',
  );
  await pumpMobileApp(
    tester,
    SessionPage(session: session),
    size: size,
    prefs: prefs,
  );
  return session;
}

List<String> _inputs(MockRemoteSession s) =>
    s.debugInputLog.where((l) => l != 'release-all').toList();

RemoteSurface _surface(WidgetTester tester) =>
    tester.widget<RemoteSurface>(find.byType(RemoteSurface));

/// Zooms the picture in with a pinch (two fingers apart, no click).
Future<void> _pinchOut(WidgetTester tester, {Offset around = _centre}) async {
  final a = await tester.startGesture(around - const Offset(30, 0), pointer: 11);
  final b = await tester.startGesture(around + const Offset(30, 0), pointer: 12);
  for (var i = 0; i < 10; i++) {
    await a.moveBy(const Offset(-9, 0));
    await b.moveBy(const Offset(9, 0));
  }
  await a.up();
  await b.up();
  await tester.pump();
}

void main() {
  setUp(resetSessionCoach);

  group('direct mode on the page', () {
    testWidgets('has the scroll bar at the right edge, and it scrolls', (tester) async {
      final s = await _pump(tester);
      final bar = find.byType(RemoteScrollBar);
      expect(bar, findsOneWidget);
      final rect = tester.getRect(bar);
      expect(rect.right, 390);
      expect(rect.width, kScrollBarWidth);
      final track = tester.getRect(find.byKey(const ValueKey('scroll-track')));
      final g = await tester.startGesture(track.center);
      await g.moveBy(const Offset(0, 30));
      await g.moveBy(const Offset(0, 30));
      await tester.pump();
      await g.up();
      await tester.pump(ms(100));
      expect(s.debugScrollEvents.first.phase, ScrollPhase.began);
      expect(s.debugScrollEvents.where((e) => e.dy > 0), isNotEmpty);
      // No click came out of it.
      expect(_inputs(s).where((l) => l.startsWith('button')), isEmpty);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('scroll-arrow-down')));
      await tester.pump(ms(600));
      expect(s.debugScrollEvents.last.phase, ScrollPhase.ended);
    });

    testWidgets('one finger moves the picture and sends nothing', (tester) async {
      final s = await _pump(tester);
      await _pinchOut(tester);
      final view = _surface(tester).view;
      expect(view.zoom, greaterThan(1));
      expect(find.byTooltip('Fit to screen'), findsOneWidget);
      final before = view.pan;
      final log = _inputs(s).length;
      final g = await tester.startGesture(const Offset(100, 300));
      await g.moveBy(const Offset(20, 0));
      await g.moveBy(const Offset(30, 10));
      await tester.pump();
      expect(view.pan.dx, closeTo(before.dx + 50, 0.01));
      await g.up();
      await tester.pump(ms(100));
      // Moved and no more: no button, no mouse move, no echo.
      expect(_inputs(s).length, log);
      expect(_echo, findsNothing);
    });

    testWidgets('a picture that is all on screen goes anywhere under one finger', (tester) async {
      final s = await _pump(tester);
      final view = _surface(tester).view;
      final g = await tester.startGesture(_centre);
      await g.moveBy(const Offset(40, 0));
      await g.moveBy(const Offset(0, 40));
      await g.up();
      await tester.pump();
      expect(view.pan.dx, closeTo(40, 0.01));
      expect(view.pan.dy, closeTo(40, 0.01));
      expect(_inputs(s), isEmpty);
      // Fitting it to the screen brings it back.
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Fit to screen'));
      await tester.pumpAndSettle();
      expect(view.pan, Offset.zero);
      expect(_inputs(s), isEmpty);
    });

    testWidgets('a tap clicks there and a ring shows where, which is gone a moment later', (
      tester,
    ) async {
      final s = await _pump(tester);
      final g = await tester.startGesture(_centre);
      await tester.pump(ms(50));
      await g.up();
      await tester.pump();
      expect(_inputs(s), ['move 960.0,540.0', 'button left down', 'button left up']);
      expect(find.byKey(const ValueKey('touch-echo-tap')), findsOneWidget);
      final ring = tester.getCenter(find.byKey(const ValueKey('touch-echo-tap')));
      expect(ring.dx, closeTo(_centre.dx, 0.01));
      expect(ring.dy, closeTo(_centre.dy, 0.01));
      await tester.pump(ms(150));
      expect(_echo, findsOneWidget);
      await tester.pump(ms(400));
      expect(_echo, findsNothing);
    });

    testWidgets('two quick taps are a double click, with a ring of its own', (tester) async {
      final s = await _pump(tester);
      for (var i = 0; i < 2; i++) {
        final g = await tester.startGesture(_centre);
        await tester.pump(ms(50));
        await g.up();
        await tester.pump(ms(100));
      }
      expect(_inputs(s).where((l) => l == 'button left down'), hasLength(2));
      expect(find.byKey(const ValueKey('touch-echo-doubleTap')), findsOneWidget);
      await tester.pump(ms(800));
      expect(_echo, findsNothing);
    });

    testWidgets('a long press right clicks, with a ring in the accent colour', (tester) async {
      final s = await _pump(tester);
      final g = await tester.startGesture(_centre);
      await tester.pump(ms(450));
      expect(_echo, findsNothing);
      await tester.pump(ms(100));
      expect(_inputs(s), ['move 960.0,540.0', 'button right down', 'button right up']);
      expect(find.byKey(const ValueKey('touch-echo-longPress')), findsOneWidget);
      await g.up();
      await tester.pump(ms(700));
      expect(_echo, findsNothing);
      expect(_inputs(s).length, 3);
    });

    testWidgets('the ring is only a dot that fades when animations are off', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        disableAnimations: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await _pump(tester);
      final g = await tester.startGesture(_centre);
      await tester.pump(ms(50));
      await g.up();
      await tester.pump();
      expect(find.byKey(const ValueKey('touch-echo-tap')), findsOneWidget);
      await tester.pump(ms(300));
      expect(_echo, findsNothing);
    });

    testWidgets('the touchpad mode shows no ring', (tester) async {
      await _pump(tester, mode: TouchMode.touchpad);
      final g = await tester.startGesture(_centre);
      await tester.pump(ms(50));
      await g.up();
      await tester.pump();
      expect(_echo, findsNothing);
    });

    testWidgets('a session that only watches sends no click and shows no ring', (tester) async {
      final s = await _pump(tester);
      await s.setViewOnly(true);
      await tester.pump();
      final g = await tester.startGesture(_centre);
      await tester.pump(ms(50));
      await g.up();
      await tester.pump();
      expect(_echo, findsNothing);
      expect(_inputs(s), isEmpty);
      expect(find.byType(RemoteScrollBar), findsNothing);
    });
  });

  group('the cursor of the touchpad mode', () {
    testWidgets('stays above the toolbar when it goes down a picture that is zoomed in', (
      tester,
    ) async {
      await _pump(tester, mode: TouchMode.touchpad);
      await _pinchOut(tester);
      await _pinchOut(tester);
      final surface = _surface(tester);
      final view = surface.view;
      final engine = surface.engine;
      final toolbar = tester.getRect(find.byType(SessionToolbar));
      expect(view.covered.bottom, greaterThan(0), reason: 'the page told the picture');
      expect(view.covered.bottom, closeTo(844 - toolbar.top + 8, 8));
      // Stroke after stroke down the screen, and the picture walks on while the finger
      // rests at the edge.
      for (var i = 0; i < 6; i++) {
        final g = await tester.startGesture(const Offset(100, 100));
        for (var j = 0; j < 6; j++) {
          await g.moveBy(const Offset(0, 90));
        }
        await g.up();
        await tester.pump(ms(100));
      }
      await tester.pump(ms(3000));
      final at = view.toView(engine.cursor);
      expect(at.dy, lessThanOrEqualTo(toolbar.top), reason: 'not under the toolbar');
      // The bottom of the other screen was brought out from under the toolbar.
      expect(engine.cursor.dy, greaterThan(1060));
      expect(view.picture.bottom, lessThanOrEqualTo(toolbar.top + 1));
    });
  });
}
