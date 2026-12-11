import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/app_shell/remote_app_shell.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/shell/app_desktop_memory.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';
import 'package:kubedesk_desktop/windowing/fake_desktop_integration.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../../windowing/fake_window_host.dart';
import '../app_windows/_seamless_harness.dart';

/// The texts in English, for what is said outside a widget.
AppLocalizations english() => lookupAppLocalizations(const Locale('en'));

/// The texts in Chinese.
AppLocalizations chinese() => lookupAppLocalizations(const Locale('zh'));

/// The remote app and the desktop it reaches out onto, with a fake desktop in place of
/// the native one: everything a test of the shell of the remote apps needs.
class ShellRig {
  ShellRig._({
    required this.rig,
    required this.desktop,
    required this.memory,
    required this.workspace,
    required this.shell,
    required this.host,
  });

  final SeamlessRig rig;
  final FakeDesktopIntegration desktop;
  final AppDesktopMemory memory;
  final Workspace workspace;
  final RemoteAppShell shell;
  final FakeWindowHost host;

  /// A shell on a fake desktop, a workspace on a fake window host, and a mock Mac with the
  /// seamless windows ready. The app is not open yet.
  static Future<ShellRig> create({
    bool mac = false,
    SeamlessMac? session,
    AppDesktopMemory? memory,
    AppLocalizations Function()? l10n,
    FakeWindowHost? windowHost,
    Future<void> Function()? stopSessions,
  }) async {
    final host =
        windowHost ??
        FakeWindowHost(
          caps: WindowCapabilities(platform: mac ? 'macos' : 'windows', multiView: true),
          firstViewId: 40,
        );
    final rig = SeamlessRig.create(host: host, session: session);
    final settings = SettingsController.instance = SettingsController(
      MockKubeDeskClient(options: const MockOptions.test()),
    );
    addTearDown(settings.dispose);
    final workspace = Workspace(host: host, stopSessions: stopSessions);
    addTearDown(workspace.dispose);
    await workspace.init();
    final desktop = FakeDesktopIntegration();
    addTearDown(desktop.dispose);
    final kept = memory ?? AppDesktopMemory();
    final shell = RemoteAppShell(
      integration: desktop,
      memory: kept,
      workspace: workspace,
      l10n: l10n ?? english,
    )..start();
    RemoteAppShell.instance = shell;
    addTearDown(() {
      shell.dispose();
      RemoteAppShell.instance = null;
    });
    return ShellRig._(
      rig: rig,
      desktop: desktop,
      memory: kept,
      workspace: workspace,
      shell: shell,
      host: host,
    );
  }

  SeamlessMac get session => rig.session;

  /// The app and its first window, up and listed by the other computer.
  Future<void> openBrowser(WidgetTester tester, {List<AppViewWindow>? windows}) async {
    await rig.open(tester);
    await rig.list(tester, windows ?? [window(1, active: true)]);
  }
}

/// A shell on a fake desktop that was not started, for what only needs one to exist.
RemoteAppShell liteShell(Workspace workspace) {
  final shell = RemoteAppShell(
    integration: FakeDesktopIntegration(),
    memory: AppDesktopMemory(),
    workspace: workspace,
    l10n: english,
  );
  addTearDown(shell.dispose);
  return shell;
}
