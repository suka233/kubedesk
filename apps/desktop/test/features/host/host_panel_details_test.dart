import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/host/host_control_pill.dart';
import 'package:kubedesk_desktop/features/host/host_live.dart';
import 'package:kubedesk_desktop/features/host/host_panel_controller.dart';
import 'package:kubedesk_desktop/features/host/host_panel_page.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/windowing/window_host.dart';

import '../home/_harness.dart' show pumpApp;
import '_host_harness.dart';

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

AppLocalizations _en() => lookupAppLocalizations(const Locale('en'));

/// A client that has no host panel capability: sessions and nothing else.
class PlainHostClient implements KubeDeskClient {
  PlainHostClient(this._sessions);

  final List<HostSessionInfo> _sessions;
  final _permissions = StreamController<SystemPermissionStatus>.broadcast();

  @override
  Stream<List<HostSessionInfo>> get hostSessions => const Stream.empty();
  @override
  List<HostSessionInfo> get currentHostSessions => _sessions;
  @override
  Stream<SystemPermissionStatus> get systemPermissions => _permissions.stream;
  @override
  Future<SystemPermissionStatus> checkSystemPermissions() async =>
      const SystemPermissionStatus(applicable: true, screenRecording: true, accessibility: true);
  @override
  Future<void> disconnectHostSession(String sessionId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

HostPanelController _controller(HostEnv env, {KubeDeskClient? client}) {
  final c = HostPanelController(
    client: client ?? env.client,
    workspace: env.workspace,
    l10n: _en,
    topLeftFor: (size) => const Offset(900, 60),
  );
  addTearDown(c.dispose);
  return c;
}

/// The "Chat" label of the tab, not the permission of the same name.
Finder _chatTab(String label) =>
    find.descendant(of: find.byType(KdSegmented<HostPanelTab>), matching: find.text(label));

Future<void> _pumpPage(WidgetTester tester, HostPanelController c, {double height = 560}) =>
    pumpApp(tester, HostPanelPage(controller: c), size: Size(420, height));

void main() {
  group('what the panel says about the session', () {
    testWidgets('platform, who allowed it and how it travels', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      env.client.simulateHostSession(
        controllerName: 'Alex Chen',
        controllerPlatform: DevicePlatform.macos,
      );
      c.start();
      c.toggleCollapsed();
      await _pumpPage(tester, c);

      expect(find.byIcon(Icons.laptop_mac_rounded), findsOneWidget);
      expect(find.textContaining('You allowed it'), findsOneWidget);
      // The mock reaches this computer over the local network.
      expect(find.textContaining('LAN direct'), findsOneWidget);
    });

    testWidgets('a session let in automatically says so, and why, and goes through a relay', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      env.client.simulateHostSession(
        controllerName: 'Unattended Desk',
        path: LinkPath.relayQuic,
        approval: SessionApproval.automatic,
      );
      c.start();
      c.toggleCollapsed();
      await _pumpPage(tester, c);

      expect(find.textContaining('Auto-allowed: unattended access'), findsOneWidget);
      expect(find.textContaining('Via relay'), findsOneWidget);
      expect(find.textContaining('You allowed it'), findsNothing);
      expect(
        find.byTooltip(
          'Nobody here approved this connection. It used the unattended-access password, '
          'or an administrator policy let it in.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('an unknown path is left out rather than guessed', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      env.client.simulateHostSession(path: null);
      c.start();
      c.toggleCollapsed();
      await _pumpPage(tester, c);

      expect(find.text('You allowed it'), findsOneWidget);
      expect(find.textContaining('Direct'), findsNothing);
      expect(find.textContaining('relay'), findsNothing);
    });

    testWidgets('a controller without a name is described, never shown as its ID twice', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      env.client.simulateHostSession(controllerName: '', controllerId: '482907133');
      c.start();
      await _pumpPage(tester, c, height: 60);
      // The slim bar names the device instead of showing an empty title.
      expect(find.text('Windows device'), findsOneWidget);

      c.toggleCollapsed();
      await _pumpPage(tester, c);
      expect(find.text('Windows device'), findsOneWidget);
      expect(find.textContaining('482907133'), findsOneWidget);
    });

    testWidgets('a name that is only the ID is treated the same way', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      env.client.simulateHostSession(
        controllerName: '482 907 133',
        controllerId: '482907133',
        controllerPlatform: DevicePlatform.unknown,
      );
      c.start();
      c.toggleCollapsed();
      await _pumpPage(tester, c);

      expect(find.text('Unnamed device'), findsOneWidget);
      expect(find.text('482 907 133'), findsNothing);
    });

    testWidgets('the summary counts against what was approved, and says why items are grey', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      // Only viewing and chat were approved; the rest cannot be switched on.
      env.client.simulateHostSession(permissions: const {Permission.view});
      c.start();
      c.toggleCollapsed();
      await _pumpPage(tester, c, height: 600);

      expect(find.byKey(const ValueKey('host-panel-summary')), findsOneWidget);
      expect(find.text('2 on · up to 2 approved'), findsOneWidget);
      expect(
        find.text(
          'Greyed-out items are outside what you approved. They need to reconnect and ask again.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('nothing to explain when everything was approved', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      env.client.simulateHostSession(permissions: Permission.values.toSet());
      c.start();
      c.toggleCollapsed();
      await _pumpPage(tester, c);

      expect(find.byKey(const ValueKey('host-panel-outside-note')), findsNothing);
      expect(c.size.height, HostPanelController.expandedHeight);
    });

    testWidgets('the explanation adds height only while it is shown', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      env.client.simulateHostSession(permissions: const {Permission.view});
      await _flush(tester);
      c.toggleCollapsed();
      await _flush(tester);
      final id = c.viewId!;
      double height() => env.host.windows.firstWhere((w) => w.viewId == id).content.height;
      expect(height(), HostPanelController.expandedHeight + HostPanelController.outsideNoteHeight);

      // The chat takes the place of the switches and of the note.
      env.client.hostChat(env.client.currentHostSessions.single.sessionId);
      c.setTab(HostPanelTab.chat);
      await _flush(tester);
      expect(height(), HostPanelController.expandedHeight);
    });

    testWidgets('reads in Chinese and dark without overflowing', (tester) async {
      final env = await HostEnv.create(tester);
      await env.useChineseAndDark(tester);
      final c = _controller(env);
      env.client.simulateHostSession(
        controllerName: '',
        controllerId: '482907133',
        controllerPlatform: DevicePlatform.macos,
        approval: SessionApproval.automatic,
        path: LinkPath.relayWs,
      );
      c.start();
      c.toggleCollapsed();
      await _pumpPage(tester, c, height: 600);
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(find.text('macOS 设备'), findsOneWidget);
      expect(find.textContaining('自动允许：无人值守访问'), findsOneWidget);
      expect(find.textContaining('经中继'), findsOneWidget);
      expect(find.textContaining('本次最多批准'), findsOneWidget);
      expect(_chatTab('聊天'), findsOneWidget);
    });
  });

