import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

const portrait = WorkspaceScreen(
  width: 900,
  height: 1800,
  scale: 2,
  orientation: WorkspaceOrientation.portrait,
);

RemoteSession session(MockOptions options) => MockRemoteSession(
  options: options,
  sessionId: 'workspace-test',
  peerId: 'example-window-host',
  peerName: 'Example desktop',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('workspace stays optional for an unsupported host', () async {
    final remote = session(const MockOptions.test(workspaceSupported: false));
    addTearDown(remote.close);
    expect(remote.workspace, isNull);
  });

  test('mock lists apps, rotates preview and returns original size PNG', () async {
    final remote = session(const MockOptions.test());
    addTearDown(remote.close);
    final workspace = remote.workspace!;
    final catalog = (await workspace.refresh()).catalog!;
    expect(catalog.apps, hasLength(4));
    expect(catalog.windows.where((window) => window.minimized == true), hasLength(1));
    expect(catalog.apps.first.iconPng, isNotEmpty);
    expect((await workspace.openApp(999)).status, WorkspaceStatus.appNotFound);
    expect((await workspace.openApp(4)).succeeded, isTrue);
    expect((await workspace.newWindow(3)).status, WorkspaceStatus.unsupported);

    expect((await workspace.reportScreen(portrait)).succeeded, isTrue);
    final change = workspace.targetChanges.first;
    expect((await workspace.selectWindow(11)).resizeStatus, WorkspaceStatus.success);
    final first = (await change)!;
    expect(first.window.minimized, isFalse);
    expect(first.adjusted, isTrue);
    expect(first.height, greaterThan(first.width));
    final rotated = await workspace.reportScreen(
      const WorkspaceScreen(
        width: 1800,
        height: 900,
        scale: 2,
        orientation: WorkspaceOrientation.landscape,
      ),
    );
    expect(rotated.resizeStatus, WorkspaceStatus.success);
    final target = workspace.currentTarget!;
    expect(target.inputId, isNot(first.inputId));
    expect(target.width, greaterThan(target.height));
    final screenshot = await workspace.screenshot();
    final codec = await ui.instantiateImageCodec(screenshot.png!);
    final frame = await codec.getNextFrame();
    expect(frame.image.width, target.width);
    expect(frame.image.height, target.height);
    frame.image.dispose();
    codec.dispose();

    final blocked = await workspace.selectWindow(12);
    expect(blocked.succeeded, isTrue);
    expect(blocked.resizeStatus, WorkspaceStatus.systemDenied);
    expect(workspace.currentTarget!.adjusted, isFalse);
    expect(
      (await workspace.quitApp(2, confirmed: false)).status,
      WorkspaceStatus.confirmationRequired,
    );
    expect((await workspace.closeWindow(12)).succeeded, isTrue);
    expect(workspace.currentTarget, isNull);
    expect((await workspace.selectWindow(12)).status, WorkspaceStatus.windowNotFound);
  });

  test('mock enforces separate input and clipboard permissions', () async {
    final remote = session(const MockOptions.test(workspaceClipboardWrite: false));
    addTearDown(remote.close);
    await remote.setViewOnly(true);
    final workspace = remote.workspace!;
    await workspace.reportScreen(portrait);
    expect((await workspace.openApp(4)).status, WorkspaceStatus.permissionDenied);
    expect((await workspace.closeWindow(10)).status, WorkspaceStatus.permissionDenied);
    expect((await workspace.quitApp(1, confirmed: true)).status, WorkspaceStatus.permissionDenied);
    final selected = await workspace.selectWindow(10);
    expect(selected.succeeded, isTrue);
    expect(selected.resizeStatus, WorkspaceStatus.permissionDenied);
    expect(
      (await workspace.screenshot(toHostClipboard: true)).status,
      WorkspaceStatus.permissionDenied,
    );
    expect((await workspace.leave()).succeeded, isTrue);
    expect(workspace.currentTarget, isNull);
  });

  test(
    'mock remembers signed zoom per app and restores it on a new selection',
    () async {
      final memory = <String, int>{};
      RemoteSession open() => MockRemoteSession(
        options: const MockOptions.test(),
        sessionId: 'workspace-zoom-test',
        peerId: 'example-windows-host',
        peerName: 'Example desktop',
        peerPlatform: DevicePlatform.windows,
        workspaceZoomPreferences: memory,
      );
      final first = open();
      addTearDown(first.close);
      final workspace = first.workspace!;
      await workspace.reportScreen(portrait);
      final terminal = (await workspace.refresh()).catalog!.apps.firstWhere(
        (app) => app.id == 2,
      );
      expect(terminal.identifier, 'windowsterminal.exe');
      expect((await workspace.selectWindow(12)).zoom!.level, 0);
      expect((await workspace.zoom.zoomIn()).zoom!.level, 1);
      expect((await workspace.zoom.zoomIn()).zoom!.level, 2);
      expect((await workspace.selectWindow(10)).zoom, isNull);
      expect(
        (await workspace.zoom.zoomOut()).status,
        WorkspaceStatus.unsupported,
      );
      await first.close();

      final second = open();
      addTearDown(second.close);
      final reconnected = second.workspace!;
      await reconnected.reportScreen(portrait);
      final selected = await reconnected.selectWindow(12);
      expect(selected.zoomStatus, WorkspaceStatus.success);
      expect(selected.zoom!.level, 2);
      expect((await reconnected.zoom.restore()).zoom!.level, 0);
      expect(memory, isEmpty);
      expect((await reconnected.zoom.zoomOut()).zoom!.level, -1);
      await second.setViewOnly(true);
      expect(
        (await reconnected.zoom.zoomIn()).status,
        WorkspaceStatus.permissionDenied,
      );
    },
  );

  test('mock exposes opt-in virtual display and fallback modes', () async {
    for (final (enabled, fails, mode) in [
      (false, false, WorkspaceCaptureMode.window),
      (true, false, WorkspaceCaptureMode.virtualDisplay),
      (true, true, WorkspaceCaptureMode.virtualDisplayFallback),
    ]) {
      final remote = session(
        MockOptions.test(
          workspaceVirtualDisplay: enabled,
          workspaceVirtualDisplayFails: fails,
        ),
      );
      addTearDown(remote.close);
      final workspace = remote.workspace!;
      expect(
        workspace.capabilities.contains(WorkspaceCapability.virtualDisplay),
        enabled,
      );
      await workspace.reportScreen(portrait);
      await workspace.selectWindow(10);
      expect(workspace.currentTarget!.captureMode, mode);
      if (mode == WorkspaceCaptureMode.virtualDisplay) {
        expect(workspace.currentTarget!.width, portrait.width);
        expect(workspace.currentTarget!.height, portrait.height);
      }
      await workspace.leave();
      expect(workspace.currentTarget, isNull);
    }
    const defaults = HostSecuritySettings();
    expect(defaults.workspaceVirtualDisplay, isFalse);
    final optedIn = defaults.copyWith(workspaceVirtualDisplay: true);
    expect(HostSecuritySettings.fromJson(optedIn.toJson()), optedIn);
  });
}
