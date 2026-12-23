import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:kd_bridge/error_reporting.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_bridge/native.dart';

import 'brand.dart';
import 'features/host/host_banner.dart';
import 'features/host/host_control_pill.dart';
import 'features/host/host_coordinator.dart';
import 'features/install/installer_offer_host.dart';
import 'features/onboarding/mac_permission_guide.dart';
import 'features/session/app_shell/app_link_banner.dart';
import 'features/session/app_shell/remote_app_desktop.dart';
import 'features/session/app_windows/app_window_registry.dart';
import 'features/session/native_cursor.dart';
import 'features/settings/maintenance_notice.dart';
import 'features/settings/whats_new_host.dart';
import 'shell/app_view_memory.dart';
import 'shell/clipboard_memory.dart';
import 'shell/codec_memory.dart';
import 'shell/match_window_memory.dart';
import 'shell/settings_controller.dart';
import 'shell/startup_gate.dart';
import 'shell/tab_pin_memory.dart';
import 'shell/toolbar_memory.dart';
import 'windowing/e2e_driver.dart';
import 'windowing/multi_view_app.dart';
import 'windowing/remote_app_windows.dart';
import 'windowing/window_host.dart';
import 'windowing/workspace.dart';

Future<void> main(List<String> arguments) => launchDesktop(arguments: arguments);

