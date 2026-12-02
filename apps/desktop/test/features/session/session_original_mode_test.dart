import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/features/session/video_geometry.dart';

import '_harness.dart';

void main() {
  Future<FakeRemoteSession> pumpOriginal(WidgetTester tester) async {
    final s = FakeRemoteSession();
    await giveFrame(tester, s);
    SessionViewState.of(s)
      ..scaleMode = VideoScaleMode.original
      ..toolbarPinned = false;
    await pumpSession(
      tester,
      SessionPage(session: s),
      controls: FakeWindowControls(),
    );
    await tester.pump();
    return s;
  }

  ScrollableState horizontal(WidgetTester tester) => tester.state<ScrollableState>(
    find.byWidgetPredicate(
      (w) => w is Scrollable && w.axisDirection == AxisDirection.right,
    ),
  );

  testWidgets(
    'original size scrolls with scrollbars and maps through the offset',
    (tester) async {
      final s = await pumpOriginal(tester);
      final h = horizontal(tester);
      expect(h.position.maxScrollExtent, 920); // 1920 - 1000
      h.position.jumpTo(300);
      await tester.pump();
      final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await g.addPointer(location: const Offset(100, 100));
      addTearDown(g.removePointer);
      await g.down(const Offset(100, 100));
      await g.up();
      await tester.pump();
      // View x 100 + scroll 300; the picture is 1:1 so y is the view y.
      expect(s.log, contains('move 400.0,100.0'));
    },
  );

  testWidgets(
    'the mouse wheel goes to the remote side, not to the local scroll',
    (tester) async {
      final s = await pumpOriginal(tester);
      final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await g.addPointer(location: const Offset(500, 300));
      addTearDown(g.removePointer);
      await g.moveTo(const Offset(500, 300));
      await tester.sendEventToBinding(
        const PointerScrollEvent(
          position: Offset(500, 300),
          scrollDelta: Offset(0, 40),
        ),
      );
      await tester.pump();
      expect(s.log.where((e) => e.startsWith('wheel')), ['wheel 0.0,40.0']);
      expect(horizontal(tester).position.pixels, 0);
    },
  );

  testWidgets('a pointer at the edge scrolls the view', (tester) async {
    await pumpOriginal(tester);
    final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: const Offset(500, 300));
    addTearDown(g.removePointer);
    await g.moveTo(const Offset(998, 300));
    await tester.pump(const Duration(milliseconds: 200));
    final after = horizontal(tester).position.pixels;
    expect(after, greaterThan(0));
    // Leaving the edge stops it.
    await g.moveTo(const Offset(500, 300));
    await tester.pump(const Duration(milliseconds: 50));
    final stopped = horizontal(tester).position.pixels;
    await tester.pump(const Duration(milliseconds: 200));
    expect(horizontal(tester).position.pixels, stopped);
  });

  testWidgets(
    'a click on the scrollbar gutter is not sent to the remote side',
    (tester) async {
      final s = await pumpOriginal(tester);
      final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await g.addPointer(location: const Offset(500, 300));
      addTearDown(g.removePointer);
      // The bottom 14 pixels belong to the horizontal scrollbar.
      await g.down(const Offset(500, 595));
      await g.up();
      await tester.pump();
      expect(s.log.where((e) => e.startsWith('button')), isEmpty);
    },
  );
}
