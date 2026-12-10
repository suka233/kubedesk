// The toolbar sits in a FittedBox, so a build that throws in it does not leave
// a hole: the error box of a release build is as large as the engine allows,
// and the box scales it to the window. These tests build the toolbar in the
// states a real host and window can be in and check that nothing is thrown.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_displays.dart';
import 'package:kubedesk_desktop/features/session/session_match_window.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/shell/match_window_memory.dart';

import '_harness.dart';

/// A Mac whose answers about displays and matching are set by the test, and
/// that records what the controller asked for.
class _Host extends MockRemoteSession {
  _Host({
    super.options = const MockOptions.test(remoteVirtualDisplays: true),
    super.peerId = 'office-mac',
    super.sessionId = 'mac-1',
  }) : super(peerName: 'Office Mac', peerPlatform: DevicePlatform.macos);

  MatchWindowState? matchOverride;
  List<RemoteDisplay>? displaysOverride;
  int? activeOverride;

  /// Leaves the start of matching unanswered, so that it stays "starting".
  bool holdStart = false;
  final started = <MatchWindowSize>[];

  final _announced = StreamController<List<RemoteDisplay>>.broadcast();

  /// The other computer lists these displays now.
  void announce(List<RemoteDisplay> displays) {
    displaysOverride = displays;
    _announced.add(displays);
  }

  @override
  Stream<List<RemoteDisplay>> get displays => _announced.stream;

  @override
  MatchWindowState get matchWindowState => matchOverride ?? super.matchWindowState;

  @override
  List<RemoteDisplay> get currentDisplays => displaysOverride ?? super.currentDisplays;

  @override
  int? get activeDisplayId => activeOverride ?? super.activeDisplayId;

  @override
  Future<MatchedDisplay> startMatchWindow(MatchWindowSize size) {
    started.add(size);
    if (holdStart) return Completer<MatchedDisplay>().future;
    return super.startMatchWindow(size);
  }
}

const _builtIn = RemoteDisplay(
  id: 1,
  name: 'Built-in Retina Display',
  width: 3456,
  height: 2234,
  scale: 2,
  primary: true,
);

/// A screen made by some other program, not by this app.
const _otherVirtual = RemoteDisplay(
  id: 2,
  name: 'Virtual 16:9',
  width: 3840,
  height: 2160,
  x: 3456,
);

const _displayLists = <String, List<RemoteDisplay>>{
  'one display': [_builtIn],
  'two displays, the second made by another program': [_builtIn, _otherVirtual],
  'two displays, the second marked virtual': [
    _builtIn,
    RemoteDisplay(
      id: 2,
      name: 'Virtual 16:9',
      width: 3840,
      height: 2160,
      x: 3456,
      isVirtual: true,
    ),
  ],
  'the matched screen among them': [
    _builtIn,
    RemoteDisplay(id: 99, name: 'Window Match', width: 1456, height: 940, isVirtual: true),
  ],
  'no displays': [],
};

const _matched = MatchedDisplay(id: 99, width: 1456, height: 940, hiDpi: true);

/// What the other computer can say about matching the window, and when.
final _matchStates = <String, MatchWindowState>{
  'not supported': const MatchWindowState(),
  'supported, no reason given': const MatchWindowState(supported: true),
  for (final code in [
    'virtual_display_disabled',
    'virtual_display_occupied',
    'virtual_display_accessibility_denied',
    'a_code_nobody_knows',
    '',
  ])
    'unavailable: "$code"': MatchWindowState(supported: true, unavailableCode: code),
  'available': const MatchWindowState(supported: true, available: true),
  'available, after a failure': const MatchWindowState(
    supported: true,
    available: true,
    failureCode: 'virtual_display_move_failed',
  ),
  'on, its screen not listed': const MatchWindowState(
    supported: true,
    available: true,
    display: _matched,
  ),
  'on, its screen is another program\'s': const MatchWindowState(
    supported: true,
    available: true,
    display: MatchedDisplay(id: 2, width: 1456, height: 940, hiDpi: false),
  ),
  'on, with a failure code': const MatchWindowState(
    supported: true,
    available: true,
    display: _matched,
    failureCode: 'virtual_display_move_failed',
  ),
  'ended by the host with a reason': const MatchWindowState(
    supported: true,
    available: true,
    failureCode: 'virtual_display_accessibility_denied',
  ),
};

/// The buttons of the bar that depend on what the session knows, and that must
/// be there whatever it knows.
const _barIcons = [
  Icons.speed_rounded,
  Icons.visibility_outlined,
  Icons.content_paste_rounded,
  Icons.fullscreen_rounded,
  Icons.info_outline_rounded,
  Icons.more_horiz_rounded,
  Icons.power_settings_new_rounded,
];

