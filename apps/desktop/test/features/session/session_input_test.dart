import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RendererBinding;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '_harness.dart';

const _a = 0x00070004;

Future<TestGesture> _mouse(WidgetTester tester, Offset at) async {
  final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await g.addPointer(location: at);
  addTearDown(g.removePointer);
  return g;
}

void main() {
  // 1000x600 window, fit mode: the picture is 1000 x 562.5 at y = 18.75.
  const centre = Offset(500, 300);

  testWidgets(
    'the first click on the picture is delivered, even before it has focus',
    (tester) async {
      final s = FakeRemoteSession();
      final controls = FakeWindowControls();
      await pumpSession(tester, SessionPage(session: s), controls: controls);
      final g = await _mouse(tester, centre);
      await g.down(centre);
      await g.up();
      await tester.pump();
      expect(
        s.log,
        containsAllInOrder([
          'move 960.0,540.0',
          'button left down',
          'button left up',
        ]),
      );
    },
  );

  testWidgets(
    'keys typed on the picture reach the session after the input method window',
    (tester) async {
      final s = FakeRemoteSession();
      await pumpSession(
        tester,
        SessionPage(session: s),
        controls: FakeWindowControls(),
      );
      await tester.pump(const Duration(milliseconds: 50));
      await tester.sendKeyDownEvent(
        LogicalKeyboardKey.keyA,
        physicalKey: PhysicalKeyboardKey.keyA,
        character: 'a',
      );
      await tester.pump(const Duration(milliseconds: 50));
      await tester.sendKeyUpEvent(
        LogicalKeyboardKey.keyA,
        physicalKey: PhysicalKeyboardKey.keyA,
      );
      await tester.pump();
      expect(s.log.where((e) => e.startsWith('key')).toList(), [
        'key $_a down',
        'key $_a up',
      ]);
    },
  );

  testWidgets('committed input-method text is sent with sendText', (
    tester,
  ) async {
    final s = FakeRemoteSession();
    await pumpSession(
      tester,
      SessionPage(session: s),
      controls: FakeWindowControls(),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.testTextInput.isRegistered, isTrue);

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'ni',
        composing: TextRange(start: 0, end: 2),
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await tester.pump();
    expect(s.log.where((e) => e.startsWith('text')), isEmpty);

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '你',
        selection: TextSelection.collapsed(offset: 1),
      ),
    );
    await tester.pump();
    expect(s.log.where((e) => e.startsWith('text')).toList(), ['text 你']);
  });

  testWidgets('losing window focus releases all keys and buttons', (
    tester,
  ) async {
    final s = FakeRemoteSession();
    final controls = FakeWindowControls();
    await pumpSession(tester, SessionPage(session: s), controls: controls);
    final g = await _mouse(tester, centre);
    await g.down(centre);
    await tester.pump();
    s.log.clear();
    controls.focusedValue.value = false;
    await tester.pump();
    expect(s.log, containsAll(['button left up', 'releaseAll']));
    // Pointer events are ignored while the window is inactive.
    s.log.clear();
    await g.up();
    await g.moveTo(const Offset(400, 200));
    await tester.pump();
    expect(s.log, isEmpty);
  });

  testWidgets('input resumes when the window gets focus back', (tester) async {
    final s = FakeRemoteSession();
    final controls = FakeWindowControls();
    await pumpSession(tester, SessionPage(session: s), controls: controls);
    controls.focusedValue.value = false;
    await tester.pump();
    controls.focusedValue.value = true;
    await tester.pump();
    await tester.pump();
    s.log.clear();
    final g = await _mouse(tester, centre);
    await g.down(centre);
    await g.up();
    await tester.pump();
    expect(s.log, contains('button left down'));
  });

  testWidgets('a tab that is no longer visible releases everything', (
    tester,
  ) async {
    final s = FakeRemoteSession();
    final controls = FakeWindowControls();
    final tab = TabState(id: 't1', kind: TabKind.session, session: s);
    await pumpSession(
      tester,
      SessionPage(session: s),
      controls: controls,
      tab: tab,
    );
    s.log.clear();
    await pumpSession(
      tester,
      SessionPage(session: s),
      controls: controls,
      tab: tab,
      tabActive: false,
    );
    await tester.pump();
    expect(s.log, contains('releaseAll'));
  });

  testWidgets('turning view-only on releases everything and stops input', (
    tester,
  ) async {
    final s = FakeRemoteSession();
    await pumpSession(
      tester,
      SessionPage(session: s),
      controls: FakeWindowControls(),
    );
    await tester.pump();
    s.log.clear();
    await s.setViewOnly(true);
    await tester.pump();
    await tester.pump();
    expect(s.log, contains('releaseAll'));
    final g = await _mouse(tester, centre);
    await g.down(centre);
    await g.up();
    await tester.pump();
    expect(
      s.log.where((e) => e.startsWith('button') || e.startsWith('move')),
      isEmpty,
    );
    expect(find.text('View only'), findsOneWidget);
  });

  testWidgets('disposing the page releases keys', (tester) async {
    final s = FakeRemoteSession();
    await pumpSession(
      tester,
      SessionPage(session: s),
      controls: FakeWindowControls(),
    );
    await tester.pump();
    s.log.clear();
    await tester.pumpWidget(const SizedBox());
    expect(s.log, contains('releaseAll'));
  });

  group('the pointer over the picture', () {
    Future<ui.Image> shape(WidgetTester tester) async =>
        (await tester.runAsync(() => createTestImage(width: 12, height: 20)))!;

    SystemMouseCursor? cursorOf() =>
        RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1) as SystemMouseCursor?;

    testWidgets('is hidden while input is live and the remote cursor shape is known', (
      tester,
    ) async {
      final s = FakeRemoteSession();
      s.emitCursor(RemoteCursor(shape: await shape(tester), position: const Offset(100, 100)));
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      await tester.pump();
      final g = await _mouse(tester, centre);
      await g.moveTo(centre);
      await tester.pump();
      expect(cursorOf(), SystemMouseCursors.none);
    });

    testWidgets('stays visible while the remote cursor shape is unknown', (tester) async {
      // The other side never described its cursor: hiding the local one would
      // leave the user with no pointer at all.
      final s = FakeRemoteSession();
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      await tester.pump();
      final g = await _mouse(tester, centre);
      await g.moveTo(centre);
      await tester.pump();
      expect(cursorOf(), SystemMouseCursors.basic);
      // Input still works with the visible pointer.
      await g.down(centre);
      await g.up();
      await tester.pump();
      expect(s.log, contains('button left down'));
    });

    testWidgets('stays visible when the remote cursor is hidden', (tester) async {
      final s = FakeRemoteSession();
      s.emitCursor(
        RemoteCursor(shape: await shape(tester), position: const Offset(100, 100), visible: false),
      );
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      await tester.pump();
      final g = await _mouse(tester, centre);
      await g.moveTo(centre);
      await tester.pump();
      expect(cursorOf(), SystemMouseCursors.basic);
    });

    testWidgets('comes back with view-only mode and hides again after it', (tester) async {
      final s = FakeRemoteSession();
      s.emitCursor(RemoteCursor(shape: await shape(tester), position: const Offset(100, 100)));
      await pumpSession(tester, SessionPage(session: s), controls: FakeWindowControls());
      await tester.pump();
      final g = await _mouse(tester, centre);
      await g.moveTo(centre);
      await tester.pump();
      expect(cursorOf(), SystemMouseCursors.none);
      await s.setViewOnly(true);
      await tester.pump();
      await g.moveTo(const Offset(510, 300));
      await tester.pump();
      expect(cursorOf(), SystemMouseCursors.basic);
      await s.setViewOnly(false);
      await tester.pump();
      await g.moveTo(centre);
      await tester.pump();
      expect(cursorOf(), SystemMouseCursors.none);
    });
  });
}
