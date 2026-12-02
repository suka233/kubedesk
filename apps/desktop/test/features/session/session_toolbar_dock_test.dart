import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/shell/toolbar_memory.dart';

import '_harness.dart';

// A 1280 x 720 window shows the 16:9 mock display without borders, so the
// picture reaches the very top edge. The handle is 44 wide and sits between the
// two 12 pixel gaps: its left edge is 12 + position * 1212 (1280 - 24 - 44).
const _size = Size(1280, 720);
const _handleSpan = 1212.0;
const _gap = 12.0;
const _handleAt = Offset(640, 7); // the middle of the handle at the default place
const _elsewhere = Offset(200, 7);
const _inPicture = Offset(640, 400);

MockRemoteSession _mock([String peerId = 'office-pc']) => MockRemoteSession(
  options: const MockOptions.test(),
  sessionId: 'dock-$peerId',
  peerId: peerId,
  peerName: 'Office PC',
);

/// Installs a settings controller holding [settings], and an empty memory of
/// the toolbar choices per device, as the app does at start-up.
Future<SettingsController> _useSettings(AppSettings settings) async {
  ToolbarMemory.instance = ToolbarMemory();
  addTearDown(() => ToolbarMemory.instance = null);
  final client = MockKubeDeskClient(options: MockOptions.test(initialSettings: settings));
  KubeDeskClient.instance = client;
  await client.start(dataDir: 'test');
  final controller = SettingsController(client);
  SettingsController.instance = controller;
  await controller.load();
  return controller;
}

/// Opens a session page, with fresh saved settings (the controller lives for
/// the whole process, so one test would hand its toolbar choices to the next),
/// and lets the first seconds, in which the toolbar is shown whatever the
/// pointer does, pass. The settings are `SettingsController.instance`.
Future<MockRemoteSession> _open(
  WidgetTester tester, {
  Size size = _size,
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.light,
}) async {
  await _useSettings(const AppSettings());
  final s = _mock();
  addTearDown(s.close);
  await pumpSession(
    tester,
    SessionPage(session: s),
    controls: FakeWindowControls(),
    size: size,
    locale: locale,
    brightness: brightness,
  );
  await tester.pump(const Duration(seconds: 4));
  await tester.pump(const Duration(milliseconds: 400));
  return s;
}

Future<TestGesture> _mouse(WidgetTester tester, [Offset at = _inPicture]) async {
  final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await g.addPointer(location: at);
  addTearDown(g.removePointer);
  await tester.pump();
  return g;
}

Future<void> _wait(WidgetTester tester, Duration by) async {
  await tester.pump(by);
  // The slide and fade of the toolbar.
  await tester.pump(const Duration(milliseconds: 400));
}

double _toolbarOpacity(WidgetTester tester) => tester
    .widget<AnimatedOpacity>(
      find.ancestor(of: find.byType(SessionToolbar), matching: find.byType(AnimatedOpacity)).first,
    )
    .opacity;

final _handle = find.byKey(const ValueKey('session-toolbar-handle'));
final _grip = find.byKey(const ValueKey('session-toolbar-grip'));
final _pin = find.byKey(const ValueKey('session-toolbar-pin'));
final _collapse = find.byKey(const ValueKey('session-toolbar-collapse'));

/// Brings the toolbar out by resting on its handle (with [mouse], or a new
/// one) and presses its pin button.
Future<void> _pressPin(WidgetTester tester, [TestGesture? mouse]) async {
  if (_toolbarOpacity(tester) < 1) {
    final g = mouse ?? await _mouse(tester);
    await g.moveTo(_handleAt);
    await _wait(tester, const Duration(milliseconds: 500));
  }
  await tester.tap(_pin);
  await tester.pump();
}

double _handleLeft(double position) => _gap + position * _handleSpan;

/// Presses at [from], moves by [by] in a few steps and lets go.
Future<void> _drag(WidgetTester tester, TestGesture g, Offset from, Offset by) async {
  await g.moveTo(from);
  await g.down(from);
  for (var i = 1; i <= 10; i++) {
    await g.moveTo(from + by * (i / 10));
  }
  await g.up();
  await tester.pump();
}

Future<void> _shortcut(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.keyT, physicalKey: PhysicalKeyboardKey.keyT);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.keyT, physicalKey: PhysicalKeyboardKey.keyT);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

