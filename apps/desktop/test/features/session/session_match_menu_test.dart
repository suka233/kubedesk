// The display menu while the screen of the match is made, resized or put back,
// and the click that closes a menu: what the row says at each step, that a
// press closes the menu so that the same place is not pressed twice, which rows
// wait and why, and that the click outside a menu does not reach the other
// computer.
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/session/session_match_window.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/shell/match_window_memory.dart';

import '_harness.dart';
import '_held_pictures.dart';

const _old = Color(0xFFD32F2F);
const _next = Color(0xFF1976D2);
const _switch = ValueKey('match-window-switch');
const _card = ValueKey('match-transition-card');

const _busyWhy = 'Window matching is switching. Try again once it is done.';

Future<HeldPictureMac> _pump(
  WidgetTester tester, {
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  final s = HeldPictureMac();
  addTearDown(s.close);
  tester.view.display.size = const Size(1920, 1080);
  s.show(solidPicture(_old, 1920, 1080));
  await pumpSession(
    tester,
    SessionPage(session: s),
    controls: FakeWindowControls(),
    brightness: brightness,
    locale: locale,
  );
  SessionViewState.of(s).toolbarPinned = true;
  await tester.pump();
  await tester.pump();
  return s;
}

SessionMatchWindow _match(HeldPictureMac s) => SessionMatchWindow.of(s)!;

/// Opens the display menu. A card turning a ring never settles, so it waits
/// for the menu to come, and not for the page.
Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(SessionToolbar),
      matching: find.byIcon(Icons.desktop_windows_outlined),
    ),
  );
  await tester.pump(const Duration(milliseconds: 400));
}

String _subtitle(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('match-window-subtitle'))).data!;

bool _enabled(WidgetTester tester, Finder finder) => switch (tester.widget(finder)) {
  final MenuItemButton item => item.onPressed != null,
  final SubmenuButton menu => menu.menuChildren.isNotEmpty,
  final other => throw StateError('not a menu entry: $other'),
};

/// A mouse over the page, for the clicks of one test.
Future<TestGesture> _mouse(WidgetTester tester) async {
  final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await gesture.addPointer(location: const Offset(2, 2));
  addTearDown(gesture.removePointer);
  return gesture;
}

