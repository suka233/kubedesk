import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/brand.dart';
import 'package:kubedesk_desktop/features/session/app_shell/app_target.dart';
import 'package:kubedesk_desktop/features/session/app_shell/remote_app_shell.dart';
import 'package:kubedesk_desktop/shell/app_desktop_memory.dart';
import 'package:kubedesk_desktop/windowing/desktop_integration.dart';
import 'package:kubedesk_desktop/windowing/fake_desktop_integration.dart';

import '../app_windows/_seamless_harness.dart';
import '_shell_harness.dart';

final _link = buildAppLink('office-mac', 'com.google.Chrome');

void main() {
  group('the groups of the windows on the task bar', () {
    seamlessTest('every top-level window joins the group of its app, with the app\'s icon', (
      tester,
    ) async {
      final r = await ShellRig.create();
      await r.openBrowser(tester, windows: [window(1, active: true), window(2, x: 300)]);
      expect(r.desktop.windowGroups.keys, unorderedEquals([r.rig.view(1), r.rig.view(2)]));
      for (final group in r.desktop.windowGroups.values) {
        expect(group.relaunchLink, _link);
        expect(group.id, _link.toString());
        // The app and the computer, so that the same app of another computer is another group.
        expect(group.name, 'Google Chrome (Office Mac)');
      }
    });

    seamlessTest('a window that opens later joins the group too, a menu does not', (tester) async {
      final r = await ShellRig.create();
      await r.openBrowser(tester);
      await r.rig.list(tester, [
        window(1, active: true),
        popup(5, parent: 1, x: 100, y: 100),
        window(3, x: 200),
      ]);
      expect(r.desktop.windowGroups.keys, unorderedEquals([r.rig.view(1), r.rig.view(3)]));
    });
  });

  seamlessTest('a window brings the app its picture where the list of apps had none', (
    tester,
  ) async {
    final r = await ShellRig.create();
    await r.openBrowser(tester);
    expect(r.desktop.windowGroups.values.first.iconPng, isNull);
    final picture = Uint8List.fromList([1, 2, 3]);
    await r.shell.windowOpened(r.rig.app, 77, icon: picture);
    expect(r.desktop.windowGroups[77]!.iconPng, picture);
    expect(r.memory.record('office-mac', 'com.google.Chrome')!.iconPng, picture);
    // Notifications carry it from then on.
    r.session.simulateAppViewNotification(title: 'Anna');
    await settle(tester);
    expect(r.desktop.notifications.single.iconPng, picture);
  });

  test('an app the other computer gives no identifier is told by its name in a link', () {
    const plain = WorkspaceApp(id: 9, name: 'Plain App', running: true, launchable: true);
    expect(appKeyOf(plain), 'Plain App');
    expect(tryBuildAppLink('office-mac', appKeyOf(plain)).toString(), contains('Plain%20App'));
    expect(
      appKeyOf(
        const WorkspaceApp(id: 1, name: 'X', running: false, launchable: true, identifier: ''),
      ),
      'X',
    );
    // A name with a slash in it cannot be a link; nothing is made of it.
    expect(tryBuildAppLink('office-mac', 'a/b'), isNull);
  });

  group('notifications', () {
    seamlessTest(
      'a notification of the app is shown here with its text, its icon and where it came from',
      (
        tester,
      ) async {
        final r = await ShellRig.create();
        await r.openBrowser(tester);
        r.session.simulateAppViewNotification(title: 'Anna', body: 'Lunch at noon?');
        await settle(tester);
        final shown = r.desktop.notifications.single;
        expect(shown.title, 'Anna');
        expect(shown.body, 'Lunch at noon?\nFrom Google Chrome on Office Mac');
        expect(shown.id, '$_link#1');
        expect(shown.iconPng, r.rig.app.launch!.icon);
      },
    );

    seamlessTest(
      'a notification with a title only, or a body only, still says where it came from',
      (
        tester,
      ) async {
        final r = await ShellRig.create();
        await r.openBrowser(tester);
        r.session
          ..simulateAppViewNotification(title: '3 new messages')
          ..simulateAppViewNotification(body: 'Only a body');
        await settle(tester);
        expect(r.desktop.notifications.map((n) => n.title), ['3 new messages', 'Google Chrome']);
        expect(r.desktop.notifications.map((n) => n.body), [
          'From Google Chrome on Office Mac',
          'Only a body\nFrom Google Chrome on Office Mac',
        ]);
      },
    );

    seamlessTest('the words of the notification follow the language', (tester) async {
      final r = await ShellRig.create(l10n: chinese);
      await r.openBrowser(tester);
      r.session.simulateAppViewNotification(title: '小王', body: '中午吃什么？');
      await settle(tester);
      expect(r.desktop.notifications.single.body, '中午吃什么？\n来自「Office Mac」上的 Google Chrome');
    });

    seamlessTest('the same notification told twice is shown once', (tester) async {
      final r = await ShellRig.create();
      await r.openBrowser(tester);
      r.session
        ..simulateAppViewNotification(title: 'Anna', sequence: 4)
        ..simulateAppViewNotification(title: 'Anna', sequence: 4)
        ..simulateAppViewNotification(title: 'Ben', sequence: 5);
      await settle(tester);
      expect(r.desktop.notifications.map((n) => n.title), ['Anna', 'Ben']);
    });

    seamlessTest('an app and computer the person turned notifications off for show none', (
      tester,
    ) async {
      final r = await ShellRig.create();
      r.memory.setNotifications(
        'office-mac',
        'com.google.Chrome',
        false,
        appName: 'Google Chrome',
        deviceName: 'Office Mac',
      );
      await r.openBrowser(tester);
      r.session.simulateAppViewNotification(title: 'Anna');
      await settle(tester);
      expect(r.desktop.notifications, isEmpty);
      // Turned on again, the next one is shown.
      r.memory.setNotifications('office-mac', 'com.google.Chrome', true);
      r.session.simulateAppViewNotification(title: 'Ben');
      await settle(tester);
      expect(r.desktop.notifications.map((n) => n.title), ['Ben']);
    });

    seamlessTest('a click on a notification asks for the app of its link', (tester) async {
      final r = await ShellRig.create();
      final asked = <Uri>[];
      r.shell.onOpenLink = asked.add;
      await r.openBrowser(tester);
      r.session.simulateAppViewNotification(title: 'Anna');
      await settle(tester);
      r.desktop.clickNotification(r.desktop.notifications.single.id);
      await settle(tester);
      expect(asked, [_link]);
      // One that is not ours is not a link to open.
      r.desktop.clickNotification('something else');
      await settle(tester);
      expect(asked, hasLength(1));
    });
  });

  group('the number on the icon', () {
    seamlessTest('goes on every window of the app, and off them again', (tester) async {
      final r = await ShellRig.create();
      await r.openBrowser(tester, windows: [window(1, active: true), window(2, x: 300)]);
      r.session.simulateAppViewBadge('7');
      await settle(tester);
      expect(r.desktop.badges, {r.rig.view(1): '7', r.rig.view(2): '7'});
      r.session.simulateAppViewBadge('12');
      await settle(tester);
      expect(r.desktop.badges.values, ['12', '12']);
      r.session.simulateAppViewBadge(null);
      await settle(tester);
      expect(r.desktop.badges, isEmpty);
    });

    seamlessTest('a window that opens while there is a number wears it', (tester) async {
      final r = await ShellRig.create();
      await r.openBrowser(tester);
      r.session.simulateAppViewBadge('3');
      await settle(tester);
      await r.rig.list(tester, [window(1, active: true), window(2, x: 300)]);
      expect(r.desktop.badges, {r.rig.view(1): '3', r.rig.view(2): '3'});
    });

    seamlessTest('goes with the app when it ends', (tester) async {
      final r = await ShellRig.create();
      await r.openBrowser(tester);
      r.session.simulateAppViewBadge('3');
      await settle(tester);
      final view = r.rig.view(1);
      r.session.simulateAppViewEnd(AppViewEndReason.appExited);
      await settle(tester);
      expect(r.desktop.badges.containsKey(view), isFalse);
      expect(r.shell.entries, isEmpty);
    });
  });

  group('the tray', () {
    seamlessTest('comes with the first app: open, the app in use, quit', (tester) async {
      final r = await ShellRig.create();
      expect(r.desktop.trayMenu, isEmpty);
      await r.openBrowser(tester);
      expect(r.desktop.trayMenu.map((i) => i.separator ? '-' : i.label), [
        'Open ${Brand.productName}',
        '-',
        'Remote apps in use',
        'Google Chrome (Office Mac)',
        '-',
        'Quit',
      ]);
      final app = r.desktop.trayMenu.firstWhere((i) => i.id.startsWith(kTrayAppPrefix));
      expect(app.id, '$kTrayAppPrefix$_link');
      expect(
        r.desktop.trayMenu.firstWhere((i) => i.label == 'Remote apps in use').enabled,
        isFalse,
      );
    });

    seamlessTest('shows what is unread for the app, and stops when it is read', (tester) async {
      final r = await ShellRig.create();
      await r.openBrowser(tester);
      r.session.simulateAppViewBadge('5');
      await settle(tester);
      expect(
        r.desktop.trayMenu.map((i) => i.label),
        contains('Google Chrome (Office Mac) · 5 unread'),
      );
      r.session.simulateAppViewBadge('');
      await settle(tester);
      expect(r.desktop.trayMenu.map((i) => i.label), contains('Google Chrome (Office Mac)'));
    });

    seamlessTest('goes back to open and quit when the app ends, and keeps the tray', (
      tester,
    ) async {
      final r = await ShellRig.create();
      await r.openBrowser(tester);
      r.session.simulateAppViewEnd(AppViewEndReason.hostEnded);
      await settle(tester);
      expect(r.desktop.trayMenu.map((i) => i.separator ? '-' : i.label), [
        'Open ${Brand.productName}',
        '-',
        'Quit',
      ]);
    });

    seamlessTest(
      'open brings the main window forward, quit asks to close it, an app comes forward',
      (
        tester,
      ) async {
        final session = SeamlessMac();
        final r = await ShellRig.create(session: session, stopSessions: session.close);
        final asked = <Uri>[];
        r.shell.onOpenLink = asked.add;
        await r.openBrowser(tester);
        final main = r.workspace.mainWindow.viewId;
        r.desktop.tapTrayItem(kTrayOpen);
        await settle(tester);
        expect(r.host.calls, contains('focus:$main'));
        r.desktop.tapTrayItem('$kTrayAppPrefix$_link');
        await settle(tester);
        expect(asked, [_link]);
        r.desktop.tapTrayItem(kTrayQuit);
        await settle(tester);
        // The session belongs to the remote app. There is no session tab.
        expect(session.currentState.closeReason, 'local');
        expect(r.host.calls, contains('quit'));
      },
    );

    seamlessTest('a header is no entry to choose', (tester) async {
      final r = await ShellRig.create();
      final asked = <Uri>[];
      r.shell.onOpenLink = asked.add;
      await r.openBrowser(tester);
      r.desktop.tapTrayItem('remote-apps');
      await settle(tester);
      expect(asked, isEmpty);
    });
  });

  group('staying in the tray', () {
    seamlessTest('is asked for while a window of the app is open', (tester) async {
      final r = await ShellRig.create();
      expect(r.desktop.keepInTray, isFalse);
      await r.openBrowser(tester);
      expect(r.desktop.keepInTray, isTrue);
      r.session.simulateAppViewEnd(AppViewEndReason.appExited);
      await settle(tester);
      expect(r.desktop.keepInTray, isFalse);
    });

    seamlessTest('is not asked for where the person turned it off, and follows the switch', (
      tester,
    ) async {
      final r = await ShellRig.create(memory: AppDesktopMemory(keepInTray: false));
      await r.openBrowser(tester);
      expect(r.desktop.keepInTray, isFalse);
      r.memory.setKeepInTray(true);
      await settle(tester);
      expect(r.desktop.keepInTray, isTrue);
      r.memory.setKeepInTray(false);
      await settle(tester);
      expect(r.desktop.keepInTray, isFalse);
    });
  });

  group('shortcuts', () {
    AppTarget target(ShellRig r) => AppTarget(
      peerId: 'office-mac',
      deviceName: 'Office Mac',
      appKey: 'com.google.Chrome',
      appName: 'Google Chrome',
      iconPng: r.rig.app.launch?.icon,
    );

    seamlessTest('one in the Start menu, then one on the desktop as well, then none', (
      tester,
    ) async {
      final r = await ShellRig.create();
      final app = target(r);
      expect(r.shell.shortcutOf(app), ShortcutPlacement.none);

      expect(await r.shell.addShortcut(app), isTrue);
      expect(r.shell.shortcutOf(app), ShortcutPlacement.menu);
      var shortcut = r.desktop.shortcuts.values.single;
      expect(shortcut.name, 'Google Chrome (Office Mac)');
      expect(shortcut.link, _link);
      expect(shortcut.desktop, isFalse);

      expect(await r.shell.addShortcut(app, desktop: true), isTrue);
      expect(r.shell.shortcutOf(app), ShortcutPlacement.menuAndDesktop);
      shortcut = r.desktop.shortcuts.values.single;
      expect(shortcut.desktop, isTrue);

      // The Start menu one is not asked for again: it is all there still.
      expect(await r.shell.addShortcut(app), isTrue);
      expect(r.shell.shortcutOf(app), ShortcutPlacement.menuAndDesktop);

      expect(await r.shell.removeShortcut(app), isTrue);
      expect(r.desktop.shortcuts, isEmpty);
      expect(r.shell.shortcutOf(app), ShortcutPlacement.none);
    });

    seamlessTest('it keeps the name it was made with when the language changes', (tester) async {
      var current = english;
      final r = await ShellRig.create(l10n: () => current());
      final app = target(r);
      await r.shell.addShortcut(app);
      current = chinese;
      await r.shell.addShortcut(app, desktop: true);
      expect(r.desktop.shortcuts.values.single.name, 'Google Chrome (Office Mac)');
      await r.shell.removeShortcut(app);
      expect(r.desktop.shortcuts, isEmpty);
    });

    seamlessTest('on a Mac it goes to Applications and never asks for a desktop copy', (
      tester,
    ) async {
      final r = await ShellRig.create(mac: true);
      expect(r.shell.isMac, isTrue);
      await r.shell.addShortcut(target(r), desktop: true);
      expect(r.desktop.shortcuts.values.single.desktop, isFalse);
      expect(r.shell.shortcutOf(target(r)), ShortcutPlacement.menu);
    });

    seamlessTest('a native layer that fails leaves nothing remembered', (tester) async {
      final r = await ShellRig.create();
      final failing = RemoteAppShell(
        integration: _FailingShortcuts(),
        memory: r.memory,
        workspace: r.workspace,
        l10n: english,
      );
      addTearDown(failing.dispose);
      expect(await failing.addShortcut(target(r)), isFalse);
      expect(r.memory.shortcutOf('office-mac', 'com.google.Chrome'), ShortcutPlacement.none);
      expect(await failing.removeShortcut(target(r)), isFalse);
    });

    seamlessTest('an app that has no link has no shortcut', (tester) async {
      final r = await ShellRig.create();
      const odd = AppTarget(
        peerId: 'office-mac',
        deviceName: 'Office Mac',
        appKey: 'a/b',
        appName: 'Odd',
      );
      expect(odd.canLink, isFalse);
      expect(await r.shell.addShortcut(odd), isFalse);
      expect(r.desktop.shortcuts, isEmpty);
    });
  });
}

/// A native layer that cannot make or remove shortcuts.
class _FailingShortcuts extends FakeDesktopIntegration {
  @override
  Future<void> createShortcut(AppShortcut shortcut) => Future.error(StateError('no'));

  @override
  Future<void> removeShortcut(AppShortcut shortcut) => Future.error(StateError('no'));
}
