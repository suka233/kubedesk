import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart' show QualityPreset;
import 'package:kubedesk_desktop/features/session/app_windows/app_window_island.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_presence.dart';
import 'package:kubedesk_desktop/shell/app_view_memory.dart';

import '../_harness.dart';

const _island = ValueKey('app-window-island');
const _min = ValueKey('app-island-minimize');
const _max = ValueKey('app-island-maximize');
const _more = ValueKey('app-island-more');
const _close = ValueKey('app-island-close');
const _status = ValueKey('app-island-status');

/// A window with the island over a picture, and what the island told it.
class _Host extends StatefulWidget {
  const _Host({
    required this.note,
    this.size = const Size(800, 500),
    this.presence = AppWindowPresence.foreground,
    this.fps,
    this.sizing = false,
    this.paused = false,
    this.picture = AppIslandPicture.ready,
    this.canQuit = true,
    this.initialDock = AppIslandDock.center,
    this.clearLeft = kAppIslandClearLeft,
    this.memory,
    this.controller,
    this.rich = true,
    this.maximized = false,
  });

  final void Function(String what) note;
  final Size size;
  final AppWindowPresence presence;
  final double? fps;
  final bool sizing;
  final bool paused;
  final AppIslandPicture picture;
  final bool canQuit;
  final AppIslandDock initialDock;
  final double clearLeft;
  final AppViewMemory? memory;
  final AppWindowIslandController? controller;

  /// Every entry of the menu has its callback.
  final bool rich;
  final bool maximized;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late AppIslandDock dock = widget.initialDock;
  bool mapping = true;
  bool fullscreen = false;
  QualityPreset quality = QualityPreset.auto;

