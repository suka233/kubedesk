import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';

import '../voice/_voice_fakes.dart';
import '_harness.dart';

/// A session of a Windows computer whose sessions the test gives by hand, and
/// that records what is chosen.
class _WinSession extends FakeRemoteSession implements SessionWindowsAccess {
  _WinSession(this._windows);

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
}) async {
  final session = _WinSession(state);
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
final _badge = find.byKey(const ValueKey('windows-session-badge'));
const _menuEntry = 'Switch Windows session';

Finder _tile(int id) => find.byKey(ValueKey('windows-session-$id'));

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
      expect(_badge, findsOneWidget);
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
      expect(_badge, findsNothing);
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

  group('switching later', () {
    testWidgets('the entry is there only while there is more than one session', (tester) async {
      await _pump(tester, _on(_console, [_console]));
      await openToolbarMore(tester);
      expect(find.text(_menuEntry), findsNothing);
    });

    testWidgets('the entry is not there where the other side has no sessions to pick', (
      tester,
    ) async {
      await _pump(tester, const WindowsSessionsState(WindowsSessionPhase.unsupported));
      await openToolbarMore(tester);
      expect(find.text(_menuEntry), findsNothing);
    });

    testWidgets('the entry opens the list, marks the current one and can be cancelled', (
      tester,
    ) async {
      await _pump(tester, _on(_console, [_console, _rdp]));
      await chooseFromToolbarMore(tester, _menuEntry);
      await _settle(tester);
      expect(_picker, findsOneWidget);
      expect(find.text('Switch Windows session'), findsOneWidget);
      expect(find.textContaining('Choose another Windows session on Office PC'), findsOneWidget);
      expect(
        find.descendant(of: _tile(1), matching: find.text('Current')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('windows-session-cancel')));
      await _settle(tester);
      expect(_picker, findsNothing);
    });

    testWidgets('choosing another one switches and closes the list', (tester) async {
      final session = await _pump(tester, _on(_console, [_console, _rdp]));
      await chooseFromToolbarMore(tester, _menuEntry);
      await _settle(tester);
      await tester.tap(_tile(2));
      await _settle(tester);
      expect(session.selected.single.key, 'k2');
      expect(_picker, findsNothing);
      expect(find.text('Remote Desktop · rdptest'), findsOneWidget);
    });

    testWidgets('choosing the one that is on only closes the list', (tester) async {
      final session = await _pump(tester, _on(_console, [_console, _rdp]));
      await chooseFromToolbarMore(tester, _menuEntry);
      await _settle(tester);
      await tester.tap(_tile(1));
      await _settle(tester);
      expect(session.selected, isEmpty);
      expect(_picker, findsNothing);
    });

    testWidgets('a session that disconnects while the list is up turns grey in it', (tester) async {
      final session = await _pump(tester, _on(_console, [_console, _rdp]));
      await chooseFromToolbarMore(tester, _menuEntry);
      await _settle(tester);
      expect(tester.widget<InkWell>(_tile(2)).onTap, isNotNull);
      session.emit(_on(_console, [_console, _rdp.copyDisconnected()]));
      await _settle(tester);
      expect(tester.widget<InkWell>(_tile(2)).onTap, isNull);
      expect(find.byKey(const ValueKey('windows-session-why-2')), findsOneWidget);
      await tester.tap(_tile(2));
      await _settle(tester);
      expect(session.selected, isEmpty);
    });
  });

  group('which session is on', () {
    testWidgets('the badge says the kind and the user', (tester) async {
      await _pump(tester, _on(_rdp, [_console, _rdp]));
      expect(
        find.descendant(of: _badge, matching: find.text('Remote Desktop · rdptest')),
        findsOneWidget,
      );
    });

    testWidgets('the badge says "login screen" for the console nobody signed in on', (
      tester,
    ) async {
      await _pump(tester, _on(_loginScreen, [_loginScreen, _rdp]));
      expect(
        find.descendant(of: _badge, matching: find.text('Console (login screen)')),
        findsOneWidget,
      );
    });

    testWidgets('pressing the badge opens the list when there is another session', (
      tester,
    ) async {
      await _pump(tester, _on(_console, [_console, _rdp]));
      await tester.tap(_badge);
      await _settle(tester);
      expect(_picker, findsOneWidget);
    });

    testWidgets('with only one session the badge just tells', (tester) async {
      await _pump(tester, _on(_console, [_console]));
      expect(_badge, findsOneWidget);
      await tester.tap(_badge);
      await _settle(tester);
      expect(_picker, findsNothing);
    });

    testWidgets('there is no badge before one is chosen', (tester) async {
      await _pump(tester, _choosing([_console, _rdp]));
      expect(_badge, findsNothing);
    });

    testWidgets('reads in Chinese', (tester) async {
      await _pump(tester, _on(_rdp, [_console, _rdp]), locale: const Locale('zh'));
      expect(
        find.descendant(of: _badge, matching: find.text('远程桌面 · rdptest')),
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
      expect(
        find.descendant(of: _badge, matching: find.text('Remote Desktop · rdptest · disconnected')),
        findsOneWidget,
      );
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
      expect(
        find.descendant(of: _badge, matching: find.text('Remote Desktop · rdptest')),
        findsOneWidget,
      );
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
        testWidgets('the list, the badge and the notices fit in $name, ${brightness.name}', (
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
