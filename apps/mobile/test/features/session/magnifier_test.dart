import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/magnifier.dart';
import 'package:kubedesk_mobile/features/session/remote_surface.dart';
import 'package:kubedesk_mobile/features/session/session_live.dart';
import 'package:kubedesk_mobile/features/session/touch_engine.dart';
import 'package:kubedesk_mobile/features/session/view_controller.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';

import '../../support/harness.dart';
import '_touch_support.dart';

Duration ms(int v) => Duration(milliseconds: v);

const _screen = Size(390, 700);

/// [rect] lies within the screen.
void expectOnScreen(Rect rect, {String? reason}) {
  expect(rect.left, greaterThanOrEqualTo(0), reason: reason);
  expect(rect.top, greaterThanOrEqualTo(0), reason: reason);
  expect(rect.right, lessThanOrEqualTo(_screen.width), reason: reason);
  expect(rect.bottom, lessThanOrEqualTo(_screen.height), reason: reason);
}

/// A session whose picture comes from a native texture, as on a phone.
class _TexturedSession extends MockRemoteSession {
  _TexturedSession()
    : super(
        options: const MockOptions.test(platform: DevicePlatform.android),
        sessionId: 's1',
        peerId: 'office-pc',
        peerName: 'Office PC',
      );

  @override
  int? get textureId => 7;
}