/// Boots one shared engine with the selected core implementation.
Future<void> launchDesktop({
  List<String> arguments = const [],
  ConnectRequest? initialConnection,
}) async {
  final elapsed = Stopwatch()..start();
  final binding = WidgetsFlutterBinding.ensureInitialized();
  final updateRelaunch = Platform.environment['KD_UPDATE_READY_FILE'] != null;
  final updateInTray =
      arguments.contains('--update-start-in-tray') ||
      Platform.environment['KD_UPDATE_LAUNCH_MODE'] == 'tray';
  if (Platform.isLinux) NativeCursor.instance = const _LinuxNativeCursor();
  installDartErrorReporting();

  final useMock =
      arguments.contains('--mock') ||
      Platform.environment['KD_MOCK'] == '1' ||
      const bool.fromEnvironment('KD_MOCK');
  // Each attempt gets its own client, settings and workspace: a native client
  // that failed halfway cannot be started again. The failed client is released
  // first, as far as it can be.
  KubeDeskClient? attempted;
  RemoteAppDesktop? desktop;
  Future<void> startup() async {
    desktop?.dispose();
    desktop = null;
    final failed = attempted;
    if (failed is NativeKubeDeskClient) {
      try {
        await failed.dispose();
      } on Object {
        // Whatever it holds cannot be released any further.
      }
    }
    final KubeDeskClient client = useMock
        ? MockKubeDeskClient()
        : NativeKubeDeskClient(
            serverAddress: Platform.environment['KD_SERVER'],
            serverKey: Platform.environment['KD_SERVER_KEY'],
            // The session picture keeps the user's own pointer and the other
            // computer stops echoing its position back.
            cursorFollow: true,
          );
    attempted = client;
    KubeDeskClient.instance = client;
    final settings = SettingsController.instance = SettingsController(client);
    final workspace = Workspace.instance = Workspace(
      settings: settings,
      beginExit: client is NativeKubeDeskClient ? client.beginDesktopExit : null,
      installOnExit: client is NativeKubeDeskClient ? client.installUpdateOnExit : null,
    );
    try {
      if (!useMock && Platform.isMacOS && !updateInTray) {
        await MacPermissionGuide.instance.restoreLaunch();
      }
      final dataDir =
          Platform.environment['KD_DATA_DIR'] ??
          (useMock
              ? (await Directory.systemTemp.createTemp('kubedesk-')).path
              : await NativeKubeDeskClient.defaultDataDir());
      await client.start(dataDir: dataDir);
      ToolbarMemory.instance = await ToolbarMemory.open(dataDir);
      MatchWindowMemory.instance = await MatchWindowMemory.open(dataDir);
      AppViewMemory.instance = await AppViewMemory.open(dataDir);
      ClipboardMemory.instance = await ClipboardMemory.open(dataDir);
      CodecMemory.instance = await CodecMemory.open(dataDir);
      TabPinMemory.instance = await TabPinMemory.open(dataDir);
      final maintenance = client.desktopMaintenance;
      if (maintenance != null && maintenance.productName.isNotEmpty) {
        Brand.productName = maintenance.productName;
        Brand.applicationId = maintenance.applicationId;
        Brand.version = maintenance.version;
      }
      await settings.load(
        initial: client is NativeKubeDeskClient ? await client.loadSettings(localOnly: true) : null,
      );
      await applyE2eSettings(settings);
      await workspace.init();
      final host = workspace.host;
      if (client is NativeKubeDeskClient &&
          (Platform.isMacOS || Platform.isWindows) &&
          host is NativeWindowHost) {
        client.configureDesktopUpdates(
          presence: host.updatePresence,
          quit: workspace.quitForUpdate,
        );
      }
      final caps = workspace.capabilities;
      RemoteAppViewRegistry.instance.windows = caps.multiView && (caps.isMac || caps.isWindows)
          ? RemoteAppWindows(workspace.host)
          : null;
      HostCoordinator(
        client: client,
        workspace: workspace,
        casts: client.cast,
        kvm: client.kvm,
        secondScreens: client.secondScreen,
      ).start();
      // Last, so that the link that started the program finds everything it needs.
      desktop = await RemoteAppDesktop.start(
        dataDir: dataDir,
        client: client,
        workspace: workspace,
        quitOnInitialCancellation: arguments.contains('--app-link-launch'),
      );
      if (client is NativeKubeDeskClient &&
          Platform.isMacOS &&
          updateRelaunch &&
          updateInTray &&
          host is NativeWindowHost) {
        await host.acknowledgeUpdateLaunch();
        client.restoreUpdateHelper();
      }
      debugPrint('stage=dart_local elapsed_ms=${elapsed.elapsedMilliseconds}');
    } on Object catch (error) {
      final message = 'stage=dart_local_failed error=$error';
      debugPrint(message);
      try {
        NativeKubeDeskClient.logDartError(message);
      } on Object {
        // Keep the original startup error if logging fails.
      }
      rethrow;
    }
  }

  final first = startup()..ignore();
  runWidget(
    StartupGate(
      initial: first,
      retry: startup,
      ready: (context) {
        final client = KubeDeskClient.instance;
        final settings = SettingsController.instance;
        final workspace = Workspace.instance;
        if (elapsed.isRunning) {
          binding.addPostFrameCallback((_) {
            elapsed.stop();
            debugPrint('stage=flutter_first_frame elapsed_ms=${elapsed.elapsedMilliseconds}');
            startE2eIfRequested(workspace);
            if (client is NativeKubeDeskClient && Platform.isMacOS) {
              final host = workspace.host;
              if (updateRelaunch && !updateInTray && host is NativeWindowHost) {
                unawaited(host.acknowledgeUpdateLaunch().then((_) => client.restoreUpdateHelper()));
              }
              unawaited(settings.load());
            }
          });
        }
        return MultiViewApp(
          workspace: workspace,
          launchArguments: arguments,
          controlNoteBuilder: (context, place) => HostControlPill(place: place),
          bannerBuilder: (context) => Column(
            children: [
              const HostBanner(),
              MaintenanceNotice(promptForPermissions: !updateInTray),
              const AppLinkBanner(),
              // Questions about an opened installer, and the welcome to a new version, are for the
              // main window only.
              if (workspace.windowByView(View.of(context).viewId)?.isMain ?? false) ...[
                const InstallerOfferHost(),
                WhatsNewHost(mainWindowOpen: mainWindowOpen(client, workspace)),
              ],
            ],
          ),
        );
      },
    ),
  );
  // Only a run that must open a connection waits; otherwise the page shows
  // a failure and offers a retry.
  if (initialConnection == null) return;
  await first;
  final session = await KubeDeskClient.instance.connect(initialConnection);
  Workspace.instance.openSession(session);
}

/// How to ask the native layer whether the main window is on the screen: an update that installed
/// itself while idle starts with the window hidden in the tray. Null where nothing is hidden that
/// way.
Future<bool> Function()? mainWindowOpen(KubeDeskClient client, Workspace workspace) {
  final host = workspace.host;
  if (client is! NativeKubeDeskClient ||
      !(Platform.isMacOS || Platform.isWindows) ||
      host is! NativeWindowHost) {
    return null;
  }
  return () async => (await host.updatePresence()).mainOpen;
}

class _LinuxNativeCursor extends TextureNativeCursor {
  const _LinuxNativeCursor();

  @override
  bool get supported => true;
}