Future<void> _pump(WidgetTester tester, RemoteSession session, {int? displayId}) async {
  tester.view.display.size = const Size(1920, 1080);
  await pumpSession(
    tester,
    SessionPage(session: session, displayId: displayId),
    controls: FakeWindowControls(),
  );
  SessionViewState.of(session).toolbarPinned = true;
  await tester.pump();
  await tester.pump();
}

/// The toolbar is on screen, whole, and nothing was thrown building it.
void _expectBuilt(WidgetTester tester, {bool secondary = false, String? why}) {
  expect(tester.takeException(), isNull, reason: why);
  expect(find.byType(ErrorWidget), findsNothing, reason: why);
  final toolbar = find.byType(SessionToolbar);
  expect(toolbar, findsOneWidget, reason: why);
  for (final icon in [
    ..._barIcons,
    if (!secondary) ...[Icons.folder_open_rounded, Icons.chat_bubble_outline_rounded],
  ]) {
    expect(
      find.descendant(of: toolbar, matching: find.byIcon(icon)),
      findsOneWidget,
      reason: '$why: $icon',
    );
  }
  // The bar is as small as its buttons, not scaled down from a huge box.
  expect(tester.getSize(toolbar).width, greaterThan(200), reason: why);
}

/// Lets the debounce of a following window run out and unmounts the page, so
/// that no timer is left.
Future<void> _end(WidgetTester tester) async {
  await tester.pump(kMatchWindowDebounce + const Duration(milliseconds: 100));
  await tester.pumpWidget(const SizedBox());
}

