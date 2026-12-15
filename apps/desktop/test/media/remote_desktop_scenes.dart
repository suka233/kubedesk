import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import 'recorder.dart';
import 'scene_support.dart';

/// Scenes for the website slot `remote-desktop`.
void registerRemoteDesktopScenes() {
  mediaScene(
    'remote-desktop',
    const MediaSpec(
      size: kLaptopWindow,
      pixelRatio: 8 / 7,
      fps: 15,
      duration: Duration(seconds: 20),
      posterAt: Duration(milliseconds: 7400),
    ),
    _remoteDesktop,
  );
}

/// A demo client whose transfers stay where they are until the script moves
/// them on, so that the progress of a copy can be seen.
Future<MockKubeDeskClient> startHeldClient(
  MediaRecorder run,
  DevicePlatform platform, {
  bool remoteVirtualDisplays = false,
  bool multiDisplay = true,
  int rasterScale = 1,
  MockAppViewOptions appView = const MockAppViewOptions(),
}) async {
  final base = run.demoOptions(platform);
  final options = MockOptions.demo(
    platform: platform,
    chinese: run.locale.languageCode == 'zh',
    dark: run.dark,
    elapsed: () => run.elapsed,
    fontFamily: base.demoData!.fontFamily,
    holdTransfers: true,
    remoteVirtualDisplays: remoteVirtualDisplays,
    multiDisplay: multiDisplay,
    rasterScale: rasterScale,
    appView: appView,
  );
  final client = MockKubeDeskClient(options: options);
  KubeDeskClient.instance = client;
  addTearDown(client.dispose);
  final starting = client.start(dataDir: '.');
  await run.tester.pump(options.stepDelay);
  await starting;
  return client;
}

/// Connects to the demo device of [platform] and opens it in a tab, letting
/// the simulated clock run until the connection is there.
Future<MockRemoteSession> openDemoSession(
  MediaRecorder run,
  MockKubeDeskClient client,
  DevicePlatform platform,
) async {
  MockRemoteSession? session;
  unawaited(openSession(client, platform).then((opened) => session = opened));
  for (var i = 0; i < 50 && session == null; i++) {
    await run.tester.pump(const Duration(milliseconds: 100));
  }
  return session!;
}

Finder _toolbarIcon(IconData icon) =>
    find.descendant(of: find.byType(SessionToolbar), matching: find.byIcon(icon));

Future<void> _remoteDesktop(MediaRecorder run) async {
  final zh = run.locale.languageCode == 'zh';
  final client = await startHeldClient(run, DevicePlatform.macos);
  await mountDesktop(run, await desktopShell(client, kLaptopWindow));

  final front = await openDemoSession(run, client, DevicePlatform.windows);
  final frontTab = Workspace.instance.mainWindow.activeTabId!;
  // A second computer in another tab.
  final server = MockRemoteSession(
    options: client.options,
    sessionId: 'media-server',
    peerId: MockDemo.server.id,
    peerName: zh ? MockDemo.server.zh : MockDemo.server.en,
    peerPlatform: DevicePlatform.linux,
    viewerName: zh ? MockDemo.mia.zh : MockDemo.mia.en,
  );
  addTearDown(server.close);
  Workspace.instance.openSession(server);
  SessionViewState.of(server).toolbarPinned = true;
  Workspace.instance.activateTab(frontTab);
  SessionViewState.of(front)
    ..toolbarPinned = true
    ..filesHeight = 400;
  run.beforeFrame = () {
    front.debugRenderFrame();
    server.debugRenderFrame();
  };
  await run.tester.pump();
  await run.wait(const Duration(milliseconds: 500));

  // All displays at once, then one of them alone.
  const quick = Duration(milliseconds: 500);
  const settle = Duration(milliseconds: 200);
  await run.place(const Offset(700, 300));
  final displays = _toolbarIcon(Icons.desktop_windows_outlined);
  await run.clickOn(displays, travel: const Duration(milliseconds: 700), settle: settle);
  await run.wait(const Duration(milliseconds: 300));
  await run.clickOn(
    find.byKey(const ValueKey('display-menu-tiled')),
    travel: quick,
    settle: settle,
  );
  await run.wait(const Duration(milliseconds: 1200));
  await run.moveToPoint(const Offset(860, 400), duration: const Duration(milliseconds: 700));
  await run.wait(const Duration(milliseconds: 200));
  await run.clickOn(displays, travel: const Duration(milliseconds: 600), settle: settle);
  await run.wait(const Duration(milliseconds: 200));
  await run.clickOn(find.byKey(const ValueKey('display-item-2')), travel: quick, settle: settle);
  await run.wait(const Duration(milliseconds: 1200));

  // Another computer in a tab, then back.
  final serverName = zh ? MockDemo.server.zh : MockDemo.server.en;
  final frontName = zh ? MockDemo.frontDesk.zh : MockDemo.frontDesk.en;
  await run.clickOn(
    find.text(serverName),
    travel: const Duration(milliseconds: 800),
    settle: settle,
  );
  await run.wait(const Duration(milliseconds: 900));
  await run.clickOn(find.text(frontName), travel: quick, settle: settle);
  await run.wait(const Duration(milliseconds: 200));

  // Something copied on the other computer arrives on the clipboard.
  front.simulateClipboardReceived(zh ? '11月销售合计 407,400' : 'November sales total 407,400');
  await run.wait(const Duration(milliseconds: 1400));

  // The file manager: pick a file here and send it over.
  await run.clickOn(
    _toolbarIcon(Icons.folder_open_rounded),
    travel: const Duration(milliseconds: 800),
    settle: settle,
  );
  await run.wait(const Duration(milliseconds: 700));
  final movie = find.text(zh ? '发布会彩排.mov' : 'Launch rehearsal.mov');
  await run.clickOn(movie, travel: const Duration(milliseconds: 600), settle: settle);
  await run.wait(const Duration(milliseconds: 200));
  await run.clickOn(find.text(zh ? '上传' : 'Upload'), travel: quick, settle: settle);
  // The panes shift as the queue opens; keep the pointer off the buttons.
  await run.moveToPoint(const Offset(560, 600), duration: const Duration(milliseconds: 350));
  await run.animate(const Duration(milliseconds: 1700), (_) {
    front.files.debugAdvance(const Duration(milliseconds: 500));
  });
  await run.wait(const Duration(milliseconds: 500));
  // Fold the queue away: the file is now in the other folder.
  await run.clickOn(
    find.text(zh ? '传输队列' : 'Transfers'),
    travel: quick,
    settle: settle,
  );
  await run.wait(const Duration(milliseconds: 1300));
}
