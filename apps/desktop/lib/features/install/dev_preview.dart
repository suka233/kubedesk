// Development entry that opens the application window as a Windows computer and
// plays one scripted scene of the install and uninstall interface, to look at it
// inside the real window shell. It is not used by the application. Run with
//   flutter run -d macos -t lib/features/install/dev_preview.dart
// and choose the scene with environment variables:
//   KD_PREVIEW_SCENE=home-portable|settings-portable|settings-installed|wizard|
//                    install-options|install-elevating|install-progress|install-done|
//                    install-failed|install-failed-details|install-timeout|
//                    install-timeout-approval|install-busy|install-launcher-missing|
//                    uninstall|uninstall-failed
//   KD_PREVIEW_THEME=dark|light   KD_PREVIEW_LANG=zh|en
//   KD_PREVIEW_WIDTH=<logical px>  (lay the page out in a narrow window)
// `install-*` scenes other than `install-options` press Install through the native window
// layer and need KUBEDESK_E2E=1. The mock waits as long as the scene needs: `install-elevating`
// (with its Cancel button) and `install-progress` stay where they are, the others run to their
// end. `install-timeout` is setup that ran out of time but is still going, `install-timeout-approval`
// the Windows prompt that nobody answered; `install-launcher-missing` a copy that cannot install
// itself, which then has no install entry at all.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../shell/settings_controller.dart';
import '../../windowing/multi_view_app.dart';
import '../../windowing/window_host.dart';
import '../../windowing/workspace.dart';
import '../home/home_navigation.dart';
import '../home/home_page.dart';
import '../settings/unattended_wizard.dart';
import 'install_dialog.dart';
import 'uninstall_dialog.dart';

String get _scene => Platform.environment['KD_PREVIEW_SCENE'] ?? 'home-portable';

/// The mock, except that an installation can be held at a step, and fails with
/// the answer the scene asks for.
class _PreviewClient extends MockKubeDeskClient {
  _PreviewClient({super.options});

  final _events = StreamController<InstallProgress>.broadcast();

  @override
  Stream<InstallProgress> get installProgress =>
      _holdsAtStep ? _events.stream : super.installProgress;

  bool get _holdsAtStep =>
      _scene == 'install-elevating' ||
      _scene == 'install-progress' ||
      _scene == 'install-timeout' ||
      _scene == 'install-timeout-approval';

  /// Setup that timed out and still goes on shows as busy.
  bool _stalled = false;

  @override
  WindowsInstallState get installState =>
      _stalled ? WindowsInstallState.installing : super.installState;

  @override
  Future<void> install({required bool desktopShortcut, required bool service}) async {
    switch (_scene) {
      case 'install-elevating':
        _events.add(InstallProgress.elevating);
        await Completer<void>().future;
      case 'install-progress':
        _events
          ..add(InstallProgress.elevating)
          ..add(InstallProgress.copying)
          ..add(InstallProgress.service);
        await Completer<void>().future;
      case 'install-timeout':
        _events
          ..add(InstallProgress.elevating)
          ..add(InstallProgress.copying);
        await Future<void>.delayed(const Duration(milliseconds: 600));
        _stalled = true;
        throw const KdError(KdErrorCode.timeout, 'Windows setup is still running');
      case 'install-timeout-approval':
        _events.add(InstallProgress.elevating);
        await Future<void>.delayed(const Duration(milliseconds: 600));
        throw const KdError(KdErrorCode.timeout, 'Windows elevation timed out');
      case 'install-busy':
        throw const KdError('busy', 'End active sessions before changing setup');
    }
    return super.install(desktopShortcut: desktopShortcut, service: service);
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final installed = _scene.startsWith('uninstall') || _scene == 'settings-installed';
  final client = _PreviewClient(
    options: MockOptions(
      stepDelay: const Duration(milliseconds: 500),
      platform: DevicePlatform.windows,
      windowsInstalled: installed,
      windowsInstallAvailable: _scene != 'install-launcher-missing',
      windowsInstallOutcome: _scene.startsWith('install-failed') || _scene == 'uninstall-failed'
          ? MockInstallOutcome.failure
          : MockInstallOutcome.success,
      windowsInstallFailureReason: _scene == 'uninstall-failed'
          ? InstallFailureReason.serviceRemove
          : InstallFailureReason.filesInUse,
      initialSettings: AppSettings(
        serverAddress: 'https://example.com',
        theme: env['KD_PREVIEW_THEME'] == 'dark' ? ThemeSetting.dark : ThemeSetting.light,
        language: env['KD_PREVIEW_LANG'] == 'zh' ? LanguageSetting.zh : LanguageSetting.en,
      ),
    ),
  );
  KubeDeskClient.instance = client;
  await client.start(dataDir: Directory.systemTemp.path);
  if (installed) client.setHostBackend(HostBackend.service);
  SettingsController.instance = SettingsController(client);
  await SettingsController.instance.load();

  Workspace.instance = Workspace();
  await Workspace.instance.init();

  runWidget(
    MultiViewApp(
      workspace: Workspace.instance,
      bannerBuilder: (context) => const SizedBox.shrink(),
      homeBuilder: (context) => _Scene(client: client),
    ),
  );
}

class _Scene extends StatefulWidget {
  const _Scene({required this.client});

