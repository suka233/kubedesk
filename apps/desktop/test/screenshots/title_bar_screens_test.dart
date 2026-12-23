// Draws the title bar of the windows, and in it the sign that somebody controls this computer.
// Only runs when KD_SHOT_DIR names a folder to write the PNGs to (see _shot_support.dart).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/host/host_control_pill.dart';
import 'package:kubedesk_desktop/features/host/host_coordinator.dart';
import 'package:kubedesk_desktop/util/second_clock.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/window_shell.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../features/host/_host_harness.dart';
import '../windowing/pump.dart';
import '../windowing/test_session.dart';
import '_shot_support.dart';

/// Stands for the picture of the other computer.
const _picture = DecoratedBox(
  decoration: BoxDecoration(
    gradient: LinearGradient(colors: [Color(0xFF2F5D8C), Color(0xFF7FA7C9)]),
  ),
  child: SizedBox.expand(),
);

void main() {
  setUpAll(loadShotFonts);

  for (final (look, locale, brightness) in [
    ('en-light', const Locale('en'), Brightness.light),
    ('zh-dark', const Locale('zh'), Brightness.dark),
    ('zh-light', const Locale('zh'), Brightness.light),
  ]) {
    Future<HostEnv> show(
      WidgetTester tester, {
      int controllers = 1,
      int tabs = 2,
      bool home = false,
      bool app = false,
      bool fullscreen = false,
      bool highContrast = false,
      TabBarPosition position = TabBarPosition.top,
      WindowCapabilities? caps,
      Size size = const Size(1100, 700),
    }) async {
      shotSize(tester, size);
      final env = await HostEnv.create(tester, caps: caps);
      SecondClock.source = () => DateTime.now().add(const Duration(hours: 21, minutes: 7));
      addTearDown(() => SecondClock.source = DateTime.now);
      for (var i = 0; i < controllers; i++) {
        env.client.simulateHostSession(controllerName: ['Alice Chen', 'Studio Mac'][i % 2]);
      }
      final ws = env.workspace;
      for (var i = 0; i < tabs; i++) {
        ws.openSession(TestSession('$i', peerName: ['Office PC', 'Build server'][i % 2]));
      }
      var window = ws.mainWindow;
      if (app) {
        final session = TestSession('app');
        ws.openSession(session);
        await ws.openAppViewWindow(session, title: 'Calculator · Office PC', onClose: () {});
        window = ws.windowOfTab(Workspace.appViewTabId(session))!;
      }
      if (home) ws.activateTab(ws.mainWindow.tabs.first.id);
      window.fullscreen.value = fullscreen;
      if (highContrast) {
        tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
          highContrast: true,
        );
        addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      }
      await tester.pumpWidget(
        shotApp(
          WindowScope(
            controls: window.controls,
            child: WindowShell(
              workspace: ws,
              window: window,
              tabBarPosition: position,
              tabBuilder: (context, tab) => home && tab.isHome ? const HomePage() : _picture,
              controlNoteBuilder: (context, place) => HostControlPill(place: place),
            ),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pump(const Duration(seconds: 5));
      return env;
    }

    testWidgets('home ($look)', (tester) async {
      await show(tester, home: true);
      await saveShot(tester, 'home-$look');
    }, skip: !canShoot);

    testWidgets('who is connected ($look)', (tester) async {
      final env = await show(tester, controllers: 2);
      final coordinator = HostCoordinator(client: env.client, workspace: env.workspace)..start();
      addTearDown(coordinator.dispose);
      env.host.emit(const TitleBarButtonChanged(0, TitleBarButton.close));
      env.client.simulateHostChatMessage(env.client.currentHostSessions.first.sessionId, 'Hi');
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.byKey(const ValueKey('host-pill')));
      await tester.pumpAndSettle();
      await saveShot(tester, 'details-$look');
    }, skip: !canShoot);

    testWidgets('a window without the focus ($look)', (tester) async {
      final env = await show(tester);
      env.host
        ..emit(const WindowFocusChanged(0, false))
        ..emit(const WindowStateChanged(0, RemoteAppWindowState.maximized));
      await tester.pump();
      await saveShot(tester, 'unfocused-maximized-$look');
    }, skip: !canShoot);

    testWidgets('tabs at the side ($look)', (tester) async {
      await show(tester, position: TabBarPosition.left);
      await saveShot(tester, 'side-$look');
    }, skip: !canShoot);

    testWidgets('one app in a window ($look)', (tester) async {
      final env = await show(tester, app: true, size: const Size(720, 480));
      env.host.emit(const TitleBarButtonChanged(1, TitleBarButton.maximize));
      await tester.pump();
      await saveShot(tester, 'app-$look');
    }, skip: !canShoot);

    testWidgets('full screen ($look)', (tester) async {
      await show(tester, controllers: 2, fullscreen: true);
      await saveShot(tester, 'fullscreen-$look');
    }, skip: !canShoot);

    testWidgets('many tabs in a narrow window ($look)', (tester) async {
      await show(tester, tabs: 8, controllers: 2, size: const Size(640, 420));
      await saveShot(tester, 'narrow-$look');
    }, skip: !canShoot);

    testWidgets('high contrast ($look)', (tester) async {
      final env = await show(tester, highContrast: true);
      env.host.emit(const TitleBarButtonChanged(0, TitleBarButton.minimize));
      await tester.pump();
      await saveShot(tester, 'high-contrast-$look');
    }, skip: !canShoot);

    testWidgets('macOS ($look)', (tester) async {
      await show(tester, caps: macChrome);
      await saveShot(tester, 'macos-$look');
    }, skip: !canShoot);

    testWidgets('Linux ($look)', (tester) async {
      const caps = WindowCapabilities(platform: 'linux', multiView: true);
      await show(tester, caps: caps, app: true, size: const Size(720, 480));
      await saveShot(tester, 'linux-app-$look');
    }, skip: !canShoot);
  }
}
