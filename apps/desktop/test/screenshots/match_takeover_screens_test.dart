// Renders reference images of taking window matching over from another
// participant: the display menu while somebody else has it (may be taken over,
// needs control first, under way), the toast when the device wanted it but
// somebody else has it, and the toast for the one it was taken from. It only
// runs when KD_SHOT_DIR names a folder to write them to, and needs a system
// font with Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/shell/match_window_memory.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';

import '../features/session/_harness.dart' show FakeWindowControls;
import '_shot_support.dart';

const _window = Size(1100, 720);
const _peerId = '482 113 906';

const _variants = [
  (Brightness.light, 'zh', 'light-zh'),
  (Brightness.light, 'en', 'light-en'),
  (Brightness.dark, 'zh', 'dark-zh'),
  (Brightness.dark, 'en', 'dark-en'),
];

/// A mock Mac whose takeover can be held half way, as it is while the old match
/// is put back.
class _Mac extends MockRemoteSession {
  _Mac(MockOptions options)
    : super(
        options: options,
        sessionId: 'shot-1',
        peerId: _peerId,
        peerName: '设计部的 MacBook',
        peerPlatform: DevicePlatform.macos,
      );

  Completer<void>? hold;

  @override
  Future<MatchedDisplay> takeOverMatchWindow(MatchWindowSize size) async {
    await hold?.future;
    return super.takeOverMatchWindow(size);
  }
}

String _occupant(String language) => language == 'zh' ? '林悦' : 'Mia Chen';

/// Opens a session of [session] in a window the size of the shots.
Future<void> _open(
  WidgetTester tester,
  _Mac session,
  Brightness brightness,
  String language,
) async {
  addTearDown(session.close);
  shotSize(tester, _window);
  // The screen the window is on is larger than the window, as it is for a
  // window that is not full screen.
  tester.view.display.size = const Size(2560, 1600);
  await tester.pumpWidget(
    shotApp(
      WindowScope(
        controls: FakeWindowControls(),
        child: SessionPage(session: session),
      ),
      brightness: brightness,
      locale: Locale(language),
    ),
  );
  SessionViewState.of(session).toolbarPinned = true;
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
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

MockOptions _occupiedBy(String name, {bool holdsControl = false}) => MockOptions.test(
  remoteVirtualDisplays: true,
  matchWindowOccupantName: name,
  matchWindowOccupantHoldsControl: holdsControl,
);

void main() {
  setUpAll(loadShotFonts);
  tearDown(() => MatchWindowMemory.instance = null);

  for (final (brightness, language, name) in _variants) {
    testWidgets('the menu while somebody else has the matching ($name)', (tester) async {
      // This viewer operates, so it may take it over.
      await _open(tester, _Mac(_occupiedBy(_occupant(language))), brightness, language);
      await _openDisplayMenu(tester);
      await saveShot(tester, 'takeover-menu-can-$name');
    }, skip: !canShoot);

    testWidgets('the menu where control is needed first ($name)', (tester) async {
      await _open(
        tester,
        _Mac(_occupiedBy(_occupant(language), holdsControl: true)),
        brightness,
        language,
      );
      await _openDisplayMenu(tester);
      await saveShot(tester, 'takeover-menu-locked-$name');
    }, skip: !canShoot);

    testWidgets('the menu while it is taken over ($name)', (tester) async {
      final session = _Mac(_occupiedBy(_occupant(language)))..hold = Completer<void>();
      await _open(tester, session, brightness, language);
      await _openDisplayMenu(tester);
      await tester.tap(find.byKey(const ValueKey('match-window-takeover')));
      await tester.pump();
      // The spinner starts to turn with the frame after it came, and is long
      // part of the way round.
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 500));
      await saveShot(tester, 'takeover-menu-busy-$name');
      session.hold!.complete();
      await tester.pump();
      await tester.pump();
    }, skip: !canShoot);

    testWidgets('the toast when the device wanted it and somebody else has it ($name)', (
      tester,
    ) async {
      MatchWindowMemory.instance = MatchWindowMemory(
        initial: {_peerId: const MatchWindowChoice(on: true)},
      );
      await _open(tester, _Mac(_occupiedBy(_occupant(language))), brightness, language);
      await tester.pump(const Duration(milliseconds: 700));
      await saveShot(tester, 'takeover-notice-occupied-$name');
    }, skip: !canShoot);

    testWidgets('the same toast where control is needed first ($name)', (tester) async {
      MatchWindowMemory.instance = MatchWindowMemory(
        initial: {_peerId: const MatchWindowChoice(on: true)},
      );
      await _open(
        tester,
        _Mac(_occupiedBy(_occupant(language), holdsControl: true)),
        brightness,
        language,
      );
      await tester.pump(const Duration(milliseconds: 700));
      await saveShot(tester, 'takeover-notice-occupied-locked-$name');
    }, skip: !canShoot);

    testWidgets('the toast for the one it was taken from ($name)', (tester) async {
      MatchWindowMemory.instance = MatchWindowMemory(
        initial: {_peerId: const MatchWindowChoice(on: true)},
      );
      final session = _Mac(const MockOptions.test(remoteVirtualDisplays: true));
      // The one who takes it is on the roster before the page opens, so that
      // nobody is announced as having come.
      final other = session.mockCollaboration.simulateJoin(_occupant(language));
      await _open(tester, session, brightness, language);
      await tester.pump(const Duration(milliseconds: 100));
      expect(session.matchWindowState.enabled, isTrue);
      session.mockCollaboration.simulateHolder(other);
      session.simulateMatchWindowTakenOver(other);
      await tester.pump();
      // The toast is built in the first frame and moves in over the next ones.
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 700));
      await saveShot(tester, 'takeover-notice-taken-$name');
    }, skip: !canShoot);
  }
}
