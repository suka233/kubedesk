// Development entry that opens the application window and plays one scripted
// scene of the account features (sign-in, settings, devices, address books) and
// of the host controls that depend on the account, to look at them inside the
// real window shell. It is not used by the application. Run with
//   flutter run -d macos -t lib/features/account/dev_preview.dart
// and choose the scene with environment variables:
//   KD_PREVIEW_SCENE=home|home-out|books|book-empty|book-add|book-edit|
//                    book-new|settings|settings-out|header-menu|signin|signin-http|
//                    signin-error|signin-totp|signin-totp-error|signin-insecure|
//                    signin-network|share-signin|agent-countdown|agent-urgent|
//                    host-sessions|host-sessions-expanded|addressbook-from-recent|addressbook-online
//   KD_PREVIEW_THEME=dark|light   KD_PREVIEW_LANG=zh|en
//   KD_PREVIEW_SERVER=<address>   (default https://example.com)
//   KD_PREVIEW_ACCOUNT=alex|sam|root|none   (default alex)
//   KD_PREVIEW_SIZE=<width>x<height>   (shows the home page in a box of that size)
// Scenes that click post real mouse events through the native window layer
// and need KUBEDESK_E2E=1.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

import '../../l10n/l10n.dart';
import '../../shell/settings_controller.dart';
import '../../windowing/multi_view_app.dart';
import '../../windowing/window_host.dart';
import '../../windowing/workspace.dart';
import '../home/home_navigation.dart';
import '../home/home_page.dart';
import '../host/host_banner.dart';
import '../host/host_control_pill.dart';
import '../host/host_coordinator.dart';
import '../host/share_dialog.dart';
import 'account_card.dart';
import 'sign_in_dialog.dart';

