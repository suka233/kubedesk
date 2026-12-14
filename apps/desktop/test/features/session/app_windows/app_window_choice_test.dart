import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/session/app_windows/app_window_choice.dart';

import '../_harness.dart';
import '_choice_fixtures.dart';

const _open = ValueKey('window-picker-open');
const _cancel = ValueKey('window-picker-cancel');
const _remember = ValueKey('window-picker-remember');
const _new = ValueKey('window-picker-new');

ValueKey<String> _row(int id) => ValueKey('window-picker-row-$id');

/// A screen with a button that brings the picker up, and what the picker returned.
class _Opened {
  RemoteAppOpenChoice? choice;
  bool done = false;
}

Future<_Opened> _show(
  WidgetTester tester, {
  required List<RemoteAppWindowChoice> windows,
  bool canOpenNewWindow = true,
  Locale locale = const Locale('en'),
  Brightness brightness = Brightness.light,
  Size size = const Size(900, 800),
}) async {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final opened = _Opened();
  await tester.pumpWidget(
    SessionHarness(
      locale: locale,
      brightness: brightness,
      child: Builder(
        builder: (context) => Center(
          child: TextButton(
            key: const ValueKey('show'),
            onPressed: () async {
              opened.choice = await showRemoteAppWindowPicker(
                context,
                appName: 'Notes',
                windows: windows,
                canOpenNewWindow: canOpenNewWindow,
              );
              opened.done = true;
            },
            child: const Text('show'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const ValueKey('show')));
  await tester.pumpAndSettle();
  return opened;
}

bool _checked(WidgetTester tester, Key row) {
  final box = tester.widget<Checkbox>(
    find.descendant(of: find.byKey(row), matching: find.byType(Checkbox)),
  );
  return box.value ?? false;
}

void main() {
  group('what is chosen to begin with', () {
    testWidgets('the window in front, with the new window there but not chosen', (tester) async {
      final opened = await _show(tester, windows: plainWindows(['A', 'B', 'C'], front: 1));
      expect(find.byKey(_new), findsOneWidget);
      expect(_checked(tester, _new), isFalse);
      expect(_checked(tester, _row(10)), isFalse);
      expect(_checked(tester, _row(11)), isTrue);
      expect(_checked(tester, _row(12)), isFalse);
      await tester.tap(find.byKey(_open));
      await tester.pumpAndSettle();
      expect(opened.choice!.newWindow, isFalse);
      expect(opened.choice!.windowIds, [11]);
      expect(opened.choice!.remember, isFalse);
    });

    testWidgets('the new window is the first row, above the windows', (tester) async {
      await _show(tester, windows: plainWindows(['A', 'B']));
      expect(
        tester.getRect(find.byKey(_new)).bottom,
        lessThanOrEqualTo(tester.getRect(find.byKey(_row(10))).top),
      );
    });

    testWidgets('the new window alone, where the app has no window', (tester) async {
      final opened = await _show(tester, windows: const []);
      expect(_checked(tester, _new), isTrue);
      await tester.tap(find.byKey(_open));
      await tester.pumpAndSettle();
      expect(opened.choice!.newWindow, isTrue);
      expect(opened.choice!.windowIds, isEmpty);
    });

    testWidgets('the window in front, where it cannot', (tester) async {
      final opened = await _show(
        tester,
        windows: plainWindows(['A', 'B', 'C'], front: 1),
        canOpenNewWindow: false,
      );
      expect(find.byKey(_new), findsNothing);
      expect(_checked(tester, _row(10)), isFalse);
      expect(_checked(tester, _row(11)), isTrue);
      expect(_checked(tester, _row(12)), isFalse);
      await tester.tap(find.byKey(_open));
      await tester.pumpAndSettle();
      expect(opened.choice!.newWindow, isFalse);
      expect(opened.choice!.windowIds, [11]);
    });

    testWidgets('the first window where none says it is in front', (tester) async {
      final opened = await _show(
        tester,
        windows: const [
          RemoteAppWindowChoice(windowId: 5, title: 'A'),
          RemoteAppWindowChoice(windowId: 6, title: 'B'),
        ],
        canOpenNewWindow: false,
      );
      expect(_checked(tester, _row(5)), isTrue);
      await tester.tap(find.byKey(_open));
      await tester.pumpAndSettle();
      expect(opened.choice!.windowIds, [5]);
    });
  });

  group('choosing', () {
    testWidgets('windows are added to each other', (tester) async {
      final opened = await _show(tester, windows: plainWindows(['A', 'B', 'C']));
      await tester.tap(find.byKey(_row(12)));
      await tester.pump();
      expect(_checked(tester, _new), isFalse);
      expect(_checked(tester, _row(10)), isTrue, reason: 'the one in front stays chosen');
      expect(_checked(tester, _row(12)), isTrue);
      await tester.tap(find.byKey(_open));
      await tester.pumpAndSettle();
      expect(opened.choice!.newWindow, isFalse);
      expect(opened.choice!.windowIds, [10, 12], reason: 'in the order of the list');
    });

    testWidgets('the new window takes the choice off the windows', (tester) async {
      final opened = await _show(tester, windows: plainWindows(['A', 'B']));
      await tester.tap(find.byKey(_row(11)));
      await tester.pump();
      await tester.tap(find.byKey(_row(10)));
      await tester.pump();
      await tester.tap(find.byKey(_new));
      await tester.pump();
      expect(_checked(tester, _new), isTrue);
      expect(_checked(tester, _row(10)), isFalse);
      expect(_checked(tester, _row(11)), isFalse);
      await tester.tap(find.byKey(_open));
      await tester.pumpAndSettle();
      expect(opened.choice!.newWindow, isTrue);
      expect(opened.choice!.windowIds, isEmpty);
    });

    testWidgets('a chosen window is taken off by pressing it again; with nothing chosen it '
        'cannot be opened', (tester) async {
      final opened = await _show(tester, windows: plainWindows(['A']), canOpenNewWindow: false);
      expect(tester.widget<FilledButton>(find.byKey(_open)).onPressed, isNotNull);
      await tester.tap(find.byKey(_row(10)));
      await tester.pump();
      expect(_checked(tester, _row(10)), isFalse);
      expect(tester.widget<FilledButton>(find.byKey(_open)).onPressed, isNull);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(opened.done, isFalse, reason: 'Enter with nothing chosen does nothing');
    });

    testWidgets('"Remember my choice" is passed on, for a new window and for windows', (
      tester,
    ) async {
      var opened = await _show(tester, windows: plainWindows(['A']));
      await tester.tap(find.byKey(_new));
      await tester.tap(find.byKey(_remember));
      await tester.pump();
      await tester.tap(find.byKey(_open));
      await tester.pumpAndSettle();
      expect(opened.choice!.newWindow, isTrue);
      expect(opened.choice!.remember, isTrue);

      opened = await _show(tester, windows: plainWindows(['A']));
      await tester.tap(find.byKey(_remember));
      await tester.pump();
      await tester.tap(find.byKey(_open));
      await tester.pumpAndSettle();
      expect(opened.choice!.windowIds, [10]);
      expect(opened.choice!.remember, isTrue);
    });

    testWidgets('Cancel, and the barrier, return nothing', (tester) async {
      var opened = await _show(tester, windows: plainWindows(['A']));
      await tester.tap(find.byKey(_cancel));
      await tester.pumpAndSettle();
      expect(opened.done, isTrue);
      expect(opened.choice, isNull);

      opened = await _show(tester, windows: plainWindows(['A']));
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(opened.done, isTrue);
      expect(opened.choice, isNull);
    });
  });

  group('the keyboard', () {
    testWidgets('Down and Space choose windows, Enter opens', (tester) async {
      final opened = await _show(tester, windows: plainWindows(['A', 'B', 'C']));
      // The cursor is on the window in front, which is chosen; two Downs and Space add the
      // last window to it.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(_checked(tester, _new), isFalse);
      expect(_checked(tester, _row(10)), isTrue);
      expect(_checked(tester, _row(12)), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(opened.choice!.windowIds, [10, 12]);
    });

    testWidgets('Up from the new window goes round to the last window', (tester) async {
      final opened = await _show(tester, windows: plainWindows(['A', 'B', 'C']));
      // Up once reaches the new window, and again the last window.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(opened.choice!.windowIds, [10, 12]);
    });

    testWidgets('Space on the new window chooses it and takes the windows off', (tester) async {
      final opened = await _show(tester, windows: plainWindows(['A', 'B', 'C']));
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(_checked(tester, _new), isTrue);
      expect(_checked(tester, _row(10)), isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(opened.choice!.newWindow, isTrue);
    });

    testWidgets('the cursor begins on the window in front, with or without a new window', (
      tester,
    ) async {
      for (final withNew in [true, false]) {
        final opened = await _show(
          tester,
          windows: plainWindows(['A', 'B', 'C'], front: 1),
          canOpenNewWindow: withNew,
        );
        // Space on the window the cursor is on unchooses the one in front; Down then Space
        // chooses the one after it.
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(opened.choice!.windowIds, [12], reason: 'with a new window: $withNew');
      }
    });

    testWidgets('Esc cancels', (tester) async {
      final opened = await _show(tester, windows: plainWindows(['A', 'B']));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(opened.done, isTrue);
      expect(opened.choice, isNull);
    });

    testWidgets('after a click the arrow keys go on from the row that was pressed', (
      tester,
    ) async {
      final opened = await _show(tester, windows: plainWindows(['A', 'B', 'C']));
      await tester.tap(find.byKey(_row(11)));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(opened.choice!.windowIds, [10, 11, 12]);
    });
  });

  group('what is shown', () {
    testWidgets('titles, "In front" on the window in front, and "Untitled window"', (tester) async {
      await _show(tester, windows: plainWindows(['Meeting notes', '', '   '], front: 0));
      expect(find.text('Meeting notes'), findsOneWidget);
      expect(find.text('Untitled window'), findsNWidgets(2));
      expect(find.byKey(const ValueKey('window-frontmost')), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(_row(10)), matching: find.text('In front')),
        findsOneWidget,
      );
      expect(find.text('Open a new window'), findsOneWidget);
      expect(
        find.text('Created on the other computer. The windows it already has stay where they are.'),
        findsOneWidget,
      );
      expect(find.text('Remember my choice'), findsOneWidget);
    });

    testWidgets('in Chinese', (tester) async {
      await _show(tester, windows: plainWindows(['笔记', '']), locale: const Locale('zh'));
      expect(find.text('选择要打开的窗口'), findsOneWidget);
      expect(find.text('新开一个窗口'), findsOneWidget);
      expect(find.text('在对方电脑上新建，不动对方已有的窗口。'), findsOneWidget);
      expect(find.text('未命名窗口'), findsOneWidget);
      expect(find.text('最前面'), findsOneWidget);
      expect(find.text('记住我的选择'), findsOneWidget);
      expect(find.text('打开'), findsOneWidget);
      expect(find.text('取消'), findsOneWidget);
    });

    testWidgets('a thumbnail where there is one, the app icon where there is not', (
      tester,
    ) async {
      final png = (await tester.runAsync(() => fakeThumbnail(Colors.teal)))!;
      await _show(
        tester,
        windows: [
          RemoteAppWindowChoice(windowId: 1, title: 'With', thumbnail: png),
          const RemoteAppWindowChoice(windowId: 2, title: 'Without'),
          RemoteAppWindowChoice(
            windowId: 3,
            title: 'Broken',
            thumbnail: Uint8List.fromList([1, 2]),
          ),
        ],
        canOpenNewWindow: false,
      );
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump();
      Finder thumb(int id) => find.descendant(
        of: find.byKey(_row(id)),
        matching: find.byKey(const ValueKey('window-thumb')),
      );
      expect(find.descendant(of: thumb(1), matching: find.byType(Image)), findsOneWidget);
      expect(
        find.descendant(of: thumb(1), matching: find.byKey(const ValueKey('app-icon-fallback'))),
        findsNothing,
      );
      expect(
        find.descendant(of: thumb(2), matching: find.byKey(const ValueKey('app-icon-fallback'))),
        findsOneWidget,
      );
      expect(
        find.descendant(of: thumb(3), matching: find.byKey(const ValueKey('app-icon-fallback'))),
        findsOneWidget,
        reason: 'a picture that cannot be drawn is the icon',
      );
    });

    testWidgets('no windows and no new window: nothing to open', (tester) async {
      final opened = await _show(tester, windows: const [], canOpenNewWindow: false);
      expect(find.byKey(const ValueKey('window-picker-empty')), findsOneWidget);
      expect(tester.widget<FilledButton>(find.byKey(_open)).onPressed, isNull);
      await tester.tap(find.byKey(_cancel));
      await tester.pumpAndSettle();
      expect(opened.choice, isNull);
    });

    testWidgets('no windows but a new one can be made: just that', (tester) async {
      final opened = await _show(tester, windows: const []);
      expect(find.byKey(_new), findsOneWidget);
      expect(find.text('Windows on the other computer (any number)'), findsNothing);
      await tester.tap(find.byKey(_open));
      await tester.pumpAndSettle();
      expect(opened.choice!.newWindow, isTrue);
    });

    testWidgets('the same heading is over the windows, with a new window and without', (
      tester,
    ) async {
      await _show(tester, windows: plainWindows(['A']));
      expect(find.text('Windows on the other computer (any number)'), findsOneWidget);
      Navigator.of(tester.element(find.byType(Dialog))).pop();
      await tester.pumpAndSettle();
      await _show(tester, windows: plainWindows(['A']), canOpenNewWindow: false);
      expect(find.text('Windows on the other computer (any number)'), findsOneWidget);
    });
  });

  group('many windows, small windows', () {
    testWidgets('the list scrolls and the keyboard brings the last window into view', (
      tester,
    ) async {
      final windows = plainWindows([for (var i = 0; i < 40; i++) 'Window $i']);
      final opened = await _show(tester, windows: windows, size: const Size(700, 600));
      final list = find.byKey(const ValueKey('window-picker-list'));
      expect(tester.getSize(list).height, lessThan(300));
      expect(
        tester.getRect(find.byKey(_row(49))).top,
        greaterThan(tester.getRect(list).bottom),
        reason: 'the last window is below what the list shows',
      );
      // The cursor is on the window in front, under the new window: Up twice goes round.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        tester.getRect(find.byKey(_row(49))).bottom,
        lessThanOrEqualTo(tester.getRect(list).bottom + 0.5),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(opened.choice!.windowIds, [10, 49]);
    });

    for (final locale in [const Locale('en'), const Locale('zh')]) {
      testWidgets('a narrow, short window does not overflow, ${locale.languageCode}', (
        tester,
      ) async {
        await _show(
          tester,
          windows: plainWindows([
            'A title that is much longer than the room that a narrow window leaves for it',
            '',
            'Short',
          ]),
          locale: locale,
          size: const Size(300, 420),
        );
        expect(tester.takeException(), isNull);
        expect(find.byKey(_open), findsOneWidget);
        // Everything is inside the window sideways.
        final dialog = tester.getRect(find.byType(Dialog));
        expect(dialog.left, greaterThanOrEqualTo(0));
        expect(dialog.right, lessThanOrEqualTo(300));
      });
    }

    testWidgets('dark, with every kind of row, does not overflow', (tester) async {
      final png = (await tester.runAsync(() => fakeThumbnail(Colors.indigo)))!;
      await _show(
        tester,
        windows: [
          RemoteAppWindowChoice(windowId: 1, title: 'Front', frontmost: true, thumbnail: png),
          const RemoteAppWindowChoice(windowId: 2, title: ''),
        ],
        brightness: Brightness.dark,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
