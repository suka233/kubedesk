// Renders reference images of what remote apps do on the desktop of this computer: the
// shortcut button in the list of apps and in the toolbar of the app's window (and its
// menu), the card shown while an app opens from a shortcut, the main window when it did not
// open, the tray menu, a notification, and the settings, in Chinese light and dark and in
// English light. It only runs when KD_SHOT_DIR names a folder to write them to, and needs a
// system font with Chinese glyphs (KD_SHOT_FONT, default: a macOS one).
//
// The tray menu and the notification are drawn by the system, which a widget test has no way
// to render: plain stand-ins are drawn in these pictures (marked in the code). They are made
// of what the program really gives the system: the items of the menu, and the title, the
// text and the icon of the notification.
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/session/app_shell/app_link_banner.dart';
import 'package:kubedesk_desktop/features/session/app_shell/app_link_launcher.dart';
import 'package:kubedesk_desktop/features/session/app_shell/app_opening.dart';
import 'package:kubedesk_desktop/features/session/app_shell/app_shortcut_button.dart';
import 'package:kubedesk_desktop/features/session/app_shell/app_target.dart';
import 'package:kubedesk_desktop/features/session/app_shell/remote_app_shell.dart';
import 'package:kubedesk_desktop/features/session/app_view_picker.dart';
import 'package:kubedesk_desktop/features/session/session_app_view.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';
import 'package:kubedesk_desktop/features/settings/settings_remote_apps.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/shell/app_desktop_memory.dart';
import 'package:kubedesk_desktop/shell/app_view_memory.dart';
import 'package:kubedesk_desktop/windowing/desktop_integration.dart';
import 'package:kubedesk_desktop/windowing/fake_desktop_integration.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../features/home/_harness.dart' show createEnv;
import '../features/session/_harness.dart' show FakeWindowControls;
import '../windowing/fake_window_host.dart';
import '_shot_support.dart';

/// The three ways each picture is taken.
const _variants = [
  ('zh-light', Locale('zh'), Brightness.light),
  ('zh-dark', Locale('zh'), Brightness.dark),
  ('en-light', Locale('en'), Brightness.light),
];

/// A small app icon, drawn here and encoded as a PNG, as the other computer sends them.
Future<Uint8List> _icon(Color top, Color bottom, void Function(ui.Canvas, double) glyph) async {
  const size = 128.0;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final body = RRect.fromRectAndRadius(
    const Rect.fromLTWH(4, 4, size - 8, size - 8),
    const Radius.circular(30),
  );
  canvas.drawRRect(
    body,
    Paint()..shader = ui.Gradient.linear(Offset.zero, const Offset(0, size), [top, bottom]),
  );
  glyph(canvas, size);
  final image = await recorder.endRecording().toImage(size.toInt(), size.toInt());
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

class _Icons {
  const _Icons(this.wechat, this.chrome, this.notes, this.terminal);

  final Uint8List wechat;
  final Uint8List chrome;
  final Uint8List notes;
  final Uint8List terminal;
}

Future<_Icons> _icons() async {
  final white = Paint()..color = Colors.white;
  final wechat = await _icon(const Color(0xFF45D86B), const Color(0xFF12A94A), (c, s) {
    c.drawOval(Rect.fromCenter(center: Offset(s * 0.43, s * 0.45), width: 62, height: 52), white);
    c.drawOval(
      Rect.fromCenter(center: Offset(s * 0.62, s * 0.6), width: 52, height: 44),
      Paint()..color = const Color(0xFFE6F8EC),
    );
  });
  final chrome = await _icon(const Color(0xFFF5F5F5), const Color(0xFFDADCE0), (c, s) {
    final disc = Rect.fromCircle(center: Offset(s / 2, s / 2), radius: 40);
    c.drawCircle(Offset(s / 2, s / 2), 40, Paint()..color = const Color(0xFFEA4335));
    c.drawArc(disc, 0.5, 2.1, true, Paint()..color = const Color(0xFF34A853));
    c.drawArc(disc, 2.6, 2.1, true, Paint()..color = const Color(0xFFFBBC05));
    c.drawCircle(Offset(s / 2, s / 2), 20, white);
    c.drawCircle(Offset(s / 2, s / 2), 14, Paint()..color = const Color(0xFF4285F4));
  });
  final notes = await _icon(const Color(0xFFFFE27A), const Color(0xFFF2B400), (c, s) {
    for (var i = 0; i < 4; i++) {
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(s * 0.26, s * 0.3 + i * 17, s * 0.48, 7),
          const Radius.circular(3.5),
        ),
        Paint()..color = Colors.white.withValues(alpha: 0.9),
      );
    }
  });
  final terminal = await _icon(const Color(0xFF3B3F47), const Color(0xFF14161A), (c, s) {
    final prompt = Path()
      ..moveTo(s * 0.28, s * 0.36)
      ..lineTo(s * 0.46, s * 0.5)
      ..lineTo(s * 0.28, s * 0.64);
    c.drawPath(
      prompt,
      Paint()
        ..color = const Color(0xFF7CF0A6)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 9
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  });
  return _Icons(wechat, chrome, notes, terminal);
}

