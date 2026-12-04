import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';

import '../voice/_voice_fakes.dart';
import '_harness.dart';

/// A session of a Windows computer whose sessions the test gives by hand, and
/// that records what is chosen.
class _WinSession extends FakeRemoteSession implements SessionWindowsAccess {
  _WinSession(this._windows, {super.displays});

  WindowsSessionsState _windows;
  final _changes = StreamController<WindowsSessionsState>.broadcast();
  final List<WindowsSessionCandidate> selected = [];
  Object? selectError;
  Completer<void>? selectGate;

  @override
  WindowsSessionsState get windowsSessions => _windows;

  @override
  Stream<WindowsSessionsState> get windowsSessionChanges => _changes.stream;

  void emit(WindowsSessionsState state) {
    _windows = state;
    _changes.add(state);
  }

  @override
  Future<void> selectWindowsSession(WindowsSessionCandidate candidate) async {
    selected.add(candidate);
    await selectGate?.future;
    final error = selectError;
    if (error != null) {
      selectError = null;
      throw error;
    }
    emit(
      WindowsSessionsState(
        WindowsSessionPhase.active,
        candidates: _windows.candidates,
        current: candidate,
      ),
    );
  }
}

final _logon = DateTime(2026, 11, 20, 8, 30);

final _console = WindowsSessionCandidate(
  id: 1,
  key: 'k1',
  kind: WindowsSessionKind.console,
  connection: WindowsSessionConnection.active,
  username: r'EXAMPLE\alex',
  logonTime: _logon.toUtc(),
);
final _rdp = WindowsSessionCandidate(
  id: 2,
  key: 'k2',
  kind: WindowsSessionKind.rdp,
  connection: WindowsSessionConnection.active,
  username: 'rdptest',
  logonTime: DateTime(2026, 11, 19, 17, 5).toUtc(),
);
final _rdpGone = WindowsSessionCandidate(
  id: 3,
  key: 'k3',
  kind: WindowsSessionKind.rdp,
  connection: WindowsSessionConnection.disconnected,
  username: 'olduser',
  logonTime: DateTime(2026, 11, 18, 9).toUtc(),
);
const _loginScreen = WindowsSessionCandidate(
  id: 4,
  key: 'k4',
  kind: WindowsSessionKind.console,
  connection: WindowsSessionConnection.active,
);

WindowsSessionsState _choosing(List<WindowsSessionCandidate> candidates) =>
    WindowsSessionsState(WindowsSessionPhase.choosing, candidates: candidates);

WindowsSessionsState _on(
  WindowsSessionCandidate current,
  List<WindowsSessionCandidate> candidates, {
  WindowsSessionPhase phase = WindowsSessionPhase.active,
}) => WindowsSessionsState(phase, candidates: candidates, current: current);

