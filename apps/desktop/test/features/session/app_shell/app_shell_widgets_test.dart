import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/app_shell/app_opening.dart';
import 'package:kubedesk_desktop/features/session/app_shell/app_shortcut_button.dart';
import 'package:kubedesk_desktop/features/session/app_shell/app_target.dart';
import 'package:kubedesk_desktop/features/session/app_shell/remote_app_shell.dart';
import 'package:kubedesk_desktop/features/session/app_view_picker.dart';
import 'package:kubedesk_desktop/features/session/app_view_toolbar.dart';
import 'package:kubedesk_desktop/features/session/session_app_view.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/shell/app_desktop_memory.dart';
import 'package:kubedesk_desktop/windowing/desktop_integration.dart';
import 'package:kubedesk_desktop/windowing/fake_desktop_integration.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../../../windowing/fake_window_host.dart';
import '../../onboarding/_harness.dart';
import '../_harness.dart';
import '_shell_harness.dart';

const _target = AppTarget(
  peerId: 'office-mac',
  deviceName: 'Office Mac',
  appKey: 'com.tencent.xinWeChat',
  appName: 'WeChat',
);

/// A shell on a fake desktop, for widgets that only need to find one.
Future<(RemoteAppShell, FakeDesktopIntegration)> _shell({
  bool mac = false,
  FakeDesktopIntegration? desktop,
  AppLocalizations Function()? l10n,
}) async {
  final host = FakeWindowHost(
    caps: WindowCapabilities(platform: mac ? 'macos' : 'windows', multiView: true),
  );
  final workspace = Workspace(host: host);
  await workspace.init();
  addTearDown(workspace.dispose);
  final fake = desktop ?? FakeDesktopIntegration();
  addTearDown(fake.dispose);
  final shell = RemoteAppShell(
    integration: fake,
    memory: AppDesktopMemory(),
    workspace: workspace,
    l10n: l10n ?? english,
  );
  addTearDown(shell.dispose);
  return (shell, fake);
}

Future<void> _pumpButton(
  WidgetTester tester,
  RemoteAppShell? shell, {
  AppTarget target = _target,
  Locale locale = const Locale('en'),
  ValueChanged<bool>? onOpenChanged,
}) async {
  setTestSize(tester, const Size(500, 500));
  await tester.pumpWidget(
    harness(
      Align(
        alignment: Alignment.topLeft,
        child: Padding(
          padding: const EdgeInsets.all(40),
          child: AppShortcutButton(target: target, shell: shell, onOpenChanged: onOpenChanged),
        ),
      ),
      locale: locale,
    ),
  );
}

Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('app-shortcut-button')));
  await tester.pumpAndSettle();
}

Finder _item(String key) => find.byKey(ValueKey(key));

