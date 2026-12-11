import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/connect/connect_errors.dart';
import 'package:kubedesk_desktop/features/connect/connect_flow.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '../home/_harness.dart';
import '../home/_lan_harness.dart';

void main() {
  group('describeGuestLinkError', () {
    for (final locale in const ['en', 'zh']) {
      test('a declined link is explained once and not offered again ($locale)', () {
        final l = lookupAppLocalizations(Locale(locale));
        final plain = describeConnectError(
          l,
          const KdError(KdErrorCode.rejected),
          peerId: 'office-pc',
        );
        final guest = describeGuestLinkError(
          l,
          const KdError(KdErrorCode.rejected),
          label: 'office-pc',
        );
        expect(guest.body, startsWith(plain.body));
        expect(guest.body, contains(l.connectGuestRejectedExtra));
        expect(guest.retryable, isFalse);
        expect(guest.title, plain.title);
      });
    }

    test('only a refused link rules out another attempt', () {
      final l = lookupAppLocalizations(const Locale('en'));
      bool retry(String code) => describeGuestLinkError(l, KdError(code), label: 'x').retryable;
      expect(retry(KdErrorCode.network), isTrue);
      expect(retry(KdErrorCode.timeout), isTrue);
      expect(retry(KdErrorCode.offline), isTrue);
      expect(retry(KdErrorCode.wrongPassword), isTrue);
      expect(retry(KdErrorCode.rejected), isFalse);
      expect(retry(KdErrorCode.peerKeyChanged), isFalse);
      // The extra line belongs to a declined link only.
      final network = describeGuestLinkError(
        l,
        const KdError(KdErrorCode.network),
        label: 'x',
      );
      expect(network.body, isNot(contains(l.connectGuestRejectedExtra)));
    });
  });

  group('ConnectFlow.runLan', () {
    testWidgets('Cancel detaches, and a session that still arrives is closed', (tester) async {
      final (env, client) = await createLanEnv(tester);
      client.gate = Completer<void>();
      await pumpApp(tester, const HomePage());
      final ctx = tester.element(find.byType(HomePage));
      unawaited(ConnectFlow.runLan(ctx, client.mockLanDevices.first));
      await settle(tester);
      expect(find.text('Connecting to Example desktop'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(ConnectFlow.running.value, isFalse);
      expect(env.workspace.mainWindow.tabs, hasLength(1));

      client.gate!.complete();
      await settle(tester);
      expect(client.mockSessions, isEmpty);
      expect(env.workspace.mainWindow.tabs, hasLength(1));
    });

    testWidgets('a changed identity asks for confirmation and retries with the new key', (
      tester,
    ) async {
      final (env, client) = await createLanEnv(tester);
      await pumpApp(tester, const HomePage());
      final ctx = tester.element(find.byType(HomePage));
      const device = LanDevice(
        id: 'keychanged',
        name: 'Changed laptop',
        fingerprint: 'aa bb',
        addresses: ['192.0.2.9:5000'],
      );
      unawaited(ConnectFlow.runLan(ctx, device));
      await settle(tester);
      expect(find.text('Device identity changed'), findsOneWidget);

      await tester.tap(find.text('I verified the new identity through a trusted channel'));
      await tester.pump();
      await tester.tap(find.widgetWithText(OutlinedButton, 'Connect anyway'));
      await settle(tester);
      expect(client.lanCalls.map((c) => c.$4), [false, true]);
      expect(client.requests.map((r) => r.acceptNewPeerKey), [false, true]);
      expect(client.requests.last.path, ConnectPath.direct);
      expect(env.workspace.mainWindow.tabs, hasLength(2));
    });

    testWidgets('a password is asked for in the usual dialog and goes through connectLan', (
      tester,
    ) async {
      final (env, client) = await createLanEnv(tester);
      await pumpApp(tester, const HomePage());
      final ctx = tester.element(find.byType(HomePage));
      final device = client.mockLanDevices.firstWhere((d) => d.id == 'pw-lan-laptop');
      unawaited(ConnectFlow.runLan(ctx, device));
      await settle(tester);

      expect(find.text('Password required'), findsOneWidget);
      expect(find.text('That password was not accepted. Check it and try again.'), findsNothing);
      await tester.enterText(find.byType(TextField).last, 'nope');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Connect').last);
      await settle(tester);
      expect(find.text('Wrong password'), findsOneWidget);

      await tester.enterText(find.byType(TextField).last, 'demo123');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);

      expect(client.lanCalls.map((c) => c.$2), [null, 'nope', 'demo123']);
      expect(env.workspace.mainWindow.tabs, hasLength(2));
      expect(env.workspace.mainWindow.activeTab!.session!.peerId, 'pw-lan-laptop');
    });

    testWidgets('giving up at the password dialog ends the flow', (tester) async {
      final (env, client) = await createLanEnv(tester);
      await pumpApp(tester, const HomePage());
      final ctx = tester.element(find.byType(HomePage));
      final device = client.mockLanDevices.firstWhere((d) => d.id == 'pw-lan-laptop');
      unawaited(ConnectFlow.runLan(ctx, device));
      await settle(tester);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(ConnectFlow.running.value, isFalse);
      expect(client.lanCalls, hasLength(1));
      expect(env.workspace.mainWindow.tabs, hasLength(1));
    });

    testWidgets('a second flow cannot start while one is running', (tester) async {
      final (_, client) = await createLanEnv(tester);
      client.gate = Completer<void>();
      await pumpApp(tester, const HomePage());
      final ctx = tester.element(find.byType(HomePage));
      unawaited(ConnectFlow.runLan(ctx, client.mockLanDevices.first));
      await settle(tester);
      await ConnectFlow.runLan(ctx, client.mockLanDevices[1]);
      expect(client.requests, hasLength(1));
      client.gate!.complete();
      await settle(tester);
    });
  });

  group('ConnectFlow.runGuest', () {
    testWidgets('a link that is not a valid share ends in the declined explanation', (
      tester,
    ) async {
      final (env, client) = await createLanEnv(tester);
      await pumpApp(tester, const HomePage());
      final ctx = tester.element(find.byType(HomePage));
      unawaited(ConnectFlow.runGuest(ctx, 'kubedesk://guest'));
      await settle(tester);

      expect(find.text('Connection declined'), findsOneWidget);
      expect(
        find.textContaining(lookupAppLocalizations(const Locale('en')).connectGuestRejectedExtra),
        findsOneWidget,
      );
      expect(client.requests, isEmpty);
      expect(env.workspace.mainWindow.tabs, hasLength(2));
      expect(env.workspace.mainWindow.activeTab!.connection, isNotNull);
    });

    testWidgets('spaces around the link are ignored', (tester) async {
      final (env, client) = await createLanEnv(tester);
      client.guestApproval = (_) async => true;
      final share = (await tester.runAsync(
        () => client.createGuestShare(permissions: {SessionPermission.view}),
      ))!;
      await pumpApp(tester, const HomePage());
      final ctx = tester.element(find.byType(HomePage));
      unawaited(ConnectFlow.runGuest(ctx, '  ${share.url}  '));
      await settle(tester);
      expect(env.workspace.mainWindow.tabs, hasLength(2));
    });

    Future<GuestShare> share(WidgetTester tester, LanTestClient client, String hostId) async {
      client.guestApproval = (_) async => true;
      client.mockGuestHostId = hostId;
      return (await tester.runAsync(
        () => client.createGuestShare(permissions: {SessionPermission.view}),
      ))!;
    }

    testWidgets('a host that wants a password asks for it, and the link survives a wrong one', (
      tester,
    ) async {
      final (env, client) = await createLanEnv(tester);
      final link = await share(tester, client, 'pw-desk');
      await pumpApp(tester, const HomePage());
      final ctx = tester.element(find.byType(HomePage));
      unawaited(ConnectFlow.runGuest(ctx, link.url));
      await settle(tester);

      expect(find.text('Password required'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'nope');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Connect').last);
      await settle(tester);
      expect(find.text('Wrong password'), findsOneWidget);

      await tester.enterText(find.byType(TextField).last, 'demo123');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);

      expect(client.requests.map((r) => r.password), [null, 'nope', 'demo123']);
      expect(env.workspace.mainWindow.tabs, hasLength(2));
      expect(env.workspace.mainWindow.activeTab!.session!.peerId, 'pw-desk');
    });

    testWidgets('a changed identity of the host asks for confirmation, then joins', (tester) async {
      final (env, client) = await createLanEnv(tester);
      final link = await share(tester, client, 'keychanged');
      await pumpApp(tester, const HomePage());
      final ctx = tester.element(find.byType(HomePage));
      unawaited(ConnectFlow.runGuest(ctx, link.url));
      await settle(tester);
      expect(find.text('Device identity changed'), findsOneWidget);

      await tester.tap(find.text('I verified the new identity through a trusted channel'));
      await tester.pump();
      await tester.tap(find.widgetWithText(OutlinedButton, 'Connect anyway'));
      await settle(tester);
      expect(client.requests.map((r) => r.acceptNewPeerKey), [false, true]);
      expect(env.workspace.mainWindow.tabs, hasLength(2));
    });

    testWidgets('a declined link after the password is explained and not offered again', (
      tester,
    ) async {
      final (env, client) = await createLanEnv(tester);
      final link = await share(tester, client, 'pw-desk');
      client.guestApproval = null;
      await pumpApp(tester, const HomePage());
      final ctx = tester.element(find.byType(HomePage));
      unawaited(ConnectFlow.runGuest(ctx, link.url));
      await settle(tester);
      await tester.enterText(find.byType(TextField).last, 'demo123');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);

      expect(find.text('Connection declined'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      expect(env.workspace.mainWindow.tabs, hasLength(2));
      expect(client.mockSessions, isEmpty);
    });
  });
}