  group('what the controller is doing', () {
    testWidgets('lights up for a moment after activity, then goes quiet', (tester) async {
      final clock = ManualClock.install();
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      final info = env.client.simulateHostSession();
      c.start();
      c.toggleCollapsed();
      await _pumpPage(tester, c);
      expect(find.text('Using keyboard and mouse'), findsNothing);

      env.client.simulateHostActivity(info.sessionId, HostActivityKind.input);
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Using keyboard and mouse'), findsOneWidget);

      // Activity that keeps coming keeps it lit; it does not blink in between.
      await clock.advance(tester, const Duration(seconds: 2));
      expect(find.text('Using keyboard and mouse'), findsOneWidget);

      await clock.advance(tester, const Duration(seconds: 2));
      expect(find.text('Using keyboard and mouse'), findsNothing);
    });

    testWidgets('each kind says what it is', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      final info = env.client.simulateHostSession();
      c.start();
      c.toggleCollapsed();
      await _pumpPage(tester, c);

      final labels = {
        HostActivityKind.clipboard: 'Using the clipboard',
        HostActivityKind.fileTransfer: 'Transferring files',
        HostActivityKind.terminal: 'Using a terminal',
      };
      for (final entry in labels.entries) {
        env.client.simulateHostActivity(info.sessionId, entry.key);
        await _flush(tester);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text(entry.value), findsOneWidget, reason: entry.key.name);
      }
    });

