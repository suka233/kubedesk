// The island in the window of a remote app: that it is in every window, what it asks of the
// windows and the session, where it is remembered, and what it leaves alone.
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart' show MockAppViewOptions;
import 'package:kubedesk_desktop/features/session/app_shell/app_target.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_island.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_link_watch.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_picture_wait.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_presence.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_view.dart';
import 'package:kubedesk_desktop/features/session/display_picture.dart';
import 'package:kubedesk_desktop/shell/app_desktop_memory.dart';
import 'package:kubedesk_desktop/shell/app_view_memory.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../../windowing/fake_window_host.dart';
import '../_harness.dart';
import '../app_shell/_shell_harness.dart';
import '_seamless_harness.dart';
import '_sharing_badge.dart';

/// The content of a window, in logical pixels (two pixels each, as the screen has): tall
/// enough for the menu to stand in it.
const _content = Size(400, 520);

/// A window of the remote app as large as [_content].
AppViewWindow _win(
  int id, {
  bool active = false,
  int? stream = 0,
  Rect? titleBar,
  Rect? buttons,
}) => window(
  id,
  active: active,
  stream: stream,
  titleBar: titleBar,
  buttons: buttons,
  width: (_content.width * 2).round(),
  height: (_content.height * 2).round(),
);

const _island = ValueKey('app-window-island');
const _min = ValueKey('app-island-minimize');
const _max = ValueKey('app-island-maximize');
const _more = ValueKey('app-island-more');
const _close = ValueKey('app-island-close');

/// A Mac whose statistics come when the test says.
class _StatMac extends SeamlessMac {
  final samples = StreamController<SessionStats>.broadcast();

  @override
  Stream<SessionStats> get stats => samples.stream;
}

/// The windows, side by side, each in a view [logical] large, at two pixels to the logical
/// pixel.
Future<void> _pump(
  WidgetTester tester,
  SeamlessRig rig,
  List<int> ids, {
  Size logical = _content,
  Locale locale = const Locale('en'),
}) async {
  tester.view
    ..devicePixelRatio = 2
    ..physicalSize = Size(logical.width * 2 * ids.length, logical.height * 2);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    SessionHarness(
      locale: locale,
      child: Align(
        alignment: Alignment.topLeft,
        child: Row(
          children: [
            for (final id in ids)
              SizedBox(
                width: logical.width,
                height: logical.height,
                child: AppWindowView(
                  key: ValueKey('view-$id'),
                  windows: rig.windows,
                  window: rig.windows.windowById(id)!,
                ),
              ),
          ],
        ),
      ),
    ),
  );
  await settle(tester);
}

Future<SeamlessRig> _rig(
  WidgetTester tester,
  List<AppViewWindow> windows, {
  SeamlessMac? session,
}) async {
  final rig = SeamlessRig.create(session: session);
  await rig.open(tester);
  await rig.list(tester, windows);
  return rig;
}

/// Remembers nothing it was not told, so that the first-time peek is only where asked for.
AppViewMemory _memory({bool introduced = true}) {
  final memory = AppViewMemory(toolbarIntroduced: introduced);
  final before = AppViewMemory.instance;
  AppViewMemory.instance = memory;
  addTearDown(() => AppViewMemory.instance = before);
  return memory;
}

Future<TestGesture> _mouse(WidgetTester tester, [Offset at = const Offset(10, 250)]) async {
  final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await gesture.addPointer(location: at);
  addTearDown(gesture.removePointer);
  await tester.pump();
  return gesture;
}

Finder _in(int id, Finder finder) =>
    find.descendant(of: find.byKey(ValueKey('view-$id')), matching: finder);

/// The island of window [id], collapsed: its middle.
Offset _islandAt(WidgetTester tester, [int id = 1]) =>
    tester.getCenter(_in(id, find.byKey(_island)));

/// Brings the island of window [id] out by a touch on it, and lets it settle.
Future<void> _out(WidgetTester tester, [int id = 1]) async {
  await tester.tapAt(_islandAt(tester, id));
  await settle(tester, by: const Duration(milliseconds: 60));
  expect(_in(id, find.byKey(_close)), findsOneWidget);
}

Future<void> _openMenu(WidgetTester tester, [int id = 1]) async {
  await _out(tester, id);
  await tester.tap(_in(id, find.byKey(_more)));
  await settle(tester, by: const Duration(milliseconds: 60));
  expect(find.byKey(const ValueKey('app-island-refresh')), findsOneWidget);
}

