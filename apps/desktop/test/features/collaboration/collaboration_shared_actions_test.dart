import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';

import '../session/_harness.dart';
import '../voice/_voice_fakes.dart';
import '_collab_harness.dart';

const _why = 'While several people are connected, whoever is operating uses this.';

/// A group of [count] others in the session before the page opens.
(CollabSession, List<int>) _group(int count) {
  final s = CollabSession();
  final ids = [
    for (var i = 0; i < count; i++)
      s.mockCollaboration.simulateJoin(
        const ['Mia Chen', 'Ben Okafor', 'Ada Lin'][i],
        platform: CollaborationPlatform.windows,
      ),
  ];
  return (s, ids);
}

/// Opens the page with an interface for swapping the control direction, so
/// that its entry is there.
Future<FakeControlSwitch> _pump(
  WidgetTester tester,
  CollabSession s, {
  Locale locale = const Locale('en'),
}) async {
  final swap = FakeControlSwitch();
  await pumpSession(
    tester,
    SessionPage(session: s, controlSwitch: swap),
    controls: FakeWindowControls(),
    size: const Size(1100, 720),
    locale: locale,
  );
  SessionViewState.of(s).toolbarPinned = true;
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return swap;
}

Future<void> _open(WidgetTester tester, IconData icon) async {
  await tester.tap(find.descendant(of: find.byType(SessionToolbar), matching: find.byIcon(icon)));
  await tester.pumpAndSettle();
}

/// The tooltip around the entry that [finder] finds, if there is one.
String? _tooltipAround(WidgetTester tester, Finder finder) {
  final tips = find.ancestor(of: finder, matching: find.byType(Tooltip));
  return tips.evaluate().isEmpty ? null : tester.widget<Tooltip>(tips.first).message;
}

MenuItemButton _item(WidgetTester tester, Finder finder) => tester.widget<MenuItemButton>(finder);