Future<void> _click(WidgetTester tester, TestGesture mouse, Offset at) async {
  await mouse.moveTo(at);
  await mouse.down(at);
  await mouse.up();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  tearDown(() => MatchWindowMemory.instance = null);

  group('the switch', () {
    testWidgets('a press closes the menu, and the card over the picture takes over', (
      tester,
    ) async {
      final s = await _pump(tester);
      s.startAnswer = Completer<void>();
      await _openMenu(tester);
      expect(
        _subtitle(tester),
        'The other screen follows this window\'s size, so there are no black bars',
      );
      await tester.tap(find.byKey(_switch));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      // The same place is not the switch any more, so a second press of the
      // same hand lands on the picture, which is not sent anything.
      expect(find.byKey(_switch), findsNothing);
      expect(_match(s).phase, MatchWindowPhase.opening);
      expect(find.byKey(_card), findsOneWidget);
      expect(s.buttons, isEmpty);
      s.startAnswer!.complete();
      await tester.pump(const Duration(seconds: 50));
    });

    testWidgets('while it is being turned on the row says that another press cancels, and does', (
      tester,
    ) async {
      final s = await _pump(tester);
      s.startAnswer = Completer<void>();
      unawaited(_match(s).setOn(true));
      await tester.pump();
      await _openMenu(tester);
      expect(_subtitle(tester), 'Turning on… (click again to cancel)');
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
      expect(_enabled(tester, find.byKey(_switch)), isTrue);

      await tester.tap(find.byKey(_switch));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(_switch), findsNothing);
      expect(_match(s).phase, MatchWindowPhase.canceling);
      expect(s.ended, 1);
      expect(find.text('Canceling…'), findsOneWidget);

      // Opened again, it says so, and cannot be pressed: it is on its way.
      await _openMenu(tester);
      expect(_subtitle(tester), 'Canceling…');
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
      expect(_enabled(tester, find.byKey(_switch)), isFalse);
      s.startAnswer!.complete();
      await tester.pump(const Duration(seconds: 50));
    });

    testWidgets('while it is put back the row says so, and cannot be pressed again', (
      tester,
    ) async {
      final s = await _pump(tester);
      await _match(s).setOn(true);
      s.show(solidPicture(_old, 1000, 600));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(_match(s).phase, MatchWindowPhase.matched);
      await _match(s).setOn(false);
      await tester.pump();
      await _openMenu(tester);
      expect(_match(s).phase, MatchWindowPhase.closing);
      expect(_subtitle(tester), 'Restoring…');
      expect(_enabled(tester, find.byKey(_switch)), isFalse);
      s.show(solidPicture(_next, 1920, 1080));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(_match(s).phase, MatchWindowPhase.closed);
      expect(_subtitle(tester), isNot('Restoring…'));
      expect(_enabled(tester, find.byKey(_switch)), isTrue);
    });

    testWidgets('while the screen is adjusted it says to what, and can still be turned off', (
      tester,
    ) async {
      final s = await _pump(tester);
      await _match(s).setOn(true);
      s.show(solidPicture(_old, 1000, 600));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      s.resizeAnswer = Completer<void>();
      tester.view.physicalSize = const Size(1200, 600);
      await tester.pump();
      await tester.pump(kMatchWindowDebounce);
      expect(_match(s).phase, MatchWindowPhase.adjusting);
      await _openMenu(tester);
      expect(_subtitle(tester), 'Adjusting to 1200×600…');
      expect(_enabled(tester, find.byKey(_switch)), isTrue);
      s.resizeAnswer!.complete();
      s.show(solidPicture(_next, 1200, 600));
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('reads in Chinese', (tester) async {
      final s = await _pump(tester, locale: const Locale('zh'), brightness: Brightness.dark);
      s.startAnswer = Completer<void>();
      unawaited(_match(s).setOn(true));
      await tester.pump();
      await _openMenu(tester);
      expect(_subtitle(tester), '正在开启…（再点一次取消）');
      expect(find.text(_busyWhy), findsNothing);
      expect(find.byTooltip('画面匹配窗口正在切换，等它完成后再操作。'), findsWidgets);
      expect(tester.takeException(), isNull);
      s.startAnswer!.complete();
      await tester.pump(const Duration(seconds: 50));
    });
  });

  group('the rows that would meet a layout that is about to change', () {
    testWidgets('wait, with the reason, until it is done', (tester) async {
      final s = await _pump(tester);
      s.startAnswer = Completer<void>();
      unawaited(_match(s).setOn(true));
      await tester.pump();
      await _openMenu(tester);
      for (final key in ['display-item-1', 'display-item-2', 'display-menu-tiled']) {
        expect(_enabled(tester, find.byKey(ValueKey(key))), isFalse, reason: key);
      }
      // Choosing a display, tiling and opening one in a tab are what the
      // matching discards meanwhile; a virtual display waits with them.
      final adding = find.byKey(const ValueKey('display-add-virtual'));
      expect(adding, findsOneWidget);
      expect(tester.widget<MenuItemButton>(adding).onPressed, isNull);
      for (final key in [
        'display-item-1',
        'display-item-2',
        'display-menu-tiled',
        'display-add-virtual',
      ]) {
        expect(
          find.ancestor(of: find.byKey(ValueKey(key)), matching: find.byTooltip(_busyWhy)),
          findsOneWidget,
          reason: key,
        );
      }

      // It is done: the rows are what they were.
      s.startAnswer!.complete();
      s.show(solidPicture(_next, 1000, 600));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(_match(s).phase, MatchWindowPhase.matched);
      expect(find.byTooltip(_busyWhy), findsNothing);
      for (final key in ['display-item-1', 'display-item-2', 'display-menu-tiled']) {
        expect(_enabled(tester, find.byKey(ValueKey(key))), isTrue, reason: key);
      }
      expect(
        tester
            .widget<SubmenuButton>(find.byKey(const ValueKey('display-add-virtual')))
            .menuChildren,
        isNotEmpty,
      );
    });

    testWidgets('a press on one does nothing, and the choice is not made', (tester) async {
      final s = await _pump(tester);
      s.startAnswer = Completer<void>();
      unawaited(_match(s).setOn(true));
      await tester.pump();
      final during = s.activeDisplayId;
      await _openMenu(tester);
      await tester.tap(find.byKey(const ValueKey('display-item-2')), warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 400));
      expect(s.activeDisplayId, during);
      s.startAnswer!.complete();
      await tester.pump(const Duration(seconds: 50));
    });

    testWidgets('the HiDPI choice stays open, says it is applied afterwards, and is kept', (
      tester,
    ) async {
      final s = await _pump(tester);
      s.startAnswer = Completer<void>();
      unawaited(_match(s).setOn(true));
      await tester.pump();
      await _openMenu(tester);
      await tester.tap(find.byKey(const ValueKey('match-window-hidpi')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Applied once the picture of the new size has arrived'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('match-window-hidpi-on')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(_match(s).hiDpi, MatchHiDpi.on);
      // Not asked for in the middle of it: it is applied with the first picture.
      expect(s.resized, isEmpty);
      s.startAnswer!.complete();
      await tester.pump(const Duration(seconds: 50));
    });
  });

  group('a click outside a menu', () {
    testWidgets('closes it and is nothing else: it does not reach the other computer', (
      tester,
    ) async {
      final s = await _pump(tester);
      final mouse = await _mouse(tester);
      await _openMenu(tester);
      expect(find.byKey(_switch), findsOneWidget);

      await _click(tester, mouse, const Offset(500, 400));
      expect(find.byKey(_switch), findsNothing);
      expect(s.buttons, isEmpty);
      expect(s.moves, isEmpty);

      // The next one is the picture's.
      await _click(tester, mouse, const Offset(500, 400));
      expect(s.buttons, ['left down', 'left up']);
      expect(s.moves, isNotEmpty);
    });

    testWidgets('also where the menu is one of the toolbar\'s others', (tester) async {
      final s = await _pump(tester);
      final mouse = await _mouse(tester);
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pump(const Duration(milliseconds: 400));
      await _click(tester, mouse, const Offset(300, 300));
      expect(s.buttons, isEmpty);
      await _click(tester, mouse, const Offset(300, 300));
      expect(s.buttons, ['left down', 'left up']);
    });
  });
}