    testWidgets('the slim bar shows only the icon of what is going on', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      final info = env.client.simulateHostSession();
      c.start();
      await _pumpPage(tester, c, height: 60);
      expect(find.byIcon(Icons.terminal_rounded), findsNothing);

      env.client.simulateHostActivity(info.sessionId, HostActivityKind.terminal);
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byIcon(Icons.terminal_rounded), findsOneWidget);
      expect(find.byTooltip('Using a terminal'), findsOneWidget);
    });

    testWidgets('activity of a session that ended is forgotten', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env)..start();
      final info = env.client.simulateHostSession();
      await _flush(tester);
      env.client.simulateHostActivity(info.sessionId, HostActivityKind.input);
      await _flush(tester);
      final live = HostLive.of(env.client);
      expect(live.activityOf(info.sessionId), isNotNull);

      await env.client.disconnectHostSession(info.sessionId);
      await _flush(tester);
      expect(live.activityOf(info.sessionId), isNull);
      expect(c.sessions, isEmpty);
    });
  });

  group('chat with the controller', () {
    testWidgets('a new message shows on the slim bar, counts as unread and opens the chat', (
      tester,
    ) async {
      final clock = ManualClock.install();
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      c.start();
      await _pumpPage(tester, c, height: 560);
      expect(find.byTooltip('Chat'), findsOneWidget);

      env.client.simulateHostChatMessage(info.sessionId, 'Can you see my screen?');
      await _flush(tester);
      await tester.pump(const Duration(milliseconds: 100));

      // The line under the name shows the message, and the chat button the count.
      expect(find.text('Alex Chen: Can you see my screen?'), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
      expect(find.byTooltip('1 new message'), findsOneWidget);
      expect(HostLive.of(env.client).unread, 1);

      // The preview goes after a few seconds; the count stays.
      await clock.advance(tester, const Duration(seconds: 9));
      expect(find.text('Alex Chen: Can you see my screen?'), findsNothing);
      expect(find.text('1'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('host-panel-chat')));
      await _flush(tester);
      await _flush(tester);
      expect(c.collapsed, isFalse);
      expect(c.tab, HostPanelTab.chat);
      expect(find.text('Can you see my screen?'), findsOneWidget);
      // Reading it clears the count.
      expect(HostLive.of(env.client).unread, 0);
    });

    testWidgets('writing back goes to the controller', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      final info = env.client.simulateHostSession();
      c.start();
      c.openChat(info.sessionId);
      await _pumpPage(tester, c);
      await _flush(tester);
      expect(
        find.text('No messages yet. Say hello to the person controlling this computer.'),
        findsOneWidget,
      );

      await tester.enterText(find.byType(TextField), 'Yes, go ahead.');
      await tester.pump();
      await tester.tap(find.widgetWithIcon(FilledButton, Icons.arrow_upward_rounded));
      await _flush(tester);

      // It goes to the group the controller is in, as the person at this computer.
      final chat = env.client.hostGroupChat!;
      expect(chat.messages.map((m) => (m.text, m.sender.kind)), [
        ('Yes, go ahead.', CollaborationParticipantKind.local),
      ]);
      expect(find.text('Yes, go ahead.'), findsOneWidget);
    });

    testWidgets('messages that arrive while the chat is open are not unread', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      final info = env.client.simulateHostSession();
      c.start();
      c.openChat(info.sessionId);
      await _pumpPage(tester, c);
      await _flush(tester);

      env.client.simulateHostChatMessage(info.sessionId, 'Are you there?');
      await _flush(tester);
      expect(find.text('Are you there?'), findsOneWidget);
      expect(HostLive.of(env.client).unread, 0);
    });

    testWidgets('on the permissions tab the chat tab carries the unread count', (tester) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      final info = env.client.simulateHostSession();
      c.start();
      c.toggleCollapsed();
      await _pumpPage(tester, c, height: 600);

      env.client.simulateHostChatMessage(info.sessionId, 'One');
      env.client.simulateHostChatMessage(info.sessionId, 'Two');
      await _flush(tester);
      expect(find.text('2'), findsOneWidget);

      await tester.tap(_chatTab('Chat'));
      await _flush(tester);
      await _flush(tester);
      expect(find.text('2'), findsNothing);
      expect(find.text('Two'), findsOneWidget);
    });

    testWidgets('with several controllers there is one chat, and it counts for all of them', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      final alex = env.client.simulateHostSession(controllerName: 'Alex Chen');
      final sam = env.client.simulateHostSession(controllerName: 'Sam');
      c.start();
      await _pumpPage(tester, c, height: c.size.height);

      env.client.simulateHostChatMessage(sam.sessionId, 'Hi from Sam');
      env.client.simulateHostChatMessage(alex.sessionId, 'And from Alex');
      await _flush(tester);
      // One count for the group, and the newest message says who wrote it.
      expect(HostLive.of(env.client).unread, 2);
      expect(find.text('Alex Chen: And from Alex'), findsOneWidget);

      c.openChat();
      expect(c.tab, HostPanelTab.chat);
      await _pumpPage(tester, c, height: c.size.height);
      await _flush(tester);
      await _flush(tester);
      expect(HostLive.of(env.client).unread, 0);
      expect(find.byKey(const ValueKey('chat-group-title')), findsOneWidget);
      expect(find.text('Hi from Sam'), findsOneWidget);
      expect(find.text('And from Alex'), findsOneWidget);
      // Whichever controller is selected, it is the same chat.
      c.select(sam.sessionId);
      await _flush(tester);
      expect(find.text('And from Alex'), findsOneWidget);
    });

    testWidgets('the pill of the other windows counts unread messages and brings the chat back', (
      tester,
    ) async {
      final env = await HostEnv.create(tester);
      final c = _controller(env);
      final info = env.client.simulateHostSession(controllerName: 'Alex Chen');
      c.start();
      await _flush(tester);
      await pumpApp(tester, const Center(child: HostControlPill()), size: const Size(900, 600));
      await tester.tap(find.byKey(const ValueKey('host-pill')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('host-pill-unread')), findsNothing);

      // The control window was closed, so the pill is the only place to see it.
      env.host.emit(WindowCloseRequested(c.viewId!));
      await _flush(tester);
      env.client.simulateHostChatMessage(info.sessionId, 'Hi there');
      await _flush(tester);
      expect(find.text('1 new message'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('host-pill-unread')));
      await _flush(tester);
      await _flush(tester);
      expect(c.tab, HostPanelTab.chat);
      expect(c.collapsed, isFalse);
      expect(env.workspace.auxWindows, hasLength(1));
    });

    testWidgets('a client without the host panel has no chat anywhere', (tester) async {
      final env = await HostEnv.create(tester);
      final info = HostSessionInfo(
        sessionId: 'host-x',
        controllerName: 'Alex Chen',
        controllerId: '482907133',
        startedAt: DateTime.now(),
        permissions: const {Permission.view},
        sessionPermissions: const {SessionPermission.view},
        maxPermissions: const {SessionPermission.view},
      );
      final plain = PlainHostClient([info]);
      final c = _controller(env, client: plain)..start();
      expect(c.chatSupported, isFalse);
      c.toggleCollapsed();
      await _pumpPage(tester, c);

      expect(find.text('Alex Chen'), findsOneWidget);
      expect(find.byType(KdSegmented<HostPanelTab>), findsNothing);
      // The switches are there without tabs.
      expect(find.text('They can currently'), findsOneWidget);
      c.toggleCollapsed();
      await _pumpPage(tester, c, height: 60);
      expect(find.byKey(const ValueKey('host-panel-chat')), findsNothing);
    });

    testWidgets('after the last session ends nothing more can be sent', (tester) async {
      final env = await HostEnv.create(tester);
      final info = env.client.simulateHostSession();
      final chat = HostLive.of(env.client).chat!;
      await _flush(tester);
      await chat.send('still here');

      await env.client.disconnectHostSession(info.sessionId);
      await _flush(tester);
      await expectLater(chat.send('too late'), throwsA(isA<KdError>()));
    });
  });
}
