// Renders reference images of the Windows session section of the display menu,
// the label of the session in the toolbar, the context menu of a tab and the
// pinned tabs. Each in both languages and both brightnesses. It only runs when
// KD_SHOT_DIR names a folder to write them to, and needs a system font with
// Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/shell/tab_pin_memory.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/window_shell.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../features/session/_harness.dart' show FakeRemoteSession, FakeWindowControls;
import '../windowing/fake_window_host.dart';
import '_shot_support.dart';

final _console = WindowsSessionCandidate(
  id: 1,
  key: 'k1',
  kind: WindowsSessionKind.console,
  connection: WindowsSessionConnection.active,
  username: r'EXAMPLE\alex',
  logonTime: DateTime.utc(2026, 11, 20, 8, 30),
);
final _rdp = WindowsSessionCandidate(
  id: 2,
  key: 'k2',
  kind: WindowsSessionKind.rdp,
  connection: WindowsSessionConnection.active,
  username: r'EXAMPLE\sam',
  logonTime: DateTime.utc(2026, 11, 19, 17, 5),
);
final _rdpGone = WindowsSessionCandidate(
  id: 3,
  key: 'k3',
  kind: WindowsSessionKind.rdp,
  connection: WindowsSessionConnection.disconnected,
  username: r'EXAMPLE\olduser',
  logonTime: DateTime.utc(2026, 11, 18, 9),
);

WindowsSessionsState _on(
  WindowsSessionCandidate current, {
  WindowsSessionPhase phase = WindowsSessionPhase.active,
  List<WindowsSessionCandidate>? all,
}) => WindowsSessionsState(phase, candidates: all ?? [_console, _rdp, _rdpGone], current: current);

/// A Windows computer with several sessions, which the picture of the mock
/// follows.
class _WindowsDesk extends MockRemoteSession {
  _WindowsDesk(this._state)
    : super(
        options: const MockOptions.test(platform: DevicePlatform.windows, multiDisplay: true),
        sessionId: 'shot-win',
        peerId: '482 113 906',
        peerName: 'Office PC',
        peerPlatform: DevicePlatform.windows,
      );

  WindowsSessionsState _state;
  final _changes = StreamController<WindowsSessionsState>.broadcast();

  @override
  WindowsSessionsState get windowsSessions => _state;
  @override
  Stream<WindowsSessionsState> get windowsSessionChanges => _changes.stream;

  void show(WindowsSessionsState next) {
    _state = next;
    _changes.add(next);
  }
}