void main() {
  tearDown(() => MatchWindowMemory.instance = null);

  group('what the other computer says about matching the window', () {
    for (final MapEntry(key: name, value: state) in _matchStates.entries) {
      testWidgets('$name, in every list of displays', (tester) async {
        for (final MapEntry(key: listName, value: displays) in _displayLists.entries) {
          final s = _Host()
            ..matchOverride = state
            ..displaysOverride = displays;
          addTearDown(s.close);
          await _pump(tester, s);
          _expectBuilt(tester, why: '$name, $listName');
          await _end(tester);
        }
      });
    }

    testWidgets('and the window of one display next to the tab, in each of them', (tester) async {
      for (final MapEntry(key: name, value: state) in _matchStates.entries) {
        final s = _Host()
          ..matchOverride = state
          ..displaysOverride = _displayLists.values.elementAt(1);
        addTearDown(s.close);
        await _pump(tester, s, displayId: 1);
        _expectBuilt(tester, secondary: true, why: name);
        await _end(tester);
      }
    });
  });

  group('the display the picture is on', () {
    for (final active in <int?>[null, 1, 2, 99, 1234]) {
      testWidgets('is ${active ?? 'not known'}', (tester) async {
        for (final MapEntry(key: name, value: displays) in _displayLists.entries) {
          final s = _Host()
            ..displaysOverride = displays
            ..activeOverride = active;
          addTearDown(s.close);
          await _pump(tester, s);
          _expectBuilt(tester, why: name);
          await _end(tester);
        }
      });
    }
  });

  group('a host that offers less', () {
    for (final (name, options) in [
      ('no virtual displays', const MockOptions.test()),
      (
        'one display at a time',
        const MockOptions.test(remoteVirtualDisplays: true, multiDisplay: false),
      ),
      (
        'no matching',
        const MockOptions.test(remoteVirtualDisplays: true, matchWindowSupported: false),
      ),
    ]) {
      testWidgets(name, (tester) async {
        for (final MapEntry(key: listName, value: displays) in _displayLists.entries) {
          final s = _Host(options: options)..displaysOverride = displays;
          addTearDown(s.close);
          await _pump(tester, s);
          _expectBuilt(tester, why: listName);
          await _end(tester);
        }
      });
    }
  });

  group('while matching goes on', () {
    testWidgets('is starting', (tester) async {
      MatchWindowMemory.instance = MatchWindowMemory(
        initial: {'office-mac': const MatchWindowChoice(on: true)},
      );
      final s = _Host()..holdStart = true;
      addTearDown(s.close);
      await _pump(tester, s);
      await tester.pump(const Duration(milliseconds: 50));
      expect(s.started, hasLength(1));
      expect(SessionMatchWindow.of(s)!.starting, isTrue);
      _expectBuilt(tester, why: 'starting');
      await _end(tester);
      // The request is never answered; ending the session ends the wait for it.
      await s.close();
      await tester.pump();
    });

    testWidgets('has failed to start, and the notice is up', (tester) async {
      MatchWindowMemory.instance = MatchWindowMemory(
        initial: {'office-mac': const MatchWindowChoice(on: true)},
      );
      final s = _Host(
        options: const MockOptions.test(
          remoteVirtualDisplays: true,
          matchWindowFailureCode: 'virtual_display_move_failed',
        ),
      );
      addTearDown(s.close);
      await _pump(tester, s);
      await tester.pump(const Duration(milliseconds: 50));
      expect(s.started, hasLength(1));
      expect(SessionMatchWindow.of(s)!.active, isFalse);
      expect(find.textContaining('could not'), findsWidgets);
      _expectBuilt(tester, why: 'start failed');
      await tester.pump(const Duration(seconds: 6));
      _expectBuilt(tester, why: 'start failed, notice gone');
      await _end(tester);
    });

    testWidgets('is on, and the host ends it', (tester) async {
      MatchWindowMemory.instance = MatchWindowMemory(
        initial: {'office-mac': const MatchWindowChoice(on: true)},
      );
      final s = _Host();
      addTearDown(s.close);
      await _pump(tester, s);
      await tester.pump(const Duration(milliseconds: 50));
      expect(s.matchWindowState.enabled, isTrue);
      _expectBuilt(tester, why: 'on');
      s.simulateMatchWindowEnd(failureCode: 'virtual_display_accessibility_denied');
      await tester.pump();
      await tester.pump();
      expect(s.matchWindowState.enabled, isFalse);
      _expectBuilt(tester, why: 'ended by the host');
      await tester.pump(const Duration(seconds: 6));
      _expectBuilt(tester, why: 'ended by the host, notice gone');
      await _end(tester);
    });

    testWidgets('is on, then the other computer lists other displays', (tester) async {
      MatchWindowMemory.instance = MatchWindowMemory(
        initial: {'office-mac': const MatchWindowChoice(on: true)},
      );
      final s = _Host();
      addTearDown(s.close);
      await _pump(tester, s);
      await tester.pump(const Duration(milliseconds: 50));
      for (final MapEntry(key: name, value: displays) in _displayLists.entries) {
        s.announce(displays);
        await tester.pump();
        _expectBuilt(tester, why: name);
      }
      await _end(tester);
    });
  });

  group('the views of the session', () {
    testWidgets('all displays tiled', (tester) async {
      final s = _Host()..displaysOverride = _displayLists.values.elementAt(1);
      addTearDown(s.close);
      await _pump(tester, s);
      await SessionDisplayViews.of(s)!.setTiled(true);
      await tester.pump();
      await tester.pump();
      expect(SessionDisplayViews.of(s)!.tiled, isTrue);
      _expectBuilt(tester, why: 'tiled');
      await _end(tester);
    });

    testWidgets('one display of the session in a window of its own, tiled in the tab', (
      tester,
    ) async {
      final s = _Host()..displaysOverride = _displayLists.values.elementAt(1);
      addTearDown(s.close);
      await _pump(tester, s);
      await SessionDisplayViews.of(s)!.setTiled(true);
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      await _pump(tester, s, displayId: 2);
      _expectBuilt(tester, secondary: true, why: 'second window');
      await _end(tester);
    });

    testWidgets('two tabs of one window, each of another computer', (tester) async {
      final first = _Host(peerId: 'office-mac', sessionId: 'mac-1')
        ..displaysOverride = _displayLists.values.elementAt(1);
      final second = _Host(peerId: 'studio-mac', sessionId: 'mac-2')
        ..matchOverride = _matchStates.values.elementAt(2)
        ..displaysOverride = _displayLists.values.elementAt(3);
      addTearDown(first.close);
      addTearDown(second.close);
      // The way a window keeps its tabs: all of them built, one shown.
      Widget tabs({required bool firstShown}) => Stack(
        fit: StackFit.expand,
        children: [
          Offstage(
            key: const ValueKey('first'),
            offstage: !firstShown,
            child: TickerMode(
              enabled: firstShown,
              child: SessionPage(session: first),
            ),
          ),
          Offstage(
            key: const ValueKey('second'),
            offstage: firstShown,
            child: TickerMode(
              enabled: !firstShown,
              child: SessionPage(session: second),
            ),
          ),
        ],
      );
      for (final firstShown in [true, false, true]) {
        await pumpSession(tester, tabs(firstShown: firstShown), controls: FakeWindowControls());
        SessionViewState.of(first).toolbarPinned = true;
        SessionViewState.of(second).toolbarPinned = true;
        await tester.pump();
        await tester.pump();
        _expectBuilt(tester, why: firstShown ? 'first tab shown' : 'second tab shown');
      }
      await _end(tester);
    });
  });
}