List<WorkspaceApp> _apps(_Icons icons, bool zh) => [
  WorkspaceApp(
    id: 1,
    name: zh ? '微信' : 'WeChat',
    running: true,
    launchable: true,
    identifier: 'com.tencent.xinWeChat',
    iconPng: icons.wechat,
  ),
  WorkspaceApp(
    id: 2,
    name: 'Google Chrome',
    running: true,
    launchable: true,
    identifier: 'com.google.Chrome',
    iconPng: icons.chrome,
  ),
  WorkspaceApp(
    id: 3,
    name: zh ? '备忘录' : 'Notes',
    running: false,
    launchable: true,
    identifier: 'com.apple.Notes',
    iconPng: icons.notes,
  ),
  WorkspaceApp(
    id: 4,
    name: zh ? '终端' : 'Terminal',
    running: false,
    launchable: true,
    identifier: 'com.apple.Terminal',
    iconPng: icons.terminal,
  ),
];

String _device(Locale locale) =>
    locale.languageCode == 'zh' ? '设计部的 MacBook' : "Design team's MacBook";

MockRemoteSession _mac(Locale locale, List<WorkspaceApp> apps) => MockRemoteSession(
  options: MockOptions.test(
    remoteVirtualDisplays: true,
    appView: MockAppViewOptions(apps: apps),
  ),
  sessionId: 'shot-shell',
  peerId: 'design-mac',
  peerName: _device(locale),
  peerPlatform: DevicePlatform.macos,
);

class _Desktop {
  _Desktop(this.shell, this.desktop, this.memory, this.workspace);

  final RemoteAppShell shell;
  final FakeDesktopIntegration desktop;
  final AppDesktopMemory memory;
  final Workspace workspace;
}

/// A shell on a fake desktop, the way the program has it on Windows (or on a Mac).
Future<_Desktop> _desktop(WidgetTester tester, Locale locale, {bool mac = false}) async {
  final host = FakeWindowHost(
    caps: WindowCapabilities(platform: mac ? 'macos' : 'windows', multiView: true),
  );
  final workspace = Workspace(host: host);
  Workspace.instance = workspace;
  await tester.runAsync(workspace.init);
  addTearDown(workspace.dispose);
  final desktop = FakeDesktopIntegration();
  addTearDown(desktop.dispose);
  final memory = AppDesktopMemory();
  final shell = RemoteAppShell(
    integration: desktop,
    memory: memory,
    workspace: workspace,
    l10n: () => lookupAppLocalizations(locale),
    isMac: mac,
  );
  RemoteAppShell.instance = shell;
  addTearDown(() {
    shell.dispose();
    RemoteAppShell.instance = null;
  });
  return _Desktop(shell, desktop, memory, workspace);
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

Future<void> _end(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 30));
}

/// The window of a remote app, shown in one window, with the app on.
Future<SessionAppView> _pumpAppWindow(
  WidgetTester tester,
  MockRemoteSession session,
  WorkspaceApp app, {
  required Locale locale,
  required Brightness brightness,
}) async {
  final controls = FakeWindowControls();
  shotSize(tester, const Size(960, 600));
  tester.view.display.size = const Size(1920, 1080);
  await tester.pumpWidget(
    shotApp(
      WindowScope(
        controls: controls,
        child: SessionPage(session: session, appView: true),
      ),
      brightness: brightness,
      locale: locale,
    ),
  );
  await _settle(tester);
  final appView = SessionAppView.of(session)!;
  unawaited(appView.open(app, controls: controls, title: (name) => name));
  await _settle(tester);
  await tester.pump(const Duration(milliseconds: 50));
  await _settle(tester);
  return appView;
}

