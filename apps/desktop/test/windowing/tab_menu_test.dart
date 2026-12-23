import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/connect/connect_flow.dart';
import 'package:kubedesk_desktop/features/connect/connection_tab.dart';
import 'package:kubedesk_desktop/features/session/session_view_state.dart';
import 'package:kubedesk_desktop/shell/kd_app.dart';
import 'package:kubedesk_desktop/shell/tab_pin_memory.dart';
import 'package:kubedesk_desktop/windowing/tab_strip.dart';
import 'package:kubedesk_desktop/windowing/window_controls.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';
import 'package:kubedesk_desktop/windowing/window_shell.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../features/home/_harness.dart';
import 'test_session.dart';

/// Shows the main window of [env] with its tab strip.
Future<void> _pumpWindow(
  WidgetTester tester,
  TestEnv env, {
  WindowState? window,
  TabBarPosition position = TabBarPosition.top,
  Size size = const Size(1100, 600),
}) async {
  final w = window ?? env.workspace.mainWindow;
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    KdApp(
      home: WindowScope(
        controls: w.controls,
        child: WindowShell(
          workspace: env.workspace,
          window: w,
          tabBarPosition: position,
          tabBuilder: (context, tab) => switch (tab.connection) {
            final connection? => ConnectionTabPage(
              connection: connection,
              onClose: () => env.workspace.closeTab(tab.id),
            ),
            null => Center(child: Text('content ${tab.id}')),
          },
        ),
      ),
    ),
  );
  await tester.pump();
}

/// A session of the mock client, as a connection would open it.
Future<RemoteSession> _connect(WidgetTester tester, TestEnv env, String peer) async {
  final session = await tester.runAsync(() => env.client.connect(ConnectRequest(peerId: peer)));
  return session!;
}

Future<void> _rightClick(WidgetTester tester, String title) async {
  await tester.tap(find.text(title), buttons: kSecondaryButton);
  await settleMenu(tester);
}

Finder _entry(String name) => find.byKey(ValueKey('tab-menu-$name'));

final _anyEntry = find.byWidgetPredicate(
  (w) => w.key is ValueKey<String> && (w.key! as ValueKey<String>).value.startsWith('tab-menu-'),
);

bool _enabled(WidgetTester tester, String name) =>
    tester.widget<PopupMenuItem<Object?>>(_entry(name)).enabled;

/// The items of the menu that is open, top to bottom.
List<String> _menuOrder(WidgetTester tester) {
  final found = <(double, String)>[];
  for (final item in tester.widgetList(_anyEntry)) {
    final name = (item.key! as ValueKey<String>).value.substring('tab-menu-'.length);
    found.add((tester.getTopLeft(_entry(name)).dy, name));
  }
  found.sort((a, b) => a.$1.compareTo(b.$1));
  return [for (final f in found) f.$2];
}

List<String> _ids(WindowState w) => [for (final t in w.tabs) t.id];

