import 'dart:async';
import 'dart:ui' show FlutterView;

import 'package:flutter/widgets.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../../shell/app_desktop_memory.dart';
import '../../../windowing/desktop_integration.dart';
import '../../../windowing/workspace.dart';
import 'app_link_launcher.dart';
import 'remote_app_shell.dart';

/// The desktop side of remote apps, brought up together: what the person chose about
/// them ([AppDesktopMemory]), the tray, notifications, numbers and shortcuts
/// ([RemoteAppShell]), and the links that open an app ([AppLinkLauncher]).
class RemoteAppDesktop {
  RemoteAppDesktop._(this.memory, this.shell, this.launcher);

  final AppDesktopMemory memory;
  final RemoteAppShell shell;
  final AppLinkLauncher launcher;

  /// Brings it up where the program has native windows and a desktop to reach out onto
  /// (a Mac or Windows); null elsewhere, where a remote app is as it was before.
  ///
  /// The links that started the program are opened as soon as this is up, so it is
  /// done once the interface is ready for them.
  static Future<RemoteAppDesktop?> start({
    required String dataDir,
    required KubeDeskClient client,
    required Workspace workspace,
    DesktopIntegration? integration,
    AppDesktopMemory? memory,
  }) async {
    final caps = workspace.capabilities;
    if (!caps.multiView || !(caps.isMac || caps.isWindows)) return null;
    final saved = memory ?? await AppDesktopMemory.open(dataDir);
    AppDesktopMemory.instance = saved;
    final native = integration ?? NativeDesktopIntegration.instance;
    final shell = RemoteAppShell.instance = RemoteAppShell(
      integration: native,
      memory: saved,
      workspace: workspace,
    )..start();
    final launcher = AppLinkLauncher.instance = AppLinkLauncher(
      shell: shell,
      workspace: workspace,
      client: client,
      view: () => mainView(workspace),
    )..listen(native.openLinks);
    return RemoteAppDesktop._(saved, shell, launcher);
  }

  /// A view of the main window, where there is one, for how big the apps' windows can be.
  static FlutterView? mainView(Workspace workspace) {
    final view = WidgetsBinding.instance.platformDispatcher.view(id: workspace.mainWindow.viewId);
    // A view that has no pixel ratio yet (a window that was never shown) cannot size anything.
    return view == null || view.devicePixelRatio <= 0 ? null : view;
  }

  void dispose() {
    launcher.dispose();
    shell.dispose();
    if (identical(AppDesktopMemory.instance, memory)) AppDesktopMemory.instance = null;
  }
}