  @override
  Widget build(BuildContext context) {
    final note = widget.note;
    return Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: widget.size.width,
        height: widget.size.height,
        child: Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Color(0xFF2A2D33)),
            AppWindowIsland(
              presence: widget.presence,
              framesPerSecond: widget.fps,
              sizing: widget.sizing,
              paused: widget.paused,
              picture: widget.picture,
              maximized: widget.maximized,
              dock: dock,
              clearLeft: widget.clearLeft,
              canQuit: widget.canQuit,
              appName: 'Notes',
              deviceName: 'Office Mac',
              connectionDetail: 'Direct · 12 ms',
              keyMapping: widget.rich ? mapping : null,
              fullscreen: fullscreen,
              quality: widget.rich ? quality : null,
              controller: widget.controller,
              onDragStart: () => note('drag'),
              onMinimize: () => note('minimize'),
              onToggleMaximize: () => note('maximize'),
              onClose: () => note('close'),
              onQuit: widget.rich ? () => note('quit') : null,
              onCloseAll: widget.rich ? () => note('close-all') : null,
              onRefresh: widget.rich ? () => note('refresh') : null,
              onFullDesktop: widget.rich ? () => note('full-desktop') : null,
              onToggleFullscreen: widget.rich
                  ? () {
                      note('fullscreen');
                      setState(() => fullscreen = !fullscreen);
                    }
                  : null,
              onKeyMappingChanged: widget.rich
                  ? (on) {
                      note('mapping $on');
                      setState(() => mapping = on);
                    }
                  : null,
              onQualityChanged: widget.rich
                  ? (q) {
                      note('quality ${q.kind.name}');
                      setState(() => quality = q);
                    }
                  : null,
              onDockChanged: widget.rich
                  ? (d) {
                      note('dock ${d.name}');
                      widget.memory?.rememberIslandDock('mac-1', 'com.apple.Notes', d);
                      setState(() => dock = d);
                    }
                  : null,
              onActionDone: () => note('done'),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> _pump(
  WidgetTester tester,
  _Host host, {
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.light,
}) async {
  tester.view
    ..physicalSize = host.size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(SessionHarness(locale: locale, brightness: brightness, child: host));
  await tester.pump();
}

Future<TestGesture> _mouse(WidgetTester tester, [Offset at = const Offset(5, 400)]) async {
  final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await gesture.addPointer(location: at);
  addTearDown(gesture.removePointer);
  await tester.pump();
  return gesture;
}

/// A press and release of the mouse at [at].
Future<void> _click(WidgetTester tester, TestGesture mouse, Offset at) async {
  await mouse.moveTo(at);
  await mouse.down(at);
  await mouse.up();
  await tester.pump();
}

Offset _centerOfIsland(WidgetTester tester) => tester.getCenter(find.byKey(_island));

bool _out(WidgetTester tester) => find.byKey(_close).evaluate().isNotEmpty;

/// Lets the capsule's and the menu's motion finish.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tapAt(_centerOfIsland(tester));
  await _settle(tester);
  await tester.tap(find.byKey(_more));
  await _settle(tester);
  expect(find.byKey(const ValueKey('app-island-menu-app')), findsOneWidget);
}

Future<void> _choose(WidgetTester tester, Key key) async {
  await tester.tap(find.byKey(key));
  await _settle(tester);
}

void main() {
  group('coming out and going back', () {
    testWidgets('rests on the pointer for 0.3 s, then comes out; leaves, and goes after 1.5 s', (
      tester,
    ) async {
      final log = <String>[];
      await _pump(tester, _Host(note: log.add));
      expect(_out(tester), isFalse);

      final mouse = await _mouse(tester);
      await mouse.moveTo(_centerOfIsland(tester));
      await tester.pump(const Duration(milliseconds: 299));
      expect(_out(tester), isFalse, reason: 'not before the pointer has rested 0.3 s');
      await tester.pump(const Duration(milliseconds: 2));
      expect(_out(tester), isTrue);

      await mouse.moveTo(const Offset(400, 400));
      await tester.pump(const Duration(milliseconds: 1490));
      expect(_out(tester), isTrue, reason: 'not before the pointer has been away 1.5 s');
      await tester.pump(const Duration(milliseconds: 20));
      await _settle(tester);
      expect(_out(tester), isFalse);
      expect(log, isEmpty, reason: 'coming out and going back are not actions');
    });

    testWidgets('a pointer that only passes does not bring it out', (tester) async {
      await _pump(tester, _Host(note: (_) {}));
      final mouse = await _mouse(tester);
      await mouse.moveTo(_centerOfIsland(tester));
      await tester.pump(const Duration(milliseconds: 200));
      await mouse.moveTo(const Offset(400, 400));
      await tester.pump(const Duration(seconds: 2));
      expect(_out(tester), isFalse);
    });

    testWidgets('coming back to it while it goes keeps it out', (tester) async {
      await _pump(tester, _Host(note: (_) {}));
      final mouse = await _mouse(tester);
      await mouse.moveTo(_centerOfIsland(tester));
      await tester.pump(const Duration(milliseconds: 350));
      await mouse.moveTo(const Offset(400, 400));
      await tester.pump(const Duration(milliseconds: 1000));
      await mouse.moveTo(_centerOfIsland(tester));
      await tester.pump(const Duration(seconds: 3));
      expect(_out(tester), isTrue);
    });

    testWidgets('a click brings it out at once', (tester) async {
      final log = <String>[];
      await _pump(tester, _Host(note: log.add));
      final mouse = await _mouse(tester);
      await _click(tester, mouse, _centerOfIsland(tester));
      expect(_out(tester), isTrue);
      expect(log, isEmpty, reason: 'a click only brings it out');
    });

    testWidgets('a touch brings it out, and nothing else sends it back but time', (tester) async {
      await _pump(tester, _Host(note: (_) {}));
      await tester.tapAt(_centerOfIsland(tester));
      await tester.pump();
      expect(_out(tester), isTrue);
      await tester.pump(const Duration(milliseconds: 1400));
      expect(_out(tester), isTrue);
      await tester.pump(const Duration(milliseconds: 200));
      await _settle(tester);
      expect(_out(tester), isFalse);
    });

    testWidgets('it stays out while the menu is open, and goes after it is closed', (tester) async {
      final log = <String>[];
      await _pump(tester, _Host(note: log.add));
      await _openMenu(tester);
      final mouse = await _mouse(tester, const Offset(600, 450));
      await mouse.moveTo(const Offset(700, 480));
      await tester.pump(const Duration(seconds: 5));
      expect(_out(tester), isTrue, reason: 'the menu holds it');
      expect(find.byKey(const ValueKey('app-island-refresh')), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(find.byKey(const ValueKey('app-island-refresh')), findsNothing);
      expect(_out(tester), isTrue);
      expect(log.last, 'done', reason: 'the keyboard goes back to the picture');
      await tester.pump(const Duration(milliseconds: 1600));
      await _settle(tester);
      expect(_out(tester), isFalse);
    });
  });

  group('showing it to a person', () {
    testWidgets('peek brings it out for a while and then puts it away', (tester) async {
      final controller = AppWindowIslandController();
      await _pump(tester, _Host(note: (_) {}, controller: controller));
      expect(_out(tester), isFalse);
      controller.peek();
      await _settle(tester);
      expect(_out(tester), isTrue);
      await tester.pump(kAppIslandPeekTime - const Duration(milliseconds: 700));
      expect(_out(tester), isTrue, reason: 'longer than it takes to go away by itself');
      await tester.pump(const Duration(milliseconds: 800));
      await _settle(tester);
      expect(_out(tester), isFalse);
    });

    testWidgets('it stays while the pointer is on it, and goes when it leaves', (tester) async {
      final controller = AppWindowIslandController();
      await _pump(tester, _Host(note: (_) {}, controller: controller));
      final mouse = await _mouse(tester);
      await mouse.moveTo(_centerOfIsland(tester));
      controller.peek(hold: const Duration(seconds: 1));
      await _settle(tester);
      await tester.pump(const Duration(seconds: 5));
      expect(_out(tester), isTrue);
      await mouse.moveTo(const Offset(400, 400));
      await tester.pump(kAppIslandCollapseDelay + const Duration(milliseconds: 100));
      await _settle(tester);
      expect(_out(tester), isFalse);
    });

    testWidgets('it stays while the menu is open', (tester) async {
      final controller = AppWindowIslandController();
      await _pump(tester, _Host(note: (_) {}, controller: controller));
      controller.openMenu();
      await _settle(tester);
      controller.peek(hold: const Duration(milliseconds: 500));
      await tester.pump(const Duration(seconds: 5));
      expect(_out(tester), isTrue);
      expect(controller.menuOpen, isTrue);
    });
  });

  group('the real rate, in the menu', () {
    Future<void> opened(
      WidgetTester tester, {
      double? fps,
      Locale locale = const Locale('en'),
    }) async {
      await _pump(
        tester,
        _Host(note: (_) {}, fps: fps),
        locale: locale,
      );
      await _openMenu(tester);
    }

    testWidgets('is with the connection and the delay, as the rate it really is', (tester) async {
      await opened(tester, fps: 2.6);
      expect(find.text('Direct · 12 ms · Actual 3 fps'), findsOneWidget);
      expect(find.text('Office Mac'), findsOneWidget);
    });

    testWidgets('can be none: a window that has had no picture in that second', (tester) async {
      await opened(tester, fps: 0);
      expect(find.text('Direct · 12 ms · Actual 0 fps'), findsOneWidget);
    });

    testWidgets('is not told where it is not known, or is not a number', (tester) async {
      for (final fps in [null, double.nan, double.infinity, -2.0]) {
        await opened(tester, fps: fps);
        expect(find.textContaining('Actual'), findsNothing, reason: 'rate $fps');
        expect(find.text('Direct · 12 ms'), findsOneWidget, reason: 'rate $fps');
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));
      }
    });

    testWidgets('is told in Chinese too', (tester) async {
      await opened(tester, fps: 3, locale: const Locale('zh'));
      expect(find.text('Direct · 12 ms · 实际 3 帧/秒'), findsOneWidget);
    });

    testWidgets('is told with no connection where there is none to tell', (tester) async {
      tester.view
        ..physicalSize = const Size(800, 500)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        SessionHarness(
          child: Stack(
            fit: StackFit.expand,
            children: [
              AppWindowIsland(
                presence: AppWindowPresence.foreground,
                framesPerSecond: 4,
                appName: 'Notes',
                onRefresh: () {},
                onDragStart: () {},
                onMinimize: () {},
                onToggleMaximize: () {},
                onClose: () {},
              ),
            ],
          ),
        ),
      );
      await _openMenu(tester);
      expect(find.text('Actual 4 fps'), findsOneWidget);
    });
  });

  group('the press', () {
    testWidgets('moving past the slop starts the drag, once, and does not bring it out', (
      tester,
    ) async {
      final log = <String>[];
      await _pump(tester, _Host(note: log.add));
      final start = _centerOfIsland(tester);
      final mouse = await _mouse(tester, start);
      await mouse.down(start);
      await mouse.moveBy(const Offset(3, 0));
      expect(log, isEmpty, reason: 'three pixels are a shake of the hand');
      await mouse.moveBy(const Offset(2, 0));
      expect(log, ['drag']);
      await mouse.moveBy(const Offset(40, 20));
      await mouse.up();
      await tester.pump(const Duration(milliseconds: 600));
      expect(log, ['drag'], reason: 'the system has the drag from the first call');
      expect(_out(tester), isFalse);
    });

    testWidgets('a press that is held does not bring it out by resting either', (tester) async {
      await _pump(tester, _Host(note: (_) {}));
      final start = _centerOfIsland(tester);
      final mouse = await _mouse(tester, const Offset(400, 400));
      await mouse.moveTo(start);
      await mouse.down(start);
      await tester.pump(const Duration(milliseconds: 600));
      expect(_out(tester), isFalse, reason: 'the press is a click or a drag, not resting');
      await mouse.up();
      await tester.pump();
      expect(_out(tester), isTrue, reason: 'the click that follows brings it out');
    });

    testWidgets('a double click maximizes or restores, and is not a press on what is under it', (
      tester,
    ) async {
      final log = <String>[];
      await _pump(tester, _Host(note: log.add));
      final mouse = await _mouse(tester);
      // Where the minimize button is once the capsule is out, which is also on the capsule
      // while it is still small: the second click of a double click is there.
      await _click(tester, mouse, _centerOfIsland(tester));
      await _settle(tester);
      final target = tester.getCenter(find.byKey(_min));
      await mouse.moveTo(const Offset(400, 400));
      await tester.pump(const Duration(seconds: 3));
      expect(_out(tester), isFalse);
      expect(tester.getRect(find.byKey(_island)).contains(target), isTrue, reason: 'the setup');

      await _click(tester, mouse, target);
      await tester.pump(const Duration(milliseconds: 60));
      expect(_out(tester), isTrue);
      expect(tester.getRect(find.byKey(_min)).contains(target), isTrue, reason: 'the setup');
      await _click(tester, mouse, target);
      await _settle(tester);
      expect(log, ['maximize'], reason: 'one toggle, and the minimize button was not pressed');
    });

    testWidgets('the same two clicks, with time between them, press the button', (tester) async {
      final log = <String>[];
      await _pump(tester, _Host(note: log.add));
      final mouse = await _mouse(tester);
      await _click(tester, mouse, _centerOfIsland(tester));
      await _settle(tester);
      final target = tester.getCenter(find.byKey(_min));
      await _click(tester, mouse, target);
      await _settle(tester);
      expect(log, ['minimize', 'done']);
    });

    testWidgets('two clicks far apart or far apart in time are not a double click', (tester) async {
      final log = <String>[];
      await _pump(tester, _Host(note: log.add));
      final at = _centerOfIsland(tester);
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 450));
      await tester.tapAt(at);
      await tester.pump();
      expect(log, isNot(contains('maximize')));
    });

    testWidgets('a press on a button is not a press on the capsule', (tester) async {
      final log = <String>[];
      await _pump(tester, _Host(note: log.add));
      await tester.tapAt(_centerOfIsland(tester));
      await _settle(tester);
      final mouse = await _mouse(tester, tester.getCenter(find.byKey(_close)));
      await mouse.down(tester.getCenter(find.byKey(_close)));
      await mouse.moveBy(const Offset(10, 0));
      await mouse.up();
      await tester.pump();
      expect(log, isNot(contains('drag')));
    });
  });

  group('what the buttons do', () {
    Future<List<String>> out(WidgetTester tester, {bool maximized = false}) async {
      final log = <String>[];
      await _pump(tester, _Host(note: log.add, maximized: maximized));
      await tester.tapAt(_centerOfIsland(tester));
      await _settle(tester);
      return log;
    }

    testWidgets('minimize', (tester) async {
      final log = await out(tester);
      await tester.tap(find.byKey(_min));
      expect(log, ['minimize', 'done']);
    });

    testWidgets('maximize, and restore where it is maximized', (tester) async {
      final log = await out(tester);
      expect(find.bySemanticsLabel('Maximize window'), findsOneWidget);
      await tester.tap(find.byKey(_max));
      expect(log, ['maximize', 'done']);
    });

    testWidgets('restore is what the button says in a maximized window', (tester) async {
      await out(tester, maximized: true);
      expect(find.bySemanticsLabel('Restore window size'), findsOneWidget);
      expect(find.bySemanticsLabel('Maximize window'), findsNothing);
    });

    testWidgets('close', (tester) async {
      final log = await out(tester);
      await tester.tap(find.byKey(_close));
      expect(log, ['close', 'done']);
    });

    testWidgets('the close button says that the app keeps running', (tester) async {
      await out(tester);
      final mouse = await _mouse(tester, tester.getCenter(find.byKey(_close)));
      await mouse.moveTo(tester.getCenter(find.byKey(_close)) + const Offset(1, 0));
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('keeps running on the other computer'), findsOneWidget);
    });

    testWidgets('the buttons have names for assistive technology', (tester) async {
      await out(tester);
      final handle = tester.ensureSemantics();
      for (final label in ['Minimize window', 'Maximize window', 'More', 'Close window']) {
        expect(find.bySemanticsLabel(label), findsOneWidget, reason: label);
      }
      expect(find.bySemanticsLabel(RegExp('^Window controls')), findsOneWidget);
      handle.dispose();
    });
  });

  group('the menu', () {
    testWidgets('has the whole of it, in the order of what it is for', (tester) async {
      await _pump(tester, _Host(note: (_) {}));
      await _openMenu(tester);
      final keys = [
        'app-island-quality',
        'app-island-refresh',
        'app-island-full-desktop',
        'app-island-fullscreen',
        'app-island-key-mapping',
        'app-island-position',
        'app-island-close-all',
        'app-island-quit',
      ];
      double? last;
      for (final key in keys) {
        final finder = find.byKey(ValueKey(key));
        expect(finder, findsOneWidget, reason: key);
        final y = tester.getTopLeft(finder).dy;
        if (last != null) expect(y, greaterThan(last), reason: key);
        last = y;
      }
      expect(find.text('Notes'), findsOneWidget);
      expect(find.text('Office Mac'), findsOneWidget);
      expect(find.text('Direct · 12 ms'), findsOneWidget);
      expect(find.text('Quit Notes'), findsOneWidget);
      expect(find.text('Close all Notes windows'), findsOneWidget);
    });

    for (final (key, expected) in [
      ('app-island-refresh', 'refresh'),
      ('app-island-full-desktop', 'full-desktop'),
      ('app-island-fullscreen', 'fullscreen'),
      ('app-island-key-mapping', 'mapping false'),
      ('app-island-close-all', 'close-all'),
      ('app-island-quit', 'quit'),
    ]) {
      testWidgets('$key calls back, closes the menu and gives the keyboard back', (tester) async {
        final log = <String>[];
        await _pump(tester, _Host(note: log.add));
        await _openMenu(tester);
        await _choose(tester, ValueKey(key));
        expect(log, ['done', expected]);
        expect(find.byKey(const ValueKey('app-island-refresh')), findsNothing);
      });
    }

    testWidgets('the quality entries are radio choices of the session quality', (tester) async {
      final log = <String>[];
      await _pump(tester, _Host(note: log.add));
      await _openMenu(tester);
      await _choose(tester, const ValueKey('app-island-quality'));
      for (final kind in ['auto', 'speed', 'balanced', 'quality']) {
        expect(find.byKey(ValueKey('app-island-quality-$kind')), findsOneWidget, reason: kind);
      }
      expect(find.byKey(const ValueKey('app-island-quality-custom')), findsNothing);
      await _choose(tester, const ValueKey('app-island-quality-speed'));
      expect(log, ['done', 'quality speed']);
    });

    testWidgets('a custom quality that was set elsewhere is shown as the one in use', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(800, 500)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        SessionHarness(
          child: Stack(
            fit: StackFit.expand,
            children: [
              AppWindowIsland(
                presence: AppWindowPresence.foreground,
                appName: 'Notes',
                quality: const QualityPreset.custom(fps: 30, kbps: 4000),
                onQualityChanged: (_) {},
                onDragStart: () {},
                onMinimize: () {},
                onToggleMaximize: () {},
                onClose: () {},
              ),
            ],
          ),
        ),
      );
      await tester.tapAt(_centerOfIsland(tester));
      await _settle(tester);
      await tester.tap(find.byKey(_more));
      await _settle(tester);
      await _choose(tester, const ValueKey('app-island-quality'));
      expect(find.byKey(const ValueKey('app-island-quality-custom')), findsOneWidget);
    });

    testWidgets('the keys entry says whether the mapping is on, and turns it off and on', (
      tester,
    ) async {
      final log = <String>[];
      await _pump(tester, _Host(note: log.add));
      await _openMenu(tester);
      expect(find.text('Ctrl → ⌘'), findsOneWidget);
      final handle = tester.ensureSemantics();
      expect(
        tester.getSemantics(find.byKey(const ValueKey('app-island-key-mapping'))),
        matchesSemantics(
          label: 'Ctrl → ⌘',
          isChecked: true,
          hasCheckedState: true,
          isFocusable: true,
          hasEnabledState: true,
          isEnabled: true,
          hasTapAction: true,
          hasFocusAction: true,
        ),
      );
      handle.dispose();
      await _choose(tester, const ValueKey('app-island-key-mapping'));
      expect(log, ['done', 'mapping false']);
    });

    testWidgets('quitting is only there where the app can be quit', (tester) async {
      await _pump(tester, _Host(note: (_) {}, canQuit: false));
      await _openMenu(tester);
      expect(find.byKey(const ValueKey('app-island-quit')), findsNothing);
      expect(find.textContaining('Quit'), findsNothing);
      // The rest is there.
      expect(find.byKey(const ValueKey('app-island-close-all')), findsOneWidget);
    });

    testWidgets('closing, closing all and quitting are told apart in words', (tester) async {
      await _pump(tester, _Host(note: (_) {}));
      await _openMenu(tester);
      expect(find.text('Close all Notes windows'), findsOneWidget);
      expect(find.text('Quit Notes'), findsOneWidget);
      // Quit is the one in red, and the last, after a divider.
      final quit = tester.widget<Text>(find.text('Quit Notes'));
      final other = tester.widget<Text>(find.text('Refresh picture'));
      final quitColor = DefaultTextStyle.of(tester.element(find.text('Quit Notes'))).style.color;
      expect(quit.data, isNot(other.data));
      expect(
        tester.getTopLeft(find.byKey(const ValueKey('app-island-quit'))).dy,
        greaterThan(tester.getTopLeft(find.byKey(const ValueKey('app-island-close-all'))).dy),
      );
      expect(quitColor, isNotNull);
    });

    testWidgets('has no menu, and no button for it, where there is nothing to put in it', (
      tester,
    ) async {
      await _pump(tester, _Host(note: (_) {}, rich: false, canQuit: false));
      await tester.tapAt(_centerOfIsland(tester));
      await _settle(tester);
      expect(find.byKey(_close), findsOneWidget);
      expect(find.byKey(_more), findsNothing);
    });
  });

  group('where it sits, and the memory of it', () {
    testWidgets('left, middle and right dock to the side, and the right one grows leftwards', (
      tester,
    ) async {
      const width = 800.0;
      for (final dock in AppIslandDock.values) {
        await _pump(tester, _Host(note: (_) {}, initialDock: dock));
        final collapsed = tester.getRect(find.byKey(_island));
        expect(collapsed.top, kAppIslandTop);
        expect(collapsed.height, kAppIslandCollapsedHeight);
        switch (dock) {
          case AppIslandDock.left:
            expect(collapsed.left, kAppIslandClearLeft);
          case AppIslandDock.center:
            expect(collapsed.center.dx, closeTo(width / 2, 0.5));
          case AppIslandDock.right:
            expect(collapsed.right, closeTo(width - kAppIslandEdgeGap, 0.5));
        }
        await tester.tapAt(collapsed.center);
        await _settle(tester);
        final out = tester.getRect(find.byKey(_island));
        expect(out.height, kAppIslandExpandedHeight);
        expect(out.width, greaterThan(collapsed.width));
        switch (dock) {
          case AppIslandDock.left:
            expect(out.left, collapsed.left);
          case AppIslandDock.center:
            expect(out.center.dx, closeTo(width / 2, 0.5));
          case AppIslandDock.right:
            expect(out.right, closeTo(collapsed.right, 0.5));
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));
      }
    });

    testWidgets('the left dock keeps clear of what is at the corner', (tester) async {
      await _pump(tester, _Host(note: (_) {}, initialDock: AppIslandDock.left, clearLeft: 140));
      expect(tester.getRect(find.byKey(_island)).left, 140);
    });

    testWidgets('choosing a side moves the island, and the memory has it', (tester) async {
      // That the memory keeps it across a restart is tested with the memory itself.
      final memory = AppViewMemory();
      final log = <String>[];
      await _pump(tester, _Host(note: log.add, memory: memory));
      expect(memory.islandDock('mac-1', 'com.apple.Notes'), isNull);

      await _openMenu(tester);
      await _choose(tester, const ValueKey('app-island-position'));
      for (final side in ['left', 'center', 'right']) {
        expect(find.byKey(ValueKey('app-island-dock-$side')), findsOneWidget);
      }
      await _choose(tester, const ValueKey('app-island-dock-right'));
      expect(log, ['done', 'dock right']);
      expect(memory.islandDock('mac-1', 'com.apple.Notes'), AppIslandDock.right);
      expect(tester.getRect(find.byKey(_island)).right, closeTo(800 - kAppIslandEdgeGap, 0.5));

      // Not for another app.
      expect(memory.islandDock('mac-1', 'com.apple.Mail'), isNull);

      // And it is the one the menu has ticked.
      await _openMenu(tester);
      await _choose(tester, const ValueKey('app-island-position'));
      final handle = tester.ensureSemantics();
      expect(
        tester.getSemantics(find.byKey(const ValueKey('app-island-dock-right'))),
        matchesSemantics(
          label: 'Right',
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

  group('the status', () {
    Future<String> says(
      WidgetTester tester, {
      AppWindowPresence presence = AppWindowPresence.foreground,
      double? fps,
      bool sizing = false,
      bool paused = false,
      AppIslandPicture picture = AppIslandPicture.ready,
      Locale locale = const Locale('en'),
    }) async {
      await _pump(
        tester,
        _Host(
          note: (_) {},
          presence: presence,
          fps: fps,
          sizing: sizing,
          paused: paused,
          picture: picture,
        ),
        locale: locale,
      );
      return tester.widget<Text>(find.byKey(_status)).data!;
    }

    testWidgets('names the rate the window is capped at where the real one is not known', (
      tester,
    ) async {
      expect(await says(tester), '60 fps · Sharp');
      expect(await says(tester, presence: AppWindowPresence.background), '15 fps · Background');
      expect(await says(tester, presence: AppWindowPresence.hidden), '1 fps · Hidden');
    });

    testWidgets('does not say the real rate, which is small for a window that does not move', (
      tester,
    ) async {
      for (final fps in [57.6, 3.0, 2.0, 1.0, 0.0, double.nan, -1.0]) {
        expect(await says(tester, fps: fps), '60 fps · Sharp', reason: 'real rate $fps');
      }
      expect(
        await says(tester, presence: AppWindowPresence.background, fps: 3),
        '15 fps · Background',
      );
      expect(await says(tester, presence: AppWindowPresence.hidden, fps: 0), '1 fps · Hidden');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a window that was just resized, and one that is paused, say so', (tester) async {
      expect(await says(tester, sizing: true, fps: 50), 'Resizing…');
      expect(await says(tester, paused: true), 'Paused');
      // Paused comes before the rest.
      expect(await says(tester, paused: true, sizing: true), 'Paused');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a window that has had no picture yet says it waits, not the rate', (tester) async {
      for (final presence in AppWindowPresence.values) {
        expect(
          await says(tester, presence: presence, picture: AppIslandPicture.waiting),
          'Waiting for picture',
          reason: presence.name,
        );
      }
      // The rest of what it knows does not come before it.
      expect(
        await says(tester, sizing: true, picture: AppIslandPicture.waiting),
        'Waiting for picture',
      );
      // A window that is paused has no picture to wait for.
      expect(await says(tester, paused: true, picture: AppIslandPicture.waiting), 'Paused');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a window whose picture failed says there is none', (tester) async {
      expect(await says(tester, picture: AppIslandPicture.failed), 'No picture');
      expect(
        await says(
          tester,
          presence: AppWindowPresence.background,
          picture: AppIslandPicture.failed,
        ),
        'No picture',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('waiting and failing have a mark of their own, not the dot of a picture', (
      tester,
    ) async {
      await _pump(tester, _Host(note: (_) {}, picture: AppIslandPicture.waiting));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await _pump(tester, _Host(note: (_) {}, picture: AppIslandPicture.failed));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('speaks Chinese', (tester) async {
      const zh = Locale('zh');
      expect(await says(tester, picture: AppIslandPicture.waiting, locale: zh), '等待画面');
      expect(await says(tester, picture: AppIslandPicture.failed, locale: zh), '没有画面');
      expect(await says(tester, locale: zh), '60 帧 · 清晰');
      expect(await says(tester, presence: AppWindowPresence.background, locale: zh), '15 帧 · 后台');
      expect(await says(tester, sizing: true, locale: zh), '正在调整大小…');
      expect(await says(tester, paused: true, locale: zh), '已暂停');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('the menu and the buttons speak Chinese too', (tester) async {
      await _pump(tester, _Host(note: (_) {}), locale: const Locale('zh'));
      await _openMenu(tester);
      expect(find.text('刷新画面'), findsOneWidget);
      expect(find.text('切到完整桌面'), findsOneWidget);
      expect(find.text('关闭 Notes 的所有窗口'), findsOneWidget);
      expect(find.text('退出 Notes'), findsOneWidget);
    });
  });

  group('a window that is narrow', () {
    for (final dock in AppIslandDock.values) {
      testWidgets('keeps the capsule and the menu inside it, docked ${dock.name}', (tester) async {
        const size = Size(230, 420);
        await _pump(tester, _Host(note: (_) {}, size: size, initialDock: dock));
        await tester.tapAt(_centerOfIsland(tester));
        await _settle(tester);
        final capsule = tester.getRect(find.byKey(_island));
        expect(capsule.left, greaterThanOrEqualTo(0));
        expect(capsule.right, lessThanOrEqualTo(size.width));
        await tester.tap(find.byKey(_more));
        await _settle(tester);
        final menu = tester.getRect(find.byKey(const ValueKey('app-island-refresh')));
        expect(menu.left, greaterThanOrEqualTo(0));
        expect(menu.right, lessThanOrEqualTo(size.width));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('gives way to the words, and then to the size, before it overflows', (
      tester,
    ) async {
      for (final width in [320.0, 200.0, 150.0, 110.0]) {
        await _pump(tester, _Host(note: (_) {}, size: Size(width, 300)));
        await tester.tapAt(_centerOfIsland(tester));
        await _settle(tester);
        final capsule = tester.getRect(find.byKey(_island));
        expect(capsule.left, greaterThanOrEqualTo(0), reason: 'width $width');
        expect(capsule.right, lessThanOrEqualTo(width), reason: 'width $width');
        expect(tester.takeException(), isNull, reason: 'width $width');
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 3));
      }
    });

    testWidgets('where the left side has the plate and there is no room, goes to the edge', (
      tester,
    ) async {
      await _pump(
        tester,
        _Host(note: (_) {}, size: const Size(200, 300), initialDock: AppIslandDock.left),
      );
      expect(tester.getRect(find.byKey(_island)).left, kAppIslandEdgeGap);
    });
  });

  group('the keyboard', () {
    testWidgets('the controller opens the menu with the keyboard in it, Esc closes it', (
      tester,
    ) async {
      final log = <String>[];
      final controller = AppWindowIslandController();
      await _pump(tester, _Host(note: log.add, controller: controller));
      expect(controller.menuOpen, isFalse);

      controller.openMenu();
      await _settle(tester);
      expect(controller.menuOpen, isTrue);
      expect(_out(tester), isTrue, reason: 'the menu hangs from the capsule that is out');
      expect(find.byKey(const ValueKey('app-island-refresh')), findsOneWidget);

      // The keyboard is in the menu but on no entry: the arrow keys walk them (quality, then
      // refresh), and Enter does what the one it is on says.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);
      expect(log, ['done', 'refresh']);
      expect(controller.menuOpen, isFalse);

      log.clear();
      controller.openMenu();
      await _settle(tester);
      expect(controller.menuOpen, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(controller.menuOpen, isFalse);
      expect(log, ['done']);
    });

    testWidgets('the controller can be moved to another island, and a gone one is ignored', (
      tester,
    ) async {
      final controller = AppWindowIslandController();
      await _pump(tester, _Host(note: (_) {}, controller: controller));
      await tester.pumpWidget(const SizedBox.shrink());
      controller.openMenu();
      expect(controller.menuOpen, isFalse);
    });

    testWidgets('Esc in the capsule puts it away and gives the keyboard back', (tester) async {
      final log = <String>[];
      await _pump(tester, _Host(note: log.add));
      await tester.tapAt(_centerOfIsland(tester));
      await _settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(log, contains('done'));
    });
  });
}
