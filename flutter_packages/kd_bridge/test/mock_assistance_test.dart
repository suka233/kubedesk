import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

void main() {
  test(
    'audio and privacy stop on revoke, mandatory recording cannot stop, restart reports waiting',
    () async {
      final session = MockRemoteSession(
        options: const MockOptions(animate: false),
        sessionId: 'assist',
        peerId: 'example',
        peerName: 'Example',
        peerPlatform: DevicePlatform.windows,
      );
      await session.assistance.setAudio(enabled: true, volume: 0.25);
      await session.assistance.setPrivacy(enabled: true);
      session.simulatePermissions({SessionPermission.view, SessionPermission.restart});
      expect(session.assistanceState.audioEnabled, isFalse);
      expect(session.assistanceState.privacyEnabled, isFalse);
      await expectLater(session.setAudio(enabled: true), throwsA(isA<KdError>()));
      await session.startRecording('session.kdvr');
      session.simulateRecordingRequired();
      await expectLater(session.stopRecording(), throwsA(isA<KdError>()));
      final waiting = <bool>[];
      final subscription = session.assistanceChanges.listen(
        (state) => waiting.add(state.waitingRestart),
      );
      await session.power(RemotePowerAction.restart, reconnect: true);
      await Future<void>.delayed(Duration.zero);
      expect(waiting, containsAllInOrder([true, false]));
      await subscription.cancel();
      await session.close();
    },
  );
  test('guest share requires confirmation, enforces scope and can be used once', () async {
    final client = MockKubeDeskClient(
      options: const MockOptions.test(),
    );
    await client.start(dataDir: 'test-data');
    final denied = await client.createGuestShare(permissions: {SessionPermission.view});
    await expectLater(client.connectGuest(denied.url), throwsA(isA<KdError>()));
    client.guestApproval = (_) async => true;
    final share = await client.createGuestShare(permissions: {SessionPermission.view});
    final session = await client.connectGuest(share.url);
    expect(session.assistance.grantedPermissions, {SessionPermission.view});
    await expectLater(client.connectGuest(share.url), throwsA(isA<KdError>()));
    await client.setLanDiscovery(false);
    expect(client.mockDiscoveryEnabled, isFalse);
    final devices = await client.discoverLan();
    expect(devices.first.id, 'lan-example');
    expect(devices.length, greaterThan(1));
    await client.wake(devices.first.id);
    expect(client.mockWakeRequests, ['lan-example']);
    await expectLater(
      client.wake('front-desk'),
      throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.notFound)),
    );
    await session.close();
    await client.dispose();
  });

  test(
    'guest links need a signed-in account; a host that approves automatically connects',
    () async {
      final client = MockKubeDeskClient(options: const MockOptions.test());
      await client.start(dataDir: 'test-data');
      client.signedInAccount = null;
      await expectLater(
        client.createGuestShare(permissions: {SessionPermission.view}),
        throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.notSignedIn)),
      );
      final auto = MockKubeDeskClient(options: const MockOptions.test(autoApproveGuests: true));
      await auto.start(dataDir: 'test-data');
      final share = await auto.createGuestShare(permissions: {SessionPermission.view});
      final session = await auto.connectGuest(share.url);
      expect(session.assistance.grantedPermissions, {SessionPermission.view});
      await session.close();
      await auto.dispose();
      await client.dispose();
    },
  );

  test('a restart with reconnect waits for the gate; the privacy options are remembered', () async {
    final session = MockRemoteSession(
      options: const MockOptions.test(),
      sessionId: 'gate',
      peerId: 'office-pc',
      peerName: 'Office PC',
      peerPlatform: DevicePlatform.windows,
    );
    final gate = Completer<void>();
    session.mockRestartGate = gate.future;
    final done = session.power(RemotePowerAction.restart, reconnect: true);
    await Future<void>.delayed(Duration.zero);
    expect(session.assistanceState.waitingRestart, isTrue);
    gate.complete();
    await done;
    expect(session.assistanceState.waitingRestart, isFalse);

    await session.setPrivacy(enabled: true, blockLocalInput: true);
    expect(session.mockPrivacyBlocksInput, isTrue);
    await session.setPrivacy(enabled: false, blockLocalInput: true);
    expect(session.mockPrivacyBlocksInput, isFalse);

    session.simulateRecordingPolicy();
    expect(session.assistanceState.recordingRequired, isTrue);
    expect(session.assistanceState.recordingPath, isNotNull);
    await expectLater(session.stopRecording(), throwsA(isA<KdError>()));

    final states = <SessionState>[];
    session.state.listen(states.add);
    session.simulateRestartTimeout();
    await Future<void>.delayed(Duration.zero);
    expect(states.single, const SessionState(SessionStateKind.closed, closeReason: 'timeout'));
  });

  test('the privacy options are part of the assistance state', () async {
    final session = MockRemoteSession(
      options: const MockOptions.test(),
      sessionId: 'privacy',
      peerId: 'office-pc',
      peerName: 'Office PC',
      peerPlatform: DevicePlatform.windows,
    );
    expect(session.assistanceState.privacyBlocksInput, isFalse);
    await session.setPrivacy(enabled: true, blockLocalInput: true);
    expect(session.assistanceState.privacyEnabled, isTrue);
    expect(session.assistanceState.privacyBlocksInput, isTrue);
    // A later change of the audio or recording state keeps the option.
    await session.setAudio(enabled: true);
    expect(session.assistanceState.privacyBlocksInput, isTrue);
    // Revoking the grant turns privacy mode, and with it the lock, off.
    session.simulatePermissions({SessionPermission.view});
    expect(session.assistanceState.privacyEnabled, isFalse);
    expect(session.assistanceState.privacyBlocksInput, isFalse);
    await session.close();
  });

  test('LAN discovery is readable and announces its changes', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    await client.start(dataDir: 'test-data');
    expect(client.lanDiscoveryEnabled, isFalse);
    final seen = <bool>[];
    final sub = client.lanDiscoveryChanges.listen(seen.add);
    await client.setLanDiscovery(true);
    await client.setLanDiscovery(true);
    await client.setLanDiscovery(false);
    await Future<void>.delayed(Duration.zero);
    expect(seen, [true, false]);
    expect(client.lanDiscoveryEnabled, isFalse);
    await sub.cancel();
    await client.dispose();
  });

  test('a LAN device behind a password or a changed key is reached with new parameters', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    await client.start(dataDir: 'test-data');
    const locked = LanDevice(
      id: 'pw-lan-laptop',
      name: 'Guest room laptop',
      fingerprint: 'c4a0',
      addresses: ['192.0.2.57:5000'],
    );
    const rekeyed = LanDevice(
      id: 'keychanged',
      name: 'Re-keyed',
      fingerprint: 'aa11',
      addresses: ['192.0.2.58:5000'],
    );
    await expectLater(
      client.connectLan(locked),
      throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.wrongPassword)),
    );
    final session = await client.connectLan(
      locked,
      password: MockKubeDeskClient.peerPassword,
      viewOnly: true,
    );
    expect(session.viewOnly, isTrue);
    await expectLater(
      client.connectLan(rekeyed),
      throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.peerKeyChanged)),
    );
    await (await client.connectLan(rekeyed, acceptNewPeerKey: true)).close();
    await session.close();
    await client.dispose();
  });

  test('a guest link behind a password stays usable until the host decides', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test(autoApproveGuests: true));
    await client.start(dataDir: 'test-data');
    client.mockGuestHostId = 'pw-desk';
    final share = await client.createGuestShare(permissions: {SessionPermission.view});
    await expectLater(
      client.connectGuest(share.url),
      throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.wrongPassword)),
    );
    final session = await client.connectGuest(
      share.url,
      password: MockKubeDeskClient.peerPassword,
    );
    expect(session.assistance.grantedPermissions, {SessionPermission.view});
    await expectLater(client.connectGuest(share.url), throwsA(isA<KdError>()));

    client.mockGuestHostId = 'keychanged';
    final other = await client.createGuestShare(permissions: {SessionPermission.view});
    await expectLater(
      client.connectGuest(other.url),
      throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.peerKeyChanged)),
    );
    await (await client.connectGuest(other.url, acceptNewPeerKey: true)).close();
    await session.close();
    await client.dispose();
  });

  test('host sessions carry the fine-grained grants and narrow only within the approval', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    await client.start(dataDir: 'test-data');
    final info = client.simulateHostSession();
    expect(
      info.maxPermissions,
      containsAll([SessionPermission.view, SessionPermission.chat, SessionPermission.privacy]),
    );
    expect(info.maxPermissions, isNot(contains(SessionPermission.audio)));
    expect(info.sessionPermissions, info.maxPermissions);

    final narrowed = info.sessionPermissions.difference({SessionPermission.input});
    await client.setHostPermissions(info.sessionId, narrowed);
    expect(client.currentHostSessions.single.sessionPermissions, narrowed);
    expect(client.currentHostSessions.single.maxPermissions, info.maxPermissions);
    expect(client.currentHostSessions.single.permissions, isNot(contains(Permission.input)));

    await expectLater(
      client.setHostPermissions(info.sessionId, {...narrowed, SessionPermission.audio}),
      throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.permissionDenied)),
    );
    await client.setHostPermissions(info.sessionId, info.maxPermissions);
    expect(client.currentHostSessions.single.sessionPermissions, info.maxPermissions);
    await client.dispose();
  });
}
