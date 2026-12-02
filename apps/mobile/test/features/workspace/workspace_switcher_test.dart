import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/workspace/workspace_controller.dart';
import 'package:kubedesk_mobile/features/workspace/workspace_messages.dart';
import 'package:kubedesk_mobile/l10n/gen/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/harness.dart';
import '../../support/workspace_fakes.dart';
import '../../support/workspace_harness.dart';

Duration ms(int v) => Duration(milliseconds: v);

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(ms(300));
}

Finder key(String k) => find.byKey(ValueKey(k));

const zhDark = AppSettings(
  serverAddress: kTestServer,
  theme: ThemeSetting.dark,
  language: LanguageSetting.zh,
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('running apps', () {
    testWidgets('are grouped by app, with the window count', (tester) async {
      await pumpSwitcher(tester);
      expect(find.text('Notes'), findsOneWidget);
      expect(find.text('2 windows'), findsOneWidget);
      expect(find.text('Terminal'), findsNWidgets(2), reason: 'the app and its window');
      expect(find.text('Calculator'), findsNWidgets(2));
      expect(find.text('1 window'), findsNWidgets(2));
      expect(find.text('Project notes'), findsOneWidget);
      expect(find.text('Personal notes'), findsOneWidget);
      // Files is not running: it is only in the list of all apps.
      expect(find.text('Files'), findsNothing);
    });

    testWidgets('the window being shown is marked, a minimized one says so', (tester) async {
      final rig = await pumpSwitcher(tester, open: false);
      await rig.spy.reportScreen(portraitScreen);
      expect((await rig.controller.select(10)).succeeded, isTrue);
      await tester.tap(find.text('open-switcher'));
      await settle(tester);
      expect(key('ws-current-10'), findsOneWidget);
      expect(find.text('Current'), findsOneWidget);
      expect(key('ws-current-11'), findsNothing);
      expect(key('ws-current-12'), findsNothing);
      expect(find.text('Minimized'), findsOneWidget);
      final current = tester.getSemantics(key('ws-window-10'));
      expect(current.flagsCollection.isSelected, ui.Tristate.isTrue);
    });

    testWidgets('a running app without windows says so', (tester) async {
      await pumpSwitcher(
        tester,
        reshape: (c) => WorkspaceCatalog(
          apps: c.apps,
          windows: c.windows.where((w) => w.appId != 3),
        ),
      );
      expect(find.text('No open windows'), findsOneWidget);
    });

    testWidgets('choosing a window switches to it and hands back the answer', (tester) async {
      final rig = await pumpSwitcher(tester, open: false);
      await rig.spy.reportScreen(portraitScreen);
      await tester.tap(find.text('open-switcher'));
      await settle(tester);
      await tester.tap(key('ws-window-11'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(rig.spy.calls, contains('select 11'));
      expect(find.text('Apps and windows'), findsNothing, reason: 'the page is closed');
      expect(rig.results.single!.resizeStatus, WorkspaceStatus.success);
      expect(rig.controller.target!.window.id, 11);
    });

    testWidgets('a window that cannot be resized is still chosen, and the answer says so', (
      tester,
    ) async {
      final rig = await pumpSwitcher(tester, open: false);
      await rig.spy.reportScreen(portraitScreen);
      await tester.tap(find.text('open-switcher'));
      await settle(tester);
      await tester.tap(key('ws-window-12'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final result = rig.results.single!;
      expect(result.succeeded, isTrue);
      expect(result.resizeStatus, WorkspaceStatus.systemDenied);
      expect(rig.controller.target!.adjusted, isFalse);
    });

    testWidgets('a window that is gone stays on the page, says so and refreshes', (tester) async {
      final rig = await pumpSwitcher(tester);
      rig.spy.scripted['select'] = const WorkspaceResult(WorkspaceStatus.windowNotFound);
      final refreshes = rig.spy.count('refresh');
      await tester.tap(key('ws-window-10'));
      await settle(tester);
      expect(find.text('That window no longer exists.'), findsOneWidget);
      expect(find.text('Apps and windows'), findsOneWidget);
      expect(rig.spy.count('refresh'), refreshes + 1);
      expect(rig.results, isEmpty);
      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('all apps', () {
    testWidgets('lists what can be opened; running ones are tagged; one tap opens', (tester) async {
      final rig = await pumpSwitcher(tester);
      await tester.tap(find.text('All apps'));
      await settle(tester);
      for (final name in ['Notes', 'Terminal', 'Calculator', 'Files']) {
        expect(find.text(name), findsOneWidget, reason: name);
      }
      // The tab itself and the three apps that run.
      expect(find.text('Running'), findsNWidgets(4));
      await tester.tap(key('ws-all-4'));
      await tester.pump();
      expect(rig.spy.calls, contains('open 4'));
      await tester.pump(const Duration(seconds: 2));
      // Opening is quiet when it works, and the list is refreshed afterwards.
      expect(find.byType(SnackBar), findsNothing);
      expect(rig.spy.count('refresh'), greaterThanOrEqualTo(2));
    });

    testWidgets('a refused opening says why', (tester) async {
      final rig = await pumpSwitcher(tester);
      rig.spy.scripted['open'] = const WorkspaceResult(WorkspaceStatus.systemDenied);
      await tester.tap(find.text('All apps'));
      await settle(tester);
      await tester.tap(key('ws-all-4'));
      await settle(tester);
      expect(find.text(_en.wsFailSystem), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('an app that cannot be launched is greyed out', (tester) async {
      final rig = await pumpSwitcher(
        tester,
        reshape: (c) => WorkspaceCatalog(
          apps: [
            for (final app in c.apps)
              WorkspaceApp(
                id: app.id,
                name: app.name,
                running: app.running,
                launchable: app.id != 4,
              ),
          ],
          windows: c.windows,
        ),
      );
      await tester.tap(find.text('All apps'));
      await settle(tester);
      await tester.tap(key('ws-all-4'), warnIfMissed: false);
      await tester.pump();
      expect(rig.spy.count('open'), 0);
    });
  });

  group('states of the list', () {
    testWidgets('while the first list is on its way there is a spinner', (tester) async {
      final session = SpySession();
      final gate = Completer<void>();
      final rig = await pumpSwitcher(tester, session: session, open: false);
      rig.spy.refreshGate = gate;
      await tester.tap(find.text('open-switcher'));
      await tester.pump();
      await tester.pump(ms(400));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      gate.complete();
      await settle(tester);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Project notes'), findsOneWidget);
    });

    testWidgets('an empty computer: a message for each tab', (tester) async {
      await pumpSwitcher(
        tester,
        reshape: (c) => WorkspaceCatalog(apps: const [], windows: const []),
      );
      expect(find.text('No apps are running'), findsOneWidget);
      expect(find.text('Open one from All apps.'), findsOneWidget);
      await tester.tap(find.text('All apps'));
      await settle(tester);
      expect(find.text('No apps to open'), findsOneWidget);
    });

    testWidgets('a list that cannot be loaded says so and can be retried', (tester) async {
      final session = SpySession();
      final rig = await pumpSwitcher(tester, session: session, open: false);
      rig.spy.scripted['refresh'] = const WorkspaceResult(WorkspaceStatus.unavailable);
      await tester.tap(find.text('open-switcher'));
      await settle(tester);
      expect(find.text('Couldn’t load the apps and windows'), findsOneWidget);
      expect(find.text(_en.wsFailUnavailable), findsOneWidget);
      rig.spy.scripted.remove('refresh');
      await tester.tap(key('ws-retry'));
      await settle(tester);
      expect(find.text('Project notes'), findsOneWidget);
      expect(find.text('Couldn’t load the apps and windows'), findsNothing);
    });

    testWidgets('a failed refresh keeps the old list under a notice', (tester) async {
      final rig = await pumpSwitcher(tester);
      expect(find.text('Project notes'), findsOneWidget);
      rig.spy.scripted['refresh'] = const WorkspaceResult(WorkspaceStatus.busy);
      await tester.tap(key('ws-refresh'));
      await settle(tester);
      expect(key('ws-stale'), findsOneWidget);
      expect(find.text('Project notes'), findsOneWidget);
    });

    testWidgets('the list is refreshed when the page opens and by pulling down', (tester) async {
      final rig = await pumpSwitcher(tester);
      expect(rig.spy.count('refresh'), 1);
      await tester.drag(find.byType(ListView).first, const Offset(0, 300));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(rig.spy.count('refresh'), 2);
    });

    testWidgets('after an operation the list is refreshed once more', (tester) async {
      final rig = await pumpSwitcher(tester);
      await tester.tap(key('ws-window-more-11'));
      await settle(tester);
      await tester.tap(key('ws-menu-close-window'));
      await tester.pump();
      await tester.pump(ms(100));
      final before = rig.spy.count('refresh');
      await tester.pump(ms(1000));
      expect(rig.spy.count('refresh'), before + 1);
      await settle(tester);
      expect(find.text('Personal notes'), findsNothing);
    });
  });

  group('search', () {
    testWidgets('finds windows and apps together, over both tabs', (tester) async {
      await pumpSwitcher(tester, reshape: chineseCatalog);
      expect(find.text('备忘录'), findsOneWidget);
      await tester.enterText(key('ws-search'), '备忘录');
      await settle(tester);
      // Its two windows (by their app's name) and the app itself.
      expect(find.text('项目笔记'), findsOneWidget);
      expect(find.text('个人笔记'), findsOneWidget);
      expect(find.text('Windows'), findsOneWidget);
      expect(find.text('Apps'), findsOneWidget);
      expect(find.text('Running'), findsOneWidget, reason: 'the app row is tagged');
      expect(find.text('终端'), findsNothing);
      // The tabs make no sense over a search.
      expect(find.text('All apps'), findsNothing);
    });

    testWidgets('the first letters of the pinyin find an app that is not running', (tester) async {
      final rig = await pumpSwitcher(tester, reshape: chineseCatalog);
      await tester.enterText(key('ws-search'), 'wx');
      await settle(tester);
      expect(key('ws-all-4'), findsOneWidget);
      expect(key('ws-all-1'), findsNothing);
      // And one tap on it opens it.
      await tester.tap(key('ws-all-4'));
      await tester.pump();
      expect(rig.spy.calls, contains('open 4'));
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('full pinyin and Chinese find it too', (tester) async {
      await pumpSwitcher(tester, reshape: chineseCatalog);
      for (final query in ['weixin', 'WeiXin', '微信', '微']) {
        await tester.enterText(key('ws-search'), query);
        await settle(tester);
        expect(key('ws-all-4'), findsOneWidget, reason: query);
        expect(key('ws-all-2'), findsNothing, reason: query);
      }
    });

    testWidgets('pinyin finds windows by title and by the name of their app', (tester) async {
      await pumpSwitcher(tester, reshape: chineseCatalog);
      await tester.enterText(key('ws-search'), 'xmbj');
      await settle(tester);
      expect(find.text('项目笔记'), findsOneWidget);
      expect(find.text('个人笔记'), findsNothing);
      await tester.enterText(key('ws-search'), 'bwl');
      await settle(tester);
      expect(find.text('项目笔记'), findsOneWidget);
      expect(find.text('个人笔记'), findsOneWidget);
    });

    testWidgets('English names are found by a part of the word', (tester) async {
      await pumpSwitcher(tester);
      await tester.enterText(key('ws-search'), 'TERM');
      await settle(tester);
      // The window, its app's name under it, and the app.
      expect(find.text('Terminal'), findsNWidgets(3));
      expect(find.text('Notes'), findsNothing);
    });

    testWidgets('nothing found says so; clearing brings the tabs back', (tester) async {
      await pumpSwitcher(tester, reshape: chineseCatalog);
      await tester.enterText(key('ws-search'), 'zzz');
      await settle(tester);
      expect(find.text('Nothing matches “zzz”'), findsOneWidget);
      await tester.tap(key('ws-search-clear'));
      await settle(tester);
      expect(find.text('Nothing matches “zzz”'), findsNothing);
      expect(find.text('All apps'), findsOneWidget);
      expect(find.text('项目笔记'), findsOneWidget);
    });
  });

  group('window actions', () {
    Future<void> openMenu(WidgetTester tester, String id) async {
      await tester.tap(key(id));
      await settle(tester);
    }

    testWidgets('a window offers a new window, closing it and quitting its app', (tester) async {
      await pumpSwitcher(tester);
      await openMenu(tester, 'ws-window-more-10');
      expect(find.text('New window'), findsOneWidget);
      expect(find.text('Not every app supports this'), findsOneWidget);
      expect(find.text('Close window'), findsOneWidget);
      expect(find.text('Quit Notes'), findsOneWidget);
    });

    testWidgets('a long press opens the same menu', (tester) async {
      await pumpSwitcher(tester);
      await tester.longPress(key('ws-window-10'));
      await settle(tester);
      expect(find.text('Close window'), findsOneWidget);
    });

    testWidgets('the app header offers a new window and quitting', (tester) async {
      await pumpSwitcher(tester);
      await openMenu(tester, 'ws-app-more-1');
      expect(find.text('New window'), findsOneWidget);
      expect(find.text('Close window'), findsNothing);
      expect(find.text('Quit Notes'), findsOneWidget);
    });

    testWidgets('a new window of an app that cannot make one says so', (tester) async {
      final rig = await pumpSwitcher(tester);
      await openMenu(tester, 'ws-app-more-3');
      await tester.tap(key('ws-menu-new-window'));
      await settle(tester);
      expect(rig.spy.calls, contains('new 3'));
      expect(
        find.text('This app doesn’t support new windows. Not every app does.'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('a new window that works is quiet and refreshes the list', (tester) async {
      final rig = await pumpSwitcher(tester);
      await openMenu(tester, 'ws-app-more-1');
      await tester.tap(key('ws-menu-new-window'));
      await settle(tester);
      expect(rig.spy.calls, contains('new 1'));
      expect(find.byType(SnackBar), findsNothing);
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('3 windows'), findsOneWidget);
    });

    testWidgets('closing a window is quiet when it works', (tester) async {
      final rig = await pumpSwitcher(tester);
      await openMenu(tester, 'ws-window-more-11');
      await tester.tap(key('ws-menu-close-window'));
      await settle(tester);
      expect(rig.spy.calls, contains('close 11'));
      expect(find.byType(SnackBar), findsNothing);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('quitting asks first, says the app may ask to save, and can be cancelled', (
      tester,
    ) async {
      final rig = await pumpSwitcher(tester);
      await openMenu(tester, 'ws-window-more-10');
      await tester.tap(key('ws-menu-quit-app'));
      await settle(tester);
      expect(find.text('Quit Notes?'), findsOneWidget);
      expect(
        find.text('The app may ask whether to save changes. You’ll need to answer on the screen.'),
        findsOneWidget,
      );
      expect(rig.spy.count('quit'), 0, reason: 'nothing is sent before the answer');
      await tester.tap(key('ws-quit-cancel'));
      await settle(tester);
      expect(rig.spy.count('quit'), 0);
      expect(find.text('Quit Notes?'), findsNothing);
    });

    testWidgets('quitting after the confirmation sends it as confirmed', (tester) async {
      final rig = await pumpSwitcher(tester);
      await openMenu(tester, 'ws-app-more-2');
      await tester.tap(key('ws-menu-quit-app'));
      await settle(tester);
      await tester.tap(key('ws-quit-confirm'));
      await settle(tester);
      expect(rig.spy.calls.where((c) => c.startsWith('quit')), ['quit 2 confirmed']);
      expect(find.byType(SnackBar), findsNothing);
      await tester.pump(const Duration(seconds: 2));
      expect(find.text('Terminal'), findsNothing, reason: 'its group is gone after the refresh');
    });

    testWidgets('the confirmation is in Chinese too', (tester) async {
      await pumpSwitcher(tester, settings: zhDark, reshape: chineseCatalog);
      await openMenu(tester, 'ws-window-more-10');
      await tester.tap(key('ws-menu-quit-app'));
      await settle(tester);
      expect(find.text('退出 备忘录？'), findsOneWidget);
      expect(find.text('App 可能会弹出是否保存的询问，需要在画面里处理。'), findsOneWidget);
    });

    group('every answer is worded', () {
      final refusals = WorkspaceStatus.values.where((s) => s != WorkspaceStatus.success);

      /// Triggers one operation with each refusal in turn and checks what the
      /// toast says; [trigger] reaches the operation from the opened page.
      Future<void> everyRefusal(
        WidgetTester tester, {
        required WorkspaceAction action,
        required String script,
        required Future<void> Function(WidgetTester) trigger,
        AppLocalizations? l,
      }) async {
        final rig = await pumpSwitcher(tester);
        for (final status in refusals) {
          rig.spy.scripted[script] = WorkspaceResult(status);
          await trigger(tester);
          final expected = workspaceFailureText(l ?? _en, action, status)!;
          expect(find.text(expected), findsOneWidget, reason: '${action.name} ${status.name}');
          await tester.pump(const Duration(seconds: 4));
          await tester.pump(ms(400));
        }
        expect(rig.spy.count(script), refusals.length);
      }

      testWidgets('choosing a window', (tester) async {
        await everyRefusal(
          tester,
          action: WorkspaceAction.select,
          script: 'select',
          trigger: (t) async {
            await t.tap(key('ws-window-10'));
            await settle(t);
          },
        );
      });

      testWidgets('opening an app', (tester) async {
        await everyRefusal(
          tester,
          action: WorkspaceAction.openApp,
          script: 'open',
          trigger: (t) async {
            if (find.text('All apps').evaluate().isNotEmpty) await t.tap(find.text('All apps'));
            await settle(t);
            await t.tap(key('ws-all-4'));
            await settle(t);
          },
        );
      });

      testWidgets('a new window', (tester) async {
        await everyRefusal(
          tester,
          action: WorkspaceAction.newWindow,
          script: 'new',
          trigger: (t) async {
            await t.tap(key('ws-app-more-1'));
            await settle(t);
            await t.tap(key('ws-menu-new-window'));
            await settle(t);
          },
        );
      });

      testWidgets('closing a window', (tester) async {
        await everyRefusal(
          tester,
          action: WorkspaceAction.closeWindow,
          script: 'close',
          trigger: (t) async {
            await t.tap(key('ws-window-more-10'));
            await settle(t);
            await t.tap(key('ws-menu-close-window'));
            await settle(t);
          },
        );
      });

      testWidgets('quitting an app, after the confirmation', (tester) async {
        await everyRefusal(
          tester,
          action: WorkspaceAction.quitApp,
          script: 'quit',
          trigger: (t) async {
            await t.tap(key('ws-window-more-10'));
            await settle(t);
            await t.tap(key('ws-menu-quit-app'));
            await settle(t);
            await t.tap(key('ws-quit-confirm'));
            await settle(t);
          },
        );
      });

      testWidgets('in Chinese, too', (tester) async {
        final zh = await AppLocalizations.delegate.load(const Locale('zh'));
        final rig = await pumpSwitcher(tester, settings: zhDark);
        for (final status in refusals) {
          rig.spy.scripted['close'] = WorkspaceResult(status);
          await tester.tap(key('ws-window-more-10'));
          await settle(tester);
          await tester.tap(key('ws-menu-close-window'));
          await settle(tester);
          expect(
            find.text(workspaceFailureText(zh, WorkspaceAction.closeWindow, status)!),
            findsOneWidget,
            reason: status.name,
          );
          await tester.pump(const Duration(seconds: 4));
          await tester.pump(ms(400));
        }
      });
    });

    testWidgets('each refusal has its own English and Chinese words', (tester) async {
      final zh = await AppLocalizations.delegate.load(const Locale('zh'));
      final seen = <String>{};
      for (final status in WorkspaceStatus.values) {
        for (final action in WorkspaceAction.values) {
          final en = workspaceFailureText(_en, action, status);
          final cn = workspaceFailureText(zh, action, status);
          if (status == WorkspaceStatus.success) {
            expect(en, isNull);
            expect(cn, isNull);
            continue;
          }
          expect(en, isNotEmpty, reason: '$action $status');
          expect(cn, isNotEmpty, reason: '$action $status');
          expect(cn, isNot(en), reason: '$action $status');
          seen.add(status.name);
        }
      }
      expect(seen, hasLength(WorkspaceStatus.values.length - 1));
      expect(
        workspaceFailureText(_en, WorkspaceAction.newWindow, WorkspaceStatus.unsupported),
        isNot(workspaceFailureText(_en, WorkspaceAction.quitApp, WorkspaceStatus.unsupported)),
      );
      expect(
        workspaceFailureText(zh, WorkspaceAction.clipboard, WorkspaceStatus.permissionDenied),
        isNot(
          workspaceFailureText(zh, WorkspaceAction.closeWindow, WorkspaceStatus.permissionDenied),
        ),
      );
    });

    testWidgets('the Chinese words for a refused new window mention that not every app can', (
      tester,
    ) async {
      final rig = await pumpSwitcher(tester, settings: zhDark);
      await openMenu(tester, 'ws-app-more-3');
      await tester.tap(key('ws-menu-new-window'));
      await settle(tester);
      expect(rig.spy.calls, contains('new 3'));
      expect(find.text('这个 App 不支持新建窗口（不是所有 App 都支持）'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('what the session may do', () {
    testWidgets('without keyboard and mouse nothing operates the computer', (tester) async {
      final rig = await pumpSwitcher(tester);
      expect(key('ws-window-more-10'), findsOneWidget);
      rig.grants.input = false;
      await tester.pump();
      expect(key('ws-window-more-10'), findsNothing);
      expect(key('ws-app-more-1'), findsNothing);
      expect(key('ws-view-only'), findsOneWidget);
      expect(
        find.textContaining('You can switch windows, but not open, create, close or quit.'),
        findsOneWidget,
      );
      // A long press has no menu either.
      await tester.longPress(key('ws-window-10'));
      await settle(tester);
      expect(find.text('Close window'), findsNothing);
      // Opening an app is off too, switching windows is not.
      await tester.tap(find.text('All apps'));
      await settle(tester);
      await tester.tap(key('ws-all-4'), warnIfMissed: false);
      await tester.pump();
      expect(rig.spy.count('open'), 0);
      await tester.tap(find.text('Running').first);
      await settle(tester);
      await tester.tap(key('ws-window-10'));
      await settle(tester);
      expect(rig.spy.calls, contains('select 10'));
    });

    testWidgets('the rows come back when the permission does', (tester) async {
      final rig = await pumpSwitcher(tester);
      rig.grants.input = false;
      await tester.pump();
      rig.grants.input = true;
      await tester.pump();
      expect(key('ws-window-more-10'), findsOneWidget);
      expect(key('ws-view-only'), findsNothing);
    });

    testWidgets('only the operations the computer has are offered', (tester) async {
      await pumpSwitcher(
        tester,
        session: SpySession(
          capabilities: {
            WorkspaceCapability.list,
            WorkspaceCapability.select,
            WorkspaceCapability.closeWindow,
          },
        ),
      );
      await tester.tap(key('ws-window-more-10'));
      await settle(tester);
      expect(find.text('Close window'), findsOneWidget);
      expect(find.text('New window'), findsNothing);
      expect(find.textContaining('Quit'), findsNothing);
      // An app header has nothing to offer then.
      expect(key('ws-app-more-1'), findsNothing);
    });

    testWidgets('a computer with no operations at all has no menus and no notice', (tester) async {
      final rig = await pumpSwitcher(
        tester,
        session: SpySession(capabilities: {WorkspaceCapability.list, WorkspaceCapability.select}),
      );
      expect(key('ws-window-more-10'), findsNothing);
      expect(key('ws-app-more-1'), findsNothing);
      rig.grants.input = false;
      await tester.pump();
      expect(key('ws-view-only'), findsNothing, reason: 'nothing would have been offered anyway');
    });
  });

  group('look', () {
    for (final (name, size, scale, settings) in [
      ('320x568', const Size(320, 568), 1.0, const AppSettings(serverAddress: kTestServer)),
      ('320x568, large text, Chinese, dark', const Size(320, 568), 1.5, zhDark),
      ('landscape', kPhoneLandscape, 1.0, const AppSettings(serverAddress: kTestServer)),
    ]) {
      testWidgets('nothing overflows: $name', (tester) async {
        final rig = await pumpSwitcher(
          tester,
          size: size,
          textScale: scale,
          settings: settings,
          reshape: chineseCatalog,
        );
        await rig.spy.reportScreen(portraitScreen);
        await rig.controller.select(10);
        await tester.pump(ms(300));
        expect(tester.takeException(), isNull);
        await tester.tap(
          find.text(settings.language == LanguageSetting.zh ? '全部 App' : 'All apps'),
        );
        await settle(tester);
        await tester.enterText(key('ws-search'), 'wx');
        await settle(tester);
        expect(tester.takeException(), isNull);
        await tester.enterText(key('ws-search'), 'zzz');
        await settle(tester);
        expect(tester.takeException(), isNull);
        await tester.enterText(key('ws-search'), '');
        await settle(tester);
        await tester.tap(
          find.text(settings.language == LanguageSetting.zh ? '运行中' : 'Running').first,
        );
        await settle(tester);
        await tester.tap(key('ws-window-more-11'));
        await settle(tester);
        expect(tester.takeException(), isNull);
        await tester.pump(const Duration(seconds: 2));
      });
    }
  });
}

final _en = lookupAppLocalizations(const Locale('en'));
