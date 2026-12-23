// Development entry that opens the application window and plays one scripted
// scene of the home, connect and host features, to look at them inside the real
// window shell. It is not used by the application. Run with
//   flutter run -d macos -t lib/features/home/dev_preview.dart
// and choose the scene with environment variables:
//   KD_PREVIEW_SCENE=home|connecting|err-keychanged|err-pw|err-pw-wrong|err-offline|
//                    err-srvkey|err-timeout|incoming|banner|menu|menu-connect|
//                    incoming-allow|permissions|status-error|minsize|
//                    lan|lan-empty|lan-scanning|wake-notfound|guest-link|
//                    connect-candidates|connect-duplicates|connect-nomatch|recent-pinned|
//                    recent-menu|recent-alias-dialog|recent-addbook|recent-addbook-signin|
//                    nearby|nearby-receiving|nearby-sending|cast-offer|cast-offer-control
//   KD_PREVIEW_THEME=dark|light   KD_PREVIEW_LANG=zh|en
//   KD_PREVIEW_SERVER=<address>   (default https://example.com; empty = first run)
//   KD_PREVIEW_PERMISSIONS=missing|granted   (default granted)
//   KD_PREVIEW_STEP_MS=<ms>       (mock step delay, default 1800; 12000 for lan-scanning)
// `lan*` scenes press Scan through the card itself (no mouse needed): `lan` shows the three
// mock devices, `lan-empty` an empty result, `lan-scanning` a scan that stays busy for
// twice the step delay. `wake-notfound` opens the dialog for the recent entry that has no
// remembered address, `guest-link` fills the ID field with a freshly created guest link.
// `connect-*` scenes type into the ID field after seeding aliases (the lookup needs a short
// step delay: KD_PREVIEW_STEP_MS=150), `recent-*` scenes show aliases, pins and the dialogs
// behind the recent list's menu (`recent-pinned` and `recent-menu` show the list on its own).
// `menu*` and `incoming-allow` scenes post real mouse events through the native window layer and
// need KUBEDESK_E2E=1.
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
import '../account/add_to_address_book.dart';
import '../connect/connect_flow.dart';
import '../host/host_banner.dart';
import '../host/host_control_pill.dart';
import '../host/host_coordinator.dart';
import 'home_navigation.dart';
import 'home_page.dart';
import 'lan_card.dart';
import 'recent_actions.dart';
import 'recent_list.dart';

String get _scene => Platform.environment['KD_PREVIEW_SCENE'] ?? 'home';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final server = env['KD_PREVIEW_SERVER'] ?? 'https://example.com';
  final step =
      int.tryParse(env['KD_PREVIEW_STEP_MS'] ?? '') ?? (_scene == 'lan-scanning' ? 12000 : 1800);
  final client = MockKubeDeskClient(
    options: MockOptions(
      stepDelay: Duration(milliseconds: step),
      // The recent list sits below the account card; without an account it is in reach.
      initialAccount:
          const {'recent-addbook-signin', 'recent-pinned', 'recent-menu'}.contains(_scene)
          ? null
          : 'alex',
      initialSettings: AppSettings(
        serverAddress: server,
        theme: env['KD_PREVIEW_THEME'] == 'dark' ? ThemeSetting.dark : ThemeSetting.light,
        language: env['KD_PREVIEW_LANG'] == 'zh' ? LanguageSetting.zh : LanguageSetting.en,
      ),
    ),
  );
  KubeDeskClient.instance = client;
  await client.start(dataDir: Directory.systemTemp.path);
  await _seedTargets(client, zh: env['KD_PREVIEW_LANG'] == 'zh');
  if (env['KD_PREVIEW_PERMISSIONS'] == 'missing' || _scene == 'permissions') {
    client.setSystemPermissions(const SystemPermissionStatus(applicable: true));
  } else {
    client.setSystemPermissions(
      const SystemPermissionStatus(applicable: true, screenRecording: true, accessibility: true),
    );
  }
  SettingsController.instance = SettingsController(client);
  await SettingsController.instance.load();

  Workspace.instance = Workspace();
  await Workspace.instance.init();
  if (_scene != 'banner') {
    HostCoordinator(
      client: client,
      workspace: Workspace.instance,
      casts: client.cast,
      kvm: client.kvm,
    ).start();
  }

  runWidget(
    MultiViewApp(
      workspace: Workspace.instance,
      bannerBuilder: (context) => const HostBanner(),
      controlNoteBuilder: (context, place) => HostControlPill(place: place),
      homeBuilder: (context) => _Scene(client: client),
    ),
  );
}