  final MockKubeDeskClient client;

  @override
  State<_Scene> createState() => _SceneState();
}

class _SceneState extends State<_Scene> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_play()));
  }

  Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

  Future<void> _play() async {
    await _wait(1500);
    if (!mounted) return;
    switch (_scene) {
      case 'home-portable' || 'install-launcher-missing':
        break;
      case 'settings-portable' || 'settings-installed':
        HomeNavigation.openSettings();
        await _wait(900);
        final key = _scene == 'settings-installed'
            ? 'settings-uninstall'
            : 'settings-background-install';
        final target = _elementWithKey(ValueKey(key));
        if (target != null && target.mounted) {
          await Scrollable.ensureVisible(target, alignment: 0.5);
        }
      case 'wizard':
        HomeNavigation.openSettings();
        await _wait(700);
        if (mounted) unawaited(showUnattendedWizard(context));
      case 'uninstall' || 'uninstall-failed':
        unawaited(showUninstallDialog(context));
        if (_scene == 'uninstall-failed') {
          await _wait(700);
          await _clickKey(const ValueKey('uninstall-confirm'));
        }
      default:
        unawaited(showInstallDialog(context));
        if (_scene != 'install-options') {
          await _wait(700);
          await _clickKey(const ValueKey('install-start'));
        }
        if (_scene == 'install-failed-details') {
          // The mock fails after its two 500 ms steps.
          await _wait(1700);
          await _clickKey(const ValueKey('install-details-toggle'));
        }
    }
  }

  BuildContext? _elementWithKey(Key key) {
    Element? found;
    void visit(Element e) {
      if (found != null) return;
      if (e.widget.key == key) {
        found = e;
        return;
      }
      e.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    return found;
  }

  Future<void> _clickKey(Key key) async {
    Offset? center;
    void visit(Element e) {
      if (center != null) return;
      if (e.widget.key == key) {
        final ro = e.renderObject;
        if (ro is RenderBox && ro.hasSize) {
          center = ro.localToGlobal(ro.size.center(Offset.zero));
          return;
        }
      }
      e.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    final host = Workspace.instance.host;
    if (center == null || host is! NativeWindowHost) return;
    final viewId = Workspace.instance.mainWindow.viewId;
    final at = (await host.snapshot()).byViewId(viewId)!.toScreen(center!);
    await host.debugMouse('down', viewId, at);
    await _wait(80);
    await host.debugMouse('up', viewId, at);
  }

  @override
  Widget build(BuildContext context) {
    final width = double.tryParse(Platform.environment['KD_PREVIEW_WIDTH'] ?? '');
    if (width == null) return const HomePage();
    return ColoredBox(
      color: context.kd.surfaceSunken,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(width: width, child: const HomePage()),
      ),
    );
  }
}