Future<void> _choose(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(ValueKey(key)));
  await settle(tester, by: const Duration(milliseconds: 60));
}

List<String> _sent(SeamlessRig rig) => [
  for (final (_, x, y, event) in rig.session.appViewPointerLog)
    switch (event) {
      AppViewPointerMove() => 'move $x,$y',
      AppViewPointerButton(:final button, :final down) =>
        '${button.name} ${down ? 'down' : 'up'} $x,$y',
      AppViewPointerWheel(:final dx, :final dy) => 'wheel $x,$y by $dx,$dy',
    },
];

void main() {
  group('the island is in every window', () {
    seamlessTest('the one the user is in and the ones they are not, each saying how it is', (
      tester,
    ) async {
      _memory();
      final rig = await _rig(tester, [_win(1), _win(2, active: true)]);
      await _pump(tester, rig, [1, 2]);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      expect(find.byKey(_island), findsNWidgets(2));
      expect(_in(1, find.textContaining('Sharp')), findsOneWidget);
      expect(_in(2, find.textContaining('Background')), findsOneWidget);
      // The one that is looked at changes with the keyboard.
      rig.host.activatedBy(rig.view(1), active: false);
      rig.host.activatedBy(rig.view(2));
      await settle(tester);
      expect(_in(1, find.textContaining('Background')), findsOneWidget);
      expect(_in(2, find.textContaining('Sharp')), findsOneWidget);
    });

    seamlessTest('it says the rate it is capped at, and the rate it really gets is in the menu', (
      tester,
    ) async {
      _memory();
      final session = _StatMac();
      addTearDown(session.samples.close);
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1]);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      final stream = rig.windows.windowById(1)!.info.streamId!;
      // A window that does not move is sent a picture when it changes: one or two a second.
      for (final real in [1.0, 2.0, 3.0, 0.0]) {
        session.samples.add(SessionStats(fps: real, rttMs: 7, displayFps: {stream: real}));
        await settle(tester);
        expect(find.text('60 fps · Sharp'), findsOneWidget, reason: 'real rate $real');
      }
      expect(find.textContaining('Actual'), findsNothing, reason: 'not in the capsule');
      session.samples.add(SessionStats(fps: 3, rttMs: 7, displayFps: {stream: 2.6}));
      await settle(tester);
      await _openMenu(tester);
      expect(find.text('Direct · 7 ms · Actual 3 fps'), findsOneWidget);
    });

    seamlessTest('the menu tells no real rate where there is none yet', (tester) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      expect(rig.windows.windowById(1)!.framesPerSecond, isNull);
      await _openMenu(tester);
      expect(find.textContaining('Actual'), findsNothing);
      expect(find.textContaining(' ms'), findsOneWidget, reason: 'the connection is there');
    });

    seamlessTest('a background window says 15, and the real rate is the same place', (
      tester,
    ) async {
      _memory();
      final session = _StatMac();
      addTearDown(session.samples.close);
      final rig = await _rig(tester, [_win(1, active: true), _win(2)], session: session);
      await _pump(tester, rig, [2]);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      final stream = rig.windows.windowById(2)!.info.streamId!;
      session.samples.add(SessionStats(fps: 1, displayFps: {stream: 2.0}));
      await settle(tester);
      expect(find.text('15 fps · Background'), findsOneWidget);
    });

    seamlessTest('a window whose picture the other computer has stopped says paused', (
      tester,
    ) async {
      _memory();
      final rig = await _rig(tester, [_win(1, stream: null)]);
      await _pump(tester, rig, [1]);
      expect(rig.windows.windowById(1)!.presence, AppWindowPresence.background);
      expect(_in(1, find.text('Paused')), findsNWidgets(2));
    });

    seamlessTest('goes over the picture, and the plate is under it, and there are no buttons', (
      tester,
    ) async {
      _memory();
      final rig = await _rig(tester, [
        _win(
          1,
          active: true,
          titleBar: const Rect.fromLTWH(0, 0, 400, 30),
          buttons: const Rect.fromLTWH(8, 9, 52, 12),
        ),
      ], session: BadgeMac());
      await _pump(tester, rig, [1]);
      expect(find.byKey(const ValueKey('app-window-badge-cover')), findsOneWidget);
      expect(find.byKey(_island), findsOneWidget);
      expect(find.byKey(const ValueKey('app-window-buttons')), findsNothing);
      // The island is over everything else, so that it can be reached whatever else is up.
      final stack = tester.widget<Stack>(
        find.ancestor(of: find.byKey(_island), matching: find.byType(Stack)).last,
      );
      final order = [for (final child in stack.children) child.runtimeType.toString()];
      expect(order.indexOf('AppWindowBadgeCover'), lessThan(order.length - 1));
    });
  });

  group('how it looks', () {
    seamlessTest('the choice is for every window, and the ones that are open have it at once', (
      tester,
    ) async {
      final memory = _memory();
      final rig = await _rig(tester, [_win(1, active: true), _win(2)]);
      await _pump(tester, rig, [1, 2]);
      expect(find.byKey(const ValueKey('app-island-bar')), findsNothing);
      memory
        ..setIslandStyle(AppIslandStyle.bar)
        ..setIslandHoverExpand(false);
      await settle(tester);
      expect(find.byKey(const ValueKey('app-island-bar')), findsNWidgets(2));
      expect(
        [
          for (final island in tester.widgetList<AppWindowIsland>(find.byType(AppWindowIsland)))
            island.hoverExpand,
        ],
        [false, false],
      );

      // And back, from the menu of one of them.
      await _openMenu(tester);
      await _choose(tester, 'app-island-style');
      await _choose(tester, 'app-island-style-capsule');
      expect(memory.islandStyle, AppIslandStyle.capsule);
      expect(find.byKey(const ValueKey('app-island-bar')), findsNothing);
    });
  });

  group('the connection', () {
    seamlessTest('a long delay, a link that is lost, and the end of the session are told', (
      tester,
    ) async {
      _memory();
      final session = _StatMac();
      addTearDown(session.samples.close);
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1]);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      for (var i = 0; i < kAppWindowPoorSamples; i++) {
        expect(find.text('Poor connection'), findsNothing);
        session.samples.add(const SessionStats(fps: 30, rttMs: 240));
        await settle(tester);
      }
      expect(find.text('Poor connection'), findsOneWidget);
      session.simulateLinkReconnecting();
      await settle(tester);
      expect(_in(1, find.text('Reconnecting…')), findsOneWidget);
      session.simulateLinkRecovered();
      await settle(tester);
      expect(find.text('Reconnecting…'), findsNothing);
      await session.close();
      await settle(tester);
      expect(tester.widget<AppWindowIsland>(find.byType(AppWindowIsland)).link, AppIslandLink.lost);
    });
  });

  group('what the island asks of the windows', () {
    seamlessTest('holding it and moving drags the window by the system, and sends nothing', (
      tester,
    ) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      final at = _islandAt(tester);
      final mouse = await _mouse(tester, at);
      await mouse.down(at);
      await mouse.moveBy(const Offset(2, 0));
      expect(rig.host.calls, isNot(contains('drag:${rig.view(1)}')), reason: 'not yet');
      await mouse.moveBy(const Offset(8, 4));
      await settle(tester);
      expect(rig.host.calls.where((c) => c == 'drag:${rig.view(1)}'), hasLength(1));
      await mouse.up();
      rig.host.emit(WindowDragEnded(rig.view(1)));
      await settle(tester);
      expect(_sent(rig), isEmpty);
      expect(find.byKey(_close), findsNothing, reason: 'a drag does not bring it out');
    });

    seamlessTest('a double click on it maximizes the window, and asks nothing over there', (
      tester,
    ) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      final at = _islandAt(tester);
      for (var i = 0; i < 2; i++) {
        await tester.tapAt(at);
        await tester.pump(const Duration(milliseconds: 60));
      }
      await settle(tester);
      expect(rig.host.remoteAppStates[rig.view(1)], RemoteAppWindowState.maximized);
      expect(rig.session.appViewWindowLog.where((e) => !e.startsWith('activate')), isEmpty);
    });

    seamlessTest(
      'the close button closes this window here, and asks nothing of the other computer',
      (tester) async {
        _memory();
        final rig = await _rig(tester, [_win(1, active: true), _win(2)]);
        await _pump(tester, rig, [1]);
        final stream = rig.windows.windowById(1)!.info.streamId;
        await _out(tester);
        rig.session.appViewWindowLog.clear();
        await tester.tap(find.byKey(_close));
        await settle(tester);
        expect(rig.windows.windowById(1), isNull);
        expect(rig.windows.windowById(2), isNotNull, reason: 'only this window is closed');
        expect(rig.session.appViewWindowLog, isNot(contains('close 1')));
        expect(rig.session.ended, 0, reason: 'the app is not ended while a window is there');
        expect(stream, isNotNull);
      },
    );

    seamlessTest('the close button says that the app keeps running', (tester) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      await _out(tester);
      final mouse = await _mouse(tester, tester.getCenter(find.byKey(_close)));
      await mouse.moveTo(tester.getCenter(find.byKey(_close)) + const Offset(1, 0));
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('keeps running on the other computer'), findsOneWidget);
    });

    seamlessTest('minimize minimizes here and sends nothing to the other computer', (tester) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      await _out(tester);
      rig.session.appViewWindowLog.clear();
      await tester.tap(find.byKey(_min));
      await settle(tester);
      expect(rig.host.remoteAppStates[rig.view(1)], RemoteAppWindowState.minimized);
      expect(rig.windows.windowById(1), isNotNull, reason: 'minimizing keeps the window');
      expect(rig.session.appViewWindowLog, isEmpty);
    });

    seamlessTest('maximize maximizes and restores, and the button says which it will do', (
      tester,
    ) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      await _out(tester);
      final handle = tester.ensureSemantics();
      await tester.pump();
      expect(find.bySemanticsLabel('Maximize window'), findsOneWidget);
      await tester.tap(find.byKey(_max));
      await settle(tester);
      expect(rig.host.remoteAppStates[rig.view(1)], RemoteAppWindowState.maximized);
      expect(find.bySemanticsLabel('Restore window size'), findsOneWidget);
      await tester.tap(find.byKey(_max));
      await settle(tester);
      expect(rig.host.remoteAppStates[rig.view(1)], RemoteAppWindowState.normal);
      handle.dispose();
    });

    seamlessTest('refresh asks for a new picture of this window\'s stream', (tester) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true), _win(2)]);
      await _pump(tester, rig, [1]);
      await _openMenu(tester);
      await _choose(tester, 'app-island-refresh');
      expect(rig.session.refreshedWindows, [rig.windows.windowById(1)!.info.streamId]);
    });

    seamlessTest('the full desktop is the session\'s, and the app goes on in its windows', (
      tester,
    ) async {
      _memory();
      final workspace = Workspace(host: FakeWindowHost());
      Workspace.instance = workspace;
      addTearDown(workspace.dispose);
      await workspace.init();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      expect(workspace.windowOfTab(Workspace.sessionTabId(rig.session)), isNull);
      await _openMenu(tester);
      await _choose(tester, 'app-island-full-desktop');
      expect(workspace.windowOfTab(Workspace.sessionTabId(rig.session)), isNotNull);
      expect(rig.windows.windowById(1), isNotNull);
      expect(rig.session.ended, 0);
    });

    seamlessTest('full screen is the window\'s, and says which it will do', (tester) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      await _openMenu(tester);
      expect(find.text('Full screen'), findsOneWidget);
      await _choose(tester, 'app-island-fullscreen');
      expect(rig.host.remoteAppStates[rig.view(1)], RemoteAppWindowState.fullscreen);
      await _openMenu(tester);
      expect(find.text('Exit full screen'), findsOneWidget);
    });
  });

  group('quitting and closing them all', () {
    seamlessTest('quit is there where the other computer can, and asks it to, for the app', (
      tester,
    ) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true), _win(2)]);
      await _pump(tester, rig, [1]);
      expect(rig.windows.canQuitApplication, isTrue);
      await _openMenu(tester);
      expect(find.text('Quit Google Chrome'), findsOneWidget);
      await _choose(tester, 'app-island-quit');
      expect(rig.session.appViewWindowLog, contains('quitApplication 0'));
      expect(rig.session.appViewWindowLog.where((e) => e.startsWith('close')), isEmpty);
    });

    seamlessTest('quit is not there where it cannot be done', (tester) async {
      _memory();
      final rig = await _rig(
        tester,
        [_win(1, active: true)],
        session: SeamlessMac(
          appView: const MockAppViewOptions(
            initialWindows: [],
            quitApplicationSupported: false,
          ),
        ),
      );
      await _pump(tester, rig, [1]);
      expect(rig.windows.canQuitApplication, isFalse);
      await _openMenu(tester);
      expect(find.byKey(const ValueKey('app-island-quit')), findsNothing);
      expect(find.textContaining('Quit'), findsNothing);
    });

    seamlessTest('closing them all is only offered where there are more than one', (tester) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      await _openMenu(tester);
      expect(find.byKey(const ValueKey('app-island-close-all')), findsNothing);
    });

    seamlessTest('closing them all closes every window here and none over there', (tester) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true), _win(2), _win(3)]);
      await _pump(tester, rig, [1]);
      await _openMenu(tester);
      expect(find.text('Close all Google Chrome windows'), findsOneWidget);
      rig.session.appViewWindowLog.clear();
      await _choose(tester, 'app-island-close-all');
      await tester.pump(const Duration(seconds: 2));
      expect(rig.windows.windows, isEmpty);
      expect(rig.session.appViewWindowLog.where((e) => e.startsWith('close')), isEmpty);
      expect(rig.session.appViewWindowLog.where((e) => e.startsWith('quit')), isEmpty);
      // The last one closed here ends the app here, which the other computer then puts
      // back on its screen; it is not quit.
      expect(rig.session.ended, 1);
    });
  });

  group('the keys and the quality', () {
    seamlessTest('the mapping of the keys is the one of the app, and the island changes it', (
      tester,
    ) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      final mapping = rig.app.keyMapping;
      expect(mapping, isNotNull, reason: 'the mock Mac says the mapping matters');
      await _openMenu(tester);
      await _choose(tester, 'app-island-key-mapping');
      expect(rig.app.keyMapping?.enabled, isNot(mapping!.enabled));
    });

    seamlessTest('the quality is the session\'s, and what is chosen is the session\'s', (
      tester,
    ) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      await _openMenu(tester);
      await _choose(tester, 'app-island-quality');
      await _choose(tester, 'app-island-quality-speed');
      expect(rig.session.quality, QualityPreset.speed);
      await _openMenu(tester);
      await _choose(tester, 'app-island-quality');
      final handle = tester.ensureSemantics();
      expect(
        tester.getSemantics(find.byKey(const ValueKey('app-island-quality-speed'))),
        matchesSemantics(
          label: 'Speed first',
          hasCheckedState: true,
          isChecked: true,
          isInMutuallyExclusiveGroup: true,
          isFocusable: true,
          hasEnabledState: true,
          isEnabled: true,
          hasTapAction: true,
          hasFocusAction: true,
        ),
      );
      handle.dispose();
    });
  });

  group('the keyboard', () {
    Future<void> shortcut(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await settle(tester, by: const Duration(milliseconds: 100));
    }

    seamlessTest('Ctrl+Alt+Shift+T opens the menu of the island, and is not sent', (tester) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      rig.session.keys.clear();
      await shortcut(tester);
      expect(find.byKey(const ValueKey('app-island-refresh')), findsOneWidget);
      expect(find.byKey(_close), findsOneWidget, reason: 'the island is out for it');
      // The modifiers went on as they are pressed, and the T is the island's own.
      expect(rig.session.keys.where((k) => k.$1 == 0x70017), isEmpty, reason: 'no T is sent');
      // Esc closes it and keys are the window\'s again.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester, by: const Duration(milliseconds: 100));
      expect(find.byKey(const ValueKey('app-island-refresh')), findsNothing);
      rig.session.keys.clear();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(tester);
      expect(rig.session.keys.map((k) => k.$2), [true, false]);
    });

    seamlessTest('the menu keeps the keyboard while it is open, however often the window says', (
      tester,
    ) async {
      _memory();
      final session = _StatMac();
      addTearDown(session.samples.close);
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1]);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      await shortcut(tester);
      // The stats come in every second, and the window tells its listeners each time.
      final stream = rig.windows.windowById(1)!.info.streamId!;
      for (var i = 0; i < 3; i++) {
        session.samples.add(SessionStats(fps: 30.0 + i, rttMs: 7, displayFps: {stream: 20.0 + i}));
        await tester.pump(const Duration(seconds: 1));
      }
      expect(find.byKey(const ValueKey('app-island-refresh')), findsOneWidget);
      rig.session.keys.clear();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(rig.session.keys, isEmpty, reason: 'the arrow key is the menu\'s');
    });

    seamlessTest('after an entry of the menu is used the keyboard is the picture\'s again', (
      tester,
    ) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      await _openMenu(tester);
      await _choose(tester, 'app-island-refresh');
      rig.session.keys.clear();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(tester);
      expect(rig.session.keys.map((k) => k.$2), [true, false]);
    });

    seamlessTest('after a button is pressed too', (tester) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true), _win(2)]);
      await _pump(tester, rig, [1]);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      await _out(tester);
      await tester.tap(find.byKey(_max));
      await settle(tester);
      rig.session.keys.clear();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await settle(tester);
      expect(rig.session.keys.map((k) => k.$2), [true, false]);
    });
  });

  group('what is done on the island is not the other computer\'s', () {
    seamlessTest('a press, a move and the wheel over it send nothing', (tester) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      rig.session.appViewPointerLog.clear();
      final at = _islandAt(tester);
      final mouse = await _mouse(tester, const Offset(10, 250));
      await mouse.moveTo(at);
      await mouse.moveTo(at + const Offset(3, 1));
      await mouse.down(at);
      await mouse.up();
      await tester.sendEventToBinding(
        PointerScrollEvent(position: at, scrollDelta: const Offset(0, 14)),
      );
      final right = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await right.down(at);
      await right.up();
      await settle(tester);
      expect(_sent(rig), isEmpty);
      // And in the expanded one, over a button.
      await _out(tester);
      rig.session.appViewPointerLog.clear();
      final button = tester.getCenter(find.byKey(_more));
      await mouse.moveTo(button);
      await mouse.down(button);
      await mouse.up();
      await settle(tester);
      expect(_sent(rig), isEmpty);
    });

    seamlessTest('beside it the window is the other computer\'s as before', (tester) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      rig.session.appViewPointerLog.clear();
      await tester.tapAt(const Offset(30, 150));
      await settle(tester);
      expect(_sent(rig), containsAllInOrder(['left down 60,300', 'left up 60,300']));
    });
  });

  group('where the island is, and that it is remembered for the app', () {
    seamlessTest('a side chosen in one window is the side in the others of the app', (
      tester,
    ) async {
      final memory = _memory();
      final rig = await _rig(tester, [_win(1, active: true), _win(2)]);
      await _pump(tester, rig, [1, 2]);
      expect(tester.getCenter(_in(1, find.byKey(_island))).dx, closeTo(200, 1));
      await _openMenu(tester);
      await _choose(tester, 'app-island-position');
      await _choose(tester, 'app-island-dock-right');
      expect(memory.islandDock('office-mac', 'com.google.Chrome'), AppIslandDock.right);
      // Both are at the right now.
      for (final id in [1, 2]) {
        final box = tester.getRect(_in(id, find.byKey(_island)));
        final view = tester.getRect(find.byKey(ValueKey('view-$id')));
        expect(box.right, closeTo(view.right - kAppIslandEdgeGap, 1), reason: 'window $id');
      }
    });

    seamlessTest('it is where it was put the next time the app is opened', (tester) async {
      final memory = _memory();
      memory.rememberIslandDock('office-mac', 'com.google.Chrome', AppIslandDock.left);
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      expect(
        tester.getRect(_in(1, find.byKey(_island))).left,
        greaterThanOrEqualTo(kAppIslandEdgeGap),
      );
      expect(tester.getRect(_in(1, find.byKey(_island))).center.dx, lessThan(200));
    });

    seamlessTest('another app, or another device, has its own', (tester) async {
      final memory = _memory();
      memory.rememberIslandDock('office-mac', 'com.apple.Notes', AppIslandDock.right);
      memory.rememberIslandDock('home-mac', 'com.google.Chrome', AppIslandDock.right);
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      expect(tester.getCenter(_in(1, find.byKey(_island))).dx, closeTo(200, 1));
    });

    seamlessTest('left of it stays clear of the plate over the sharing badge', (tester) async {
      final memory = _memory();
      memory.rememberIslandDock('office-mac', 'com.google.Chrome', AppIslandDock.left);
      final rig = await _rig(tester, [
        _win(
          1,
          active: true,
          titleBar: const Rect.fromLTWH(0, 0, 400, 30),
          buttons: const Rect.fromLTWH(8, 9, 52, 12),
        ),
      ], session: BadgeMac());
      await _pump(tester, rig, [1]);
      final plate = tester.getRect(find.byKey(const ValueKey('app-window-badge-cover')));
      expect(tester.getRect(find.byKey(_island)).left, greaterThanOrEqualTo(plate.right + 8 - 0.5));
    });
  });

  group('the first time', () {
    seamlessTest('the island comes out for a moment, once, and it is not told again', (
      tester,
    ) async {
      final memory = _memory(introduced: false);
      final rig = await _rig(tester, [_win(1, active: true), _win(2)]);
      await _pump(tester, rig, [1, 2]);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(memory.toolbarIntroduced, isTrue);
      expect(_in(1, find.byKey(_close)), findsOneWidget);
      expect(_in(2, find.byKey(_close)), findsNothing);
      await tester.pump(kAppIslandPeekTime + const Duration(milliseconds: 600));
      expect(_in(1, find.byKey(_close)), findsNothing);
      // The next window to have the keyboard does not do it again.
      rig.host.activatedBy(rig.view(1), active: false);
      rig.host.activatedBy(rig.view(2));
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(_in(2, find.byKey(_close)), findsNothing);
    });

    seamlessTest('not at all for a person who has seen it', (tester) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(_close), findsNothing);
    });
  });

  group('a window whose size was just changed', () {
    seamlessTest('draws its picture stretched over the whole view, not cropped or edged', (
      tester,
    ) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      final whole = tester.getRect(find.byType(DisplayPicture).first);
      expect(whole.size, _content, reason: 'one picture pixel is one pixel of the screen');
      // The view made smaller and narrower and larger: the picture is as large as the view.
      for (final view in [const Size(300, 300), const Size(400, 200), const Size(520, 340)]) {
        await _pump(tester, rig, [1], logical: view);
        final picture = tester.getRect(find.byType(DisplayPicture).first);
        expect(picture.topLeft, Offset.zero, reason: '$view');
        expect(picture.size, view, reason: '$view');
      }
    });

    seamlessTest('a window that is a pixel off is not stretched', (tester) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1], logical: const Size(400.5, 520));
      expect(tester.getSize(find.byType(DisplayPicture).first), _content);
    });

    seamlessTest('the pointer is where it is in the picture, not in the stretched view', (
      tester,
    ) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1], logical: const Size(200, 520));
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      rig.session.appViewPointerLog.clear();
      // The middle of the view is the middle of the picture: 400 of its 800 pixels across.
      await tester.tapAt(const Offset(100, 260));
      await settle(tester);
      expect(_sent(rig), containsAllInOrder(['left down 400,520', 'left up 400,520']));
    });

    seamlessTest('the island says so for as long as the picture shown is stretched', (
      tester,
    ) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      expect(find.text('Resizing…'), findsNothing);
      // The native window is made narrower: the picture is stretched to it at once.
      await _pump(tester, rig, [1], logical: const Size(300, 520));
      expect(rig.windows.windowById(1)!.sizing, isFalse, reason: 'nothing was asked for yet');
      expect(find.text('Resizing…'), findsOneWidget);
      // And back as large as the picture: it is not stretched, and the island is as it was.
      await _pump(tester, rig, [1]);
      expect(find.text('Resizing…'), findsNothing);
      expect(find.text('60 fps · Sharp'), findsOneWidget);
    });

    seamlessTest('and until the picture of the new size has come, though the window knows it', (
      tester,
    ) async {
      _memory();
      final session = _StatMac();
      addTearDown(session.samples.close);
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1]);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      final stream = rig.windows.windowById(1)!.info.streamId!;
      // The user makes the window larger. At once the picture is stretched...
      await _pump(tester, rig, [1], logical: const Size(450, 560));
      rig.host.resized(rig.view(1), const Size(900, 1120));
      await tester.pump(const Duration(milliseconds: 40));
      expect(rig.windows.windowById(1)!.sizing, isTrue);
      expect(find.text('Resizing…'), findsOneWidget);
      // ...the other computer answers, and the window is the size the view is: the picture
      // is as large as the view and it is not stretched any more. It is the old one still.
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      final window = rig.windows.windowById(1)!;
      expect(window.sizing, isFalse, reason: 'the reply came');
      expect(window.info.widthPx, 900);
      expect(find.byType(DisplayPicture).first, findsOneWidget);
      expect(tester.getSize(find.byType(DisplayPicture).first), const Size(450, 560));
      expect(find.text('Resizing…'), findsOneWidget, reason: 'no picture of the new size yet');
      // The app is animated, so decoded frames of the old size keep arriving.
      for (var i = 0; i < 3; i++) {
        session.samples.add(
          SessionStats(
            displayFps: {stream: 60},
            displayFrameSizes: {stream: const Size(800, 1040)},
          ),
        );
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('Resizing…'), findsOneWidget);
      }
      session.samples.add(const SessionStats(displayFrameSizes: {999: Size(900, 1120)}));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Resizing…'), findsOneWidget, reason: 'the pictures of another window');
      // The first picture of the new size: the next sample has it in it.
      session.samples.add(SessionStats(displayFrameSizes: {stream: window.info.captureRect.size}));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Resizing…'), findsNothing);
      expect(find.text('60 fps · Sharp'), findsOneWidget);
    });

    seamlessTest('a picture that does not come does not keep the island waiting for ever', (
      tester,
    ) async {
      _memory();
      final rig = await _rig(tester, [_win(1, active: true)]);
      await _pump(tester, rig, [1]);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      await _pump(tester, rig, [1], logical: const Size(450, 560));
      rig.host.resized(rig.view(1), const Size(900, 1120));
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.text('Resizing…'), findsOneWidget);
      await tester.pump(kAppWindowPictureWait - const Duration(seconds: 1));
      expect(find.text('Resizing…'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Resizing…'), findsNothing);
    });

    seamlessTest('a window that the other computer makes another size is waited for too', (
      tester,
    ) async {
      _memory();
      final session = _StatMac();
      addTearDown(session.samples.close);
      final rig = await _rig(tester, [_win(1, active: true)], session: session);
      await _pump(tester, rig, [1]);
      rig.host.activatedBy(rig.view(1));
      await settle(tester);
      // The app makes its own window larger (the native window follows it).
      final larger = window(
        1,
        active: true,
        width: 900,
        height: 1120,
        stream: rig.windows.windowById(1)!.info.streamId,
      );
      session.simulateAppViewWindows([larger]);
      await settle(tester);
      // The native window follows, and is as large as the window is: the picture is the old
      // one, and is waited for.
      await _pump(tester, rig, [1], logical: const Size(450, 560));
      expect(find.text('Resizing…'), findsOneWidget);
      final windowInfo = rig.windows.windowById(1)!.info;
      session.samples.add(
        SessionStats(
          displayFrameSizes: {windowInfo.streamId!: windowInfo.captureRect.size},
        ),
      );
      await settle(tester);
      expect(find.text('Resizing…'), findsNothing);
    });

    seamlessTest('the plate over the sharing badge is stretched with the picture', (tester) async {
      _memory();
      final rig = await _rig(tester, [
        _win(
          1,
          active: true,
          titleBar: const Rect.fromLTWH(0, 0, 400, 30),
          buttons: const Rect.fromLTWH(8, 9, 52, 12),
        ),
      ], session: BadgeMac());
      await _pump(tester, rig, [1]);
      final plain = tester.getRect(find.byKey(const ValueKey('app-window-badge-cover')));
      await _pump(tester, rig, [1], logical: const Size(800, 520));
      final stretched = tester.getRect(find.byKey(const ValueKey('app-window-badge-cover')));
      expect(stretched.right, closeTo(plain.right * 2, 1));
      expect(stretched.bottom, closeTo(plain.bottom, 1));
    });
  });

  group('the shortcuts of the app', () {
    seamlessTest('are in the menu, as an entry that opens the ones of the button', (tester) async {
      _memory();
      final shell = await ShellRig.create();
      await shell.openBrowser(tester);
      final rig = shell.rig;
      await _pump(tester, rig, [1]);
      await _openMenu(tester);
      expect(find.byKey(const ValueKey('app-shortcut-submenu')), findsOneWidget);
      await _choose(tester, 'app-shortcut-submenu');
      expect(find.byKey(const ValueKey('app-shortcut-add-menu')), findsOneWidget);
      expect(find.byKey(const ValueKey('app-shortcut-add-desktop')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('app-shortcut-add-menu')));
      await settle(tester, by: const Duration(milliseconds: 60));
      // The menu stays open and the entry is what it did.
      expect(find.byKey(const ValueKey('app-shortcut-in-menu')), findsOneWidget);
      expect(find.byKey(const ValueKey('app-shortcut-add-menu')), findsNothing);
      expect(shell.shell.shortcutOf(_target(rig)), ShortcutPlacement.menu);
      await tester.tap(find.byKey(const ValueKey('app-shortcut-remove')));
      await settle(tester, by: const Duration(milliseconds: 60));
      expect(shell.shell.shortcutOf(_target(rig)), ShortcutPlacement.none);
    });
  });
}

AppTarget _target(SeamlessRig rig) => AppTarget.of(rig.session, browser, deviceName: 'Office Mac');