/// The pointer rests in the middle of the top edge: the toolbar comes out.
Future<void> _revealToolbar(WidgetTester tester) async {
  final zone = tester.getCenter(find.byKey(const ValueKey('app-view-reveal-zone')));
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: const Offset(300, 300));
  addTearDown(mouse.removePointer);
  await mouse.moveTo(zone);
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
}

Finder _inRow(int id, String key) => find.descendant(
  of: find.byKey(ValueKey('app-picker-row-$id')),
  matching: find.byKey(ValueKey(key)),
);

void main() {
  setUpAll(loadShotFonts);

  for (final (tag, locale, brightness) in _variants) {
    final zh = locale.languageCode == 'zh';

    /// The list of apps with shortcuts made for two of them.
    Future<(_Desktop, MockRemoteSession, SessionAppView, List<WorkspaceApp>)> pumpPicker(
      WidgetTester tester, {
      bool mac = false,
      bool seed = true,
    }) async {
      final icons = (await tester.runAsync(_icons))!;
      final apps = _apps(icons, zh);
      final session = _mac(locale, apps);
      addTearDown(session.close);
      final d = await _desktop(tester, locale, mac: mac);
      if (seed) {
        await tester.runAsync(() async {
          await d.shell.addShortcut(
            AppTarget.of(session, apps[0], deviceName: _device(locale)),
            desktop: true,
          );
          await d.shell.addShortcut(AppTarget.of(session, apps[1], deviceName: _device(locale)));
        });
      }
      shotSize(tester, const Size(900, 720));
      await tester.pumpWidget(
        shotApp(const SizedBox.expand(), brightness: brightness, locale: locale),
      );
      final appView = SessionAppView.of(session)!;
      unawaited(
        showAppViewPicker(
          tester.element(find.byType(Scaffold)),
          appView: appView,
          peerName: _device(locale),
        ),
      );
      await tester.pumpAndSettle();
      return (d, session, appView, apps);
    }

    testWidgets('the list of apps with shortcuts, $tag', (tester) async {
      await pumpPicker(tester);
      await saveShot(tester, 'picker-shortcuts-$tag');
    }, skip: !canShoot);

    testWidgets('the list of apps, the menu of an app without a shortcut, $tag', (tester) async {
      await pumpPicker(tester);
      await tester.tap(_inRow(3, 'app-shortcut-button'));
      await tester.pumpAndSettle();
      await saveShot(tester, 'picker-shortcut-menu-$tag');
    }, skip: !canShoot);

    testWidgets('the list of apps, the menu of an app with a shortcut, $tag', (tester) async {
      await pumpPicker(tester);
      await tester.tap(_inRow(2, 'app-shortcut-button'));
      await tester.pumpAndSettle();
      await saveShot(tester, 'picker-shortcut-menu-added-$tag');
    }, skip: !canShoot);

    testWidgets('the list of apps on a Mac, the menu, $tag', (tester) async {
      await pumpPicker(tester, mac: true, seed: false);
      await tester.tap(_inRow(1, 'app-shortcut-button'));
      await tester.pumpAndSettle();
      await saveShot(tester, 'picker-shortcut-menu-mac-$tag');
    }, skip: !canShoot);

    testWidgets('the toolbar of the window of an app, $tag', (tester) async {
      final icons = (await tester.runAsync(_icons))!;
      final apps = _apps(icons, zh);
      final session = _mac(locale, apps);
      addTearDown(session.close);
      final d = await _desktop(tester, locale);
      await tester.runAsync(
        () => d.shell.addShortcut(AppTarget.of(session, apps[1], deviceName: _device(locale))),
      );
      await _pumpAppWindow(tester, session, apps[1], locale: locale, brightness: brightness);
      await _revealToolbar(tester);
      await saveShot(tester, 'toolbar-$tag');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the toolbar with its shortcut menu, $tag', (tester) async {
      final icons = (await tester.runAsync(_icons))!;
      final apps = _apps(icons, zh);
      final session = _mac(locale, apps);
      addTearDown(session.close);
      await _desktop(tester, locale);
      await _pumpAppWindow(tester, session, apps[1], locale: locale, brightness: brightness);
      await _revealToolbar(tester);
      await tester.tap(find.byKey(const ValueKey('app-shortcut-button')));
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'toolbar-shortcut-menu-$tag');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the toolbar once the shortcut was made, $tag', (tester) async {
      final icons = (await tester.runAsync(_icons))!;
      final apps = _apps(icons, zh);
      final session = _mac(locale, apps);
      addTearDown(session.close);
      await _desktop(tester, locale);
      await _pumpAppWindow(tester, session, apps[1], locale: locale, brightness: brightness);
      await _revealToolbar(tester);
      await tester.tap(find.byKey(const ValueKey('app-shortcut-button')));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.byKey(const ValueKey('app-shortcut-add-menu')));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 400));
      await saveShot(tester, 'toolbar-shortcut-done-$tag');
      await tester.pump(kShortcutFlashTime + const Duration(milliseconds: 200));
      await _end(tester);
    }, skip: !canShoot);

    for (final (name, step) in [
      ('connecting', AppOpeningStep.connecting),
      ('starting', AppOpeningStep.starting),
    ]) {
      testWidgets('the card while an app opens from a shortcut, $name, $tag', (tester) async {
        final icons = (await tester.runAsync(_icons))!;
        final progress = AppOpeningProgress(
          appName: zh ? '微信' : 'WeChat',
          deviceName: _device(locale),
          icon: icons.wechat,
        )..setStep(step);
        addTearDown(progress.dispose);
        shotSize(tester, const Size(420, 300 + _captionHeight));
        await tester.pumpWidget(
          shotApp(
            Column(
              children: [
                _Caption(title: 'KubeDesk', dark: brightness == Brightness.dark),
                Expanded(child: AppOpeningCard(progress: progress)),
              ],
            ),
            brightness: brightness,
            locale: locale,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await saveShot(tester, 'opening-$name-$tag');
        await _end(tester);
      }, skip: !canShoot);
    }

    testWidgets('the main window when an app did not open, $tag', (tester) async {
      await createEnv(tester);
      final d = await _desktop(tester, locale);
      final launcher = AppLinkLauncher(
        shell: d.shell,
        workspace: d.workspace,
        client: KubeDeskClient.instance,
        presenter: _SilentPresenter(),
        l10n: () => lookupAppLocalizations(locale),
        connect: (peerId, progress, presenter) => Future.error(const KdError(KdErrorCode.offline)),
      );
      addTearDown(launcher.dispose);
      AppDesktopMemory.instance = d.memory;
      d.memory.noteUsed(
        'design-mac',
        'com.tencent.xinWeChat',
        appName: zh ? '微信' : 'WeChat',
        deviceName: _device(locale),
      );
      await tester.runAsync(
        () => launcher.open(buildAppLink('design-mac', 'com.tencent.xinWeChat')),
      );
      shotSize(tester, const Size(1000, 720));
      await tester.pumpWidget(
        shotApp(
          Column(
            children: [
              AppLinkBanner(launcher: launcher, isMain: true),
              const Expanded(child: HomePage()),
            ],
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
      await saveShot(tester, 'failed-$tag');
      await _end(tester);
      AppDesktopMemory.instance = null;
    }, skip: !canShoot);

    testWidgets('the tray menu, $tag', (tester) async {
      final icons = (await tester.runAsync(_icons))!;
      final apps = _apps(icons, zh);
      final session = _mac(locale, apps);
      addTearDown(session.close);
      final d = await _desktop(tester, locale);
      await _pumpAppWindow(tester, session, apps[0], locale: locale, brightness: brightness);
      session.simulateAppViewBadge('3');
      await _settle(tester);
      final items = d.desktop.trayMenu;
      shotSize(tester, const Size(560, 420));
      await tester.pumpWidget(
        shotApp(
          _TrayStandIn(items: items, dark: brightness == Brightness.dark),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pump();
      await saveShot(tester, 'tray-$tag');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('a notification, $tag', (tester) async {
      final icons = (await tester.runAsync(_icons))!;
      final apps = _apps(icons, zh);
      final session = _mac(locale, apps);
      addTearDown(session.close);
      final d = await _desktop(tester, locale);
      await _pumpAppWindow(tester, session, apps[0], locale: locale, brightness: brightness);
      session.simulateAppViewNotification(
        title: zh ? '小林' : 'Lin',
        body: zh ? '下午的评审改到三点了，记得带样稿。' : 'The review moved to 3 pm. Bring the draft.',
      );
      await _settle(tester);
      final shown = d.desktop.notifications.single;
      shotSize(tester, const Size(560, 220));
      await tester.pumpWidget(
        shotApp(
          _ToastStandIn(notification: shown, dark: brightness == Brightness.dark),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pump();
      await saveShot(tester, 'notification-$tag');
      await _end(tester);
    }, skip: !canShoot);

    testWidgets('the settings, $tag', (tester) async {
      final icons = (await tester.runAsync(_icons))!;
      final memory = AppDesktopMemory()
        ..noteUsed(
          'design-mac',
          'com.tencent.xinWeChat',
          appName: zh ? '微信' : 'WeChat',
          deviceName: _device(locale),
          iconPng: icons.wechat,
          at: DateTime.utc(2026, 12, 9),
        )
        ..noteUsed(
          'design-mac',
          'com.google.Chrome',
          appName: 'Google Chrome',
          deviceName: _device(locale),
          iconPng: icons.chrome,
          at: DateTime.utc(2026, 12, 8),
        )
        ..noteUsed(
          'home-mac',
          'com.apple.Notes',
          appName: zh ? '备忘录' : 'Notes',
          deviceName: zh ? '家里的 Mac mini' : 'Mac mini at home',
          iconPng: icons.notes,
          at: DateTime.utc(2026, 12, 3),
        )
        ..setNotifications('design-mac', 'com.google.Chrome', false)
        ..rememberShortcut(
          'design-mac',
          'com.tencent.xinWeChat',
          placement: ShortcutPlacement.menuAndDesktop,
          name: 'WeChat',
          appName: zh ? '微信' : 'WeChat',
          deviceName: _device(locale),
        );
      final island = AppViewMemory(
        islandStyle: zh ? AppIslandStyle.bar : AppIslandStyle.capsule,
      );
      shotSize(tester, const Size(860, 920));
      await tester.pumpWidget(
        shotApp(
          Builder(
            builder: (context) => ColoredBox(
              color: context.kd.canvas,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(24),
                    child: RemoteAppsSettingsSection(memory: memory, island: island, isMac: false),
                  ),
                ),
              ),
            ),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
      await saveShot(tester, 'settings-$tag');
    }, skip: !canShoot);

    testWidgets('the settings with no app used yet, $tag', (tester) async {
      final memory = AppDesktopMemory();
      shotSize(tester, const Size(860, 420));
      await tester.pumpWidget(
        shotApp(
          Builder(
            builder: (context) => ColoredBox(
              color: context.kd.canvas,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(24),
                    child: RemoteAppsSettingsSection(memory: memory, isMac: true),
                  ),
                ),
              ),
            ),
          ),
          brightness: brightness,
          locale: locale,
        ),
      );
      await tester.pumpAndSettle();
      await saveShot(tester, 'settings-empty-mac-$tag');
    }, skip: !canShoot);
  }
}

const double _captionHeight = 32;

/// What stands in for the title bar of a small window on Windows.
class _Caption extends StatelessWidget {
  const _Caption({required this.title, required this.dark});

  final String title;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final ink = dark ? const Color(0xFFF2F2F2) : const Color(0xFF1A1A1A);
    return Container(
      height: _captionHeight,
      color: dark ? const Color(0xFF202020) : const Color(0xFFF3F3F3),
      child: Row(
        children: [
          const SizedBox(width: 12),
          Text(
            title,
            style: TextStyle(fontFamily: 'KdShot', fontSize: 12, color: ink),
          ),
          const Spacer(),
          for (final glyph in [Icons.remove, Icons.close])
            SizedBox(
              width: 46,
              height: _captionHeight,
              child: Icon(glyph, size: 14, color: ink),
            ),
        ],
      ),
    );
  }
}

class _SilentPresenter implements AppOpeningPresenter {
  @override
  Future<void> hide() async {}

  @override
  Future<void> show(AppOpeningProgress progress) async {}

  @override
  Future<void> showMain() async {}
}

/// What stands in for the menu of the tray on Windows, which the system draws: the items
/// the program gave it, over a strip of the task bar.
class _TrayStandIn extends StatelessWidget {
  const _TrayStandIn({required this.items, required this.dark});

  final List<TrayItem> items;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final ink = dark ? const Color(0xFFF2F2F2) : const Color(0xFF1A1A1A);
    final muted = dark ? const Color(0xFF9A9A9A) : const Color(0xFF7A7A7A);
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark
              ? const [Color(0xFF1B2A4A), Color(0xFF0E1526)]
              : const [Color(0xFFBBD3F2), Color(0xFFE4EEFB)],
        ),
      ),
      child: Stack(
        children: [
          Positioned(
            right: 30,
            bottom: 56,
            width: 290,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 6),
              decoration: BoxDecoration(
                color: dark ? const Color(0xFF2B2B2B) : const Color(0xFFFAFAFA),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: dark ? const Color(0x33FFFFFF) : const Color(0x1F000000),
                ),
                boxShadow: const [
                  BoxShadow(color: Color(0x40000000), blurRadius: 24, offset: Offset(0, 8)),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final item in items)
                    if (item.separator)
                      Container(
                        height: 1,
                        margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
                        color: dark ? const Color(0x22FFFFFF) : const Color(0x14000000),
                      )
                    else
                      Container(
                        height: 34,
                        alignment: Alignment.centerLeft,
                        margin: const EdgeInsets.symmetric(horizontal: 4),
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Text(
                          item.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: 'KdShot',
                            fontSize: item.enabled ? 13 : 12,
                            color: item.enabled ? ink : muted,
                          ),
                        ),
                      ),
                ],
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 44,
            child: Container(
              color: dark ? const Color(0xE6202020) : const Color(0xE6F3F3F3),
              alignment: Alignment.centerRight,
              padding: const EdgeInsets.only(right: 22),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.keyboard_arrow_up_rounded, size: 18, color: ink),
                  const SizedBox(width: 14),
                  Container(
                    width: 22,
                    height: 22,
                    decoration: BoxDecoration(
                      color: dark ? const Color(0x33FFFFFF) : const Color(0x14000000),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Icon(Icons.cast_connected_rounded, size: 14, color: ink),
                  ),
                  const SizedBox(width: 14),
                  Icon(Icons.wifi_rounded, size: 16, color: ink),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// What stands in for a notification of Windows, which the system draws: the title, the text
/// and the icon the program gave it.
class _ToastStandIn extends StatelessWidget {
  const _ToastStandIn({required this.notification, required this.dark});

  final DesktopNotification notification;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final ink = dark ? const Color(0xFFF2F2F2) : const Color(0xFF1A1A1A);
    final muted = dark ? const Color(0xFFB0B0B0) : const Color(0xFF5A5A5A);
    final lines = notification.body.split('\n');
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dark
              ? const [Color(0xFF1B2A4A), Color(0xFF0E1526)]
              : const [Color(0xFFBBD3F2), Color(0xFFE4EEFB)],
        ),
      ),
      alignment: Alignment.bottomRight,
      padding: const EdgeInsets.all(24),
      child: Container(
        width: 380,
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
        decoration: BoxDecoration(
          color: dark ? const Color(0xFF2B2B2B) : const Color(0xFFFAFAFA),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: dark ? const Color(0x33FFFFFF) : const Color(0x1F000000)),
          boxShadow: const [
            BoxShadow(color: Color(0x40000000), blurRadius: 24, offset: Offset(0, 8)),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.cast_connected_rounded, size: 14, color: muted),
                const SizedBox(width: 6),
                Text(
                  'KubeDesk',
                  style: TextStyle(fontFamily: 'KdShot', fontSize: 11, color: muted),
                ),
                const Spacer(),
                Icon(Icons.close_rounded, size: 14, color: muted),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (notification.iconPng != null)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.memory(notification.iconPng!, width: 48, height: 48),
                  ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        notification.title,
                        style: TextStyle(
                          fontFamily: 'KdShot',
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      for (final line in lines)
                        Text(
                          line,
                          style: TextStyle(fontFamily: 'KdShot', fontSize: 12, color: muted),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
