import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_match_window.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/shell/match_window_memory.dart';

import '_harness.dart';

/// The window of a view whose monitor the engine has not listed. Windows names
/// the monitor a window is on by its handle, and the list of monitors is
/// refreshed on its own schedule, so for a while the handle can be one that is
/// not in the list. Asking such a view for its display fails with a null check,
/// as the engine's own lookup does.
class _UnlistedMonitorView extends TestFlutterView {
  _UnlistedMonitorView(TestFlutterView view)
    : super(view: view, platformDispatcher: view.platformDispatcher, display: view.display);

  @override
  TestDisplay get display {
    final listed = <int, TestDisplay>{};
    return listed[0]!;
  }
}

class _Mac extends MockRemoteSession {
  _Mac()
    : super(
        options: const MockOptions.test(remoteVirtualDisplays: true),
        sessionId: 'mac-1',
        peerId: 'office-mac',
        peerName: 'Office Mac',
        peerPlatform: DevicePlatform.macos,
      );

  final started = <MatchWindowSize>[];

  @override
  Future<MatchedDisplay> startMatchWindow(MatchWindowSize size) {
    started.add(size);
    return super.startMatchWindow(size);
  }
}

/// Pumps the page of [session] in a window whose monitor is not listed.
Future<void> _pumpOnUnlistedMonitor(WidgetTester tester, RemoteSession session) async {
  tester.view
    ..physicalSize = const Size(1000, 600)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    View(
      view: _UnlistedMonitorView(tester.view),
      child: SessionHarness(
        controls: FakeWindowControls(),
        child: SessionPage(session: session),
      ),
    ),
    wrapWithView: false,
  );
  await tester.pump();
  SessionViewState.of(session).toolbarPinned = true;
  await tester.pump();
  await tester.pump();
}

void main() {
  tearDown(() => MatchWindowMemory.instance = null);

  testWidgets('the toolbar is built while the window is on a monitor the engine has not listed', (
    tester,
  ) async {
    final s = _Mac();
    addTearDown(s.close);
    await _pumpOnUnlistedMonitor(tester, s);
    expect(tester.takeException(), isNull);
    // Not the grey box a failed build leaves in a release build.
    expect(find.byType(ErrorWidget), findsNothing);
    for (final icon in [
      Icons.desktop_windows_outlined,
      Icons.fit_screen_outlined,
      Icons.speed_rounded,
      Icons.more_horiz_rounded,
      Icons.power_settings_new_rounded,
    ]) {
      expect(
        find.descendant(of: find.byType(SessionToolbar), matching: find.byIcon(icon)),
        findsOneWidget,
        reason: '$icon',
      );
    }
  });

  testWidgets('matching the window still starts there, within the size of the window', (
    tester,
  ) async {
    MatchWindowMemory.instance = MatchWindowMemory(
      initial: {'office-mac': const MatchWindowChoice(on: true)},
    );
    final s = _Mac();
    addTearDown(s.close);
    await _pumpOnUnlistedMonitor(tester, s);
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
    // The other computer is asked. Without the screen the limit is the window.
    final size = s.started.single;
    expect((size.width, size.height), (1000, 600));
    expect((size.maxWidth, size.maxHeight), (1000, 600));
    expect(s.matchWindowState.enabled, isTrue);
    // The size is still followed once the window changes.
    tester.view.physicalSize = const Size(1200, 700);
    await tester.pump();
    await tester.pump(kMatchWindowDebounce + const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
  });
}
