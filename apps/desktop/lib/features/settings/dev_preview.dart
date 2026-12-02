// Development entry that opens the application window and plays one scripted
// scene of the settings page and the dialogs around it, to look at them inside
// the real window shell. It is not used by the application. Run with
//   flutter run -d macos -t lib/features/settings/dev_preview.dart
// and choose the scene with environment variables:
//   KD_PREVIEW_SCENE=settings-top|settings-top-locked|settings-display|
//                    settings-security|settings-security-managed|settings-hostsec|
//                    settings-hostsec-managed|settings-hostsec-virtual|settings-lock|
//                    settings-lock-locked|
//                    settings-lock-unlocked|settings-unlock-dialog|settings-pin-dialog|
//                    settings-proxy|settings-proxy-invalid|settings-proxy-unreachable|
//                    settings-device-name|settings-unattended|settings-unattended-ready|
//                    settings-background|home-unattended
//   KD_PREVIEW_THEME=dark|light   KD_PREVIEW_LANG=zh|en
//   KD_PREVIEW_PLATFORM=macos|windows   (windows = portable edition, no service)
//   KD_PREVIEW_WIDTH=<logical px>       (lay the page out in a narrow window)
// `settings-proxy-invalid` and `settings-proxy-unreachable` press Save through the
// native window layer and need KUBEDESK_E2E=1.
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
import 'device_name_editor.dart';
import 'settings_lock.dart';
import 'settings_lock_section.dart';
import 'settings_proxy.dart';
import 'unattended_wizard.dart';