Future<void> _pumpSession(
  WidgetTester tester,
  RemoteSession session, {
  required Brightness brightness,
  required Locale locale,
}) async {
  shotSize(tester, const Size(1100, 640));
  tester.view.display.size = const Size(3024, 1964);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    shotApp(
      WindowScope(controls: FakeWindowControls(), child: SessionPage(session: session)),
      brightness: brightness,
      locale: locale,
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

/// A window with the tabs of [sessions]: the one at [front] in front, the
/// ones named in [pinned] pinned.
Future<(Workspace, List<TabState>)> _pumpWindow(
  WidgetTester tester,
  List<RemoteSession> sessions, {
  required Brightness brightness,
  required Locale locale,
  Set<int> pinned = const {},
  int front = 0,
  Size size = const Size(1100, 560),
  TabBarPosition position = TabBarPosition.top,
}) async {
  TabPinMemory.instance = null;
  final host = FakeWindowHost()
    ..addWindow(0, Offset.zero & size, kind: WindowKind.main);
  final workspace = Workspace(host: host);
  Workspace.instance = workspace;
  await tester.runAsync(workspace.init);
  final tabs = [for (final s in sessions) workspace.openSession(s)];
  for (final i in pinned) {
    workspace.setPinned(tabs[i].id, true);
  }
  workspace.activateTab(tabs[front].id);
  shotSize(tester, size);
  await tester.pumpWidget(
    shotApp(
      WindowScope(
        controls: workspace.mainWindow.controls,
        child: WindowShell(
          workspace: workspace,
          window: workspace.mainWindow,
          tabBarPosition: position,
          tabBuilder: (context, tab) => tab.kind == TabKind.home
              ? const SizedBox.expand()
              : SessionPage(session: tab.session!),
        ),
      ),
      brightness: brightness,
      locale: locale,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return (workspace, tabs);
}

MockRemoteSession _mock(String id, String name, DevicePlatform platform, String peer) =>
    MockRemoteSession(
      options: const MockOptions.test(),
      sessionId: id,
      peerId: peer,
      peerName: name,
      peerPlatform: platform,
    );

Future<void> _rightClick(WidgetTester tester, String title) async {
  await tester.tap(find.text(title), buttons: kSecondaryButton);
  // A tab that is still connecting pulses for ever: no settling.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  setUpAll(loadShotFonts);
  tearDown(() => TabPinMemory.instance = null);

  for (final (name, locale) in const [('en', Locale('en')), ('zh', Locale('zh'))]) {
    for (final brightness in Brightness.values) {
      final look = '$name-${brightness.name}';

      testWidgets('display menu with the Windows sessions ($look)', (tester) async {
        final s = _WindowsDesk(_on(_rdp));
        addTearDown(s.close);
        await _pumpSession(tester, s, brightness: brightness, locale: locale);
        await _openDisplayMenu(tester);
        await saveShot(tester, 'session-menu-$look');
      }, skip: !canShoot);

      testWidgets('display menu on the console ($look)', (tester) async {
        final s = _WindowsDesk(_on(_console));
        addTearDown(s.close);
        await _pumpSession(tester, s, brightness: brightness, locale: locale);
        await _openDisplayMenu(tester);
        await saveShot(tester, 'session-menu-console-$look');
      }, skip: !canShoot);

      testWidgets('the session in the toolbar ($look)', (tester) async {
        final s = _WindowsDesk(_on(_rdp));
        addTearDown(s.close);
        await _pumpSession(tester, s, brightness: brightness, locale: locale);
        await saveShot(tester, 'session-chip-$look');
      }, skip: !canShoot);

      testWidgets('the session in the toolbar while it is disconnected ($look)', (tester) async {
        final s = _WindowsDesk(_on(_rdp));
        addTearDown(s.close);
        await _pumpSession(tester, s, brightness: brightness, locale: locale);
        final gone = WindowsSessionCandidate(
          id: _rdp.id,
          key: _rdp.key,
          kind: _rdp.kind,
          connection: WindowsSessionConnection.disconnected,
          username: _rdp.username,
          logonTime: _rdp.logonTime,
        );
        s.show(
          _on(gone, phase: WindowsSessionPhase.disconnected, all: [_console, gone, _rdpGone]),
        );
        // The notice fades in over a few frames.
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 150));
        }
        await saveShot(tester, 'session-chip-paused-$look');
      }, skip: !canShoot);

      testWidgets('the context menu of a tab ($look)', (tester) async {
        final sessions = [
          _mock('s1', 'Design MacBook', DevicePlatform.macos, '482 113 906'),
          _mock('s2', 'Office PC', DevicePlatform.windows, '519 204 377'),
          _mock('s3', 'Build server', DevicePlatform.linux, '703 662 018'),
          _mock('s4', 'Home NAS', DevicePlatform.linux, '264 905 441'),
        ];
        addTearDown(() => [for (final s in sessions) s.close()]);
        await _pumpWindow(
          tester,
          sessions,
          brightness: brightness,
          locale: locale,
          pinned: const {0},
          front: 2,
        );
        await _rightClick(tester, 'Build server');
        await saveShot(tester, 'tab-menu-$look');
      }, skip: !canShoot);

      testWidgets('the context menu of a pinned tab ($look)', (tester) async {
        final sessions = [
          _mock('s1', 'Design MacBook', DevicePlatform.macos, '482 113 906'),
          _mock('s2', 'Office PC', DevicePlatform.windows, '519 204 377'),
          _mock('s3', 'Build server', DevicePlatform.linux, '703 662 018'),
        ];
        addTearDown(() => [for (final s in sessions) s.close()]);
        await _pumpWindow(
          tester,
          sessions,
          brightness: brightness,
          locale: locale,
          pinned: const {0, 1},
        );
        await _rightClick(tester, 'Design MacBook');
        await saveShot(tester, 'tab-menu-pinned-$look');
      }, skip: !canShoot);

      testWidgets('the context menu of a session that is still connecting ($look)', (tester) async {
        final connecting = FakeRemoteSession(
          state: const SessionState(SessionStateKind.authenticating),
          peerName: 'Office PC',
        );
        final sessions = [
          _mock('s1', 'Design MacBook', DevicePlatform.macos, '482 113 906'),
          connecting,
        ];
        addTearDown(sessions.first.close);
        await _pumpWindow(tester, sessions, brightness: brightness, locale: locale, front: 1);
        await _rightClick(tester, 'Office PC');
        await saveShot(tester, 'tab-menu-connecting-$look');
      }, skip: !canShoot);

      testWidgets('pinned tabs in the strip ($look)', (tester) async {
        final sessions = [
          _mock('s1', 'Design MacBook', DevicePlatform.macos, '482 113 906'),
          _mock('s2', 'Office PC', DevicePlatform.windows, '519 204 377'),
          _mock('s3', 'Build server', DevicePlatform.linux, '703 662 018'),
          _mock('s4', 'Home NAS', DevicePlatform.linux, '264 905 441'),
          _mock('s5', 'Front desk', DevicePlatform.windows, '338 019 552'),
        ];
        addTearDown(() => [for (final s in sessions) s.close()]);
        await _pumpWindow(
          tester,
          sessions,
          brightness: brightness,
          locale: locale,
          pinned: const {1, 3},
          front: 1,
        );
        await saveShot(tester, 'tab-pinned-$look');
      }, skip: !canShoot);

      testWidgets('pinned tabs in a vertical strip ($look)', (tester) async {
        final sessions = [
          _mock('s1', 'Design MacBook', DevicePlatform.macos, '482 113 906'),
          _mock('s2', 'Office PC', DevicePlatform.windows, '519 204 377'),
          _mock('s3', 'Build server', DevicePlatform.linux, '703 662 018'),
        ];
        addTearDown(() => [for (final s in sessions) s.close()]);
        await _pumpWindow(
          tester,
          sessions,
          brightness: brightness,
          locale: locale,
          pinned: const {2},
          front: 0,
          position: TabBarPosition.left,
          size: const Size(900, 480),
        );
        await saveShot(tester, 'tab-pinned-vertical-$look');
      }, skip: !canShoot);
    }
  }
}