void main() {
  setUp(() => TabPinMemory.instance = null);
  tearDown(() => TabPinMemory.instance = null);

  group('what the menu offers', () {
    testWidgets('open all displays restores only missing tabs', (tester) async {
      final env = await createEnv(tester);
      final ws = env.workspace;
      final session = await _connect(tester, env, 'office-pc');
      final main = ws.openSession(session);
      await _pumpWindow(tester, env);
      await _rightClick(tester, main.title);
      await tester.tap(_entry('openAllDisplays'));
      await settleMenu(tester);
      final second = ws.tabById(Workspace.displayTabId(session, 2))!;
      expect(ws.mainWindow.activeTab, same(main));
      expect(ws.mainWindow.tabs.skip(1), [main, second]);
      expect(second.session, same(session));
      expect(session.displayAccess!.subscribedDisplayIds, [1]);

      await ws.closeTab(main.id);
      await tester.pumpAndSettle();
      expect(session.currentState.isClosed, isFalse);
      expect(session.displayAccess!.subscribedDisplayIds, isEmpty);
      ws.activateTab(second.id);
      await tester.pumpAndSettle();
      expect(session.displayAccess!.subscribedDisplayIds, [2]);
      await _rightClick(tester, second.title);
      await tester.tap(_entry('openAllDisplays'));
      await settleMenu(tester);
      final first = ws.tabById(Workspace.displayTabId(session, 1))!;
      expect(ws.mainWindow.tabs.skip(1), [second, first]);
      expect(ws.mainWindow.activeTab, same(second));
      expect(session.displayAccess!.subscribedDisplayIds, [2]);
      ws.activateTab(first.id);
      await tester.pumpAndSettle();
      expect(session.displayAccess!.subscribedDisplayIds, [1]);
    });

    testWidgets('a connected session: every item, grouped by how often it is used', (tester) async {
      final env = await createEnv(tester);
      final session = await _connect(tester, env, 'office-pc');
      final tab = env.workspace.openSession(session);
      await _pumpWindow(tester, env);
      await _rightClick(tester, tab.title);
      expect(_menuOrder(tester), [
        'reconnect',
        'openAnother',
        'openAllDisplays',
        'newWindow',
        'pin',
        'rename',
        'copyId',
        'addToBook',
        'editAlias',
        'info',
        'close',
        'closeOthers',
        'closeRight',
      ]);
      for (final name in [
        'reconnect',
        'openAnother',
        'openAllDisplays',
        'newWindow',
        'pin',
        'rename',
        'copyId',
        'info',
        'close',
      ]) {
        expect(_enabled(tester, name), isTrue, reason: name);
      }
      // Nothing is open next to it: nothing to close with it.
      expect(_enabled(tester, 'closeOthers'), isFalse);
      expect(_enabled(tester, 'closeRight'), isFalse);
      expect(find.byType(PopupMenuDivider), findsNWidgets(3));
      for (final text in [
        'Reconnect',
        'Open another connection',
        'Open all displays',
        'Move to new window',
        'Pin tab',
        'Rename',
        'Copy device ID',
        'Add to address book…',
        'Edit alias…',
        'Connection info',
        'Close',
        'Close other tabs',
        'Close tabs to the right',
      ]) {
        expect(find.text(text), findsOneWidget, reason: text);
      }
    });

    testWidgets('it reads in Chinese', (tester) async {
      final env = await createEnv(tester);
      await setLanguage(tester, env, LanguageSetting.zh);
      final tab = env.workspace.openSession(await _connect(tester, env, 'office-pc'));
      await _pumpWindow(tester, env);
      await _rightClick(tester, tab.title);
      for (final text in [
        '重新连接',
        '再开一个连接',
        '打开所有屏幕',
        '移到新窗口',
        '固定标签页',
        '重命名',
        '复制设备 ID',
        '加入地址簿…',
        '修改别名…',
        '连接信息',
        '关闭',
        '关闭其他标签',
        '关闭右侧标签页',
      ]) {
        expect(find.text(text), findsOneWidget, reason: text);
      }
    });

    testWidgets('a pinned tab offers to unpin it', (tester) async {
      final env = await createEnv(tester);
      final tab = env.workspace.openSession(await _connect(tester, env, 'office-pc'));
      env.workspace.setPinned(tab.id, true);
      await _pumpWindow(tester, env);
      await _rightClick(tester, tab.title);
      expect(find.text('Unpin tab'), findsOneWidget);
      expect(find.text('Pin tab'), findsNothing);
    });

    testWidgets('the home tab has no connection to remake, and nothing to close, so no menu', (
      tester,
    ) async {
      final env = await createEnv(tester);
      await _pumpWindow(tester, env);
      await _rightClick(tester, 'Home');
      expect(_anyEntry, findsNothing);
    });

    testWidgets('the home tab can only ask for the other tabs to close', (tester) async {
      final env = await createEnv(tester);
      final a = env.workspace.openSession(await _connect(tester, env, 'office-pc'));
      final b = env.workspace.openSession(await _connect(tester, env, 'home-mac'));
      env.workspace.setPinned(a.id, true);
      await _pumpWindow(tester, env);
      await _rightClick(tester, 'Home');
      expect(_menuOrder(tester), ['closeOthers']);
      expect(find.text('Reconnect'), findsNothing);
      await tester.tap(_entry('closeOthers'));
      await settleMenu(tester);
      // The pinned one stays.
      expect(_ids(env.workspace.mainWindow), ['home', a.id]);
      expect(b.session!.currentState.isClosed, isTrue);
    });

    testWidgets('a camera tab has no connection of its own to offer', (tester) async {
      final env = await createEnv(tester);
      final session = await _connect(tester, env, 'office-pc');
      env.workspace.openSession(session);
      env.workspace.openCamera(session, title: 'Camera of Office PC', onClose: () {});
      await _pumpWindow(tester, env);
      await _rightClick(tester, 'Camera of Office PC');
      expect(_menuOrder(tester), ['newWindow', 'rename', 'close', 'closeOthers', 'closeRight']);
    });

    testWidgets('moving to a window of its own is left out where windows cannot be made', (
      tester,
    ) async {
      final env = await createEnv(tester);
      env.workspace.capabilities = const WindowCapabilities(platform: 'linux');
      final tab = env.workspace.openSession(await _connect(tester, env, 'office-pc'));
      await _pumpWindow(tester, env);
      await _rightClick(tester, tab.title);
      expect(_entry('newWindow'), findsNothing);
      expect(_entry('reconnect'), findsOneWidget);
    });

    testWidgets('and from a window where it is the only tab', (tester) async {
      final env = await createEnv(tester);
      final tab = env.workspace.openSession(await _connect(tester, env, 'office-pc'));
      final alone = (await tester.runAsync(() => env.workspace.detachTab(tab.id)))!;
      await _pumpWindow(tester, env, window: alone);
      await _rightClick(tester, tab.title);
      expect(_entry('newWindow'), findsNothing);
      expect(_entry('reconnect'), findsOneWidget);
    });

    testWidgets('a session that is still connecting cannot be reconnected or opened again', (
      tester,
    ) async {
      final env = await createEnv(tester);
      final session = TestSession(
        'a',
        peerName: 'Office PC',
        state: const SessionState(SessionStateKind.authenticating),
      );
      env.workspace.openSession(session);
      await _pumpWindow(tester, env);
      await _rightClick(tester, 'Office PC');
      expect(_enabled(tester, 'reconnect'), isFalse);
      expect(_enabled(tester, 'openAnother'), isFalse);
      expect(_enabled(tester, 'info'), isFalse);
      // The rest is still there to use.
      expect(_enabled(tester, 'copyId'), isTrue);
      expect(_enabled(tester, 'pin'), isTrue);
      expect(_enabled(tester, 'close'), isTrue);
      await tester.tap(_entry('reconnect'), warnIfMissed: false);
      await settleMenu(tester);
      expect(env.client.requests, isEmpty);
    });

    testWidgets('says why in a tooltip', (tester) async {
      final env = await createEnv(tester);
      env.workspace.openSession(
        TestSession(
          'a',
          peerName: 'Office PC',
          state: const SessionState(SessionStateKind.connecting),
        ),
      );
      await _pumpWindow(tester, env);
      await _rightClick(tester, 'Office PC');
      final tip = tester.widget<Tooltip>(
        find.descendant(of: _entry('reconnect'), matching: find.byType(Tooltip)),
      );
      expect(tip.message, 'Available once the connection is made.');
    });

    testWidgets('a session that has ended can be reconnected, and has no info to show', (
      tester,
    ) async {
      final env = await createEnv(tester);
      env.workspace.openSession(
        TestSession(
          'a',
          peerName: 'Office PC',
          state: const SessionState(SessionStateKind.closed, closeReason: 'remote'),
        ),
      );
      await _pumpWindow(tester, env);
      await _rightClick(tester, 'Office PC');
      expect(_enabled(tester, 'reconnect'), isTrue);
      expect(_enabled(tester, 'openAnother'), isTrue);
      expect(_enabled(tester, 'info'), isFalse);
      final tip = tester.widget<Tooltip>(
        find.descendant(of: _entry('info'), matching: find.byType(Tooltip)),
      );
      expect(tip.message, 'The connection has ended.');
    });

    testWidgets('while another connection is being made they wait', (tester) async {
      final env = await createEnv(tester);
      env.workspace.openSession(TestSession('a', peerName: 'Office PC'));
      await _pumpWindow(tester, env);
      ConnectFlow.running.value = true;
      addTearDown(() => ConnectFlow.running.value = false);
      await _rightClick(tester, 'Office PC');
      expect(_enabled(tester, 'reconnect'), isFalse);
      expect(_enabled(tester, 'openAnother'), isFalse);
      final tip = tester.widget<Tooltip>(
        find.descendant(of: _entry('openAnother'), matching: find.byType(Tooltip)),
      );
      expect(tip.message, contains('Another connection is being made'));
    });

    testWidgets('closing the others and closing to the right are only there to use when they close something', (
      tester,
    ) async {
      final env = await createEnv(tester);
      for (final id in ['a', 'b', 'c']) {
        env.workspace.openSession(TestSession(id, peerName: 'PC $id'));
      }
      await _pumpWindow(tester, env);
      await _rightClick(tester, 'PC b');
      expect(_enabled(tester, 'closeOthers'), isTrue);
      expect(_enabled(tester, 'closeRight'), isTrue);
      await tester.tapAt(const Offset(5, 590));
      await settleMenu(tester);
      await _rightClick(tester, 'PC c');
      expect(_enabled(tester, 'closeOthers'), isTrue);
      expect(_enabled(tester, 'closeRight'), isFalse);
    });

    testWidgets('a session whose toolbar was put away can be given it back', (tester) async {
      final env = await createEnv(tester);
      final session = TestSession('a', peerName: 'Office PC');
      env.workspace.openSession(session);
      await _pumpWindow(tester, env);
      await _rightClick(tester, 'Office PC');
      expect(_entry('showToolbar'), findsNothing);
      await tester.tapAt(const Offset(5, 590));
      await settleMenu(tester);
      SessionViewState.of(session).toolbarHidden = true;
      await _rightClick(tester, 'Office PC');
      expect(_entry('showToolbar'), findsOneWidget);
      await tester.tap(_entry('showToolbar'));
      await settleMenu(tester);
      expect(SessionViewState.of(session).toolbarHidden, isFalse);
    });
  });

  group('what the items do', () {
    testWidgets('Reconnect connects to the device again; the new tab takes the place of the old', (
      tester,
    ) async {
      final env = await createEnv(tester);
      final first = await _connect(tester, env, 'office-pc');
      final other = await _connect(tester, env, 'home-mac');
      final third = await _connect(tester, env, 'cloud-box');
      final tab = env.workspace.openSession(first);
      env.workspace.openSession(other);
      env.workspace.openSession(third);
      env.workspace.renameTab(tab.id, 'Work PC');
      env.workspace.setPinned(tab.id, true);
      env.client.requests.clear();
      await _pumpWindow(tester, env);
      await _rightClick(tester, 'Work PC');
      await tester.tap(_entry('reconnect'));
      await settle(tester);
      await settle(tester);
      expect(env.client.requests.single.peerId, 'office-pc');
      final ids = _ids(env.workspace.mainWindow);
      expect(ids, hasLength(4));
      // The new tab is where the old one was, pinned and with the same name.
      final next = env.workspace.mainWindow.tabs[1];
      expect(next.id, isNot(tab.id));
      expect(next.session!.peerId, 'office-pc');
      expect(next.pinned, isTrue);
      expect(next.title, 'Work PC');
      expect(ids, isNot(contains(tab.id)));
      expect(first.currentState.isClosed, isTrue);
      expect(other.currentState.isClosed, isFalse);
      expect(env.workspace.mainWindow.activeTabId, next.id);
    });

    testWidgets('Reconnect that fails explains, and leaves the tab as it was', (tester) async {
      final env = await createEnv(tester);
      final tab = env.workspace.openSession(await _connect(tester, env, 'office-pc'));
      env.client.failNextConnect(const KdError(KdErrorCode.offline));
      await _pumpWindow(tester, env);
      await _rightClick(tester, tab.title);
      await tester.tap(_entry('reconnect'));
      await settle(tester);
      expect(find.text('Device is offline'), findsOneWidget);
      expect(env.workspace.mainWindow.activeTab!.kind, TabKind.connecting);
      expect(_ids(env.workspace.mainWindow), hasLength(3));
      expect(tab.session!.currentState.isClosed, isFalse);
      await env.workspace.closeTab(env.workspace.mainWindow.activeTab!.id);
      expect(_ids(env.workspace.mainWindow), ['home', tab.id]);
      expect(tab.session!.currentState.isClosed, isFalse);
    });

    testWidgets('Open another connection opens the same device in a tab next to this one', (
      tester,
    ) async {
      final env = await createEnv(tester);
      final first = env.workspace.openSession(await _connect(tester, env, 'office-pc'));
      final second = env.workspace.openSession(await _connect(tester, env, 'home-mac'));
      env.client.requests.clear();
      env.client.gate = Completer<void>();
      await _pumpWindow(tester, env);
      await _rightClick(tester, first.title);
      await tester.tap(_entry('openAnother'));
      await tester.pump();
      expect(env.workspace.mainWindow.activeTab!.kind, TabKind.connecting);
      expect(find.text('Connecting to office-pc'), findsOneWidget);
      env.client.gate!.complete();
      await settle(tester);
      expect(env.client.requests.single.peerId, 'office-pc');
      final ids = _ids(env.workspace.mainWindow);
      expect(ids, hasLength(4));
      expect(ids[1], first.id);
      expect(ids[3], second.id);
      final extra = env.workspace.mainWindow.tabs[2];
      expect(extra.session!.peerId, 'office-pc');
      // The first stays connected.
      expect(first.session!.currentState.isClosed, isFalse);
    });

    testWidgets('an extra connection to a pinned device is not pinned', (tester) async {
      final env = await createEnv(tester);
      TabPinMemory.instance = TabPinMemory();
      final first = env.workspace.openSession(await _connect(tester, env, 'office-pc'));
      env.workspace.setPinned(first.id, true);
      await _pumpWindow(tester, env);
      await _rightClick(tester, first.title);
      await tester.tap(_entry('openAnother'));
      await settle(tester);
      await settle(tester);
      final tabs = env.workspace.mainWindow.tabs;
      expect(tabs.map((t) => t.pinned), [false, true, false]);
      expect(tabs[2].session!.peerId, 'office-pc');
    });

    testWidgets('Move to new window moves the tab to a window of its own', (tester) async {
      final env = await createEnv(tester);
      final tab = env.workspace.openSession(await _connect(tester, env, 'office-pc'));
      await _pumpWindow(tester, env);
      await _rightClick(tester, tab.title);
      await tester.tap(_entry('newWindow'));
      await settleMenu(tester);
      await tester.pump(const Duration(milliseconds: 50));
      expect(env.workspace.windows, hasLength(2));
      expect(env.workspace.windowOfTab(tab.id)!.isMain, isFalse);
    });

    testWidgets('Pin tab moves the tab to the front and shows the pin where the close button was', (
      tester,
    ) async {
      final env = await createEnv(tester);
      final memory = TabPinMemory.instance = TabPinMemory();
      env.workspace.openSession(await _connect(tester, env, 'home-mac'));
      final tab = env.workspace.openSession(await _connect(tester, env, 'office-pc'));
      await _pumpWindow(tester, env);
      await _rightClick(tester, tab.title);
      await tester.tap(_entry('pin'));
      await settleMenu(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(tab.pinned, isTrue);
      expect(env.workspace.mainWindow.tabs[1], tab);
      expect(memory.isPinned('office-pc'), isTrue);
      expect(find.byKey(const ValueKey('tab-unpin')), findsOneWidget);
      // And it leaves the strip: the pinned tab is the first after Home.
      expect(
        tester.getTopLeft(find.text(tab.title)).dx,
        lessThan(tester.getTopLeft(find.text(env.workspace.mainWindow.tabs[2].title)).dx),
      );
    });

    testWidgets('Unpin tab puts it back among the others', (tester) async {
      final env = await createEnv(tester);
      final memory = TabPinMemory.instance = TabPinMemory();
      final a = env.workspace.openSession(await _connect(tester, env, 'office-pc'));
      env.workspace.openSession(await _connect(tester, env, 'home-mac'));
      env.workspace.setPinned(a.id, true);
      await _pumpWindow(tester, env);
      await _rightClick(tester, a.title);
      await tester.tap(_entry('pin'));
      await settleMenu(tester);
      expect(a.pinned, isFalse);
      expect(memory.isPinned('office-pc'), isFalse);
      expect(find.byKey(const ValueKey('tab-unpin')), findsNothing);
    });

    testWidgets('Rename starts editing the name in the tab', (tester) async {
      final env = await createEnv(tester);
      final tab = env.workspace.openSession(await _connect(tester, env, 'office-pc'));
      await _pumpWindow(tester, env);
      await _rightClick(tester, tab.title);
      await tester.tap(_entry('rename'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('Copy device ID puts the ID on the clipboard and says so', (tester) async {
      final env = await createEnv(tester);
      final copied = captureClipboard(tester);
      final tab = env.workspace.openSession(await _connect(tester, env, 'office-pc'));
      await _pumpWindow(tester, env);
      await _rightClick(tester, tab.title);
      await tester.tap(_entry('copyId'));
      await settleMenu(tester);
      expect(copied, ['office-pc']);
      expect(find.text('ID copied'), findsOneWidget);
    });

    testWidgets('Add to address book offers the books of the account for this device', (tester) async {
      final env = await createEnv(tester);
      final tab = env.workspace.openSession(await _connect(tester, env, 'office-pc'));
      await _pumpWindow(tester, env);
      await _rightClick(tester, tab.title);
      await tester.tap(_entry('addToBook'));
      await tester.pumpAndSettle();
      expect(find.text('Which address book?'), findsOneWidget);
      expect(find.text('office-pc'), findsWidgets);
      final dialog = find.byType(KdDialog);
      await tester.tap(find.descendant(of: dialog, matching: find.text('Home')));
      await tester.pump();
      await tester.tap(find.descendant(of: dialog, matching: find.widgetWithText(FilledButton, 'Add')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Added to “Home”'), findsOneWidget);
    });

    testWidgets('Edit alias saves the alias of the device in the recent connections', (tester) async {
      final env = await createEnv(tester);
      final tab = env.workspace.openSession(await _connect(tester, env, 'office-pc'));
      await _pumpWindow(tester, env);
      expect(env.client.currentRecentConnections.map((r) => r.peerId), contains('office-pc'));
      await _rightClick(tester, tab.title);
      await tester.tap(_entry('editAlias'));
      await tester.pumpAndSettle();
      expect(find.text('Alias'), findsWidgets);
      await tester.enterText(find.byType(TextField), 'Front desk');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settleMenu(tester);
      await tester.pump(const Duration(milliseconds: 300));
      final entry = env.client.currentRecentConnections.firstWhere((r) => r.peerId == 'office-pc');
      expect(entry.alias, 'Front desk');
    });

    testWidgets('Connection info shows the path, the delay and the security code', (tester) async {
      final env = await createEnv(tester);
      final session = await _connect(tester, env, 'office-pc');
      final tab = env.workspace.openSession(session);
      await _pumpWindow(tester, env);
      await _rightClick(tester, tab.title);
      await tester.tap(_entry('info'));
      await tester.pumpAndSettle();
      expect(find.text('Connection info'), findsOneWidget);
      expect(find.text('Connection'), findsOneWidget);
      expect(find.text('Latency'), findsOneWidget);
      expect(find.text('Security code'), findsOneWidget);
      expect(find.text(session.sas), findsOneWidget);
      expect(find.text('Office PC (office-pc)'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Close'));
      await tester.pumpAndSettle();
      expect(find.text('Security code'), findsNothing);
    });

    testWidgets('Close ends the session of a pinned tab, too', (tester) async {
      final env = await createEnv(tester);
      final tab = env.workspace.openSession(await _connect(tester, env, 'office-pc'));
      env.workspace.setPinned(tab.id, true);
      await _pumpWindow(tester, env);
      await _rightClick(tester, tab.title);
      await tester.tap(_entry('close'));
      await settleMenu(tester);
      expect(tab.session!.currentState.isClosed, isTrue);
      expect(_ids(env.workspace.mainWindow), ['home']);
    });

    testWidgets('Close other tabs keeps this one, the pinned ones and Home', (tester) async {
      final env = await createEnv(tester);
      final a = env.workspace.openSession(TestSession('a', peerName: 'PC a'));
      final b = env.workspace.openSession(TestSession('b', peerName: 'PC b'));
      env.workspace.openSession(TestSession('c', peerName: 'PC c'));
      env.workspace.openSession(TestSession('d', peerName: 'PC d'));
      env.workspace.setPinned(a.id, true);
      await _pumpWindow(tester, env);
      await _rightClick(tester, 'PC b');
      await tester.tap(_entry('closeOthers'));
      await settleMenu(tester);
      expect(_ids(env.workspace.mainWindow), ['home', a.id, b.id]);
    });

    testWidgets('Close tabs to the right closes what comes after, and only that', (tester) async {
      final env = await createEnv(tester);
      for (final id in ['a', 'b', 'c', 'd']) {
        env.workspace.openSession(TestSession(id, peerName: 'PC $id'));
      }
      await _pumpWindow(tester, env);
      await _rightClick(tester, 'PC b');
      await tester.tap(_entry('closeRight'));
      await settleMenu(tester);
      expect(_ids(env.workspace.mainWindow), ['home', 'tab-a', 'tab-b']);
    });
  });

  group('a pinned tab in the strip', () {
    testWidgets('has a pin where the close button is, whether or not it is under the pointer', (
      tester,
    ) async {
      final env = await createEnv(tester);
      final a = env.workspace.openSession(TestSession('a', peerName: 'PC a'));
      env.workspace.openSession(TestSession('b', peerName: 'PC b'));
      env.workspace.setPinned(a.id, true);
      await _pumpWindow(tester, env);
      expect(find.byKey(const ValueKey('tab-unpin')), findsOneWidget);
      expect(find.byTooltip('Unpin tab'), findsOneWidget);
      // The tab that is in front, and not pinned, has the close button.
      expect(find.byTooltip('Close'), findsOneWidget);
      await hover(tester, find.text('PC a'));
      expect(find.byTooltip('Close'), findsOneWidget);
    });

    testWidgets('the pin lets the tab go back among the others', (tester) async {
      final env = await createEnv(tester);
      final memory = TabPinMemory.instance = TabPinMemory();
      final a = env.workspace.openSession(TestSession('a', peerName: 'PC a', peerId: 'pc-a'));
      env.workspace.openSession(TestSession('b', peerName: 'PC b'));
      env.workspace.setPinned(a.id, true);
      await _pumpWindow(tester, env);
      await tester.tap(find.byKey(const ValueKey('tab-unpin')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(a.pinned, isFalse);
      expect(memory.isPinned('pc-a'), isFalse);
      expect(find.byKey(const ValueKey('tab-unpin')), findsNothing);
    });

    testWidgets('does not close by a middle click, and can by its menu', (tester) async {
      final env = await createEnv(tester);
      final session = TestSession('a', peerName: 'PC a');
      final a = env.workspace.openSession(session);
      env.workspace.setPinned(a.id, true);
      await _pumpWindow(tester, env);
      await tester.tap(find.text('PC a'), buttons: kMiddleMouseButton);
      await tester.pumpAndSettle();
      expect(session.closed, isFalse);
      await _rightClick(tester, 'PC a');
      await tester.tap(_entry('close'));
      await settleMenu(tester);
      expect(session.closed, isTrue);
    });

    testWidgets('sits in front of the others in a horizontal strip and a vertical one', (
      tester,
    ) async {
      final env = await createEnv(tester);
      env.workspace.openSession(TestSession('a', peerName: 'PC a'));
      env.workspace.openSession(TestSession('b', peerName: 'PC b'));
      env.workspace.openSession(TestSession('c', peerName: 'PC c'));
      env.workspace.setPinned('tab-c', true);
      await _pumpWindow(tester, env);
      double x(String title) => tester.getTopLeft(find.text(title)).dx;
      expect(x('Home'), lessThan(x('PC c')));
      expect(x('PC c'), lessThan(x('PC a')));
      expect(x('PC a'), lessThan(x('PC b')));
      await _pumpWindow(tester, env, position: TabBarPosition.left);
      await tester.pumpAndSettle();
      double y(String title) => tester
          .getTopLeft(find.descendant(of: find.byType(TabStrip), matching: find.text(title)))
          .dy;
      expect(y('Home'), lessThan(y('PC c')));
      expect(y('PC c'), lessThan(y('PC a')));
      expect(y('PC a'), lessThan(y('PC b')));
    });

    testWidgets('a pinned tab keeps its width, the others share the rest', (tester) async {
      final env = await createEnv(tester);
      for (final id in ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h']) {
        env.workspace.openSession(TestSession(id, peerName: 'PC $id'));
      }
      env.workspace.setPinned('tab-a', true);
      await _pumpWindow(tester, env, size: const Size(900, 600));
      final pinned = tester.getRect(
        find.ancestor(of: find.text('PC a'), matching: find.byType(AnimatedContainer)).first,
      );
      final other = tester.getRect(
        find.ancestor(of: find.text('PC b'), matching: find.byType(AnimatedContainer)).first,
      );
      expect(pinned.width, 132);
      expect(other.width, greaterThanOrEqualTo(112));
      expect(tester.takeException(), isNull);
    });

    testWidgets('looks right in dark, in Chinese, in a narrow window', (tester) async {
      final env = await createEnv(tester);
      await setDark(tester, env);
      await setLanguage(tester, env, LanguageSetting.zh);
      env.workspace.openSession(TestSession('a', peerName: '办公室电脑'));
      env.workspace.openSession(TestSession('b', peerName: 'PC b'));
      env.workspace.setPinned('tab-a', true);
      await _pumpWindow(tester, env, size: const Size(480, 600));
      await _rightClick(tester, '办公室电脑');
      expect(find.text('取消固定'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
