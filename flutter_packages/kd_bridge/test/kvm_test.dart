import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_bridge/src/native/native_kvm.dart';

Matcher kvmError(String code) => isA<KdError>().having((error) => error.code, 'code', code);

void main() {
  test('native snapshots and approval actions preserve bridge fields', () async {
    final calls = <Map<String, dynamic>>[];
    final requests = <IncomingRequest>[];
    final api = NativeKvm(
      (payload) async => calls.add(jsonDecode(payload) as Map<String, dynamic>),
      requests.add,
    );
    addTearDown(api.dispose);
    final snapshot = {
      'enabled': true,
      'role': 'receiving',
      'peerId': 'desk-two',
      'members': [
        {
          'deviceId': 'desk-two',
          'name': 'Desk Two',
          'platform': 'windows',
          'online': true,
          'direct': true,
          'swapCtrlCommand': true,
          'screens': [
            {
              'deviceId': 'desk-two',
              'displayId': '18446744073709551615',
              'width': 1920,
              'height': 1080,
              'x': -1920.0,
              'y': 12.5,
            },
          ],
        },
      ],
      'captureSupported': true,
      'permission': 'needInputMonitoring',
      'secureInputActive': true,
      'releaseHotkey': 'Ctrl+Alt+Shift+Esc',
      'requireModifier': true,
      'candidates': <Object>[],
      'invites': [
        {
          'id': 20,
          'fromId': 'desk-three',
          'fromName': 'Desk Three',
          'platform': 'macos',
          'fingerprint': 'AAAA-BBBB-CCCC-DDDD-EEEE',
          'sas': '426187',
          'expiresAtMs': 60000,
        },
      ],
    };
    api.receive(jsonEncode(snapshot));
    api.receive(jsonEncode(snapshot));
    expect(api.current.role, KvmRole.receiving);
    expect(api.current.permission, KvmPermission.needInputMonitoring);
    expect(api.current.secureInputActive, isTrue);
    final screen = api.current.members.single.screens.single;
    expect(screen.displayId, '18446744073709551615');
    expect(screen.y, 12.5);
    expect(requests, hasLength(1));
    await requests.single.approve(requests.single.requestedPermissions);
    expect(calls.single, {'kind': 'answer', 'id': 20, 'accept': true});
    await api.setLayout([screen]);
    expect((calls.last['screens'] as List).single, containsPair('x', -1920.0));
    api.receive(jsonEncode({...snapshot, 'invites': <Object>[]}));
    await requests.single.closed;
  });

  test(
    'the mock arranges three desktops and switches and restores control',
    () async {
      final client = MockKubeDeskClient(options: const MockOptions.test());
      addTearDown(client.dispose);
      final api = client.kvm;
      final initial = await api.state.first;
      expect(initial.members, hasLength(3));

      final screens = [
        for (final member in initial.members)
          for (final screen in member.screens)
            KvmScreen(
              deviceId: screen.deviceId,
              displayId: screen.displayId,
              width: screen.width,
              height: screen.height,
              x: screen.x,
              y: screen.y + 75,
            ),
      ];
      await api.setLayout(screens);
      expect(
        api.current.members.expand((member) => member.screens).map((screen) => screen.y),
        everyElement(75),
      );
      await api.setSwapCtrlCommand('studio-pc', true);
      await api.setRequireModifier(true);
      await api.setReleaseHotkey('Ctrl+F12');
      await api.switchTo('studio-pc');
      expect(api.current.role, KvmRole.sending);
      expect(api.current.peerId, 'studio-pc');
      expect(api.current.releaseHotkey, 'Ctrl+F12');
      expect(api.current.requireModifier, isTrue);
      expect(api.current.members[1].swapCtrlCommand, isTrue);

      await api.switchTo(null);
      expect(api.current.role, KvmRole.idle);
      expect(api.current.peerId, isNull);
    },
  );

  test(
    'the mock reports permissions, secure input and relay-only members',
    () async {
      final client = MockKubeDeskClient(options: const MockOptions.test());
      addTearDown(client.dispose);
      final api = client.kvm;

      client.mockKvm.simulatePermission(KvmPermission.needBoth);
      expect(api.current.permission, KvmPermission.needBoth);
      await expectLater(
        api.switchTo('studio-pc'),
        throwsA(kvmError(KdErrorCode.kvmPermissionMissing)),
      );
      client.mockKvm.simulatePermission(KvmPermission.granted);
      await api.switchTo('studio-pc');

      client.mockKvm.simulateSecureInput(true);
      expect(api.current.role, KvmRole.idle);
      expect(api.current.secureInputActive, isTrue);
      client.mockKvm.simulateSecureInput(false);
      client.mockKvm.simulateDirect('studio-pc', false);
      await expectLater(
        api.switchTo('studio-pc'),
        throwsA(kvmError(KdErrorCode.kvmNeedsDirect)),
      );
      client.mockKvm.simulatePolicy(false);
      await expectLater(
        api.setEnabled(true),
        throwsA(kvmError(KdErrorCode.kvmPolicyDenied)),
      );
    },
  );

  test(
    'an invitation can be approved from the existing local approval stream',
    () async {
      final client = MockKubeDeskClient(options: const MockOptions.test());
      addTearDown(client.dispose);
      final invitation = client.kvm.invites.first;
      final request = client.incomingRequests.first;
      client.mockKvm.simulateIncoming();

      final pending = await request as KvmIncomingRequest;
      expect(await invitation, same(pending.invite));
      expect(pending.controllerName, contains('Keyboard and mouse sharing'));
      await pending.approve(pending.requestedPermissions);
      await pending.closed;
      expect(client.kvm.current.members, hasLength(4));
      await expectLater(
        client.kvm.invite('side-desk'),
        throwsA(kvmError(KdErrorCode.kvmGroupFull)),
      );

      await client.kvm.removeMember('guest-laptop');
      await client.kvm.leaveGroup();
      expect(client.kvm.current.members, hasLength(1));
    },
  );
}