String get _scene => Platform.environment['KD_PREVIEW_SCENE'] ?? 'settings-top';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final windows = env['KD_PREVIEW_PLATFORM'] == 'windows';
  final client = MockKubeDeskClient(
    options: MockOptions(
      stepDelay: const Duration(milliseconds: 600),
      platform: windows ? DevicePlatform.windows : DevicePlatform.macos,
      initialSettings: AppSettings(
        serverAddress: 'https://example.com',
        theme: env['KD_PREVIEW_THEME'] == 'dark' ? ThemeSetting.dark : ThemeSetting.light,
        language: env['KD_PREVIEW_LANG'] == 'zh' ? LanguageSetting.zh : LanguageSetting.en,
        proxy: switch (_scene) {
          'settings-proxy' => const ProxySettings(
            kind: ProxyKind.socks5,
            host: 'proxy.example.com',
            port: 1080,
            username: 'alex',
            password: 'example-secret',
          ),
          'settings-proxy-invalid' => const ProxySettings(kind: ProxyKind.http, host: 'bad host'),
          'settings-proxy-unreachable' => const ProxySettings(
            kind: ProxyKind.socks5,
            host: 'proxy.example.com',
            port: 8080,
          ),
          _ => const ProxySettings(),
        },
      ),
    ),
  );
  KubeDeskClient.instance = client;
  await client.start(dataDir: Directory.systemTemp.path);
  final granted = _scene != 'settings-unattended';
  client.setSystemPermissions(
    SystemPermissionStatus(applicable: true, screenRecording: granted, accessibility: granted),
  );
  if (_scene == 'settings-unattended-ready') await client.setFixedPassword('example-password');
  SettingsController.instance = SettingsController(client);
  await SettingsController.instance.load();
  if (_scene == 'settings-unattended-ready') {
    await SettingsController.instance.update((s) => s.copyWith(launchAtLogin: true));
  }
  if (_scene == 'settings-proxy-unreachable') {
    client.proxyApplyError = const KdError(KdErrorCode.network, 'unreachable');
  }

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

  /// A PIN is set and the settings are locked.
  Future<void> _lockedState(MockKubeDeskClient client) async {
    await client.setSettingsPin('1234');
  }

  Future<void> _play() async {
    await _wait(1500);
    if (!mounted) return;
    final client = widget.client;
    switch (_scene) {
      case 'settings-top':
        HomeNavigation.openSettings();
      case 'settings-top-locked':
        await _lockedState(client);
        HomeNavigation.openSettings();
      case 'settings-display':
        await _openSettings('settings-display-scale', 0.3);
      case 'settings-security':
        await _openSettings('settings-accept-fixedPasswordDirect', 0.2);
      case 'settings-security-managed':
        client.simulateHostSecurity(const HostSecuritySettings(managed: {'approvalMode'}));
        await _openSettings('settings-accept-fixedPasswordDirect', 0.2);
      case 'settings-hostsec':
        await _openSettings('settings-idle-minutes', 0.05);
      case 'settings-hostsec-virtual':
        // The switch of the macOS virtual display, the last of the section.
        await _openSettings('settings-workspace-virtual-display', 0.55);
      case 'settings-hostsec-managed':
        client.simulateHostSecurity(
          const HostSecuritySettings(
            idleDisconnectMinutes: 20,
            serverIdleDisconnectMinutes: 30,
            ipAllowlist: ['192.0.2.0/24', '198.51.100.7', '2001:db8::/32'],
            keepAwake: true,
            autoRecord: true,
            recordingDirectory: 'recordings/support',
            managed: {'ipAllowlist', 'autoRecord', 'recordingDirectory'},
          ),
        );
        await _openSettings('settings-idle-minutes', 0.03);
      case 'settings-lock':
        await _openSettings('settings-lock-set', 0.5);
      case 'settings-lock-locked':
        await _lockedState(client);
        await _openSettings('settings-lock-change', 0.4);
      case 'settings-lock-unlocked':
        await _lockedState(client);
        await client.unlockSettings('1234');
        await _openSettings('settings-lock-now', 0.4);
      case 'settings-unlock-dialog':
        await _lockedState(client);
        HomeNavigation.openSettings();
        await _wait(700);
        if (mounted) unawaited(showSettingsUnlockDialog(context));
      case 'settings-pin-dialog':
        HomeNavigation.openSettings();
        await _wait(700);
        if (mounted) unawaited(showSettingsPinDialog(context, changing: false));
      case 'settings-proxy':
        HomeNavigation.openSettings();
        await _wait(700);
        if (mounted) unawaited(showProxyDialog(context));
      case 'settings-proxy-invalid' || 'settings-proxy-unreachable':
        HomeNavigation.openSettings();
        await _wait(700);
        if (mounted) unawaited(showProxyDialog(context));
        await _wait(700);
        // Changing the kind makes the draft differ from what is saved.
        if (_scene == 'settings-proxy-unreachable') await _clickText('HTTP');
        await _wait(300);
        await _clickKey(const ValueKey('settings-proxy-save'));
      case 'settings-device-name':
        HomeNavigation.openSettings();
        await _wait(700);
        if (mounted) unawaited(showDeviceNameDialog(context));
      case 'settings-unattended' || 'settings-unattended-ready':
        HomeNavigation.openSettings();
        await _wait(700);
        if (mounted) unawaited(showUnattendedWizard(context));
      case 'settings-background':
        final windows = Platform.environment['KD_PREVIEW_PLATFORM'] == 'windows';
        await _openSettings(
          windows ? 'settings-background-state' : 'settings-launch-at-login',
          0.3,
        );
      case 'home-unattended':
        break;
    }
  }

  Future<void> _openSettings(String keyName, double alignment) async {
    HomeNavigation.openSettings();
    await _wait(900);
    final target = _elementWithKey(ValueKey(keyName));
    if (target != null && target.mounted) {
      await Scrollable.ensureVisible(target, alignment: alignment);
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

  Future<void> _clickText(String text) => _clickWhere((w) => w is Text && w.data == text);

  Future<void> _clickKey(Key key) => _clickWhere((w) => w.key == key);

  Future<void> _clickWhere(bool Function(Widget w) match) async {
    Offset? center;
    void visit(Element e) {
      if (center != null) return;
      if (match(e.widget)) {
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