/// Aliases and pins for the connect and recent scenes. `connect-duplicates` gives two
/// devices the same name, so the list has to tell them apart.
Future<void> _seedTargets(MockKubeDeskClient client, {required bool zh}) async {
  if (_scene == 'connect-duplicates') {
    final name = zh ? '工作室' : 'Studio';
    await client.setRecentAlias('office-pc', name);
    await client.setRecentAlias('front-desk', name);
  } else if (_scene.startsWith('connect-') || _scene.startsWith('recent-')) {
    await client.setRecentAlias('office-pc', zh ? '办公室电脑' : 'Office desktop');
    await client.setRecentAlias('front-desk', zh ? '办公室前台' : 'Office front desk');
  }
  if (_scene == 'recent-pinned' || _scene == 'recent-menu') {
    await client.setRecentAlias('mac-mini', zh ? '客厅里的 Mac' : 'Living room Mac');
    await client.setRecentPinned('build-box', true);
    await client.setRecentPinned('office-pc', true);
  }
}

/// Wraps the home page and runs the scene once the first frame is shown.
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

  Future<void> _play() async {
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    if (!mounted) return;
    final client = widget.client;
    switch (_scene) {
      case 'connecting':
        unawaited(ConnectFlow.run(context, const ConnectRequest(peerId: 'slow')));
      case 'err-keychanged':
        unawaited(ConnectFlow.run(context, const ConnectRequest(peerId: 'keychanged')));
      case 'err-pw':
        unawaited(ConnectFlow.run(context, const ConnectRequest(peerId: 'pw-office')));
      case 'err-pw-wrong':
        unawaited(
          ConnectFlow.run(
            context,
            const ConnectRequest(peerId: 'pw-office', password: 'not-the-password'),
          ),
        );
      case 'err-offline':
        unawaited(ConnectFlow.run(context, const ConnectRequest(peerId: 'office-pc-x')));
        client.failNextConnect(const KdError(KdErrorCode.offline));
      case 'err-srvkey':
        unawaited(ConnectFlow.run(context, const ConnectRequest(peerId: 'srvkey')));
      case 'err-timeout':
        unawaited(ConnectFlow.run(context, const ConnectRequest(peerId: 'timeout')));
      case 'incoming':
        client.simulateIncomingRequest();
      case 'nearby':
        HomeNavigation.openNearby();
      case 'nearby-receiving':
        HomeNavigation.openNearby();
        await client.mockCast.setReceiving(true);
      case 'nearby-sending':
        HomeNavigation.openNearby();
        final target = (await client.mockCast.targets.first).first;
        final sources = await client.mockCast.sources();
        await client.mockCast.startCast(target, CastOptions(source: sources.first)).result;
      case 'cast-offer' || 'cast-offer-control':
        await client.mockCast.setReceiving(true);
        client.mockCast.simulateOffer(allowControl: _scene == 'cast-offer-control');
      case 'banner':
        final session = await client.connect(const ConnectRequest(peerId: 'demo'));
        Workspace.instance.openSession(session, title: session.peerName);
        final r = client.simulateIncomingRequest(controllerName: 'Alice Chen');
        await r.approve({Permission.view, Permission.input});
      case 'incoming-allow':
        client.simulateIncomingRequest(controllerName: 'Alice Chen');
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        final auxId = Workspace.instance.auxWindows.keys.first;
        await _clickText('Allow', viewId: auxId);
      case 'status-error':
        client.setServerStatus(
          const ServerStatus.error(KdErrorCode.network, 'Cannot reach the server'),
        );
      case 'lan':
        await _lanCard()?.scan();
      case 'lan-empty':
        client.mockLanDevices = const [];
        await _lanCard()?.scan();
      case 'lan-scanning':
        unawaited(_lanCard()?.scan());
      case 'wake-notfound':
        final entry = client.currentRecentConnections.firstWhere((r) => r.peerId == 'front-desk');
        unawaited(wakeRecent(context, entry));
      case 'guest-link':
        final share = await client.createGuestShare(permissions: {SessionPermission.view});
        _find<TextField>()?.controller?.text = share.url;
      case 'connect-candidates' || 'connect-duplicates' || 'connect-nomatch':
        final zh = SettingsController.instance.value.language == LanguageSetting.zh;
        final text = switch (_scene) {
          'connect-duplicates' => zh ? '工作室' : 'studio',
          'connect-nomatch' => 'office-9',
          _ => zh ? '办公室' : 'office',
        };
        _find<TextField>()?.controller?.value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        );
      case 'recent-menu':
        // Opens the menu of the first row through its button; the row stays lit while it is open.
        final zh = SettingsController.instance.value.language == LanguageSetting.zh;
        _find<KdIconButton>(
          (b) => b.tooltip == (zh ? '更多操作' : 'More actions'),
        )?.onPressed?.call();
      case 'recent-alias-dialog':
        unawaited(
          editRecentAlias(
            context,
            client.currentRecentConnections.firstWhere((r) => r.peerId == 'front-desk'),
          ),
        );
      case 'recent-addbook' || 'recent-addbook-signin':
        unawaited(
          addRecentToAddressBook(
            context,
            client.currentRecentConnections.firstWhere((r) => r.peerId == 'front-desk'),
          ),
        );
      case 'menu':
        await _clickTooltip('Mock tools');
      case 'menu-connect':
        await _clickTooltip('Mock tools');
        await Future<void>.delayed(const Duration(milliseconds: 600));
        await _clickText('Quick connect');
    }
  }

  /// The first widget of type [T] in the tree (that satisfies [where], if given).
  T? _find<T extends Widget>([bool Function(T w)? where]) {
    T? found;
    void visit(Element e) {
      if (found != null) return;
      final w = e.widget;
      if (w is T && (where == null || where(w))) {
        found = w;
        return;
      }
      e.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    return found;
  }

  LanDevicesCardState? _lanCard() {
    LanDevicesCardState? found;
    void visit(Element e) {
      if (found != null) return;
      if (e is StatefulElement && e.state is LanDevicesCardState) {
        found = e.state as LanDevicesCardState;
        return;
      }
      e.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    return found;
  }

  Future<Offset?> _centerOf(bool Function(Widget w) match) async {
    RenderBox? box;
    void visit(Element e) {
      if (box != null) return;
      if (match(e.widget)) {
        final ro = e.renderObject;
        if (ro is RenderBox && ro.hasSize) box = ro;
        if (box != null) return;
      }
      e.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    final b = box;
    if (b == null) return null;
    return b.localToGlobal(b.size.center(Offset.zero));
  }

  Future<void> _click(Offset local, {int? viewId}) async {
    final host = Workspace.instance.host;
    if (host is! NativeWindowHost) return;
    viewId ??= Workspace.instance.mainWindow.viewId;
    final at = (await host.snapshot()).byViewId(viewId)!.toScreen(local);
    await host.debugMouse('down', viewId, at);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    await host.debugMouse('up', viewId, at);
  }

  Future<void> _clickTooltip(String message) async {
    final c = await _centerOf((w) => w is Tooltip && w.message == message);
    if (c != null) await _click(c);
  }

  Future<void> _clickText(String text, {int? viewId}) async {
    final c = await _centerOf((w) => w is Text && w.data == text);
    if (c != null) await _click(c, viewId: viewId);
  }

  @override
  Widget build(BuildContext context) {
    // The recent list sits far down the home page; these scenes show it on its own.
    if (_scene == 'recent-pinned' || _scene == 'recent-menu') {
      return ColoredBox(
        color: context.kd.canvas,
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: RecentCard(onFill: (_) {}, onConnect: (_, {viewOnly = false}) {}),
            ),
          ),
        ),
      );
    }
    if (_scene != 'minsize') return const HomePage();
    // The home page in the smallest window it is meant for (940 x 580 content).
    final t = context.kd;
    return ColoredBox(
      color: t.surfaceSunken,
      child: const Align(
        alignment: Alignment.topLeft,
        child: SizedBox(width: 940, height: 580, child: HomePage()),
      ),
    );
  }
}
