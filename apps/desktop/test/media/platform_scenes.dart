import 'dart:ui';

import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';

import 'recorder.dart';
import 'remote_desktop_scenes.dart' show openDemoSession;
import 'scene_support.dart';

/// The desktop app in a session, as one still of the platforms picture.
void registerPlatformScenes() {
  mediaScene(
    'platform-desktop',
    const MediaSpec(
      size: kLaptopWindow,
      pixelRatio: 1.2,
      fps: 2,
      duration: Duration(milliseconds: 3000),
      posterAt: Duration(milliseconds: 2500),
    ),
    (run) async {
      final client = await run.startClient(DevicePlatform.macos);
      await mountDesktop(run, await desktopShell(client, kLaptopWindow));
      final session = await openDemoSession(run, client, DevicePlatform.windows);
      SessionViewState.of(session).toolbarPinned = true;
      run.beforeFrame = session.debugRenderFrame;
      final desktop = DemoLayout(const Size(1920, 1080), DevicePlatform.windows, 0);
      await run.tester.pump();
      await run.place(remotePoint(run.tester, desktop.fileTile(2).center));
      await run.wait(const Duration(milliseconds: 600));
      await run.clickAtPoint(remotePoint(run.tester, desktop.fileTile(1).center));
    },
  );
}
