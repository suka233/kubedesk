// The entries of the island's menu that open more windows of the app: "Open a new window" and
// "Other windows (N)".
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart' show QualityPreset;
import 'package:kubedesk_desktop/features/session/app_windows/app_window_choice.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_island.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_presence.dart';

import '../_harness.dart';

const _island = ValueKey('app-window-island');
const _more = ValueKey('app-island-more');
const _newWindow = ValueKey('app-island-new-window');
const _others = ValueKey('app-island-other-windows');

/// A window with the island over a picture; [note] is told what the island asked for.
class _Host extends StatelessWidget {
  const _Host({
    required this.note,
    this.otherWindows = const [],
    this.canOpenNewWindow = false,
    this.onOpenWindow = true,
    this.onOpenNewWindow = true,
    this.rich = true,
  });

  final void Function(String what) note;
  final List<RemoteAppWindowChoice> otherWindows;
  final bool canOpenNewWindow;

  /// The callbacks are given at all.
  final bool onOpenWindow;
  final bool onOpenNewWindow;

  /// The rest of the menu is there too.
  final bool rich;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topLeft,
    child: SizedBox(
      width: 800,
      height: 500,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(color: Color(0xFF2A2D33)),
          AppWindowIsland(
            presence: AppWindowPresence.foreground,
            appName: 'Notes',
            deviceName: 'Office Mac',
            quality: rich ? QualityPreset.auto : null,
            otherWindows: otherWindows,
            canOpenNewWindow: canOpenNewWindow,
            onOpenWindow: onOpenWindow ? (id) => note('window $id') : null,
            onOpenNewWindow: onOpenNewWindow ? () => note('new-window') : null,
            onQualityChanged: rich ? (_) {} : null,
            onRefresh: rich ? () => note('refresh') : null,
            onDragStart: () => note('drag'),
            onMinimize: () => note('minimize'),
            onToggleMaximize: () => note('maximize'),
            onClose: () => note('close'),
            onActionDone: () => note('done'),
          ),
        ],
      ),
    ),
  );
}

Future<void> _pump(
  WidgetTester tester,
  _Host host, {
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.light,
}) async {
  tester.view
    ..physicalSize = const Size(800, 500)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(SessionHarness(locale: locale, brightness: brightness, child: host));
  await tester.pump();
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tapAt(tester.getCenter(find.byKey(_island)));
  await _settle(tester);
  await tester.tap(find.byKey(_more));
  await _settle(tester);
  expect(find.byKey(const ValueKey('app-island-menu-app')), findsOneWidget);
}

Future<void> _choose(WidgetTester tester, Key key) async {
  await tester.tap(find.byKey(key));
  await _settle(tester);
}

ValueKey<String> _entry(int id) => ValueKey('app-island-other-window-$id');

const _windows = [
  RemoteAppWindowChoice(windowId: 21, title: 'Meeting notes', frontmost: true),
  RemoteAppWindowChoice(windowId: 22, title: ''),
  RemoteAppWindowChoice(windowId: 23, title: 'Shopping list'),
];

