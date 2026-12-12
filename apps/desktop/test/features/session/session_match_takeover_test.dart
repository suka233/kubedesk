import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/collaboration/participant_style.dart';
import 'package:kubedesk_desktop/features/session/session_match_window.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/shell/match_window_memory.dart';

import '_harness.dart';

/// A mock Mac that records what the controller asked for, and can hold a
/// takeover half way as the real one does while the old match is put back.
class _Mac extends MockRemoteSession {
  _Mac({super.options = _occupied, super.peerId = 'office-mac'})
    : super(sessionId: 'mac-1', peerName: 'Office Mac', peerPlatform: DevicePlatform.macos);

  final started = <MatchWindowSize>[];
  final takeOvers = <MatchWindowSize>[];
  final resized = <MatchWindowSize>[];
  int ended = 0;

  /// While it is set a takeover waits for it.
  Completer<void>? hold;

  /// Somebody else (this ID on the roster) takes the matching just before the
  /// next start, which is refused for it.
  int? occupyOnStart;

  @override
  Future<MatchedDisplay> startMatchWindow(MatchWindowSize size) {
    started.add(size);
    if (occupyOnStart case final id?) {
      simulateMatchWindowOccupancy(id);
      return Future.error(const KdError('virtual_display_occupied'));
    }
    return super.startMatchWindow(size);
  }

  @override
  Future<MatchedDisplay> takeOverMatchWindow(MatchWindowSize size) async {
    takeOvers.add(size);
    await hold?.future;
    return super.takeOverMatchWindow(size);
  }

  @override
  Future<MatchedDisplay> resizeMatchWindow(MatchWindowSize size) {
    resized.add(size);
    return super.resizeMatchWindow(size);
  }

  @override
  Future<void> endMatchWindow() {
    ended++;
    return super.endMatchWindow();
  }

  /// The person who has the matching, as the roster knows them.
  CollaborationParticipant get occupantPerson =>
      mockCollaboration.state.participants.firstWhere((p) => p.displayName == 'Other viewer');
}

/// The matching is in the hands of a named viewer, and this viewer operates.
const _occupied = MockOptions.test(
  remoteVirtualDisplays: true,
  matchWindowOccupantName: 'Other viewer',
);

/// The matching is in the hands of the viewer who operates.
const _occupiedByOperator = MockOptions.test(
  remoteVirtualDisplays: true,
  matchWindowOccupantName: 'Other viewer',
  matchWindowOccupantHoldsControl: true,
);

Future<_Mac> _pump(
  WidgetTester tester, {
  _Mac? session,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  final s = session ?? _Mac();
  addTearDown(s.close);
  tester.view.display.size = const Size(1920, 1080);
  await pumpSession(
    tester,
    SessionPage(session: s),
    controls: FakeWindowControls(),
    brightness: brightness,
    locale: locale,
  );
  SessionViewState.of(s).toolbarPinned = true;
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = const Size(1000, 600);
  await tester.pump();
  await tester.pump();
  return s;
}

/// A mock Mac, with nobody matching, where a second viewer is on the roster
/// already, so that nobody is announced as having come. Returns it and the ID of
/// that viewer, as the roster has it.
(_Mac, int) _macWithOther({String other = 'Other viewer'}) {
  final s = _Mac(options: const MockOptions.test(remoteVirtualDisplays: true));
  final id = s.mockCollaboration.simulateJoin(other);
  s.mockCollaboration.simulateHolder(s.mockCollaboration.state.selfId);
  return (s, id);
}

Future<void> _openDisplayMenu(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(SessionToolbar),
      matching: find.byIcon(Icons.desktop_windows_outlined),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

/// Closes the menu with a click outside it, if it is open: that closes it and
/// does nothing else. A press on the rows closes it by itself.
Future<void> _closeMenu(WidgetTester tester) async {
  if (find.byKey(_switch).evaluate().isEmpty && find.byKey(_takeOver).evaluate().isEmpty) return;
  await tester.tapAt(const Offset(5, 590));
  await tester.pumpAndSettle();
}

/// Opens the display menu while something is going on that never settles (a
/// card over the picture turns a ring).
Future<void> _openDisplayMenuBusy(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(SessionToolbar),
      matching: find.byIcon(Icons.desktop_windows_outlined),
    ),
  );
  await tester.pump(const Duration(milliseconds: 400));
}