Future<_WinSession> _pump(
  WidgetTester tester,
  WindowsSessionsState state, {
  Size size = const Size(1000, 600),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  FakeVoiceClient? voice,
  FakeControlSwitch? controlSwitch,
  List<RemoteDisplay>? displays,
}) async {
  final session = _WinSession(state, displays: displays);
  SessionViewState.of(session).toolbarPinned = true;
  await pumpSession(
    tester,
    SessionPage(session: session, voice: voice, controlSwitch: controlSwitch),
    size: size,
    controls: FakeWindowControls(),
    brightness: brightness,
    locale: locale,
  );
  await tester.pump();
  return session;
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

final _picker = find.byKey(const ValueKey('windows-session-picker'));
final _chip = find.byKey(const ValueKey('windows-session-chip'));
final _section = find.byKey(const ValueKey('windows-session-section'));

Finder _tile(int id) => find.byKey(ValueKey('windows-session-$id'));
Finder _item(int id) => find.byKey(ValueKey('windows-session-item-$id'));

/// Opens the display menu, the one that lists the Windows sessions.
Future<void> _openDisplayMenu(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(SessionToolbar),
      matching: find.byIcon(Icons.desktop_windows_outlined),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
}

const _twoDisplays = [
  RemoteDisplay(id: 1, name: 'Display 1', width: 1920, height: 1080, primary: true),
  RemoteDisplay(id: 2, name: 'Display 2', width: 1280, height: 720, x: 1920),
];

void main() {
  group('the first choice', () {
    testWidgets('is asked for when the connection waits for it, naming the computer', (
      tester,
    ) async {
      await _pump(tester, _choosing([_console, _rdp]));
      expect(_picker, findsOneWidget);
      expect(find.text('Choose a Windows session'), findsOneWidget);
      expect(find.textContaining('Office PC has more than one Windows session'), findsOneWidget);
    });

    testWidgets('lists each session with its type, user, state and sign-in time', (tester) async {
      await _pump(tester, _choosing([_console, _rdp]));
      expect(find.text(r'Console · EXAMPLE\alex'), findsOneWidget);
      expect(find.text('Remote Desktop · rdptest'), findsOneWidget);
      expect(find.text('Active · Signed in 2026-11-20 08:30'), findsOneWidget);
      expect(find.text('Active · Signed in 2026-11-19 17:05'), findsOneWidget);
    });

    testWidgets('names the console at the login screen as that', (tester) async {
      await _pump(tester, _choosing([_loginScreen, _rdp]));
      expect(find.text('Console (login screen)'), findsOneWidget);
      expect(find.text('Active · Nobody is signed in'), findsOneWidget);
    });

    testWidgets('lists a disconnected session greyed out, with the reason', (tester) async {
      final session = await _pump(tester, _choosing([_console, _rdpGone]));
      expect(find.text('Remote Desktop · olduser'), findsOneWidget);
      expect(find.text('Disconnected · Signed in 2026-11-18 09:00'), findsOneWidget);
      expect(find.byKey(const ValueKey('windows-session-why-3')), findsOneWidget);
      expect(find.textContaining('no picture'), findsOneWidget);
      expect(tester.widget<InkWell>(_tile(3)).onTap, isNull);
      expect(tester.widget<InkWell>(_tile(1)).onTap, isNotNull);
      await tester.tap(_tile(3));
      await _settle(tester);
      expect(session.selected, isEmpty);
      expect(_picker, findsOneWidget);
    });

    testWidgets('a lone disconnected session is still listed, so nobody is left staring', (
      tester,
    ) async {
      await _pump(tester, _choosing([_rdpGone]));
      expect(_picker, findsOneWidget);
      expect(tester.widget<InkWell>(_tile(3)).onTap, isNull);
      expect(find.byKey(const ValueKey('windows-session-disconnect')), findsOneWidget);
    });

    testWidgets('choosing one switches to it and puts the list away', (tester) async {
      final session = await _pump(tester, _choosing([_console, _rdp]));
      await tester.tap(_tile(2));
      await _settle(tester);
      expect(session.selected.single.key, 'k2');
      expect(_picker, findsNothing);
      expect(_chip, findsOneWidget);
    });

    testWidgets('shows that the choice is on its way, and takes no second one', (tester) async {
      final session = await _pump(tester, _choosing([_console, _rdp]));
      session.selectGate = Completer<void>();
      await tester.tap(_tile(2));
      await tester.pump();
      expect(
        find.descendant(of: _tile(2), matching: find.byType(CircularProgressIndicator)),
        findsOneWidget,
      );
      expect(tester.widget<InkWell>(_tile(1)).onTap, isNull);
      session.selectGate!.complete();
      await _settle(tester);
      expect(_picker, findsNothing);
    });

    final failures = <String, String>{
      'disconnected': 'That session just disconnected.',
      'stale': 'The list has changed. Choose again.',
      'rejected': 'The other side did not allow switching to that session.',
      'busy': 'A switch is already in progress. Try again in a moment.',
      'unavailable': 'That session cannot be used right now.',
      'something_else': 'Switching did not work.',
    };
    for (final MapEntry(key: code, value: words) in failures.entries) {
      testWidgets('$code is said in words, and the list stays', (tester) async {
        final session = await _pump(tester, _choosing([_console, _rdp]));
        session.selectError = KdError(code);
        await tester.tap(_tile(1));
        await _settle(tester);
        expect(find.text(words), findsOneWidget);
        expect(find.byKey(const ValueKey('windows-session-error')), findsOneWidget);
        expect(_picker, findsOneWidget);
        // The code itself is never shown.
        expect(find.text(code), findsNothing);
        // And another try is possible.
        await tester.tap(_tile(2));
        await _settle(tester);
        expect(_picker, findsNothing);
      });
    }

    testWidgets('can only be left by disconnecting', (tester) async {
      final session = await _pump(tester, _choosing([_console, _rdp]));
      expect(find.byKey(const ValueKey('windows-session-cancel')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('windows-session-disconnect')));
      await _settle(tester);
      expect(session.log, contains('close'));
    });

    testWidgets('is not asked for before it is time', (tester) async {
      await _pump(tester, const WindowsSessionsState(WindowsSessionPhase.unsupported));
      expect(_picker, findsNothing);
      expect(_chip, findsNothing);
    });

    testWidgets('comes up when the core asks, and goes when the choice is made elsewhere', (
      tester,
    ) async {
      final session = await _pump(tester, _on(_console, [_console, _rdp]));
      expect(_picker, findsNothing);
      session.emit(_choosing([_console, _rdp]));
      await _settle(tester);
      expect(_picker, findsOneWidget);
      session.emit(_on(_rdp, [_console, _rdp]));
      await _settle(tester);
      expect(_picker, findsNothing);
    });
  });

  group('switching later, from the display menu', () {
    testWidgets('the section lists the sessions, the one that is on ticked', (tester) async {
      await _pump(tester, _on(_console, [_console, _rdp]));
      await _openDisplayMenu(tester);
      expect(_section, findsOneWidget);
      expect(find.text('Windows session'), findsOneWidget);
      expect(find.text(r'Console · EXAMPLE\alex'), findsOneWidget);
      expect(find.text('Remote Desktop · rdptest'), findsOneWidget);
      expect(find.descendant(of: _item(1), matching: find.byIcon(Icons.check_rounded)), findsOneWidget);
      expect(find.descendant(of: _item(2), matching: find.byIcon(Icons.check_rounded)), findsNothing);
      expect(tester.widget<MenuItemButton>(_item(2)).onPressed, isNotNull);
    });

    testWidgets('it follows the session that is on', (tester) async {
      await _pump(tester, _on(_rdp, [_console, _rdp]));
      await _openDisplayMenu(tester);
      expect(find.descendant(of: _item(1), matching: find.byIcon(Icons.check_rounded)), findsNothing);
      expect(find.descendant(of: _item(2), matching: find.byIcon(Icons.check_rounded)), findsOneWidget);
    });

    testWidgets('it comes before the displays, which get a title of their own', (tester) async {
      await _pump(tester, _on(_console, [_console, _rdp]), displays: _twoDisplays);
      await _openDisplayMenu(tester);
      expect(find.text('Displays'), findsOneWidget);
      expect(find.byKey(const ValueKey('display-item-1')), findsOneWidget);
      final section = tester.getTopLeft(_section).dy;
      final displays = tester.getTopLeft(find.text('Displays')).dy;
      expect(section, lessThan(tester.getTopLeft(_item(1)).dy));
      expect(tester.getTopLeft(_item(2)).dy, lessThan(displays));
      expect(displays, lessThan(tester.getTopLeft(find.byKey(const ValueKey('display-item-1'))).dy));
    });

    testWidgets('a lone display is not listed next to the sessions', (tester) async {
      await _pump(tester, _on(_console, [_console, _rdp]));
      await _openDisplayMenu(tester);
      expect(find.byKey(const ValueKey('display-item-1')), findsNothing);
      expect(find.text('Displays'), findsNothing);
    });

    testWidgets('choosing another one switches to it and closes the menu', (tester) async {
      final session = await _pump(tester, _on(_console, [_console, _rdp]));
      await _openDisplayMenu(tester);
      await tester.tap(_item(2));
      await _settle(tester);
      expect(session.selected.single.key, 'k2');
      expect(_item(2), findsNothing);
      expect(_picker, findsNothing);
      expect(
        find.descendant(of: _chip, matching: find.text('Remote Desktop · rdptest')),
        findsOneWidget,
      );
    });

    testWidgets('choosing the one that is on only closes the menu', (tester) async {
      final session = await _pump(tester, _on(_console, [_console, _rdp]));
      await _openDisplayMenu(tester);
      await tester.tap(_item(1));
      await _settle(tester);
      expect(session.selected, isEmpty);
      expect(_item(1), findsNothing);
    });

    testWidgets('a disconnected session is greyed out, says why, and cannot be chosen', (
      tester,
    ) async {
      final session = await _pump(tester, _on(_console, [_console, _rdpGone]));
      await _openDisplayMenu(tester);
      expect(find.text('Remote Desktop · olduser'), findsOneWidget);
      expect(find.byKey(const ValueKey('windows-session-why-3')), findsOneWidget);
      expect(find.text('Disconnected. You can pick it again after they reconnect.'), findsOneWidget);
      expect(tester.widget<MenuItemButton>(_item(3)).onPressed, isNull);
      await tester.tap(_item(3), warnIfMissed: false);
      await _settle(tester);
      expect(session.selected, isEmpty);
      expect(_item(3), findsOneWidget);
    });

    testWidgets('a session that disconnects while the menu is open turns grey in it', (
      tester,
    ) async {
      final session = await _pump(tester, _on(_console, [_console, _rdp]));
      await _openDisplayMenu(tester);
      expect(tester.widget<MenuItemButton>(_item(2)).onPressed, isNotNull);
      expect(find.byKey(const ValueKey('windows-session-why-2')), findsNothing);
      session.emit(_on(_console, [_console, _rdp.copyDisconnected()]));
      await _settle(tester);
      expect(tester.widget<MenuItemButton>(_item(2)).onPressed, isNull);
      expect(find.byKey(const ValueKey('windows-session-why-2')), findsOneWidget);
    });

    testWidgets('the console at the login screen is listed as that', (tester) async {
      await _pump(tester, _on(_loginScreen, [_loginScreen, _rdp]));
      await _openDisplayMenu(tester);
      expect(find.text('Console (login screen)'), findsOneWidget);
      expect(tester.widget<MenuItemButton>(_item(4)).onPressed, isNotNull);
    });

    testWidgets('a choice that did not work is said in words, and nothing changes', (
      tester,
    ) async {
      final session = await _pump(tester, _on(_console, [_console, _rdp]));
      session.selectError = const KdError('rejected');
      await _openDisplayMenu(tester);
      await tester.tap(_item(2));
      await _settle(tester);
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text('The other side did not allow switching to that session.'),
        ),
        findsOneWidget,
      );
      expect(find.text('rejected'), findsNothing);
      // The list of the first choice does not come up for it.
      expect(_picker, findsNothing);
      expect(_chip, findsNothing);
      // And the next one is tried afresh.
      await _openDisplayMenu(tester);
      await tester.tap(_item(2));
      await _settle(tester);
      expect(session.selected.map((c) => c.key), ['k2', 'k2']);
      expect(_chip, findsOneWidget);
    });

    testWidgets('while a choice is on its way the row shows it and takes no other', (tester) async {
      final session = await _pump(tester, _on(_console, [_console, _rdp]));
      session.selectGate = Completer<void>();
      await _openDisplayMenu(tester);
      await tester.tap(_item(2));
      await tester.pump();
      await _openDisplayMenu(tester);
      expect(
        find.descendant(of: _item(2), matching: find.byType(CircularProgressIndicator)),
        findsOneWidget,
      );
      expect(tester.widget<MenuItemButton>(_item(1)).onPressed, isNull);
      session.selectGate!.complete();
      await _settle(tester);
    });

    testWidgets('with only one session there is no section, and no menu to open', (tester) async {
      await _pump(tester, _on(_console, [_console]));
      expect(
        find.descendant(
          of: find.byType(SessionToolbar),
          matching: find.byIcon(Icons.desktop_windows_outlined),
        ),
        findsNothing,
      );
      expect(_chip, findsNothing);
    });

    testWidgets('with only one session the display menu stays as it was', (tester) async {
      await _pump(tester, _on(_console, [_console]), displays: _twoDisplays);
      await _openDisplayMenu(tester);
      expect(_section, findsNothing);
      expect(find.text('Displays'), findsNothing);
      expect(find.byKey(const ValueKey('display-item-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('display-item-2')), findsOneWidget);
    });

    testWidgets('where the other side has no Windows sessions there is no section', (
      tester,
    ) async {
      await _pump(
        tester,
        const WindowsSessionsState(WindowsSessionPhase.unsupported),
        displays: _twoDisplays,
      );
      await _openDisplayMenu(tester);
      expect(_section, findsNothing);
      expect(find.byKey(const ValueKey('display-item-2')), findsOneWidget);
    });

    testWidgets('the "more" menu has no entry for it any more', (tester) async {
      await _pump(tester, _on(_console, [_console, _rdp]));
      await openToolbarMore(tester);
      expect(find.text('Switch Windows session'), findsNothing);
    });

    testWidgets('the menu reads in Chinese', (tester) async {
      await _pump(tester, _on(_console, [_console, _rdpGone]), locale: const Locale('zh'));
      await _openDisplayMenu(tester);
      expect(find.text('Windows 会话'), findsOneWidget);
      expect(find.text(r'控制台 · EXAMPLE\alex'), findsOneWidget);
      expect(find.text('远程桌面 · olduser'), findsOneWidget);
      expect(find.text('已断开，对方重新连接后可以再选。'), findsOneWidget);
    });
  });

  group('which session is on', () {
    testWidgets('the toolbar names a remote desktop by kind and user', (tester) async {
      await _pump(tester, _on(_rdp, [_console, _rdp]));
      expect(
        find.descendant(of: _chip, matching: find.text('Remote Desktop · rdptest')),
        findsOneWidget,
      );
      // It is in the toolbar, not in the corner of the picture.
      expect(find.ancestor(of: _chip, matching: find.byType(SessionToolbar)), findsOneWidget);
    });

    testWidgets('a domain in front of the user is left out of the label, not of the menu', (
      tester,
    ) async {
      final domainRdp = WindowsSessionCandidate(
        id: 5,
        key: 'k5',
        kind: WindowsSessionKind.rdp,
        connection: WindowsSessionConnection.active,
        username: r'EXAMPLE\bob',
        logonTime: _logon.toUtc(),
      );
      await _pump(tester, _on(domainRdp, [_console, domainRdp]));
      expect(
        find.descendant(of: _chip, matching: find.text('Remote Desktop · bob')),
        findsOneWidget,
      );
      await _openDisplayMenu(tester);
      expect(find.text(r'Remote Desktop · EXAMPLE\bob'), findsOneWidget);
    });

    testWidgets('on the console there is nothing to say', (tester) async {
      await _pump(tester, _on(_console, [_console, _rdp]));
      expect(_chip, findsNothing);
    });

    testWidgets('on the console at the login screen there is none either', (tester) async {
      await _pump(tester, _on(_loginScreen, [_loginScreen, _rdp]));
      expect(_chip, findsNothing);
    });

    testWidgets('it comes and goes with the session that is on', (tester) async {
      final session = await _pump(tester, _on(_console, [_console, _rdp]));
      expect(_chip, findsNothing);
      session.emit(_on(_rdp, [_console, _rdp]));
      await _settle(tester);
      expect(_chip, findsOneWidget);
      session.emit(_on(_console, [_console, _rdp]));
      await _settle(tester);
      expect(_chip, findsNothing);
    });

    testWidgets('pressing it opens the display menu with the sessions', (tester) async {
      await _pump(tester, _on(_rdp, [_console, _rdp]));
      expect(_section, findsNothing);
      await tester.tap(_chip);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(_section, findsOneWidget);
      expect(_picker, findsNothing);
      expect(find.descendant(of: _item(2), matching: find.byIcon(Icons.check_rounded)), findsOneWidget);
    });

    testWidgets('it is a button where there is another session to switch to', (tester) async {
      await _pump(tester, _on(_rdp, [_console, _rdp]));
      final semantics = tester.getSemantics(_chip);
      expect(semantics.flagsCollection.isButton, isTrue);
      expect(semantics.label, 'Remote Desktop · rdptest');
      expect(find.byIcon(Icons.unfold_more_rounded), findsOneWidget);
    });

    testWidgets('with nothing to switch to it only tells', (tester) async {
      await _pump(tester, _on(_rdp, [_rdp]));
      expect(_chip, findsOneWidget);
      expect(find.byIcon(Icons.unfold_more_rounded), findsNothing);
      await tester.tap(_chip);
      await _settle(tester);
      expect(_section, findsNothing);
      expect(_picker, findsNothing);
      expect(
        tester.getSemantics(_chip).flagsCollection.isButton,
        isFalse,
      );
    });

    testWidgets('there is none before one is chosen', (tester) async {
      await _pump(tester, _choosing([_console, _rdp]));
      expect(_chip, findsNothing);
    });

    testWidgets('there is none in the corner of the picture any more', (tester) async {
      await _pump(tester, _on(_rdp, [_console, _rdp]));
      expect(find.byKey(const ValueKey('windows-session-badge')), findsNothing);
      final chip = tester.getRect(_chip);
      // The toolbar is over the top edge of the window, not at the corner pills.
      expect(chip.top, lessThan(60));
    });

    testWidgets('reads in Chinese', (tester) async {
      await _pump(tester, _on(_rdp, [_console, _rdp]), locale: const Locale('zh'));
      expect(
        find.descendant(of: _chip, matching: find.text('远程桌面 · rdptest')),
        findsOneWidget,
      );
    });
  });

  group('when the picture stops', () {
    const paused = 'The other side\'s remote desktop disconnected. The picture is paused.';

    testWidgets('a remote desktop that disconnects pauses the picture, and says so', (
      tester,
    ) async {
      final session = await _pump(tester, _on(_rdp, [_console, _rdp]));
      expect(find.text(paused), findsNothing);
      session.emit(
        _on(
          _rdp.copyDisconnected(),
          [_console, _rdp.copyDisconnected()],
          phase: WindowsSessionPhase.disconnected,
        ),
      );
      await _settle(tester);
      expect(find.text(paused), findsOneWidget);
      expect(find.text('It carries on by itself when they reconnect.'), findsOneWidget);
      expect(find.descendant(of: _chip, matching: find.text('Remote Desktop · rdptest')), findsOneWidget);
      expect(find.byIcon(Icons.pause_circle_outline_rounded), findsWidgets);
      expect(tester.getSemantics(_chip).label, 'Remote Desktop · rdptest · disconnected');
      // Nothing to press: it is not asking for anything.
      expect(find.byKey(const ValueKey('session-windows-notice-disconnected')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('session-windows-notice-disconnected')),
          matching: find.byType(KdIconButton),
        ),
        findsNothing,
      );
    });

    testWidgets('and goes by itself when they reconnect', (tester) async {
      final session = await _pump(tester, _on(_rdp, [_console, _rdp]));
      session.emit(
        _on(
          _rdp.copyDisconnected(),
          [_console, _rdp.copyDisconnected()],
          phase: WindowsSessionPhase.disconnected,
        ),
      );
      await _settle(tester);
      expect(find.text(paused), findsOneWidget);
      session.emit(_on(_rdp, [_console, _rdp]));
      await _settle(tester);
      expect(find.text(paused), findsNothing);
      expect(tester.getSemantics(_chip).label, 'Remote Desktop · rdptest');
    });

    testWidgets('a desktop that is being made ready says so', (tester) async {
      final session = await _pump(tester, _on(_console, [_console, _rdp]));
      session.emit(_on(_rdp, [_console, _rdp], phase: WindowsSessionPhase.unavailable));
      await _settle(tester);
      expect(find.text("Getting that session's desktop ready…"), findsOneWidget);
      session.emit(_on(_rdp, [_console, _rdp]));
      await _settle(tester);
      expect(find.text("Getting that session's desktop ready…"), findsNothing);
    });

    testWidgets('a session that ended says why, and offers to connect again', (tester) async {
      final session = await _pump(tester, _on(_rdp, [_console, _rdp]));
      session.emitState(
        const SessionState(SessionStateKind.closed, closeReason: KdErrorCode.windowsSessionEnded),
      );
      await _settle(tester);
      expect(find.text('The Windows session you chose has ended.'), findsOneWidget);
      expect(find.textContaining('Connect again to choose a session'), findsOneWidget);
      expect(find.text('Reconnect'), findsOneWidget);
      // Never the code.
      expect(find.textContaining('windows_session_ended'), findsNothing);
    });

    testWidgets('the end reason reads in Chinese', (tester) async {
      final session = await _pump(
        tester,
        _on(_rdp, [_console, _rdp]),
        locale: const Locale('zh'),
      );
      session.emitState(
        const SessionState(SessionStateKind.closed, closeReason: KdErrorCode.windowsSessionEnded),
      );
      await _settle(tester);
      expect(find.text('你选择的 Windows 会话已经结束。'), findsOneWidget);
    });
  });

  group('what a remote desktop cannot do', () {
    final micButton = find.byKey(const ValueKey('voice-toolbar-start'));

    testWidgets('voice is greyed out in a remote desktop, and says why', (tester) async {
      final client = FakeVoiceClient();
      client.sessions[(false, 'fake-1')] = FakeVoiceSession();
      await _pump(tester, _on(_rdp, [_console, _rdp]), voice: client);
      final button = tester.widget<KdIconButton>(micButton);
      expect(button.onPressed, isNull);
      expect(button.tooltip, contains('Voice calls do not work in a Remote Desktop session'));
      expect(client.sessions[(false, 'fake-1')]!.log, isEmpty);
    });

    testWidgets('voice is greyed out at the login screen, with its own reason', (tester) async {
      final client = FakeVoiceClient();
      client.sessions[(false, 'fake-1')] = FakeVoiceSession();
      await _pump(tester, _on(_loginScreen, [_loginScreen, _rdp]), voice: client);
      final button = tester.widget<KdIconButton>(micButton);
      expect(button.onPressed, isNull);
      expect(button.tooltip, contains('sign-in screen'));
    });

    testWidgets('voice works in a console session where somebody is signed in', (tester) async {
      final client = FakeVoiceClient();
      client.sessions[(false, 'fake-1')] = FakeVoiceSession();
      await _pump(tester, _on(_console, [_console, _rdp]), voice: client);
      expect(tester.widget<KdIconButton>(micButton).onPressed, isNotNull);
    });

    testWidgets('voice comes back when the person switches to the console', (tester) async {
      final client = FakeVoiceClient();
      client.sessions[(false, 'fake-1')] = FakeVoiceSession();
      final session = await _pump(tester, _on(_rdp, [_console, _rdp]), voice: client);
      expect(tester.widget<KdIconButton>(micButton).onPressed, isNull);
      session.emit(_on(_console, [_console, _rdp]));
      await _settle(tester);
      expect(tester.widget<KdIconButton>(micButton).onPressed, isNotNull);
    });

    testWidgets('swapping the control direction is greyed out, says why, and asks for nothing', (
      tester,
    ) async {
      final swap = FakeControlSwitch();
      await _pump(tester, _on(_rdp, [_console, _rdp]), controlSwitch: swap);
      await openToolbarMore(tester);
      const entry = 'Swap control direction';
      expect(
        tester.widget<MenuItemButton>(find.widgetWithText(MenuItemButton, entry)).onPressed,
        isNull,
      );
      const why =
          'Swapping who controls whom does not work in a Remote Desktop session. Switch to the console session first.';
      final tip = tester.widget<Tooltip>(
        find.ancestor(
          of: find.widgetWithText(MenuItemButton, entry),
          matching: find.byType(Tooltip),
        ),
      );
      expect(tip.message, why);
      await tester.tap(find.text(entry));
      await tester.pump();
      expect(find.descendant(of: find.byType(SnackBar), matching: find.text(why)), findsOneWidget);
      expect(swap.requests, isEmpty);
    });

    testWidgets('swapping is possible in a console session', (tester) async {
      final swap = FakeControlSwitch();
      await _pump(tester, _on(_console, [_console, _rdp]), controlSwitch: swap);
      await openToolbarMore(tester);
      expect(
        tester
            .widget<MenuItemButton>(find.widgetWithText(MenuItemButton, 'Swap control direction'))
            .onPressed,
        isNotNull,
      );
    });
  });

  group('layout', () {
    final all = [_console, _rdp, _rdpGone, _loginScreen];
    for (final (name, size) in [
      ('480 wide', const Size(480, 640)),
      ('320x568', const Size(320, 568)),
    ]) {
      for (final (brightness, locale) in [
        (Brightness.light, const Locale('en')),
        (Brightness.dark, const Locale('zh')),
      ]) {
        testWidgets('the list, the chip, the menu and the notices fit in $name, ${brightness.name}', (
          tester,
        ) async {
          final session = await _pump(
            tester,
            _choosing(all),
            size: size,
            brightness: brightness,
            locale: locale,
          );
          expect(_picker, findsOneWidget);
          session.emit(_on(_rdp, all));
          await _settle(tester);
          await _openDisplayMenu(tester);
          await tester.tapAt(const Offset(2, 2));
          await _settle(tester);
          session.emit(_on(_rdp.copyDisconnected(), all, phase: WindowsSessionPhase.disconnected));
          await _settle(tester);
          session.emit(_on(_rdp, all, phase: WindowsSessionPhase.unavailable));
          await _settle(tester);
          expect(tester.takeException(), isNull);
        });
      }
    }
  });
}

extension on WindowsSessionCandidate {
  WindowsSessionCandidate copyDisconnected() => WindowsSessionCandidate(
    id: id,
    key: key,
    kind: kind,
    connection: WindowsSessionConnection.disconnected,
    username: username,
    logonTime: logonTime,
  );
}