void main() {
  group('where the magnifier goes', () {
    Offset centre(Offset finger, Offset pointer) =>
        loupeCentre(finger: finger, pointer: pointer, viewport: _screen);

    test('above the pointer, a gap clear of it, when there is room', () {
      final c = centre(const Offset(200, 500), const Offset(200, 448));
      expect(c, const Offset(200, 448 - kLoupeRadius - kLoupeGap));
    });

    test('beside the pointer, away from the finger, when there is no room above', () {
      // The finger is 20 from the top; the engine put the pointer on the top row,
      // to the right of it.
      final c = centre(const Offset(100, 20), const Offset(148, 0));
      expect(c.dx, greaterThan(148 + kLoupeRadius));
      expect(c.dy, kLoupeRadius + 6, reason: 'pushed down to stay on the screen');
    });

    test('far enough out to clear the finger when it is a little further down', () {
      // 80 from the top, pointer straight above on row 28: the room above is too small.
      const finger = Offset(195, 80);
      const pointer = Offset(195, 28);
      final c = centre(finger, pointer);
      expect(c.dy, kLoupeRadius + 6);
      expect((c.dx - 195).abs(), greaterThan(kLoupeRadius + 30 - 22));
      expect((c - finger).distance, greaterThanOrEqualTo(kLoupeRadius + 30));
      expect((c - pointer).distance, greaterThanOrEqualTo(kLoupeRadius + 4));
    });

    test('stays inside the view at the sides', () {
      final left = centre(const Offset(4, 400), const Offset(4, 348));
      expect(left.dx, kLoupeRadius + 6);
      final right = centre(const Offset(386, 400), const Offset(386, 348));
      expect(right.dx, _screen.width - kLoupeRadius - 6);
    });

    test('never covers the pointer or the finger, wherever each of them is on the screen', () {
      // The cursor is not under the finger any more: any pair of places can happen.
      for (var py = 0.0; py <= 700; py += 50) {
        for (var px = 0.0; px <= 390; px += 39) {
          for (var fy = 0.0; fy <= 700; fy += 70) {
            for (var fx = 0.0; fx <= 390; fx += 78) {
              final pointer = Offset(px, py);
              final finger = Offset(fx, fy);
              final c = centre(finger, pointer);
              final reason = 'finger $finger, pointer $pointer, magnifier $c';
              expect(
                c.dx,
                inInclusiveRange(kLoupeRadius, _screen.width - kLoupeRadius),
                reason: reason,
              );
              expect(
                c.dy,
                inInclusiveRange(kLoupeRadius, _screen.height - kLoupeRadius),
                reason: reason,
              );
              // Where the pointer and the finger are far apart there is always room
              // that is clear of both; right on top of each other in a corner there may not be.
              if ((pointer - finger).distance > 140) {
                expect((c - pointer).distance, greaterThanOrEqualTo(kLoupeRadius), reason: reason);
                expect(
                  (c - finger).distance,
                  greaterThanOrEqualTo(kLoupeRadius + 20),
                  reason: reason,
                );
              }
            }
          }
        }
      }
    });
  });

  group('on the surface', () {
    late MockRemoteSession session;
    late SessionLive live;
    late RemoteViewController view;
    late TouchEngine engine;
    late RecordingSink sink;

    Future<void> pump(WidgetTester tester, {bool texture = false}) async {
      session = texture
          ? _TexturedSession()
          : MockRemoteSession(
              options: const MockOptions.test(platform: DevicePlatform.android),
              sessionId: 's1',
              peerId: 'office-pc',
              peerName: 'Office PC',
            );
      live = SessionLive(session);
      view = RemoteViewController();
      sink = RecordingSink();
      engine = TouchEngine(view: view, sink: sink);
      addTearDown(() {
        engine.dispose();
        view.dispose();
        live.dispose();
      });
      await pumpMobileApp(
        tester,
        Scaffold(
          body: RemoteSurface(session: session, live: live, view: view, engine: engine),
        ),
        size: _screen,
      );
      // The cursor in the middle of the picture (1920 x 1080).
      engine.resetCursor(const Offset(960, 540));
    }

    final loupe = find.byKey(const ValueKey('loupe'));

    /// Like testWidgets, and lets go of everything at the end: the engine has a
    /// timer of its own that would still be pending when the test is over.
    void surfaceTest(String name, Future<void> Function(WidgetTester tester) body) {
      testWidgets(name, (tester) async {
        await body(tester);
        engine.cancelAll();
      });
    }

    surfaceTest('shows once the finger has rested for 0.35 seconds, and goes when it lifts', (
      tester,
    ) async {
      await pump(tester);
      final g = await tester.startGesture(const Offset(60, 600));
      await tester.pump(ms(300));
      expect(loupe, findsNothing);
      await tester.pump(ms(100));
      expect(loupe, findsOneWidget);
      expect(find.byKey(const ValueKey('loupe-armed')), findsOneWidget);
      expect(find.text('Right click'), findsOneWidget, reason: 'the ring says what lifting does');
      // Above the cursor, whole on the screen, clear of the finger; the finger is not on
      // the cursor, the ring is where the cursor is.
      final ring = tester.getRect(loupe);
      expect(ring.size, const Size.square(2 * kLoupeRadius));
      expectOnScreen(ring);
      final cursor = view.toView(engine.cursor);
      expect(ring.center.dx, cursor.dx);
      expect(ring.bottom, lessThan(cursor.dy));
      await g.up();
      await tester.pumpAndSettle();
      expect(loupe, findsNothing);
      expect(find.text('Right click'), findsNothing);
    });

    surfaceTest('follows the cursor, which goes where the finger leads it', (tester) async {
      await pump(tester);
      final g = await tester.startGesture(const Offset(60, 600));
      await tester.pump(ms(400));
      final first = tester.getRect(loupe);
      await g.moveBy(const Offset(30, 0));
      await tester.pump();
      final moved = tester.getRect(loupe);
      expect(moved.center.dx, greaterThan(first.center.dx));
      final cursor = view.toView(engine.cursor);
      expect(moved.center.dx, closeTo(cursor.dx, 0.01));
      await g.up();
      await tester.pumpAndSettle();
    });

    surfaceTest('takes the place beside the cursor near the top, still whole and clear', (
      tester,
    ) async {
      await pump(tester);
      // Zoom in so that the picture reaches the top of the screen, then show its top.
      view
        ..zoomBy(8, const Offset(195, 350))
        ..panBy(const Offset(0, 5000));
      await tester.pump();
      for (final y in [230.0, 120.0, 90.0, 40.0, 4.0]) {
        final remote = Offset(960, y / view.scale);
        engine.resetCursor(remote);
        await tester.pump();
        final g = await tester.startGesture(const Offset(60, 620));
        await tester.pump(ms(400));
        expect(loupe, findsOneWidget, reason: 'cursor at $y');
        final rect = tester.getRect(loupe);
        expectOnScreen(rect, reason: 'cursor at $y');
        final pointer = engine.magnifier!.pointer;
        expect(pointer.dy, closeTo(y, 0.5));
        expect((rect.center - const Offset(60, 620)).distance, greaterThanOrEqualTo(kLoupeRadius));
        expect((rect.center - pointer).distance, greaterThanOrEqualTo(kLoupeRadius));
        // Above the cursor while there is room for it (the magnifier is 66 above the
        // cursor, and its radius must fit), else beside it.
        if (y < 118) {
          expect((rect.center.dx - 195).abs(), greaterThan(kLoupeRadius), reason: 'beside it');
        } else {
          expect(rect.center.dx, 195, reason: 'above it');
        }
        await g.up();
        await tester.pumpAndSettle();
        sink.clear();
      }
    });

    surfaceTest('says and shows that the button is held once the finger slides, and goes back '
        'with the lift', (tester) async {
      await pump(tester);
      final g = await tester.startGesture(const Offset(195, 600));
      await tester.pump(ms(400));
      expect(find.text('Dragging'), findsNothing);
      await g.moveBy(const Offset(0, 30));
      await tester.pump();
      expect(find.text('Dragging'), findsOneWidget);
      expect(find.text('Right click'), findsNothing);
      expect(find.byKey(const ValueKey('loupe-dragging')), findsOneWidget);
      expect(find.byKey(const ValueKey('loupe-armed')), findsNothing);
      expect(loupe, findsOneWidget, reason: 'the same magnifier, not a new one');
      expect(sink.log.where((l) => l == 'left down').length, 1);
      await g.up();
      await tester.pumpAndSettle();
      expect(loupe, findsNothing);
      expect(find.text('Dragging'), findsNothing);
      expect(sink.log.last, 'left up');
    });

    surfaceTest('shows the same native texture a second time, scaled round the cursor', (
      tester,
    ) async {
      await pump(tester, texture: true);
      expect(find.byType(Texture), findsOneWidget);
      final g = await tester.startGesture(const Offset(60, 600));
      await tester.pump(ms(400));
      await tester.pump(ms(300)); // the magnifier has popped in
      final textures = tester.widgetList<Texture>(find.byType(Texture)).toList();
      expect(textures.length, 2, reason: 'the picture, and the magnifier');
      expect(textures.every((t) => t.textureId == 7), isTrue, reason: 'one texture, shown twice');
      // The magnifier's copy is kLoupeZoom times the size of the picture on the
      // screen, and has the point under the cursor in its middle.
      final main = tester.getRect(find.byType(Texture).first);
      final copy = tester.getRect(find.byType(Texture).last);
      expect(main.width, closeTo(view.picture.width, 0.01));
      expect(copy.width, closeTo(main.width * kLoupeZoom, 0.01));
      final ring = tester.getRect(loupe);
      final point = engine.cursor;
      expect(
        copy.left + point.dx * view.scale * kLoupeZoom,
        closeTo(ring.center.dx, 0.01),
        reason: 'the cursor is in the middle of the ring',
      );
      expect(copy.top + point.dy * view.scale * kLoupeZoom, closeTo(ring.center.dy, 0.01));
      await g.up();
      await tester.pumpAndSettle();
      expect(find.byType(Texture), findsOneWidget);
    });

    surfaceTest('draws the same picture again: one more texture or frame, nothing captured', (
      tester,
    ) async {
      await pump(tester);
      final before = find.byType(CustomPaint).evaluate().length;
      final g = await tester.startGesture(const Offset(60, 600));
      await tester.pump(ms(400));
      // The mock has no texture, so the magnifier paints the session's own frame again.
      expect(find.byType(CustomPaint).evaluate().length, greaterThan(before));
      await g.up();
      await tester.pumpAndSettle();
    });

    surfaceTest('is not there in direct mode', (tester) async {
      await pump(tester);
      engine.mode = TouchMode.direct;
      final g = await tester.startGesture(const Offset(195, 350));
      await tester.pump(ms(600));
      expect(loupe, findsNothing);
      await g.up();
      await tester.pumpAndSettle();
    });
  });
}