const _switch = ValueKey('match-window-switch');
const _takeOver = ValueKey('match-window-takeover');

bool _enabled(WidgetTester tester, Finder finder) =>
    tester.widget<MenuItemButton>(finder).onPressed != null;

String _takeOverSubtitle(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('match-window-takeover-subtitle'))).data!;

/// The words of the line that says who has the matching, and the colour of the
/// name in it.
(String, Color?) _occupantLine(WidgetTester tester) {
  final text = tester.widget<Text>(
    find.descendant(
      of: find.byKey(const ValueKey('match-window-occupant')),
      matching: find.byWidgetPredicate((w) => w is Text && w.textSpan != null),
    ),
  );
  final span = text.textSpan! as TextSpan;
  final name = span.children!.cast<TextSpan>().firstWhere(
    (s) => s.text == 'Other viewer' || s.text == '小陈的电脑',
  );
  return (span.toPlainText(), name.style?.color);
}

Color _colorOf(CollaborationParticipant person, {bool dark = false}) =>
    ParticipantStyle.indexed(person.colorIndex, dark: dark).fill;

void main() {
  tearDown(() => MatchWindowMemory.instance = null);

  group('the menu when somebody else has the matching', () {
    testWidgets('says who, in their colour, and offers to take it over', (tester) async {
      final s = await _pump(tester);
      await _openDisplayMenu(tester);
      final (line, color) = _occupantLine(tester);
      expect(line, 'Other viewer is using it');
      expect(color, _colorOf(s.occupantPerson));
      // The switch itself waits: the matching is not this viewer's to switch on.
      expect(_enabled(tester, find.byKey(_switch)), isFalse);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
      expect(find.byKey(const ValueKey('match-window-subtitle')), findsNothing);
      // The way to get it is in the same place.
      expect(find.text('Take over'), findsOneWidget);
      expect(_enabled(tester, find.byKey(_takeOver)), isTrue);
      expect(
        _takeOverSubtitle(tester),
        "Other viewer returns to the normal picture and this window's size is used",
      );
      expect(s.takeOvers, isEmpty);
    });

    testWidgets('has the colour of the participant under the dark theme too', (tester) async {
      final s = await _pump(tester, brightness: Brightness.dark);
      await _openDisplayMenu(tester);
      expect(_occupantLine(tester).$2, _colorOf(s.occupantPerson, dark: true));
      expect(_occupantLine(tester).$2, isNot(_colorOf(s.occupantPerson)));
    });

    testWidgets('is greyed out and says to take control first, when somebody else operates', (
      tester,
    ) async {
      final s = await _pump(tester, session: _Mac(options: _occupiedByOperator));
      await _openDisplayMenu(tester);
      // They are still named: only what can be done about it changes.
      expect(_occupantLine(tester).$1, 'Other viewer is using it');
      expect(find.text('Take over'), findsOneWidget);
      expect(_enabled(tester, find.byKey(_takeOver)), isFalse);
      expect(_takeOverSubtitle(tester), 'Take control first, then take over');
      await tester.tap(find.byKey(_takeOver), warnIfMissed: false);
      await _settle(tester);
      expect(s.takeOvers, isEmpty);
    });

    testWidgets('becomes available when this viewer gets control, and the other way round', (
      tester,
    ) async {
      final s = await _pump(tester, session: _Mac(options: _occupiedByOperator));
      await _openDisplayMenu(tester);
      expect(_enabled(tester, find.byKey(_takeOver)), isFalse);
      s.mockCollaboration.simulateHolder(s.mockCollaboration.state.selfId);
      await _settle(tester);
      expect(_enabled(tester, find.byKey(_takeOver)), isTrue);
      s.mockCollaboration.simulateHolder(s.occupantPerson.id);
      await _settle(tester);
      expect(_enabled(tester, find.byKey(_takeOver)), isFalse);
    });

    testWidgets('is open to the only person connected, whoever has the matching', (tester) async {
      // The one who has it is not on the roster, so nobody else is connected.
      final s = await _pump(
        tester,
        session: _Mac(options: const MockOptions.test(remoteVirtualDisplays: true)),
      );
      s.simulateMatchWindowOccupancy(77);
      await _settle(tester);
      await _openDisplayMenu(tester);
      expect(_enabled(tester, find.byKey(_takeOver)), isTrue);
    });

    testWidgets('falls back to the old words when the roster does not know them', (tester) async {
      final s = await _pump(
        tester,
        session: _Mac(options: const MockOptions.test(remoteVirtualDisplays: true)),
      );
      s.simulateMatchWindowOccupancy(77);
      await _settle(tester);
      await _openDisplayMenu(tester);
      expect(find.byKey(const ValueKey('match-window-occupant')), findsNothing);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('match-window-subtitle'))).data,
        'Unavailable: another connection is using it',
      );
      // It can still be taken over; the old one is just not named.
      expect(
        _takeOverSubtitle(tester),
        "The other connection returns to the normal picture and this window's size is used",
      );
    });

    testWidgets('falls back too where the other computer did not say who', (tester) async {
      await _pump(
        tester,
        session: _Mac(
          options: const MockOptions.test(
            remoteVirtualDisplays: true,
            matchWindowFailureCode: 'virtual_display_occupied',
          ),
        ),
      );
      await _openDisplayMenu(tester);
      expect(find.byKey(const ValueKey('match-window-occupant')), findsNothing);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('match-window-subtitle'))).data,
        'Unavailable: another connection is using it',
      );
      expect(find.byKey(_takeOver), findsOneWidget);
    });

    testWidgets('has no row for it when nobody has the matching', (tester) async {
      await _pump(
        tester,
        session: _Mac(options: const MockOptions.test(remoteVirtualDisplays: true)),
      );
      await _openDisplayMenu(tester);
      expect(find.byKey(_takeOver), findsNothing);
      expect(find.text('Take over'), findsNothing);
      expect(_enabled(tester, find.byKey(_switch)), isTrue);
    });

    testWidgets('has no row for it while this viewer has the matching', (tester) async {
      final s = await _pump(
        tester,
        session: _Mac(options: const MockOptions.test(remoteVirtualDisplays: true)),
      );
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(_switch));
      await _settle(tester);
      expect(s.matchWindowState.enabled, isTrue);
      expect(find.byKey(_takeOver), findsNothing);
    });

    testWidgets('reads in Chinese', (tester) async {
      final s = _Mac(
        options: const MockOptions.test(
          remoteVirtualDisplays: true,
          matchWindowOccupantName: '小陈的电脑',
        ),
      );
      await _pump(tester, session: s, locale: const Locale('zh'));
      await _openDisplayMenu(tester);
      expect(_occupantLine(tester).$1, '小陈的电脑 正在使用');
      expect(find.text('接管'), findsOneWidget);
      expect(_takeOverSubtitle(tester), '小陈的电脑 会退回普通画面，改用本窗口的大小');
      s.mockCollaboration.simulateHolder(s.mockCollaboration.state.participants.last.id);
      await _settle(tester);
      expect(_takeOverSubtitle(tester), '请先接手控制，才能接管');
    });
  });

  group('taking it over', () {
    testWidgets('asks for the size of the window, shows that it is under way, and then it is '
        'as if it had been switched on', (tester) async {
      final memory = MatchWindowMemory.instance = MatchWindowMemory();
      final s = await _pump(tester);
      s.hold = Completer<void>();
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(_takeOver));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // The press closes the menu, and the card over the picture says that it is
      // under way: the old match is put back first. It can be cancelled.
      expect(find.byKey(_takeOver), findsNothing);
      expect(find.text('Taking over…'), findsOneWidget);
      expect(
        find.text(
          'The other computer puts the old match back first, then opens one for this window. '
          'This takes a few seconds.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('match-transition-cancel')), findsOneWidget);
      // Opened again meanwhile, the row says the same, and that another press
      // cancels.
      await _openDisplayMenuBusy(tester);
      expect(
        _takeOverSubtitle(tester),
        'Restoring the old match and opening yours. This can take a few seconds.',
      );
      expect(find.text('Taking over… (click again to cancel)'), findsOneWidget);
      expect(_enabled(tester, find.byKey(_takeOver)), isTrue);
      // And still says who is being taken it from.
      expect(_occupantLine(tester).$1, 'Other viewer is using it');
      expect(s.takeOvers, hasLength(1));
      expect((s.takeOvers.single.width, s.takeOvers.single.height), (1000, 600));
      expect((s.takeOvers.single.maxWidth, s.takeOvers.single.maxHeight), (1920, 1080));
      // Nothing is chosen for the device before it worked.
      expect(memory.of('office-mac'), isNull);

      s.hold!.complete();
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(s.matchWindowState.enabled, isTrue);
      expect(s.started, isEmpty);
      await _closeMenu(tester);
      await _openDisplayMenu(tester);
      // As with the switch: its size is in the menu, the switch is on, and the
      // device remembers it.
      expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('match-window-subtitle'))).data,
        '1000×600',
      );
      expect(find.byKey(_takeOver), findsNothing);
      expect(find.byKey(const ValueKey('match-window-occupant')), findsNothing);
      expect(memory.of('office-mac'), const MatchWindowChoice(on: true));
      // The switch ends it like any other match.
      await tester.tap(find.byKey(_switch));
      await _settle(tester);
      expect(s.matchWindowState.enabled, isFalse);
      expect(memory.of('office-mac'), const MatchWindowChoice());
    });

    testWidgets('can be cancelled from the card, and from the row where it was pressed', (
      tester,
    ) async {
      final s = await _pump(tester);
      s.hold = Completer<void>();
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(_takeOver));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(s.takeOvers, hasLength(1));

      // The row: opened again, another press cancels, and the menu closes.
      await _openDisplayMenuBusy(tester);
      await tester.tap(find.byKey(_takeOver));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(_takeOver), findsNothing);
      expect(s.ended, 1);
      // Nothing was open yet, so there is nothing to put back: it is over, and
      // the picture is the normal one again.
      expect(SessionMatchWindow.of(s)!.phase, MatchWindowPhase.closed);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('match-transition')), findsNothing);
      s.hold!.complete();
      await tester.pump(const Duration(seconds: 35));
    });

    testWidgets('then follows the window like any other match', (tester) async {
      final s = await _pump(tester);
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(_takeOver));
      await _settle(tester);
      await _closeMenu(tester);
      expect(s.matchWindowState.enabled, isTrue);
      tester.view.physicalSize = const Size(900, 600);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(s.resized, hasLength(1));
      expect(s.resized.single.width, 900);
    });

    for (final (name, options, code, message) in [
      (
        'the other computer is too old',
        const MockOptions.test(
          remoteVirtualDisplays: true,
          matchWindowOccupantName: 'Other viewer',
          matchWindowTakeoverSupported: false,
        ),
        'virtual_display_unsupported',
        "Could not take over window matching: the other computer's version cannot do this, "
            'update it and try again',
      ),
      (
        'the old connection does not let go in time',
        const MockOptions.test(
          remoteVirtualDisplays: true,
          matchWindowOccupantName: 'Other viewer',
          matchWindowFailureCode: 'virtual_display_move_failed',
        ),
        'virtual_display_move_failed',
        'Could not take over window matching: the other connection did not let go in time, '
            'try again in a moment',
      ),
    ]) {
      testWidgets('says why it did not work: $name', (tester) async {
        final memory = MatchWindowMemory.instance = MatchWindowMemory();
        final s = await _pump(tester, session: _Mac(options: options));
        await _openDisplayMenu(tester);
        await tester.tap(find.byKey(_takeOver));
        await _settle(tester);
        await _closeMenu(tester);
        expect(find.text(message), findsOneWidget, reason: code);
        expect(find.byType(AlertDialog), findsNothing);
        // The normal picture stays, nothing is remembered, and it can be tried again.
        expect(s.matchWindowState.enabled, isFalse);
        expect(memory.of('office-mac'), isNull);
        await _openDisplayMenu(tester);
        expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
        expect(_enabled(tester, find.byKey(_takeOver)), isTrue);
        expect(find.text('Taking over…'), findsNothing);
      });
    }

    testWidgets('says to take control first when the other computer refuses for want of it', (
      tester,
    ) async {
      final s = await _pump(tester);
      // The viewer lost control between the menu and the other computer's answer.
      s.mockCollaboration.simulateHolder(s.occupantPerson.id);
      await tester.pump();
      unawaited(SessionMatchWindow.of(s)!.takeOver());
      await _settle(tester);
      expect(
        find.text(
          'Could not take over window matching: you do not have control, take control first',
        ),
        findsOneWidget,
      );
      expect(s.matchWindowState.enabled, isFalse);
    });

    testWidgets('says why in Chinese too', (tester) async {
      final s = await _pump(
        tester,
        session: _Mac(
          options: const MockOptions.test(
            remoteVirtualDisplays: true,
            matchWindowOccupantName: 'Other viewer',
            matchWindowTakeoverSupported: false,
          ),
        ),
        locale: const Locale('zh'),
      );
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(_takeOver));
      await _settle(tester);
      expect(find.text('没能接管画面匹配窗口：对方电脑的版本不支持接管，请更新后再试'), findsOneWidget);
      expect(s.matchWindowState.enabled, isFalse);
    });

    testWidgets('is not asked of a closed session', (tester) async {
      final s = await _pump(tester);
      final match = SessionMatchWindow.of(s)!;
      await s.close();
      await match.takeOver();
      expect(s.takeOvers, isEmpty);
    });
  });

  group('when the device remembered the matching and somebody else has it', () {
    setUp(() {
      MatchWindowMemory.instance = MatchWindowMemory(
        initial: {'office-mac': const MatchWindowChoice(on: true)},
      );
    });

    testWidgets('says who, offers to take it over, and takes nothing by itself', (tester) async {
      final s = await _pump(tester);
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.text(
          'Window matching did not start: Other viewer is using it. Showing the normal picture.',
        ),
        findsOneWidget,
      );
      expect(find.widgetWithText(SnackBarAction, 'Take over'), findsOneWidget);
      // Neither started nor taken over; the switch is off; what the device chose stays.
      await tester.pump(const Duration(seconds: 1));
      expect(s.started, isEmpty);
      expect(s.takeOvers, isEmpty);
      expect(s.matchWindowState.enabled, isFalse);
      expect(MatchWindowMemory.instance!.of('office-mac'), const MatchWindowChoice(on: true));
      await _openDisplayMenu(tester);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    });

    testWidgets('has the toast stay long enough to read and decide', (tester) async {
      await _pump(tester);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(seconds: 6));
      expect(find.byType(SnackBarAction), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('takes it over when the button is pressed, and says that it is under way', (
      tester,
    ) async {
      final s = await _pump(tester);
      s.hold = Completer<void>();
      // The toast has come up, as a person could press it only then.
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.widgetWithText(SnackBarAction, 'Take over'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Taking over…'), findsOneWidget);
      expect(s.takeOvers, hasLength(1));
      expect((s.takeOvers.single.width, s.takeOvers.single.height), (1000, 600));
      s.hold!.complete();
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 600));
      expect(s.matchWindowState.enabled, isTrue);
      expect(find.text('Taking over…'), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(s.started, isEmpty);
    });

    testWidgets('a failure of the takeover replaces the toast that says it is under way', (
      tester,
    ) async {
      final s = await _pump(
        tester,
        session: _Mac(
          options: const MockOptions.test(
            remoteVirtualDisplays: true,
            matchWindowOccupantName: 'Other viewer',
            matchWindowTakeoverSupported: false,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.widgetWithText(SnackBarAction, 'Take over'));
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('Taking over…'), findsNothing);
      expect(find.textContaining('Could not take over window matching'), findsOneWidget);
      expect(s.matchWindowState.enabled, isFalse);
    });

    testWidgets('does not come back by itself when the other one lets go', (tester) async {
      final s = await _pump(tester);
      await tester.pump(const Duration(milliseconds: 50));
      s.simulateMatchWindowOccupancy(null);
      await tester.pump(const Duration(seconds: 1));
      expect(s.started, isEmpty);
      expect(s.matchWindowState.enabled, isFalse);
    });

    testWidgets('is told once', (tester) async {
      final s = await _pump(tester);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(seconds: 9));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      // Whatever the other computer says next about the same thing is not news.
      s.simulateMatchWindowOccupancy(s.occupantPerson.id);
      tester.view.physicalSize = const Size(900, 600);
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('has no button where this viewer would have to take control first', (tester) async {
      final s = await _pump(tester, session: _Mac(options: _occupiedByOperator));
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.text(
          'Window matching did not start: Other viewer is using it. Showing the normal picture. '
          'Take control first to take over.',
        ),
        findsOneWidget,
      );
      expect(find.byType(SnackBarAction), findsNothing);
      expect(s.takeOvers, isEmpty);
    });

    testWidgets('falls back to the old words when the roster does not know them', (tester) async {
      final s = await _pump(
        tester,
        session: _Mac(
          options: const MockOptions.test(
            remoteVirtualDisplays: true,
            matchWindowFailureCode: 'virtual_display_occupied',
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.text(
          'Window matching did not start: another connection is using it. '
          'Showing the normal picture.',
        ),
        findsOneWidget,
      );
      expect(find.widgetWithText(SnackBarAction, 'Take over'), findsOneWidget);
      expect(s.takeOvers, isEmpty);
    });

    testWidgets('also names them when the refusal comes in answer to the request', (tester) async {
      // The other computer did not say it was occupied before it was asked.
      final s = _Mac(options: const MockOptions.test(remoteVirtualDisplays: true));
      final other = s.mockCollaboration.simulateJoin('Other viewer');
      s.mockCollaboration.simulateHolder(s.mockCollaboration.state.selfId);
      s.occupyOnStart = other;
      await _pump(tester, session: s);
      await tester.pump(const Duration(milliseconds: 50));
      expect(s.started, hasLength(1));
      expect(
        find.text(
          'Window matching did not start: Other viewer is using it. Showing the normal picture.',
        ),
        findsOneWidget,
      );
      expect(find.widgetWithText(SnackBarAction, 'Take over'), findsOneWidget);
      // Once, and nothing is taken.
      await tester.pump(const Duration(seconds: 1));
      expect(s.started, hasLength(1));
      expect(s.takeOvers, isEmpty);
    });

    testWidgets('reads in Chinese', (tester) async {
      await _pump(tester, locale: const Locale('zh'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.text('画面匹配窗口没能开启：Other viewer 正在使用。已显示普通画面。'),
        findsOneWidget,
      );
      expect(find.widgetWithText(SnackBarAction, '接管'), findsOneWidget);
    });

    testWidgets('fits a narrow window', (tester) async {
      await _pump(tester);
      tester.view.physicalSize = const Size(360, 600);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.widgetWithText(SnackBarAction, 'Take over'), findsOneWidget);
      expect(tester.getSize(find.byType(SnackBar)).width, lessThanOrEqualTo(360));
      expect(tester.takeException(), isNull);
    });
  });

  group('when it is taken over by somebody else', () {
    testWidgets('says who, shows the normal picture, and keeps what the device chose', (
      tester,
    ) async {
      MatchWindowMemory.instance = MatchWindowMemory(
        initial: {'office-mac': const MatchWindowChoice(on: true)},
      );
      final (s, other) = _macWithOther();
      await _pump(tester, session: s);
      await tester.pump(const Duration(milliseconds: 50));
      expect(s.matchWindowState.enabled, isTrue);
      final active = s.activeDisplayId;
      // Whoever took it had control, so this viewer does not any more.
      s.mockCollaboration.simulateHolder(other);
      s.simulateMatchWindowTakenOver(other);
      await _settle(tester);
      expect(
        find.text(
          'Window matching was taken over by Other viewer. Showing the normal picture; to get it '
          'back, take it over from the display menu.',
        ),
        findsOneWidget,
      );
      // It is not mistaken for the other computer having ended it.
      expect(find.textContaining('The other computer ended'), findsNothing);
      expect(find.textContaining('Window matching ended'), findsNothing);
      expect(s.matchWindowState.enabled, isFalse);
      expect(s.activeDisplayId, isNot(active));
      expect(MatchWindowMemory.instance!.of('office-mac'), const MatchWindowChoice(on: true));
      // The switch is off; the menu names who has it now. Taking it back waits
      // until this viewer operates.
      await tester.pump(const Duration(seconds: 1));
      await _openDisplayMenu(tester);
      expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
      expect(_occupantLine(tester).$1, 'Other viewer is using it');
      expect(_enabled(tester, find.byKey(_takeOver)), isFalse);
      // Nothing is started again by itself.
      await tester.pump(const Duration(seconds: 2));
      expect(s.started, hasLength(1));
      expect(s.takeOvers, isEmpty);
    });

    testWidgets('says so once, and can take it back', (tester) async {
      final (s, other) = _macWithOther();
      await _pump(tester, session: s);
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(_switch));
      await _settle(tester);
      await _closeMenu(tester);
      s.simulateMatchWindowTakenOver(other);
      await _settle(tester);
      expect(find.textContaining('was taken over by Other viewer'), findsOneWidget);
      // It stays long enough to read, and goes by itself.
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(seconds: 7));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      // Taking it back is a takeover like the first one.
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(_takeOver));
      await _settle(tester);
      expect(s.takeOvers, hasLength(1));
      expect(s.matchWindowState.enabled, isTrue);
      expect(s.matchWindowState.takenOverByParticipantId, isNull);
    });

    testWidgets('names nobody where the roster does not know who it was', (tester) async {
      final s = _Mac(options: const MockOptions.test(remoteVirtualDisplays: true));
      await _pump(tester, session: s);
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(_switch));
      await _settle(tester);
      await _closeMenu(tester);
      s.simulateMatchWindowTakenOver(88);
      await _settle(tester);
      expect(
        find.text(
          'Window matching was taken over by another connection. Showing the normal picture; to '
          'get it back, take it over from the display menu.',
        ),
        findsOneWidget,
      );
      expect(s.matchWindowState.enabled, isFalse);
    });

    testWidgets('reads in Chinese', (tester) async {
      final (s, other) = _macWithOther(other: '小陈的电脑');
      await _pump(tester, session: s, locale: const Locale('zh'));
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(_switch));
      await _settle(tester);
      await _closeMenu(tester);
      s.simulateMatchWindowTakenOver(other);
      await _settle(tester);
      expect(find.text('画面匹配窗口已被 小陈的电脑 接管，已显示普通画面。想拿回来，可以在显示器菜单里接管。'), findsOneWidget);
    });

    testWidgets('a session that is over is not told', (tester) async {
      final s = _Mac(options: const MockOptions.test(remoteVirtualDisplays: true));
      await _pump(tester, session: s);
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(_switch));
      await _settle(tester);
      await _closeMenu(tester);
      await s.close();
      await _settle(tester);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.textContaining('taken over'), findsNothing);
    });
  });
}