void main() {
  group('what changes the whole computer, with several people connected', () {
    testWidgets('is greyed in the display menu for somebody who does not operate, and says why', (
      tester,
    ) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0]);
      await _pump(tester, s);
      await _open(tester, Icons.desktop_windows_outlined);
      final add = find.byKey(const ValueKey('display-add-virtual'));
      expect(_item(tester, add).onPressed, isNull);
      expect(_tooltipAround(tester, add), _why);
      final match = find.byKey(const ValueKey('match-window-switch'));
      expect(_item(tester, match).onPressed, isNull);
      expect(_tooltipAround(tester, match), _why);
      // The reason is also written in the menu.
      expect(find.text(_why), findsWidgets);
      // Switching displays is not shared: it is every viewer's own.
      expect(_item(tester, find.byKey(const ValueKey('display-item-2'))).onPressed, isNotNull);
    });

    testWidgets('says it in Chinese', (tester) async {
      final (s, ids) = _group(2);
      s.mockCollaboration.simulateHolder(ids[0]);
      await _pump(tester, s, locale: const Locale('zh'));
      await _open(tester, Icons.desktop_windows_outlined);
      expect(
        _tooltipAround(tester, find.byKey(const ValueKey('match-window-switch'))),
        '多人协作时由正在操作的人使用',
      );
    });

    testWidgets('is greyed while nobody operates, too', (tester) async {
      final (s, _) = _group(2);
      await _pump(tester, s);
      await _open(tester, Icons.desktop_windows_outlined);
      expect(_item(tester, find.byKey(const ValueKey('match-window-switch'))).onPressed, isNull);
    });

    testWidgets('is there for the one who operates', (tester) async {
      final (s, _) = _group(2);
      s.mockCollaboration.simulateHolder(s.selfId);
      await _pump(tester, s);
      await _open(tester, Icons.desktop_windows_outlined);
      expect(_item(tester, find.byKey(const ValueKey('match-window-switch'))).onPressed, isNotNull);
      // Adding a display is a menu of sizes, as it always was.
      expect(find.byKey(const ValueKey('display-add-virtual')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('display-add-virtual')),
          matching: find.byType(MenuItemButton),
        ),
        findsNothing,
      );
    });

    testWidgets('is as it was for one person', (tester) async {
      final s = CollabSession();
      await _pump(tester, s);
      await _open(tester, Icons.desktop_windows_outlined);
      expect(_item(tester, find.byKey(const ValueKey('match-window-switch'))).onPressed, isNotNull);
      await tester.tapAt(const Offset(10, 700));
      await tester.pumpAndSettle();
      await _open(tester, Icons.more_horiz_rounded);
      expect(find.byKey(const ValueKey('power-menu-restricted')), findsNothing);
      expect(find.text('Remote power'), findsOneWidget);
    });

    testWidgets('keeps a virtual display from being removed by somebody who does not operate', (
      tester,
    ) async {
      final (s, ids) = _group(2);
      final display = await s.addVirtualDisplay(width: 2560, height: 1440);
      s.mockCollaboration.simulateHolder(ids[0]);
      await _pump(tester, s);
      await _open(tester, Icons.desktop_windows_outlined);
      await tester.tap(find.byKey(ValueKey('display-more-$display')));
      await tester.pumpAndSettle();
      final remove = find.byKey(ValueKey('display-remove-virtual-$display'));
      expect(tester.widget<PopupMenuItem<Object?>>(remove).enabled, isFalse);
    });

    testWidgets(
      'keeps swapping the control direction, locking, signing out and restarting from the '
      'ones who do not operate',
      (tester) async {
        final (s, ids) = _group(2);
        s.mockCollaboration.simulateHolder(ids[0]);
        final swap = await _pump(tester, s);
        await _open(tester, Icons.more_horiz_rounded);
        final entry = find.widgetWithText(MenuItemButton, 'Swap control direction');
        expect(_item(tester, entry).onPressed, isNull);
        expect(_tooltipAround(tester, entry), _why);
        final power = find.byKey(const ValueKey('power-menu-restricted'));
        expect(power, findsOneWidget);
        expect(_item(tester, power).onPressed, isNull);
        expect(_tooltipAround(tester, power), _why);
        // The submenu with lock, sign out and restart is not there to open.
        expect(find.text('Restart'), findsNothing);
        expect(swap.requests, isEmpty);
      },
    );

    testWidgets('are there for the one who operates', (tester) async {
      final (s, _) = _group(2);
      s.mockCollaboration.simulateHolder(s.selfId);
      await _pump(tester, s);
      await _open(tester, Icons.more_horiz_rounded);
      expect(find.byKey(const ValueKey('power-menu-restricted')), findsNothing);
      expect(
        _item(tester, find.widgetWithText(MenuItemButton, 'Swap control direction')).onPressed,
        isNotNull,
      );
    });
  });

  group('the confirmation of a restart or a sign-out', () {
    Future<void> choose(WidgetTester tester, String action) async {
      await _open(tester, Icons.more_horiz_rounded);
      await tester.tap(find.text('Remote power'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
    }

    Finder inDialog(String text) =>
        find.descendant(of: find.byType(Dialog), matching: find.text(text));

    testWidgets('says how many other people it disconnects, and goes out with that number', (
      tester,
    ) async {
      final (s, _) = _group(3);
      s.mockCollaboration.simulateHolder(s.selfId);
      await _pump(tester, s);
      await choose(tester, 'Sign out');
      expect(s.spy.log, ['prepare logout']);
      expect(find.byKey(const ValueKey('power-others-note')), findsOneWidget);
      expect(find.text('This disconnects 3 other people.'), findsOneWidget);
      await tester.tap(inDialog('Sign out'));
      await tester.pumpAndSettle();
      expect(s.spy.log, ['prepare logout', 'confirm logout 3']);
    });

    testWidgets('says it for one other person in the singular', (tester) async {
      final (s, _) = _group(1);
      s.mockCollaboration.simulateHolder(s.selfId);
      await _pump(tester, s);
      await choose(tester, 'Restart');
      expect(find.text('This disconnects 1 other person.'), findsOneWidget);
      await tester.tap(inDialog('Cancel'));
      await tester.pumpAndSettle();
    });

    testWidgets('on a restart that reconnects goes the usual way; without, with the number', (
      tester,
    ) async {
      final (s, _) = _group(2);
      s.mockCollaboration.simulateHolder(s.selfId);
      await _pump(tester, s);
      await choose(tester, 'Restart');
      expect(find.text('This disconnects 2 other people.'), findsOneWidget);
      // The default is to reconnect afterwards.
      await tester.tap(find.byType(Checkbox));
      await tester.pumpAndSettle();
      await tester.tap(inDialog('Restart'));
      await tester.pumpAndSettle();
      expect(s.spy.log, ['prepare restart', 'confirm restart 2']);
    });

    testWidgets('does nothing when it is cancelled', (tester) async {
      final (s, _) = _group(2);
      s.mockCollaboration.simulateHolder(s.selfId);
      await _pump(tester, s);
      await choose(tester, 'Restart');
      await tester.tap(inDialog('Cancel'));
      await tester.pumpAndSettle();
      expect(s.spy.log, ['prepare restart']);
    });

    testWidgets('of locking the screen disconnects nobody, and says nothing about it', (
      tester,
    ) async {
      final (s, _) = _group(2);
      s.mockCollaboration.simulateHolder(s.selfId);
      await _pump(tester, s);
      await choose(tester, 'Lock screen');
      expect(find.byKey(const ValueKey('power-others-note')), findsNothing);
      await tester.tap(inDialog('Lock'));
      await tester.pumpAndSettle();
      expect(s.spy.log, ['prepare lock', 'confirm lock 0']);
    });

    testWidgets('is the old one while one person is alone: nothing is asked first', (
      tester,
    ) async {
      final s = CollabSession();
      await _pump(tester, s);
      await choose(tester, 'Sign out');
      expect(s.spy.log, isEmpty);
      expect(find.byKey(const ValueKey('power-others-note')), findsNothing);
      await tester.tap(inDialog('Sign out'));
      await tester.pumpAndSettle();
      expect(s.spy.log, isEmpty);
    });

    testWidgets('says it in Chinese', (tester) async {
      final (s, _) = _group(3);
      s.mockCollaboration.simulateHolder(s.selfId);
      await _pump(tester, s, locale: const Locale('zh'));
      await _open(tester, Icons.more_horiz_rounded);
      await tester.tap(find.text('远程电源'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重启'));
      await tester.pumpAndSettle();
      expect(find.text('这会断开其他 3 人的连接。'), findsOneWidget);
    });
  });
}
