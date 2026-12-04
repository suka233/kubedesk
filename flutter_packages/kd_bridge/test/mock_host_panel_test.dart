import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

MockKubeDeskClient newClient() =>
    MockKubeDeskClient(options: const MockOptions.test(platform: DevicePlatform.windows));

Future<void> flush() => Future<void>.delayed(Duration.zero);

void main() {
  group('host panel', () {
    testWidgets('incoming session traffic grows with the configured direct route', (tester) async {
      final client = MockKubeDeskClient(
        options: const MockOptions(directRoute: DirectRoute.overlay),
      );
      final initial = client.simulateHostSession();
      expect(initial.path, LinkPath.direct);
      expect(initial.directRoute, DirectRoute.overlay);
      await tester.pump(const Duration(seconds: 2));
      final latest = client.currentHostSessions.single;
      expect(latest.directRoute, DirectRoute.overlay);
      expect(latest.bytesSent, greaterThan(initial.bytesSent));
      expect(latest.bytesReceived, greaterThan(initial.bytesReceived));
      await client.setHostPermissions(initial.sessionId, {SessionPermission.view});
      final narrowed = client.currentHostSessions.single.withAnnotation(null);
      expect(narrowed.directRoute, DirectRoute.overlay);
      expect(narrowed.bytesSent, latest.bytesSent);
      expect(narrowed.bytesReceived, latest.bytesReceived);
      await client.dispose();
    });

    test('a virtual display is published and can be removed from the host panel', () async {
      final client = MockKubeDeskClient(options: const MockOptions.test());
      addTearDown(client.dispose);
      final incoming = client.simulateHostSession();
      final changes = client.hostSessions.take(2).toList();
      client.simulateHostVirtualDisplay(
        incoming.sessionId,
        const HostVirtualDisplay(id: 3, width: 640, height: 480),
      );
      await client.hostVirtualDisplayAccess!.removeHostVirtualDisplay(incoming.sessionId, 3);
      final snapshots = await changes;
      expect(snapshots[0].single.virtualDisplay?.id, 3);
      expect(snapshots[1].single.virtualDisplay, isNull);
    });

    test('the host panel observes and ends a window match', () async {
      final client = MockKubeDeskClient(options: const MockOptions.test());
      addTearDown(client.dispose);
      final incoming = client.simulateHostSession();
      final changes = client.hostSessions.take(2).toList();
      const display = MatchedDisplay(id: 4, width: 800, height: 600, hiDpi: true);
      client.simulateHostMatchedDisplay(incoming.sessionId, display);
      await client.hostMatchWindowAccess!.endHostMatchWindow(incoming.sessionId);
      final snapshots = await changes;
      expect(snapshots.first.single.matchedDisplay, display);
      expect(snapshots.last.single.matchedDisplay, isNull);
    });

    test('the client offers the panel through the optional getter', () async {
      final c = newClient();
      expect(c.hostPanel, isNotNull);
      expect(c.hostBackend, HostBackend.app);
      expect(c.applicationDevice, isNull);
      await c.dispose();
    });

    test('switching the backend is announced and gives the app its own identity', () async {
      final c = newClient();
      final seen = <HostBackend>[];
      final sub = c.hostBackendChanges.listen(seen.add);

      c.setHostBackend(HostBackend.service);
      c.setHostBackend(HostBackend.service);
      await flush();
      expect(seen, [HostBackend.service]);
      final app = c.applicationDevice!;
      expect(app.id, isNotNull);
      expect(app.id, isNot(c.localDevice.id));
      expect(app.fingerprint, isNot(c.localDevice.fingerprint));

      c.setHostBackend(HostBackend.app);
      await flush();
      expect(seen, [HostBackend.service, HostBackend.app]);
      expect(c.applicationDevice, isNull);
      await sub.cancel();
      await c.dispose();
    });

    test('simulates all Windows service access levels with independent status', () async {
      final client = newClient();
      addTearDown(client.dispose);
      final panel = client.hostPanel!;
      expect(panel.hostServiceConnection.access, HostServiceAccess.unavailable);
      expect(panel.hostServiceStatus, isNull);
      client.setHostServiceConnection(HostServiceConnection.attached);
      expect(panel.hostServiceConnection.access, HostServiceAccess.full);
      expect(client.oneTimePassword, isNotEmpty);

      const status = WindowsHostStatus(
        deviceId: 'service-id',
        deviceName: 'Example PC',
        serverStatus: ServerStatusKind.offline,
        readOnlyReason: HostServiceReadOnlyReason.differentConsoleUser,
        currentWindowsSessionId: 4,
        windowsSessions: [
          HostWindowsSession(id: 4, kind: WindowsSessionKind.rdp, selectable: false),
        ],
      );
      final readOnly = panel.hostServiceStatusChanges.first;
      client.setHostServiceConnection(HostServiceConnection.readOnly, status: status);
      expect(await readOnly, same(status));
      expect(panel.hostServiceConnection.access, HostServiceAccess.readOnly);
      expect(panel.hostServiceConnection.controllerOnly, isTrue);
      expect(panel.hostServiceStatus?.currentWindowsSessionSelectable, isFalse);
      expect(panel.hostServiceStatus?.online, isFalse);
      expect(client.oneTimePassword, isEmpty);
      await expectLater(client.setFixedPassword('private-password'), throwsA(isA<KdError>()));

      final cleared = panel.hostServiceStatusChanges.first;
      client.setHostServiceConnection(HostServiceConnection.otherSession);
      expect(await cleared, isNull);
      expect(panel.hostServiceConnection.access, HostServiceAccess.unavailable);
    });

    test('simulates a read-only panel when a vacant console requires an administrator', () async {
      final client = newClient();
      addTearDown(client.dispose);
      client.setHostServiceConnection(HostServiceConnection.readOnly);
      expect(
        client.hostServiceStatus?.readOnlyReason,
        HostServiceReadOnlyReason.differentConsoleUser,
      );

      final changed = client.hostServiceStatusChanges.first;
      client.setHostServiceConnection(
        HostServiceConnection.readOnly,
        readOnlyReason: HostServiceReadOnlyReason.vacantConsoleNeedsAdministrator,
      );
      expect(
        (await changed)?.readOnlyReason,
        HostServiceReadOnlyReason.vacantConsoleNeedsAdministrator,
      );
      expect(client.hostServiceConnection.access, HostServiceAccess.readOnly);
    });

    test('host sessions carry the controller platform, path and approval', () async {
      final c = newClient();
      final shown = c.simulateHostSession(
        controllerName: 'Alex Chen',
        controllerPlatform: DevicePlatform.macos,
        path: LinkPath.relayQuic,
        approval: SessionApproval.automatic,
      );
      expect(shown.controllerPlatform, DevicePlatform.macos);
      expect(shown.path, LinkPath.relayQuic);
      expect(shown.approval, SessionApproval.automatic);

      final plain = c.simulateHostSession(path: null);
      expect(plain.path, isNull);
      expect(plain.approval, SessionApproval.user);

      // Narrowing a grant keeps the new details.
      await c.setHostPermissions(shown.sessionId, {SessionPermission.view});
      final after = c.currentHostSessions.firstWhere((s) => s.sessionId == shown.sessionId);
      expect(after.controllerPlatform, DevicePlatform.macos);
      expect(after.path, LinkPath.relayQuic);
      expect(after.approval, SessionApproval.automatic);
      await c.dispose();
    });

    test('a controller without a distinct name can be simulated', () async {
      final c = newClient();
      final info = c.simulateHostSession(controllerName: '', controllerId: '482 907 133');
      expect(info.controllerName, isEmpty);
      expect(info.controllerId, '482 907 133');
      await c.dispose();
    });

    test('approved requests are marked as approved by a person', () async {
      final c = newClient();
      final request = c.simulateIncomingRequest();
      await request.approve({Permission.view});
      final info = c.currentHostSessions.single;
      expect(info.approval, SessionApproval.user);
      expect(info.path, LinkPath.direct);
      await c.dispose();
    });

    test('host chat exists per session, keeps messages and fails after the session', () async {
      final c = newClient();
      final info = c.simulateHostSession();
      final chat = c.hostChat(info.sessionId);
      expect(c.hostChat(info.sessionId), same(chat));
      final seen = <List<ChatMessage>>[];
      final sub = chat.changes.listen(seen.add);

      c.simulateHostChatMessage(info.sessionId, 'Can you see my screen?');
      await chat.send('Yes, go ahead.');
      await flush();
      expect(chat.messages.map((m) => (m.text, m.fromMe)), [
        ('Can you see my screen?', false),
        ('Yes, go ahead.', true),
      ]);
      expect(seen, hasLength(2));

      await c.disconnectHostSession(info.sessionId);
      await expectLater(chat.send('too late'), throwsA(isA<KdError>()));
      expect(() => c.hostChat(info.sessionId), throwsA(isA<KdError>()));
      expect(chat.messages, hasLength(2), reason: 'what was said stays readable');
      await sub.cancel();
      await c.dispose();
    });

    test('host chat of an unknown session is not found', () async {
      final c = newClient();
      expect(
        () => c.hostChat('nope'),
        throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.notFound)),
      );
      await c.dispose();
    });

    test('controller activity is delivered on the activity stream', () async {
      final c = newClient();
      final info = c.simulateHostSession();
      final seen = <HostActivity>[];
      final sub = c.hostActivity.listen(seen.add);
      c.simulateHostActivity(info.sessionId, HostActivityKind.clipboard);
      c.simulateHostActivity(info.sessionId, HostActivityKind.terminal);
      await flush();
      expect(seen.map((a) => (a.sessionId, a.kind)), [
        (info.sessionId, HostActivityKind.clipboard),
        (info.sessionId, HostActivityKind.terminal),
      ]);
      await sub.cancel();
      await c.dispose();
    });

    testWidgets('animated sessions show activity by themselves and stop with the session', (
      tester,
    ) async {
      final c = MockKubeDeskClient(options: const MockOptions());
      final info = c.simulateHostSession();
      final seen = <HostActivity>[];
      final sub = c.hostActivity.listen(seen.add);
      await tester.pump(const Duration(seconds: 6));
      expect(seen, isNotEmpty);
      // Awaiting the cancel would never return inside the test's fake clock.
      unawaited(sub.cancel());
      await c.disconnectHostSession(info.sessionId);
      await tester.pump(const Duration(seconds: 3));
      await c.dispose();
      // testWidgets fails the test if a timer is still pending here.
    });
  });
}