String get _scene => Platform.environment['KD_PREVIEW_SCENE'] ?? 'home';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final env = Platform.environment;
  final account = env['KD_PREVIEW_ACCOUNT'] ?? 'alex';
  final client = MockKubeDeskClient(
    options: MockOptions(
      stepDelay: const Duration(milliseconds: 400),
      initialAccount: account == 'none' || _scene.endsWith('-out') ? null : account,
      initialSettings: AppSettings(
        serverAddress: env['KD_PREVIEW_SERVER'] ?? 'https://example.com',
        theme: env['KD_PREVIEW_THEME'] == 'dark' ? ThemeSetting.dark : ThemeSetting.light,
        language: env['KD_PREVIEW_LANG'] == 'zh' ? LanguageSetting.zh : LanguageSetting.en,
      ),
    ),
  );
  KubeDeskClient.instance = client;
  await client.start(dataDir: Directory.systemTemp.path);
  if (_scene == 'addressbook-online') {
    // The book holds a device the server cannot tell the state of, next to
    // an online one and an offline one: no dot, no word.
    await client.addEntry(
      'book-1',
      deviceId: 'lab-nas-07',
      alias: env['KD_PREVIEW_LANG'] == 'zh' ? '实验室 NAS' : 'Lab NAS',
    );
  }
  if (_scene == 'addressbook-from-recent') {
    await client.setRecentAlias(
      'front-desk',
      env['KD_PREVIEW_LANG'] == 'zh' ? '前台电脑' : 'Front desk',
    );
  }
  client.setSystemPermissions(
    const SystemPermissionStatus(applicable: true, screenRecording: true, accessibility: true),
  );
  SettingsController.instance = SettingsController(client);
  await SettingsController.instance.load();

  Workspace.instance = Workspace();
  await Workspace.instance.init();
  HostCoordinator(client: client, workspace: Workspace.instance).start();

  runWidget(
    MultiViewApp(
      workspace: Workspace.instance,
      bannerBuilder: (context) => const HostBanner(),
      controlNoteBuilder: (context, place) => HostControlPill(place: place),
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

/// The shell may build the home tab content twice; the scene must run once.
bool _sceneStarted = false;

class _SceneState extends State<_Scene> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_play()));
  }

  Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

  Future<void> _play() async {
    await _wait(1500);
    if (!mounted || _sceneStarted) return;
    _sceneStarted = true;
    final client = widget.client;
    final l = context.l10n;
    switch (_scene) {
      case 'home' || 'home-out':
        await _showCard();
      case 'books':
        await _openBooks(l);
      case 'book-empty':
        await _openBooks(l);
        final book = await client.account.createAddressBook('Lab');
        await _clickTooltip(l.addressBookSelect);
        await _wait(300);
        await _clickText(book.name);
      case 'book-add':
        await _openBooks(l);
        await _clickButton<OutlinedButton>(l.addressBookAddDevice);
      case 'book-edit':
        await _openBooks(l);
        await _clickTooltip(l.addressBookMore);
        await _wait(300);
        await _clickText(l.addressBookEdit);
      case 'book-new':
        await _openBooks(l);
        await _clickTooltip(l.addressBookNew);
      case 'addressbook-from-recent':
        await _openBooks(l);
        await _clickButton<OutlinedButton>(l.bookFromRecent);
      case 'addressbook-online':
        await _openBooks(l);
      case 'settings' || 'settings-out':
        HomeNavigation.openSettings();
      case 'header-menu':
        await _clickTooltip(l.accountMenuTooltip('Alex Morgan'));
      case 'signin' || 'signin-http':
        unawaited(showSignInDialog(context));
      case 'signin-error':
        unawaited(showSignInDialog(context));
        await _wait(500);
        _fill(0, 'alex');
        _fill(1, 'wrong-password');
        await _submit();
      case 'signin-totp' || 'signin-totp-error':
        unawaited(showSignInDialog(context));
        await _wait(500);
        _fill(0, 'sam');
        _fill(1, MockAccounts.password);
        await _submit();
        await _wait(900);
        if (_scene == 'signin-totp-error') {
          _fill(0, '000000');
          await _submit();
        }
      case 'signin-insecure' || 'signin-network':
        unawaited(showSignInDialog(context));
        await _wait(500);
        _fill(0, _scene == 'signin-network' ? MockAccounts.unreachable : 'alex');
        _fill(1, MockAccounts.password);
        await _submit();
      case 'share-signin':
        client.signedInAccount = null;
        unawaited(showGuestShareDialog(context));
        await _wait(700);
        await _clickButton<FilledButton>(l.hostShareCreate);
      case 'agent-countdown' || 'agent-urgent':
        await client.setAgentEnabled(true);
        client.simulateAgentConfirmation(
          peerName: 'Build agent',
          method: 'exec',
          summary: 'git -C ~/projects/site pull --rebase && npm ci && npm run build',
          timeout: Duration(seconds: _scene == 'agent-urgent' ? 9 : 42),
        );
      case 'host-sessions' || 'host-sessions-expanded':
        client
          ..simulateHostSession(controllerName: 'Admin Console')
          ..simulateHostSession(
            controllerName: 'Alice Chen',
            permissions: const {Permission.view, Permission.input, Permission.clipboard},
          );
        if (_scene == 'host-sessions-expanded') {
          await _wait(600);
          await _clickTooltip(l.hostSessionsShowPermissions);
          await _wait(300);
          await _clickKey(const ValueKey('host-permission-clipboardWrite'));
          await _clickKey(const ValueKey('host-permission-fileWrite'));
        }
    }
  }

  Future<void> _openBooks(AppLocalizations l) async {
    await _showCard();
    await _clickText(l.addressBookTab);
    await _wait(700);
    await _showCard();
  }

  /// Types [text] into the [index]-th text field of the open sign-in dialog.
  void _fill(int index, String text) {
    final fields = <TextField>[];
    void collect(Element e) {
      final w = e.widget;
      if (w is TextField) fields.add(w);
      e.visitChildren(collect);
    }

    void visit(Element e) {
      if (e.widget is SignInDialog) {
        collect(e);
        return;
      }
      e.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    if (index >= fields.length) return;
    fields[index].controller?.text = text;
    // Typing reports each change; the dialog's code step submits on the sixth digit.
    fields[index].onChanged?.call(text);
  }

  /// Brings the account card to the top of the home page.
  Future<void> _showCard() async {
    Element? card;
    void visit(Element e) {
      if (card != null) return;
      if (e.widget is AccountCard) {
        card = e;
        return;
      }
      e.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    final target = card;
    if (target != null && target.mounted) {
      await Scrollable.ensureVisible(target, alignment: 0.02);
      await _wait(200);
    }
  }

  /// Runs the primary button of the open sign-in dialog (after a frame, so
  /// that it sees the text typed before).
  Future<void> _submit() async {
    await _wait(300);
    FilledButton? button;
    void collect(Element e) {
      final w = e.widget;
      if (w is FilledButton && w.onPressed != null) button = w;
      e.visitChildren(collect);
    }

    void visit(Element e) {
      if (e.widget is SignInDialog) {
        collect(e);
        return;
      }
      e.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    button?.onPressed?.call();
    await _wait(900);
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

  Future<void> _click(Offset local) async {
    final host = Workspace.instance.host;
    if (host is! NativeWindowHost) return;
    final viewId = Workspace.instance.mainWindow.viewId;
    final at = (await host.snapshot()).byViewId(viewId)!.toScreen(local);
    await host.debugMouse('down', viewId, at);
    await _wait(80);
    await host.debugMouse('up', viewId, at);
    await _wait(400);
  }

  Future<void> _clickKey(Key key) async {
    final c = await _centerOf((w) => w.key == key);
    if (c != null) await _click(c);
  }

  Future<void> _clickTooltip(String message) async {
    final c = await _centerOf((w) => w is Tooltip && w.message == message);
    if (c != null) await _click(c);
  }

  Future<void> _clickText(String text) async {
    final c = await _centerOf((w) => w is Text && w.data == text);
    if (c != null) await _click(c);
  }

  /// Presses the button of type [B] whose label is [label].
  Future<void> _clickButton<B extends Widget>(String label) async {
    Offset? at;
    void visit(Element e) {
      if (at != null) return;
      if (e.widget is B) {
        var hasLabel = false;
        void look(Element c) {
          final w = c.widget;
          if (w is Text && w.data == label) hasLabel = true;
          if (!hasLabel) c.visitChildren(look);
        }

        e.visitChildren(look);
        final ro = e.renderObject;
        if (hasLabel && ro is RenderBox && ro.hasSize) {
          at = ro.localToGlobal(ro.size.center(Offset.zero));
          return;
        }
      }
      e.visitChildren(visit);
    }

    WidgetsBinding.instance.rootElement?.visitChildren(visit);
    final target = at;
    if (target != null) await _click(target);
  }

  @override
  Widget build(BuildContext context) {
    final size = RegExp(r'^(\d+)x(\d+)$').firstMatch(Platform.environment['KD_PREVIEW_SIZE'] ?? '');
    if (size == null) return const HomePage();
    return ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: double.parse(size.group(1)!),
          height: double.parse(size.group(2)!),
          child: const HomePage(),
        ),
      ),
    );
  }
}