void main() {
  group('the toolbar comes out only from its handle', () {
    testWidgets('the first seconds show it, then it tucks away behind the handle', (tester) async {
      await _useSettings(const AppSettings());
      final s = _mock();
      addTearDown(s.close);
      await pumpSession(
        tester,
        SessionPage(session: s),
        controls: FakeWindowControls(),
        size: _size,
      );
      expect(_toolbarOpacity(tester), 1);
      await tester.pump(const Duration(seconds: 3));
      expect(_toolbarOpacity(tester), 1);
      await _wait(tester, const Duration(seconds: 1));
      expect(_toolbarOpacity(tester), 0);
      expect(
        tester
            .widget<AnimatedOpacity>(
              find.ancestor(
                of: _handle,
                matching: find.byType(AnimatedOpacity),
              ),
            )
            .opacity,
        1,
      );
    });

    testWidgets('the pointer at the top edge, away from the handle, does not bring it out', (
      tester,
    ) async {
      final s = await _open(tester);
      final g = await _mouse(tester, _elsewhere);
      for (final x in [200.0, 40.0, 1000.0, 1250.0, 480.0, 800.0]) {
        await g.moveTo(Offset(x, 2));
        await tester.pump(const Duration(milliseconds: 400));
      }
      await g.moveTo(const Offset(300, 40));
      await _wait(tester, const Duration(seconds: 1));
      expect(_toolbarOpacity(tester), 0);

      // The top of the picture is the picture: the clicks go to the other computer.
      await g.moveTo(_elsewhere);
      await g.down(_elsewhere);
      await g.up();
      await tester.pump();
      expect(s.debugInputLog, contains('button left down'));
      expect(s.debugInputLog, contains('button left up'));
    });

    testWidgets('resting on the handle brings it out, and leaving sends it back after a while', (
      tester,
    ) async {
      await _open(tester);
      final g = await _mouse(tester);
      await g.moveTo(_handleAt);
      // Not yet: it only comes out once the pointer has rested.
      await tester.pump(const Duration(milliseconds: 200));
      expect(_toolbarOpacity(tester), 0);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 400));
      expect(_toolbarOpacity(tester), 1);
      // The handle gives way to it.
      expect(
        tester
            .widget<AnimatedOpacity>(
              find.ancestor(of: _handle, matching: find.byType(AnimatedOpacity)),
            )
            .opacity,
        0,
      );

      // It stays a moment after the pointer left ...
      await g.moveTo(_inPicture);
      await tester.pump(const Duration(milliseconds: 700));
      expect(_toolbarOpacity(tester), 1);
      // ... and goes then.
      await tester.pump(const Duration(milliseconds: 300));
      expect(_toolbarOpacity(tester), 0);
    });

    testWidgets('passing over the handle without resting on it does nothing', (tester) async {
      await _open(tester);
      final g = await _mouse(tester);
      await g.moveTo(_handleAt);
      await tester.pump(const Duration(milliseconds: 100));
      await g.moveTo(_inPicture);
      await _wait(tester, const Duration(seconds: 1));
      expect(_toolbarOpacity(tester), 0);
    });

    testWidgets('the area around the handle counts, a little further away does not', (
      tester,
    ) async {
      await _open(tester);
      final g = await _mouse(tester);
      // 70 away from the middle of the handle: inside the 160 wide area.
      await g.moveTo(const Offset(640 + 70, 12));
      await _wait(tester, const Duration(milliseconds: 500));
      expect(_toolbarOpacity(tester), 1);
      await g.moveTo(_inPicture);
      await _wait(tester, const Duration(seconds: 2));
      expect(_toolbarOpacity(tester), 0);
      // 90 away: outside it.
      await g.moveTo(const Offset(640 + 90, 12));
      await _wait(tester, const Duration(seconds: 1));
      expect(_toolbarOpacity(tester), 0);
    });

    testWidgets('moving from the handle down onto the toolbar keeps it out', (tester) async {
      await _open(tester);
      final g = await _mouse(tester);
      await g.moveTo(_handleAt);
      await _wait(tester, const Duration(milliseconds: 500));
      expect(_toolbarOpacity(tester), 1);

      await g.moveTo(tester.getCenter(find.byType(SessionToolbar)));
      await _wait(tester, const Duration(seconds: 3));
      expect(_toolbarOpacity(tester), 1);

      await g.moveTo(_inPicture);
      await _wait(tester, const Duration(seconds: 1));
      expect(_toolbarOpacity(tester), 0);
    });
  });

  group('the toolbar can be moved along the top edge', () {
    testWidgets('dragging the handle moves it and is remembered for every session', (tester) async {
      final s = await _open(tester);
      final controller = SettingsController.instance;
      final view = SessionViewState.of(s);
      expect(view.toolbarPosition, 0.5);
      expect(tester.getCenter(_handle).dx, closeTo(640, 0.5));

      final g = await _mouse(tester);
      await _drag(tester, g, _handleAt, const Offset(-300, 0));
      const expected = 0.5 - 300 / _handleSpan;
      expect(view.toolbarPosition, closeTo(expected, 0.01));
      expect(tester.getCenter(_handle).dx, closeTo(640 - 300, 3));
      // The press and the movement belong to the handle, not to the picture.
      expect(s.debugInputLog.where((e) => e != 'release-all' && !e.startsWith('move')), isEmpty);

      // Saved with the other settings ...
      await tester.pump();
      expect(controller.value.toolbarPosition, closeTo(expected, 0.01));
      // ... so that a session opened afterwards starts there.
      final later = _mock();
      addTearDown(later.close);
      expect(SessionViewState.of(later).toolbarPosition, closeTo(expected, 0.01));
    });

    testWidgets('the toolbar itself can be dragged by its grip, one to one with the pointer', (
      tester,
    ) async {
      final s = await _open(tester);
      final view = SessionViewState.of(s)..toolbarPinned = true;
      await _wait(tester, const Duration(milliseconds: 100));
      expect(_toolbarOpacity(tester), 1);
      final before = tester.getTopLeft(find.byType(SessionToolbar)).dx;

      final g = await _mouse(tester);
      await _drag(tester, g, tester.getCenter(_grip), const Offset(-150, 0));
      expect(tester.getTopLeft(find.byType(SessionToolbar)).dx, closeTo(before - 150, 3));
      expect(view.toolbarPosition, lessThan(0.5));
      // Clicks on the grip never reach the picture.
      expect(s.debugInputLog.where((e) => e != 'release-all' && !e.startsWith('move')), isEmpty);
    });

    testWidgets('at the ends the toolbar and the handle stay inside the window', (tester) async {
      final s = await _open(tester);
      final view = SessionViewState.of(s)..toolbarPosition = 0;
      await tester.pump();
      expect(tester.getRect(_handle).left, closeTo(_gap, 0.5));
      expect(tester.getTopLeft(find.byType(SessionToolbar)).dx, closeTo(_gap, 0.5));

      view.toolbarPosition = 1;
      await tester.pump();
      expect(tester.getTopRight(find.byType(SessionToolbar)).dx, closeTo(1280 - _gap, 0.5));
      expect(tester.getRect(_handle).right, closeTo(1280 - _gap, 0.5));

      // Out of range is held to the ends.
      view.toolbarPosition = 7;
      expect(view.toolbarPosition, 1);
    });

    testWidgets('the area that brings the toolbar out follows the handle', (tester) async {
      final s = await _open(tester);
      SessionViewState.of(s).toolbarPosition = 0.2;
      await tester.pump();
      final g = await _mouse(tester);
      // Where the handle was: nothing now.
      await g.moveTo(_handleAt);
      await _wait(tester, const Duration(seconds: 1));
      expect(_toolbarOpacity(tester), 0);
      // Where it is now.
      final at = Offset(_handleLeft(0.2) + 22, 7);
      await g.moveTo(at);
      await _wait(tester, const Duration(milliseconds: 500));
      expect(_toolbarOpacity(tester), 1);
    });

    testWidgets('a session that is already open follows a move made in another one', (
      tester,
    ) async {
      final s = await _open(tester);
      final controller = SettingsController.instance;
      await controller.update((c) => c.copyWith(toolbarPosition: 0.1));
      await tester.pump();
      expect(SessionViewState.of(s).toolbarPosition, 0.1);
      expect(tester.getCenter(_handle).dx, closeTo(_handleLeft(0.1) + 22, 0.5));
    });
  });

  group('keeping the toolbar out', () {
    testWidgets('is remembered for the device, not for every session', (tester) async {
      final s = await _open(tester);
      final memory = ToolbarMemory.instance!;
      await _pressPin(tester);
      expect(SessionViewState.of(s).toolbarPinned, isTrue);
      expect(memory.of('office-pc')?.pinned, isTrue);

      // The next session with the same device starts that way, another device
      // does not.
      final again = _mock();
      addTearDown(again.close);
      expect(SessionViewState.of(again).toolbarPinned, isTrue);
      final other = _mock('home-pc');
      addTearDown(other.close);
      expect(SessionViewState.of(other).toolbarPinned, isFalse);

      // And undone the same way, for that device only.
      await _pressPin(tester);
      expect(SessionViewState.of(s).toolbarPinned, isFalse);
      expect(memory.of('office-pc')?.pinned, isFalse);
    });

    testWidgets('keeps the toolbar out although the pointer is somewhere else', (tester) async {
      await _open(tester);
      final g = await _mouse(tester);
      await _pressPin(tester, g);
      await g.moveTo(_inPicture);
      await _wait(tester, const Duration(seconds: 5));
      expect(_toolbarOpacity(tester), 1);
      await _pressPin(tester, g);
      await g.moveTo(const Offset(300, 300));
      await _wait(tester, const Duration(seconds: 2));
      expect(_toolbarOpacity(tester), 0);
    });

    testWidgets('the settings value is the default of a device without a choice', (tester) async {
      await _useSettings(const AppSettings(toolbarPinned: true));
      final first = _mock();
      addTearDown(first.close);
      expect(SessionViewState.of(first).toolbarPinned, isTrue);
      // A choice made for the device wins over it.
      SessionViewState.of(first).toolbarPinned = false;
      final later = _mock();
      addTearDown(later.close);
      expect(SessionViewState.of(later).toolbarPinned, isFalse);
      final other = _mock('home-pc');
      addTearDown(other.close);
      expect(SessionViewState.of(other).toolbarPinned, isTrue);
    });

    testWidgets('a session that is already open follows a change made in another one', (
      tester,
    ) async {
      final s = await _open(tester);
      final view = SessionViewState.of(s);
      ToolbarMemory.instance!.remember(
        'office-pc',
        const ToolbarChoice(pinned: true, collapsed: true),
      );
      await tester.pump();
      expect(view.toolbarPinned, isTrue);
      expect(view.toolbarCollapsed, isTrue);
    });
  });

  group('collapsing the toolbar', () {
    testWidgets('a button puts it away at once, even with the pointer on it', (tester) async {
      final s = await _open(tester);
      final view = SessionViewState.of(s);
      final g = await _mouse(tester);
      await g.moveTo(_handleAt);
      await _wait(tester, const Duration(milliseconds: 500));
      expect(_toolbarOpacity(tester), 1);

      // Press it where it is, and keep the pointer there.
      final at = tester.getCenter(_collapse);
      await g.moveTo(at);
      await g.down(at);
      await g.up();
      await tester.pump(const Duration(milliseconds: 400));
      expect(view.toolbarCollapsed, isTrue);
      expect(_toolbarOpacity(tester), 0);
      // Only the handle is left of it, and the click did not reach the picture.
      expect(_handle, findsOneWidget);
      expect(s.debugInputLog.where((e) => e.startsWith('button')), isEmpty);
      // It stays away for as long as the pointer stays.
      await tester.pump(const Duration(seconds: 3));
      expect(_toolbarOpacity(tester), 0);
    });

    testWidgets('is remembered for the device, and the next session starts without the toolbar', (
      tester,
    ) async {
      await _open(tester);
      final g = await _mouse(tester);
      await g.moveTo(_handleAt);
      await _wait(tester, const Duration(milliseconds: 500));
      await tester.tap(_collapse);
      await tester.pump(const Duration(milliseconds: 400));
      expect(ToolbarMemory.instance!.of('office-pc')?.collapsed, isTrue);
      await g.moveTo(_inPicture);

      // The same device: no toolbar to start with, only the handle.
      final again = _mock();
      addTearDown(again.close);
      await pumpSession(
        tester,
        SessionPage(key: ValueKey(again), session: again),
        controls: FakeWindowControls(),
        size: _size,
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(_toolbarOpacity(tester), 0);
      expect(_handle, findsOneWidget);

      // Another device shows its toolbar as usual.
      final other = _mock('home-pc');
      addTearDown(other.close);
      await pumpSession(
        tester,
        SessionPage(key: ValueKey(other), session: other),
        controls: FakeWindowControls(),
        size: _size,
      );
      expect(_toolbarOpacity(tester), 1);
    });

    testWidgets('resting on the handle brings it out for a while, and it is still collapsed', (
      tester,
    ) async {
      final s = await _open(tester);
      final view = SessionViewState.of(s)..toolbarCollapsed = true;
      final g = await _mouse(tester);
      await g.moveTo(_handleAt);
      await _wait(tester, const Duration(milliseconds: 500));
      expect(_toolbarOpacity(tester), 1);
      await g.moveTo(_inPicture);
      await _wait(tester, const Duration(seconds: 2));
      expect(_toolbarOpacity(tester), 0);
      expect(view.toolbarCollapsed, isTrue);
    });

    testWidgets('a click on the handle brings it out, and takes it out of the collapsed state', (
      tester,
    ) async {
      final s = await _open(tester);
      final view = SessionViewState.of(s)..toolbarCollapsed = true;
      await tester.pump(const Duration(milliseconds: 400));
      final g = await _mouse(tester);
      // No resting: the click is enough.
      await g.moveTo(_handleAt);
      await g.down(_handleAt);
      await g.up();
      await tester.pump(const Duration(milliseconds: 400));
      expect(_toolbarOpacity(tester), 1);
      expect(view.toolbarCollapsed, isFalse);
      expect(ToolbarMemory.instance!.of('office-pc')?.collapsed, isFalse);
      // The click on the handle is not the picture's.
      expect(s.debugInputLog.where((e) => e.startsWith('button')), isEmpty);
      // Moved away, the toolbar tucks away like an ordinary one.
      await g.moveTo(_inPicture);
      await _wait(tester, const Duration(seconds: 2));
      expect(_toolbarOpacity(tester), 0);
    });

    testWidgets(
      'a pinned toolbar that was collapsed comes back pinned when its handle is clicked',
      (
        tester,
      ) async {
        final s = await _open(tester);
        final view = SessionViewState.of(s)
          ..toolbarPinned = true
          ..toolbarCollapsed = true;
        await _wait(tester, const Duration(milliseconds: 100));
        // Pinned, yet put away: it is only a handle.
        expect(_toolbarOpacity(tester), 0);
        final g = await _mouse(tester);
        await g.moveTo(_handleAt);
        await g.down(_handleAt);
        await g.up();
        await g.moveTo(_inPicture);
        await _wait(tester, const Duration(seconds: 4));
        expect(view.toolbarCollapsed, isFalse);
        expect(_toolbarOpacity(tester), 1);
      },
    );

    testWidgets('Ctrl+Alt+Shift+T brings it out with the keyboard in it, and leaves it collapsed', (
      tester,
    ) async {
      final s = await _open(tester);
      final view = SessionViewState.of(s)..toolbarCollapsed = true;
      await _wait(tester, const Duration(milliseconds: 100));
      expect(_toolbarOpacity(tester), 0);

      await _shortcut(tester);
      await _wait(tester, const Duration(milliseconds: 100));
      expect(_toolbarOpacity(tester), 1);
      final focused = FocusManager.instance.primaryFocus?.context;
      expect(
        find.descendant(
          of: find.byType(SessionToolbar),
          matching: find.byElementPredicate((e) => identical(e, focused)),
        ),
        findsOneWidget,
      );
      expect(view.toolbarCollapsed, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _wait(tester, const Duration(seconds: 5));
      expect(_toolbarOpacity(tester), 0);
      expect(view.toolbarCollapsed, isTrue);
    });

    testWidgets('the buttons say what they do, in both languages', (tester) async {
      await _open(tester, locale: const Locale('zh'));
      final g = await _mouse(tester);
      await g.moveTo(_handleAt);
      await _wait(tester, const Duration(milliseconds: 500));
      expect(find.byTooltip('固定工具栏'), findsOneWidget);
      expect(
        find.byTooltip('收起工具栏\n点顶部的小条，或按 Ctrl+Alt+Shift+T，可以再展开。'),
        findsOneWidget,
      );
    });
  });

  group('hiding the toolbar', () {
    testWidgets('puts away the toolbar and the handle, and says how to get it back', (
      tester,
    ) async {
      final s = await _open(tester);
      final view = SessionViewState.of(s);
      final g = await _mouse(tester);
      await g.moveTo(_handleAt);
      await _wait(tester, const Duration(milliseconds: 500));
      expect(_toolbarOpacity(tester), 1);

      await chooseFromToolbarMore(tester, 'Hide toolbar');
      expect(view.toolbarHidden, isTrue);
      expect(
        find.text('Toolbar hidden. Press Ctrl+Alt+Shift+T to bring it back.'),
        findsOneWidget,
      );
      await g.moveTo(_inPicture);
      await _wait(tester, const Duration(seconds: 6));
      expect(_toolbarOpacity(tester), 0);
      expect(_handle, findsNothing);

      // Resting where the handle was does nothing: there is no handle.
      await g.moveTo(_handleAt);
      await _wait(tester, const Duration(seconds: 1));
      expect(_toolbarOpacity(tester), 0);
      // The place is the picture's again.
      await g.down(_handleAt);
      await g.up();
      await tester.pump();
      expect(s.debugInputLog, contains('button left down'));
    });

    testWidgets('Ctrl+Alt+Shift+T brings it back, with its handle', (tester) async {
      final s = await _open(tester);
      final view = SessionViewState.of(s)..toolbarHidden = true;
      await _wait(tester, const Duration(milliseconds: 100));
      expect(_handle, findsNothing);

      await _shortcut(tester);
      await _wait(tester, const Duration(milliseconds: 100));
      expect(view.toolbarHidden, isFalse);
      expect(_toolbarOpacity(tester), 1);
      // The keyboard went into the toolbar, as the shortcut always did.
      final focused = FocusManager.instance.primaryFocus?.context;
      expect(focused, isNotNull);
      expect(
        find.descendant(
          of: find.byType(SessionToolbar),
          matching: find.byElementPredicate((e) => identical(e, focused)),
        ),
        findsOneWidget,
      );

      // After Esc and a while it tucks away behind its handle again.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _wait(tester, const Duration(seconds: 5));
      expect(_toolbarOpacity(tester), 0);
      expect(_handle, findsOneWidget);
    });

    testWidgets('the shortcut also works as before while only tucked away', (tester) async {
      final s = await _open(tester);
      await _wait(tester, const Duration(milliseconds: 100));
      expect(_toolbarOpacity(tester), 0);
      await _shortcut(tester);
      await _wait(tester, const Duration(milliseconds: 100));
      expect(_toolbarOpacity(tester), 1);
      expect(SessionViewState.of(s).toolbarHidden, isFalse);
    });

    testWidgets('only the session that hid it is without a toolbar', (tester) async {
      final s = await _open(tester);
      SessionViewState.of(s).toolbarHidden = true;
      final other = _mock();
      addTearDown(other.close);
      expect(SessionViewState.of(other).toolbarHidden, isFalse);
    });
  });

  group('look', () {
    testWidgets('in Chinese and dark, in a small window, nothing overflows', (tester) async {
      final s = await _open(
        tester,
        size: const Size(640, 420),
        locale: const Locale('zh'),
        brightness: Brightness.dark,
      );
      final view = SessionViewState.of(s)..toolbarPinned = true;
      await tester.pump(const Duration(milliseconds: 400));
      view.toolbarPosition = 0;
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('隐藏工具栏'), findsOneWidget);
      expect(find.byTooltip('自动隐藏工具栏'), findsOneWidget);
      expect(tester.takeException(), isNull);
      view.toolbarPosition = 1;
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.takeException(), isNull);
    });
  });
}

/// Opens the "More" menu while the toolbar is tucked away: it is brought out
/// first by resting on its handle.
Future<void> chooseFromToolbarMoreWhenOut(WidgetTester tester, String label) async {
  final g = await _mouse(tester);
  await g.moveTo(_handleAt);
  await _wait(tester, const Duration(milliseconds: 500));
  await chooseFromToolbarMore(tester, label);
  await g.moveTo(_inPicture);
}