void main() {
  group('Other windows', () {
    testWidgets('the entry says how many; its list is the titles, and one opens a window', (
      tester,
    ) async {
      final log = <String>[];
      await _pump(tester, _Host(note: log.add, otherWindows: _windows));
      await _openMenu(tester);
      expect(find.text('Other windows (3)'), findsOneWidget);
      expect(find.byKey(_entry(21)), findsNothing, reason: 'the list is in the submenu');

      await _choose(tester, _others);
      expect(find.text('Meeting notes'), findsOneWidget);
      expect(find.text('Untitled window'), findsOneWidget);
      expect(find.text('Shopping list'), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(_entry(21)), matching: find.text('In front')),
        findsOneWidget,
        reason: 'the window in front is told',
      );
      expect(
        find.descendant(of: find.byKey(_entry(23)), matching: find.text('In front')),
        findsNothing,
      );

      await _choose(tester, _entry(23));
      expect(log, ['done', 'window 23']);
      expect(
        find.byKey(const ValueKey('app-island-menu-app')),
        findsNothing,
        reason: 'the menu closes',
      );
    });

    testWidgets('an untitled window can be opened too', (tester) async {
      final log = <String>[];
      await _pump(tester, _Host(note: log.add, otherWindows: _windows));
      await _openMenu(tester);
      await _choose(tester, _others);
      await _choose(tester, _entry(22));
      expect(log, ['done', 'window 22']);
    });

    testWidgets('with none left there is no entry, and no menu if nothing else is in it', (
      tester,
    ) async {
      await _pump(tester, _Host(note: (_) {}, rich: false));
      await tester.tapAt(tester.getCenter(find.byKey(_island)));
      await _settle(tester);
      expect(find.byKey(_more), findsNothing, reason: 'nothing for the menu to hold');
      expect(find.byKey(const ValueKey('app-island-close')), findsOneWidget);

      await _pump(tester, _Host(note: (_) {}));
      await _openMenu(tester);
      expect(find.byKey(_others), findsNothing);
      expect(find.textContaining('Other windows'), findsNothing);
    });

    testWidgets('they are the only thing in the menu, and that is enough to have one', (
      tester,
    ) async {
      await _pump(tester, _Host(note: (_) {}, otherWindows: _windows, rich: false));
      await tester.tapAt(tester.getCenter(find.byKey(_island)));
      await _settle(tester);
      expect(find.byKey(_more), findsOneWidget);
    });

    testWidgets('without the way to open one, the entry is not there', (tester) async {
      await _pump(tester, _Host(note: (_) {}, otherWindows: _windows, onOpenWindow: false));
      await _openMenu(tester);
      expect(find.byKey(_others), findsNothing);
    });

    testWidgets('in Chinese', (tester) async {
      await _pump(
        tester,
        _Host(note: (_) {}, otherWindows: _windows, canOpenNewWindow: true),
        locale: const Locale('zh'),
      );
      await _openMenu(tester);
      expect(find.text('其他窗口（3）'), findsOneWidget);
      expect(find.text('新开一个窗口'), findsOneWidget);
      await _choose(tester, _others);
      expect(find.text('未命名窗口'), findsOneWidget);
      expect(find.text('最前面'), findsOneWidget);
    });

    testWidgets('many windows scroll in the submenu, with long titles cut short', (
      tester,
    ) async {
      final log = <String>[];
      await _pump(
        tester,
        _Host(
          note: log.add,
          otherWindows: [
            for (var i = 0; i < 40; i++)
              RemoteAppWindowChoice(
                windowId: 100 + i,
                title: i == 1
                    ? 'A title that is a lot longer than the room the menu has for it'
                    : 'Window $i',
              ),
          ],
        ),
        brightness: Brightness.dark,
      );
      await _openMenu(tester);
      await _choose(tester, _others);
      expect(tester.takeException(), isNull);
      final first = tester.getRect(find.byKey(_entry(100)));
      expect(first.width, lessThanOrEqualTo(kAppIslandMenuWidth));
      // 40 entries are 1360 high; the list is held to a height of its own.
      expect(find.byKey(_entry(139)).hitTestable(), findsNothing);
      await tester.dragFrom(first.center, const Offset(0, -4000));
      await tester.pump();
      expect(find.byKey(_entry(139)).hitTestable(), findsOneWidget);
      await _choose(tester, _entry(139));
      expect(log, ['done', 'window 139']);
    });
  });

  group('Open a new window', () {
    testWidgets('is the first entry of the menu, and asks for the window', (tester) async {
      final log = <String>[];
      await _pump(
        tester,
        _Host(note: log.add, otherWindows: _windows, canOpenNewWindow: true),
      );
      await _openMenu(tester);
      expect(find.text('Open a new window'), findsOneWidget);
      final newAt = tester.getTopLeft(find.byKey(_newWindow)).dy;
      expect(newAt, lessThan(tester.getTopLeft(find.byKey(_others)).dy));
      expect(
        newAt,
        lessThan(tester.getTopLeft(find.byKey(const ValueKey('app-island-quality'))).dy),
        reason: 'before the picture quality and the rest',
      );
      await _choose(tester, _newWindow);
      expect(log, ['done', 'new-window']);
    });

    testWidgets('is there without other windows', (tester) async {
      await _pump(tester, _Host(note: (_) {}, canOpenNewWindow: true));
      await _openMenu(tester);
      expect(find.byKey(_newWindow), findsOneWidget);
      expect(find.byKey(_others), findsNothing);
    });

    testWidgets('is not there where the app cannot open one', (tester) async {
      await _pump(tester, _Host(note: (_) {}, otherWindows: _windows));
      await _openMenu(tester);
      expect(find.byKey(_newWindow), findsNothing);
      expect(find.byKey(_others), findsOneWidget);
    });

    testWidgets('is not there without the callback', (tester) async {
      await _pump(
        tester,
        _Host(note: (_) {}, canOpenNewWindow: true, onOpenNewWindow: false),
      );
      await _openMenu(tester);
      expect(find.byKey(_newWindow), findsNothing);
    });

    testWidgets('can be reached and chosen with the keyboard', (tester) async {
      final log = <String>[];
      await _pump(tester, _Host(note: log.add, canOpenNewWindow: true));
      await _openMenu(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);
      expect(log, contains('new-window'));
    });
  });
}
