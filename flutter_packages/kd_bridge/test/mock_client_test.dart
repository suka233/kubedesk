import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

MockKubeDeskClient newClient({
  DevicePlatform platform = DevicePlatform.macos,
  AppSettings settings = const AppSettings(),
}) => MockKubeDeskClient(
  options: MockOptions.test(platform: platform, initialSettings: settings),
);

Future<String> connectError(MockKubeDeskClient c, ConnectRequest r) async {
  try {
    await c.connect(r);
  } on KdError catch (e) {
    return e.code;
  }
  return 'ok';
}

void main() {
  test('Windows service in another session leaves the mock controller online', () async {
    final c = newClient(
      platform: DevicePlatform.windows,
      settings: const AppSettings(serverAddress: 'https://example.com'),
    );
    addTearDown(c.dispose);
    await c.start(dataDir: 'mock');
    final update = c.hostServiceConnectionChanges.first;
    c.setHostServiceConnection(HostServiceConnection.otherSession);
    expect(await update, HostServiceConnection.otherSession);
    expect(c.currentServerStatus.isOnline, isTrue);
    expect(c.localDevice.id, isNull);
    expect(c.currentServerStatus.deviceId, c.applicationDevice?.id);
    expect(c.oneTimePassword, isEmpty);
    expect((await c.unattendedStatus()).backgroundEnabled, isTrue);
    final peer = await c.connect(const ConnectRequest(peerId: 'example-host'));
    await peer.close();
    c.setHostServiceConnection(HostServiceConnection.attached);
    expect(c.hostBackend, HostBackend.service);
    expect(c.localDevice.id, isNotNull);
  });

  group('connect', () {
    test('scripted failures map to the documented error codes', () async {
      final c = newClient();
      final expected = {
        'offline': KdErrorCode.offline,
        'server-unavailable': KdErrorCode.serverUnavailable,
        'notfound': KdErrorCode.notFound,
        'NF': KdErrorCode.notFound,
        'reject': KdErrorCode.rejected,
        'pending-approval': KdErrorCode.pendingApproval,
        'timeout': KdErrorCode.timeout,
        'keychanged': KdErrorCode.peerKeyChanged,
        'ratelimit': KdErrorCode.rateLimited,
        'network': KdErrorCode.network,
        'srvkey': KdErrorCode.serverKeyMismatch,
        'pw-lab': KdErrorCode.wrongPassword,
      };
      for (final entry in expected.entries) {
        expect(
          await connectError(c, ConnectRequest(peerId: entry.key)),
          entry.value,
          reason: entry.key,
        );
      }
      expect(await connectError(c, const ConnectRequest(peerId: '')), KdErrorCode.notFound);
      // Every code the interface documents is reachable.
      expect(expected.values.toSet(), containsAll(KdErrorCode.all));
      await c.dispose();
    });

    test('password peers need the right password', () async {
      final c = newClient();
      expect(
        await connectError(c, const ConnectRequest(peerId: 'pw1', password: 'nope')),
        KdErrorCode.wrongPassword,
      );
      expect(await connectError(c, const ConnectRequest(peerId: 'pw1', password: 'demo123')), 'ok');
      await c.dispose();
    });

    test('remembers fixed passwords and uses them only on the current server', () async {
      final c = newClient(settings: const AppSettings(serverAddress: 'https://one.example.com'));
      addTearDown(c.dispose);
      const request = ConnectRequest(peerId: 'pw-office');
      final oneTime = await c.connect(
        request.copyWith(password: MockKubeDeskClient.peerOneTimePassword, rememberPassword: true),
      );
      expect(oneTime.passwordSaved, isFalse);
      expect(await c.hasSavedPassword('pw-office'), isFalse);

      final fixed = await c.connect(
        request.copyWith(password: MockKubeDeskClient.peerPassword, rememberPassword: true),
      );
      expect(fixed.passwordSaved, isTrue);
      expect(await c.hasSavedPassword('PW-OFFICE'), isTrue);
      final stages = <SessionStateKind>[];
      final automatic = await c.connect(request.copyWith(onStage: stages.add));
      expect(automatic.passwordSaved, isFalse);
      expect(stages, isNot(contains(SessionStateKind.waitingApproval)));

      final settings = await c.loadSettings();
      await c.saveSettings(settings.copyWith(serverAddress: 'https://two.example.com'));
      expect(await c.hasSavedPassword('pw-office'), isFalse);
      await c.forgetPassword('pw-office');
      await c.saveSettings(settings);
      expect(await c.hasSavedPassword('pw-office'), isTrue);
      await c.forgetPassword('PW-OFFICE');
      expect(await c.hasSavedPassword('pw-office'), isFalse);
    });

    test('withdraws a rejected saved password before retrying local approval', () async {
      final c = newClient(settings: const AppSettings(serverAddress: 'https://example.com'));
      addTearDown(c.dispose);
      c.simulateSavedPassword('office-pc', valid: false);
      const request = ConnectRequest(peerId: 'office-pc');
      expect(await connectError(c, request), KdErrorCode.savedPasswordRejected);
      expect(await c.hasSavedPassword('office-pc'), isFalse);
      final stages = <SessionStateKind>[];
      final session = await c.connect(request.copyWith(onStage: stages.add));
      expect(stages, contains(SessionStateKind.waitingApproval));
      expect(session.passwordSaved, isFalse);
    });

    test('a changed peer key is accepted once the user confirmed', () async {
      final c = newClient();
      expect(
        await connectError(c, const ConnectRequest(peerId: 'keychanged')),
        KdErrorCode.peerKeyChanged,
      );
      expect(
        await connectError(c, const ConnectRequest(peerId: 'keychanged', acceptNewPeerKey: true)),
        'ok',
      );
      await c.dispose();
    });

    test('failNextConnect fails exactly one attempt', () async {
      final c = newClient();
      c.failNextConnect(const KdError(KdErrorCode.network, 'boom'));
      expect(await connectError(c, const ConnectRequest(peerId: 'demo')), KdErrorCode.network);
      expect(await connectError(c, const ConnectRequest(peerId: 'demo')), 'ok');
      await c.dispose();
    });

    test(
      'success returns a connected session and moves the peer to the front of the recents',
      () async {
        final c = newClient();
        expect(c.currentRecentConnections, hasLength(5));
        final s = await c.connect(const ConnectRequest(peerId: 'build-box', viewOnly: true));
        expect(s.currentState.kind, SessionStateKind.connected);
        expect(s.peerName, 'Build box');
        expect(s.viewOnly, isTrue);
        expect(s.textureId, isNull);
        expect(s.frames, isNotNull);
        expect(c.mockSessions, [s]);
        expect(c.currentRecentConnections.first.peerId, 'build-box');
        expect(c.currentRecentConnections, hasLength(5));

        await c.connect(const ConnectRequest(peerId: 'brand-new'));
        expect(c.currentRecentConnections.first.peerId, 'brand-new');
        expect(c.currentRecentConnections.first.name, 'Remote brand-new');
        expect(c.currentRecentConnections, hasLength(6));

        await s.close();
        expect(c.mockSessions.map((e) => e.peerId), ['brand-new']);
        await c.dispose();
      },
    );

    test('connectingStage reports the handshake steps', () async {
      final c = newClient();
      final stages = <SessionStateKind>[];
      final sub = c.connectingStage.listen(stages.add);
      await c.connect(const ConnectRequest(peerId: 'demo'));
      await Future<void>.delayed(Duration.zero);
      expect(stages, [
        SessionStateKind.connecting,
        SessionStateKind.authenticating,
        SessionStateKind.waitingApproval,
        SessionStateKind.connected,
      ]);
      await sub.cancel();
      await c.dispose();
    });

    test('removeRecentConnection', () async {
      final c = newClient();
      await c.removeRecentConnection('office-pc');
      expect(c.currentRecentConnections.map((e) => e.peerId), isNot(contains('office-pc')));
      await c.dispose();
    });
  });

  group('server', () {
    test('probe normalises the address and flags http', () async {
      final c = newClient();
      final https = await c.probeServer('  Example.com/ ');
      expect(https.address, 'https://example.com');
      expect(https.isHttp, isFalse);
      expect(https.isSelfSigned, isFalse);
      expect(https.isFirstUse, isTrue);
      expect(https.fingerprint.split(' '), hasLength(8));
      final http = await c.probeServer('http://127.0.0.1:8080');
      expect(http.isHttp, isTrue);
      expect(http.isSelfSigned, isFalse);
      // Same address, same fingerprint.
      expect((await c.probeServer('https://example.com')).fingerprint, https.fingerprint);
      await c.dispose();
    });

    test('probing a self-signed server reports it before and after trust', () async {
      final c = MockKubeDeskClient(options: const MockOptions.test(selfSignedTls: true));
      final first = await c.probeServer('https://127.0.0.1');
      expect(first.isSelfSigned, isTrue);
      expect(first.isFirstUse, isTrue);
      await c.trustServer(first.address, first.fingerprint);
      final trusted = await c.probeServer(first.address);
      expect(trusted.isSelfSigned, isTrue);
      expect(trusted.isFirstUse, isFalse);
      expect((await c.probeServer('http://127.0.0.1')).isSelfSigned, isFalse);
      await c.dispose();
    });

    test('trusting a server makes the next probe not first use', () async {
      final c = newClient();
      final p = await c.probeServer('example.com');
      await c.trustServer(p.address, p.fingerprint);
      expect((await c.probeServer('example.com')).isFirstUse, isFalse);
      await expectLater(
        c.trustServer(p.address, 'aaaa bbbb'),
        throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.serverKeyMismatch)),
      );
      await c.dispose();
    });

    test('probe failures', () async {
      final c = newClient();
      await expectLater(
        c.probeServer('badkey.example.com'),
        throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.serverKeyMismatch)),
      );
      await expectLater(
        c.probeServer('unreachable.example.com'),
        throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.network)),
      );
      await c.dispose();
    });

    test('status follows the server address in the settings', () async {
      final c = newClient();
      await c.start(dataDir: 'unused');
      expect((await c.loadSettings()).serverAddress, isEmpty);
      expect(c.currentServerStatus.kind, ServerStatusKind.offline);
      expect(c.localDevice.id, isNull);

      final seen = <ServerStatusKind>[];
      final sub = c.serverStatus.listen((s) => seen.add(s.kind));
      await c.saveSettings((await c.loadSettings()).copyWith(serverAddress: 'https://example.com'));
      await Future<void>.delayed(Duration.zero);
      expect(seen, [ServerStatusKind.connecting, ServerStatusKind.online]);
      expect(c.currentServerStatus.deviceId, 'desk-482907');
      expect(c.localDevice.id, 'desk-482907');
      expect(c.localDevice.platform, DevicePlatform.macos);

      c.simulateServerOffline();
      expect(c.currentServerStatus.kind, ServerStatusKind.offline);
      c.setServerStatus(const ServerStatus.error(KdErrorCode.network, 'down'));
      expect(c.currentServerStatus.errorCode, KdErrorCode.network);
      await sub.cancel();
      await c.dispose();
    });

    test('start goes online when a server is already configured', () async {
      final c = newClient(settings: const AppSettings(serverAddress: 'https://example.com'));
      await c.start(dataDir: 'unused');
      expect(c.currentServerStatus.isOnline, isTrue);
      await c.dispose();
    });

    test('a dropped server link can recover automatically or from an immediate retry', () async {
      final c = newClient(settings: const AppSettings(serverAddress: 'https://example.com'));
      addTearDown(c.dispose);
      await c.start(dataDir: 'unused');
      final seen = <ServerStatus>[];
      final sub = c.serverStatus.listen(seen.add);
      addTearDown(sub.cancel);
      await c.reconnectServer();
      expect(seen, isEmpty);

      for (final manual in [false, true]) {
        final online = c.serverStatus.firstWhere((status) => status.isOnline);
        c.simulateServerDisconnect(
          retryDelay: manual ? const Duration(seconds: 30) : Duration.zero,
        );
        expect(c.currentServerStatus.retryAt, isNotNull);
        if (manual) await c.reconnectServer();
        await online;
        expect(seen.map((status) => status.kind), [
          ServerStatusKind.connecting,
          ServerStatusKind.connecting,
          ServerStatusKind.online,
        ]);
        expect(seen.first.retryAt, isNotNull);
        expect(seen[1].retryAt, isNull);
        expect(seen.last.retryAt, isNull);
        seen.clear();
      }
    });
  });

  group('host side', () {
    test('one-time password follows the configured length', () async {
      final c = newClient();
      expect(c.oneTimePassword, hasLength(6));
      await c.saveSettings((await c.loadSettings()).copyWith(otpLength: 10));
      expect(c.oneTimePassword, hasLength(10));
      final before = c.oneTimePassword;
      final after = await c.refreshOneTimePassword();
      expect(after, hasLength(10));
      expect(after, c.oneTimePassword);
      expect(after, isNot(before));
      await c.dispose();
    });

    test('fixed password can be set and cleared', () async {
      final c = newClient();
      expect(c.hasFixedPassword, isFalse);
      await c.setFixedPassword('secret-1');
      expect(c.hasFixedPassword, isTrue);
      await c.setFixedPassword(null);
      expect(c.hasFixedPassword, isFalse);
      await c.dispose();
    });

    test('approved requests become host sessions until disconnected', () async {
      final c = newClient();
      final requests = <IncomingRequest>[];
      final lists = <List<HostSessionInfo>>[];
      final a = c.incomingRequests.listen(requests.add);
      final b = c.hostSessions.listen(lists.add);

      final request = c.simulateIncomingRequest(controllerName: 'Test Laptop');
      await Future<void>.delayed(Duration.zero);
      expect(requests.single, same(request));
      expect(request.controllerName, 'Test Laptop');
      expect(request.requestedPermissions, contains(Permission.view));
      expect(request.expiresAt.isAfter(DateTime.now()), isTrue);

      await request.approve({Permission.view});
      await Future<void>.delayed(Duration.zero);
      expect(request.approved, isTrue);
      expect(c.currentHostSessions.single.controllerName, 'Test Laptop');
      expect(c.currentHostSessions.single.permissions, {Permission.view});
      expect(lists, hasLength(1));

      await c.disconnectHostSession(c.currentHostSessions.single.sessionId);
      expect(c.currentHostSessions, isEmpty);
      await a.cancel();
      await b.cancel();
      await c.dispose();
    });

    test('rejected requests leave no host session and cannot be answered twice', () async {
      final c = newClient();
      final request = c.simulateIncomingRequest();
      await request.reject();
      await request.approve({Permission.view});
      expect(request.approved, isFalse);
      expect(c.currentHostSessions, isEmpty);
      await c.dispose();
    });

    test('system permissions can be toggled and are not applicable off macOS', () async {
      final c = newClient();
      var s = await c.checkSystemPermissions();
      expect(s.applicable, isTrue);
      expect(s.allGranted, isFalse);
      final seen = <SystemPermissionStatus>[];
      final sub = c.systemPermissions.listen(seen.add);
      c.toggleSystemPermission(SystemPermission.screenRecording);
      c.toggleSystemPermission(SystemPermission.accessibility);
      await Future<void>.delayed(Duration.zero);
      s = await c.checkSystemPermissions();
      expect(s.allGranted, isTrue);
      expect(seen, hasLength(2));
      c.toggleSystemPermission(SystemPermission.accessibility);
      expect((await c.checkSystemPermissions()).accessibility, isFalse);

      await c.openSystemSettings(SystemPermission.accessibility);
      expect(c.lastOpenedSettingsPage, SystemPermission.accessibility);
      // No timers in test mode: the permission is still missing.
      expect((await c.checkSystemPermissions()).accessibility, isFalse);
      await sub.cancel();
      await c.dispose();

      final win = newClient(platform: DevicePlatform.windows);
      final w = await win.checkSystemPermissions();
      expect(w.applicable, isFalse);
      expect(w.allGranted, isTrue);
      await win.dispose();
    });
  });

  group('default server', () {
    Future<MockKubeDeskClient> started(String defaultServer, String serverAddress) async {
      final c = MockKubeDeskClient(
        options: MockOptions.test(
          defaultServer: defaultServer,
          initialSettings: AppSettings(serverAddress: serverAddress),
        ),
      );
      addTearDown(c.dispose);
      await c.start(dataDir: 'mock');
      return c;
    }

    test('is reported while the saved server is the built-in one', () async {
      final c = await started('https://example.com', 'https://EXAMPLE.com/');
      expect(c.usesDefaultServer, isTrue);
      expect(c.usingDefaultServer, isTrue);
    });

    test('is not reported for an own server, or a build without one', () async {
      expect(
        (await started('https://example.com', 'https://example.org')).usesDefaultServer,
        isFalse,
      );
      expect((await started('', 'https://example.com')).usesDefaultServer, isFalse);
      expect((await started('https://example.com', '')).usesDefaultServer, isFalse);
    });

    test('follows a change of the server', () async {
      final c = await started('https://example.com', 'https://example.com');
      expect(c.usingDefaultServer, isTrue);
      await c.saveSettings((await c.loadSettings()).copyWith(serverAddress: 'https://example.org'));
      expect(c.usingDefaultServer, isFalse);
    });
  });
}
