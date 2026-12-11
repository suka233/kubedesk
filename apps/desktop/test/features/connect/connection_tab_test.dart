import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/connect/connect_dialogs.dart';
import 'package:kubedesk_desktop/features/session/session_loading.dart';
import 'package:kubedesk_desktop/windowing/multi_view_app.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '../home/_connect_harness.dart';
import '../home/_harness.dart';
import '../home/_lan_harness.dart';

Future<void> _pumpWorkspace(WidgetTester tester, Workspace workspace, {List<String>? links}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1100, 1400);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MultiViewApp(workspace: workspace, launchArguments: links),
    wrapWithView: false,
  );
  await tester.pump();
}

TabState _expectPending(Workspace workspace) {
  final tab = workspace.mainWindow.activeTab!;
  expect(tab.kind, TabKind.connecting);
  expect(tab.session, isNull);
  expect(find.byType(SessionLoadingView), findsOneWidget);
  expect(find.byType(ConnectingDialog), findsNothing);
  return tab;
}

void main() {
  testWidgets('Connect reserves a tab even while the typed ID is being resolved', (tester) async {
    final env = await createConnectEnv(tester);
    final lookup = Completer<List<ConnectCandidate>>();
    env.client.held['example-desktop'] = lookup;
    await _pumpWorkspace(tester, env.workspace);
    await typeId(tester, 'example-desktop');
    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await tester.pump();
    final pending = _expectPending(env.workspace);
    expect(find.text('Looking for example-desktop and opening a route to it…'), findsOneWidget);
    expect(env.client.requests, isEmpty);

    await tester.tap(find.byTooltip('Close'));
    await tester.pump();
    lookup.complete(const []);
    await settle(tester);
    expect(env.workspace.mainWindow.tabs, hasLength(1));
    expect(pending.connection!.isClosed, isTrue);
    expect(env.client.requests, isEmpty);
  });

  for (final source in ['Enter', 'My devices', 'Address books', 'Recent']) {
    testWidgets('$source opens the loader before the handshake finishes', (tester) async {
      final env = await createEnv(tester);
      env.client.gate = Completer<void>();
      env.client.mockAccountDevices = const [
        AccountDevice(id: 'design-mac', name: 'Design Mac', platform: 'macos', online: true),
      ];
      await _pumpWorkspace(tester, env.workspace);
      switch (source) {
        case 'Enter':
          await typeId(tester, 'office-pc');
          await submitField(tester);
        case 'My devices':
          await tester.tap(find.text('Design Mac'));
        case 'Address books':
          await tester.tap(find.text('Address books'));
          await settle(tester);
          await tester.tap(find.byKey(const ValueKey('book-1/entry-1')));
        case 'Recent':
          final row = find.text('Mac mini (living room)');
          await tester.ensureVisible(row);
          await tester.tap(row);
          await tester.pump(const Duration(milliseconds: 60));
          await tester.tap(row);
      }
      await tester.pump();
      final pending = _expectPending(env.workspace);
      final loader = find.byKey(pending.connection!.loadingKey);
      final loadingState = tester.state(loader);
      await tester.pump();
      expect(env.client.requests.single.peerId, switch (source) {
        'My devices' => 'design-mac',
        'Recent' => 'mac-mini',
        _ => 'office-pc',
      });
      env.client.requests.single.onSas?.call('123 456');
      await tester.pump();
      // The panel with the code opens softly.
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('123 456', findRichText: true), findsOneWidget);

      env.client.gate!.complete();
      await settle(tester);
      expect(pending.kind, TabKind.session);
      expect(env.workspace.mainWindow.activeTab, same(pending));
      expect(tester.state(loader), same(loadingState));
    });
  }

  testWidgets('a LAN row opens a tab before the direct connection finishes', (tester) async {
    final (env, client) = await createLanEnv(tester);
    client.gate = Completer<void>();
    await _pumpWorkspace(tester, env.workspace);
    final scan = find.widgetWithText(OutlinedButton, 'Scan');
    await tester.ensureVisible(scan);
    await tester.tap(scan);
    await settle(tester);
    await tester.tap(find.text('Example desktop'));
    await tester.pump();
    _expectPending(env.workspace);
    await tester.pump();
    expect(client.requests.single.path, ConnectPath.direct);
    client.gate!.complete();
    await settle(tester);
  });

  for (final via in ['field', 'arguments', 'system']) {
    testWidgets('a guest link via $via opens a tab before approval', (tester) async {
      final (env, client) = await createLanEnv(tester);
      final approval = Completer<bool>();
      client.guestApproval = (_) => approval.future;
      final share = (await tester.runAsync(
        () => client.createGuestShare(permissions: {SessionPermission.view}),
      ))!;
      if (via == 'system') {
        const channel = MethodChannel('kubedesk/guest-links');
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'takePending');
          return [share.url];
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      }
      await _pumpWorkspace(
        tester,
        env.workspace,
        links: switch (via) {
          'field' => null,
          'arguments' => [share.url],
          _ => [],
        },
      );
      if (via == 'field') {
        await typeId(tester, share.url);
        await submitField(tester);
      }
      await tester.pump();
      _expectPending(env.workspace);
      approval.complete(true);
      await settle(tester);
      expect(env.workspace.mainWindow.activeTab!.kind, TabKind.session);
    });
  }
}