void main() {
  group('the shortcut button', () {
    testWidgets('offers the Start menu and the desktop where there is no shortcut yet', (
      tester,
    ) async {
      final (shell, desktop) = await _shell();
      await _pumpButton(tester, shell);
      expect(find.byIcon(Icons.push_pin_outlined), findsOneWidget);
      await _open(tester);
      expect(find.text('Add to Start menu'), findsOneWidget);
      expect(find.text('Add to desktop'), findsOneWidget);
      expect(find.text('Remove shortcut'), findsNothing);
      expect(
        find.text(
          'Open this app straight from the Start menu, the desktop or the taskbar, without opening KubeDesk first.',
        ),
        findsOneWidget,
      );
      expect(desktop.shortcuts, isEmpty);
    });

    testWidgets('adds one to the Start menu, says so, and then offers the rest', (tester) async {
      final (shell, desktop) = await _shell();
      await _pumpButton(tester, shell);
      await _open(tester);
      await tester.tap(_item('app-shortcut-add-menu'));
      await tester.pumpAndSettle();
      final shortcut = desktop.shortcuts.values.single;
      expect(shortcut.name, 'WeChat (Office Mac)');
      expect(shortcut.link, buildAppLink('office-mac', 'com.tencent.xinWeChat'));
      expect(shortcut.desktop, isFalse);
      // For a moment the button says it was done, then it shows where the shortcut is.
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      await tester.pump(kShortcutFlashTime + const Duration(milliseconds: 100));
      expect(find.byIcon(Icons.push_pin_rounded), findsOneWidget);

      await _open(tester);
      expect(find.text('In the Start menu'), findsOneWidget);
      expect(find.text('Add to desktop'), findsOneWidget);
      expect(find.text('Remove shortcut'), findsOneWidget);
      // What is there is not offered again.
      final inMenu = tester.widget<MenuItemButton>(_item('app-shortcut-in-menu'));
      expect(inMenu.onPressed, isNull);
    });

    testWidgets('adds the desktop copy, and takes everything away', (tester) async {
      final (shell, desktop) = await _shell();
      await _pumpButton(tester, shell);
      await _open(tester);
      await tester.tap(_item('app-shortcut-add-desktop'));
      await tester.pumpAndSettle();
      expect(desktop.shortcuts.values.single.desktop, isTrue);
      await tester.pump(kShortcutFlashTime + const Duration(milliseconds: 100));

      await _open(tester);
      expect(find.text('In the Start menu'), findsOneWidget);
      expect(find.text('On the desktop'), findsOneWidget);
      expect(find.text('Add to desktop'), findsNothing);
      await tester.tap(_item('app-shortcut-remove'));
      await tester.pumpAndSettle();
      expect(desktop.shortcuts, isEmpty);
      await tester.pump(kShortcutFlashTime + const Duration(milliseconds: 100));
      expect(find.byIcon(Icons.push_pin_outlined), findsOneWidget);
    });

    testWidgets('on a Mac it says Applications, and has no desktop', (tester) async {
      final (shell, desktop) = await _shell(mac: true);
      await _pumpButton(tester, shell);
      await _open(tester);
      expect(find.text('Add to Applications'), findsOneWidget);
      expect(find.text('Add to Start menu'), findsNothing);
      expect(find.text('Add to desktop'), findsNothing);
      expect(
        find.text(
          'Open this app straight from Launchpad or the Dock, without opening KubeDesk first.',
        ),
        findsOneWidget,
      );
      await tester.tap(_item('app-shortcut-add-applications'));
      await tester.pumpAndSettle();
      expect(desktop.shortcuts, hasLength(1));
      await tester.pump(kShortcutFlashTime + const Duration(milliseconds: 100));
      await _open(tester);
      expect(find.text('In Applications'), findsOneWidget);
      expect(find.text('Remove shortcut'), findsOneWidget);
    });

    testWidgets('says in the button when it could not be done, and leaves no mark', (tester) async {
      final (shell, _) = await _shell(desktop: _Refusing());
      await _pumpButton(tester, shell);
      await _open(tester);
      await tester.tap(_item('app-shortcut-add-menu'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
      expect(shell.shortcutOf(_target), ShortcutPlacement.none);
      await tester.pump(kShortcutFlashTime + const Duration(milliseconds: 100));
      expect(find.byIcon(Icons.push_pin_outlined), findsOneWidget);
    });

    testWidgets('is in Chinese too', (tester) async {
      final (shell, _) = await _shell(l10n: chinese);
      await _pumpButton(tester, shell, locale: const Locale('zh'));
      await _open(tester);
      expect(find.text('添加到开始菜单'), findsOneWidget);
      expect(find.text('添加到桌面'), findsOneWidget);
      await tester.tap(_item('app-shortcut-add-menu'));
      await tester.pumpAndSettle();
      expect(
        shell.memory.record('office-mac', 'com.tencent.xinWeChat')!.shortcutName,
        'WeChat（Office Mac）',
      );
    });

    testWidgets('is not there without a desktop to put shortcuts on, or for an app with no link', (
      tester,
    ) async {
      await _pumpButton(tester, null);
      expect(find.byKey(const ValueKey('app-shortcut-button')), findsNothing);
      final (shell, _) = await _shell();
      await _pumpButton(
        tester,
        shell,
        target: const AppTarget(
          peerId: 'office-mac',
          deviceName: 'Office Mac',
          appKey: 'a/b',
          appName: 'Odd',
        ),
      );
      expect(find.byKey(const ValueKey('app-shortcut-button')), findsNothing);
      // A computer that is told by an address and not by an ID has no link either.
      await _pumpButton(
        tester,
        shell,
        target: const AppTarget(
          peerId: 'host.example:21118',
          deviceName: 'Guest',
          appKey: 'x',
          appName: 'X',
        ),
      );
      expect(find.byKey(const ValueKey('app-shortcut-button')), findsNothing);
    });

    testWidgets('tells when its menu is open', (tester) async {
      final (shell, _) = await _shell();
      final changes = <bool>[];
      await _pumpButton(tester, shell, onOpenChanged: changes.add);
      await _open(tester);
      expect(changes, [true]);
      await tester.tapAt(const Offset(450, 450));
      await tester.pumpAndSettle();
      expect(changes, [true, false]);
    });
  });

  group('in the list of apps', () {
    Future<void> pumpPicker(WidgetTester tester, {required RemoteAppShell? shell}) async {
      RemoteAppShell.instance = shell;
      addTearDown(() => RemoteAppShell.instance = null);
      final session = MockRemoteSession(
        options: const MockOptions.test(
          remoteVirtualDisplays: true,
          appView: MockAppViewOptions(
            apps: [
              WorkspaceApp(
                id: 1,
                name: 'WeChat',
                running: true,
                launchable: true,
                identifier: 'com.tencent.xinWeChat',
              ),
              WorkspaceApp(
                id: 2,
                name: 'Gone',
                running: false,
                launchable: false,
                identifier: 'com.example.Gone',
              ),
            ],
          ),
        ),
        sessionId: 'picker',
        peerId: 'office-mac',
        peerName: 'Office Mac',
        peerPlatform: DevicePlatform.macos,
      );
      addTearDown(session.close);
      setTestSize(tester, const Size(700, 700));
      await tester.pumpWidget(
        harness(
          AppViewPickerDialog(appView: SessionAppView.of(session)!, peerName: 'Office Mac'),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('every app that can be opened has a shortcut button', (tester) async {
      final (shell, _) = await _shell();
      await pumpPicker(tester, shell: shell);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('app-picker-row-1')),
          matching: find.byKey(const ValueKey('app-shortcut-button')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('app-picker-row-2')),
          matching: find.byKey(const ValueKey('app-shortcut-button')),
        ),
        findsNothing,
      );
    });

    testWidgets('the button makes the shortcut and does not choose the app', (tester) async {
      final (shell, desktop) = await _shell();
      await pumpPicker(tester, shell: shell);
      await tester.tap(find.byKey(const ValueKey('app-shortcut-button')));
      await tester.pumpAndSettle();
      await tester.tap(_item('app-shortcut-add-menu'));
      await tester.pumpAndSettle();
      expect(desktop.shortcuts.values.single.name, 'WeChat (Office Mac)');
      // The list is still up: nothing was opened.
      expect(find.byKey(const ValueKey('app-picker-row-1')), findsOneWidget);
      await tester.pump(kShortcutFlashTime + const Duration(milliseconds: 100));
      expect(find.byIcon(Icons.push_pin_rounded), findsOneWidget);
    });

    testWidgets('there is none where the program has no desktop to put it on', (tester) async {
      await pumpPicker(tester, shell: null);
      expect(find.byKey(const ValueKey('app-shortcut-button')), findsNothing);
      expect(find.byKey(const ValueKey('app-picker-row-1')), findsOneWidget);
    });
  });

  group('in the toolbar of the app window', () {
    Future<(SessionAppView, MockRemoteSession)> pumpToolbar(
      WidgetTester tester, {
      RemoteAppShell? shell,
      AppViewToolbarReveal? reveal,
    }) async {
      RemoteAppShell.instance = shell;
      addTearDown(() => RemoteAppShell.instance = null);
      final session = MockRemoteSession(
        options: const MockOptions.test(remoteVirtualDisplays: true),
        sessionId: 'toolbar',
        peerId: 'office-mac',
        peerName: 'Office Mac',
        peerPlatform: DevicePlatform.macos,
      );
      addTearDown(session.close);
      final app = SessionAppView.of(session)!;
      const wechat = WorkspaceApp(
        id: 1,
        name: 'WeChat',
        running: true,
        launchable: true,
        identifier: 'com.tencent.xinWeChat',
      );
      unawaited(app.open(wechat, controls: FakeWindowControls(), title: (name) => name));
      setTestSize(tester, const Size(900, 500));
      await tester.pumpWidget(
        harness(
          Align(
            alignment: Alignment.topCenter,
            child: AppViewToolbar(
              session: session,
              appView: app,
              stats: ValueNotifier(const SessionStats()),
              onFullDesktop: () {},
              onEnd: () {},
              onActionDone: () {},
              onMenuChanged: reveal?.menuChanged,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      return (app, session);
    }

    testWidgets('has the shortcut button, which makes a shortcut of the app of the window', (
      tester,
    ) async {
      final (shell, desktop) = await _shell();
      await pumpToolbar(tester, shell: shell);
      expect(find.byKey(const ValueKey('app-shortcut-button')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('app-shortcut-button')));
      await tester.pumpAndSettle();
      await tester.tap(_item('app-shortcut-add-desktop'));
      await tester.pumpAndSettle();
      final shortcut = desktop.shortcuts.values.single;
      expect(shortcut.name, 'WeChat (Office Mac)');
      expect(shortcut.desktop, isTrue);
      await tester.pump(kShortcutFlashTime + const Duration(milliseconds: 100));
    });

    testWidgets('has none where the program has no desktop to put it on', (tester) async {
      await pumpToolbar(tester);
      expect(find.byKey(const ValueKey('app-shortcut-button')), findsNothing);
      expect(find.byKey(const ValueKey('app-view-end')), findsOneWidget);
    });

    testWidgets('stays out while the menu is open, and goes when it is closed', (tester) async {
      final (shell, _) = await _shell();
      final reveal = AppViewToolbarReveal();
      addTearDown(reveal.dispose);
      await pumpToolbar(tester, shell: shell, reveal: reveal);
      expect(reveal.visible, isFalse);
      await tester.tap(find.byKey(const ValueKey('app-shortcut-button')));
      await tester.pumpAndSettle();
      expect(reveal.visible, isTrue);
      // The pointer left the toolbar for the menu: it is not hidden.
      reveal
        ..toolbarEntered()
        ..toolbarExited();
      await tester.pump(const Duration(seconds: 2));
      expect(reveal.visible, isTrue);
      await tester.tapAt(const Offset(10, 480));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));
      expect(reveal.visible, isFalse);
    });
  });

  group('the card of an app that opens', () {
    Future<void> pumpCard(
      WidgetTester tester,
      AppOpeningProgress progress, {
      Locale locale = const Locale('en'),
    }) async {
      setTestSize(tester, const Size(420, 300));
      await tester.pumpWidget(harness(AppOpeningCard(progress: progress), locale: locale));
      await tester.pump();
    }

    testWidgets('says which app on which computer, and how far it has come', (tester) async {
      final progress = AppOpeningProgress(appName: 'WeChat', deviceName: 'MacBook');
      addTearDown(progress.dispose);
      await pumpCard(tester, progress);
      expect(find.text('Opening WeChat (MacBook)…'), findsOneWidget);
      expect(find.text('Contacting the server and the device…'), findsOneWidget);
      progress.connectStage(SessionStateKind.waitingApproval);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Waiting for the other side to accept…'), findsOneWidget);
      progress.connectStage(SessionStateKind.connected);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Starting WeChat on the other computer…'), findsOneWidget);
      progress.setStep(AppOpeningStep.windows);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Waiting for its window…'), findsOneWidget);
    });

    testWidgets('is in Chinese too, and takes the name the other computer gives the app', (
      tester,
    ) async {
      final progress = AppOpeningProgress(appName: 'com.tencent.xinWeChat', deviceName: 'MacBook');
      addTearDown(progress.dispose);
      await pumpCard(tester, progress, locale: const Locale('zh'));
      expect(find.text('正在打开 com.tencent.xinWeChat（MacBook）…'), findsOneWidget);
      progress.setApp('微信', null);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('正在打开 微信（MacBook）…'), findsOneWidget);
      expect(find.text('取消'), findsOneWidget);
    });

    testWidgets('Cancel asks to stop, once', (tester) async {
      final progress = AppOpeningProgress(appName: 'WeChat', deviceName: 'MacBook');
      addTearDown(progress.dispose);
      var stopped = 0;
      progress.onCancel = () => stopped++;
      await pumpCard(tester, progress);
      await tester.tap(find.byKey(const ValueKey('app-opening-cancel')));
      await tester.pump();
      expect(stopped, 1);
      expect(progress.cancelled, isTrue);
      // Pressed again, or closed after, it is no new request.
      progress.cancel();
      expect(stopped, 1);
      expect(
        tester.widget<OutlinedButton>(find.byKey(const ValueKey('app-opening-cancel'))).onPressed,
        isNull,
      );
    });

    testWidgets('a card that opened has no cancel to ask for after it is done', (tester) async {
      final progress = AppOpeningProgress(appName: 'WeChat', deviceName: 'MacBook');
      addTearDown(progress.dispose);
      var stopped = 0;
      progress.onCancel = () => stopped++;
      progress.finish();
      progress.cancel();
      expect(stopped, 0);
      expect(progress.cancelled, isFalse);
    });
  });
}

/// A native layer that cannot make shortcuts.
class _Refusing extends FakeDesktopIntegration {
  @override
  Future<void> createShortcut(AppShortcut shortcut) => Future.error(StateError('no'));
}
