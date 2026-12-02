import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

Matcher code(String value) => isA<KdError>().having((err) => err.code, 'code', value);

void main() {
  test('exact aliases precede prefixes and distinct devices keep their own candidates', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    addTearDown(client.dispose);
    final targets = client.connectTargets;
    await targets.setRecentAlias(' MAC-MINI ', '  Office  ');
    await targets.setRecentAlias('build-box', 'office');
    await targets.setRecentPinned('build-box', true);
    expect(client.currentRecentConnections.first.alias, 'office');
    expect(client.currentRecentConnections.first.pinned, isTrue);
    final candidates = await targets.resolveConnectTarget('  OFFICE ');
    expect(candidates.map((item) => item.deviceId), ['build-box', 'mac-mini', 'office-pc']);
    expect(candidates.first.label, 'office');
    expect(candidates.first.online, isFalse);
    expect(candidates.first.matchKind, ConnectMatchKind.exact);
    expect(candidates.first.matchField, ConnectMatchField.alias);
    expect(candidates.last.matchKind, ConnectMatchKind.prefix);
    expect(candidates.last.matchField, ConnectMatchField.deviceId);
    final exactId = (await targets.resolveConnectTarget('MAC-MINI')).single;
    expect((exactId.source, exactId.label), ('id', 'Office'));
    expect(exactId.matchKind, ConnectMatchKind.exact);
    expect(exactId.matchField, ConnectMatchField.deviceId);
    expect(exactId.platform, DevicePlatform.macos);
    final session = await client.connect(const ConnectRequest(peerId: 'build-box'));
    expect(client.currentRecentConnections.first.pinned, isTrue);
    expect(client.currentRecentConnections.first.alias, 'office');
    await session.close();
    await client.removeRecentConnection('mac-mini');
    expect(
      (await targets.resolveConnectTarget('office')).any((item) => item.deviceId == 'mac-mini'),
      isTrue,
    );
    await targets.setRecentAlias('mac-mini', '');
    expect(
      (await targets.resolveConnectTarget('office')).any((item) => item.deviceId == 'mac-mini'),
      isFalse,
    );
  });

  test('address book aliases and account names are considered with local matches', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    addTearDown(client.dispose);
    client.mockAccountDevices = [
      const AccountDevice(id: 'lab', name: 'Office', platform: 'linux', online: true),
    ];
    final book = (await client.addressBooks()).first;
    await client.addEntry(book.id, deviceId: 'bench', alias: 'Office');
    final candidates = await client.resolveConnectTarget('office');
    expect(candidates.map((item) => item.source), ['addressBook', 'myDevice', 'id']);
    expect(candidates.first.online, isNull);
    expect(candidates.first.platform, isNull);
    expect(candidates.first.matchField, ConnectMatchField.alias);
    expect(candidates[1].online, isTrue);
    expect(candidates[1].platform, DevicePlatform.linux);
    expect(candidates[1].matchField, ConnectMatchField.deviceName);
    await client.signOut();
    final local = await client.resolveConnectTarget('office');
    expect(local.single.deviceId, 'office-pc');
    expect(await client.resolveConnectTarget('  '), isEmpty);
  });

  test(
    'the exact device name is matched even when an alias supplies the label',
    () async {
      final client = MockKubeDeskClient(options: const MockOptions.test());
      addTearDown(client.dispose);
      client.mockAccountDevices = [
        const AccountDevice(
          id: 'device-one',
          name: 'Rendering Station',
          alias: 'Office',
          platform: 'windows',
          online: false,
        ),
      ];
      await client.addEntry('book-1', deviceId: 'device-one', alias: 'Lab');
      final exact = (await client.resolveConnectTarget(
        ' rendering station ',
      )).single;
      expect(exact.label, 'Lab');
      expect(exact.source, 'myDevice');
      expect(exact.matchKind, ConnectMatchKind.exact);
      expect(exact.matchField, ConnectMatchField.deviceName);
      expect(exact.platform, DevicePlatform.windows);
      final prefix = (await client.resolveConnectTarget('render')).single;
      expect(prefix.matchKind, ConnectMatchKind.prefix);
      expect(prefix.matchField, ConnectMatchField.deviceName);
    },
  );

  test('rename and approval mode respect the settings lock', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    addTearDown(client.dispose);
    await client.setSettingsPin('1234');
    await expectLater(client.setDeviceName('Studio'), throwsA(code(KdErrorCode.settingsLocked)));
    await expectLater(
      client.saveSettings(const AppSettings(approvalMode: ApprovalMode.alwaysConfirm)),
      throwsA(code(KdErrorCode.settingsLocked)),
    );
    await client.unlockSettings('1234');
    await expectLater(client.setDeviceName(' '), throwsA(code(KdErrorCode.invalidArgument)));
    await expectLater(client.setDeviceName('名' * 43), throwsA(code(KdErrorCode.invalidArgument)));
    await client.setDeviceName('  Studio  ');
    expect(client.localDevice.name, 'Studio');
    await client.setFixedPassword('fixed-password');
    await client.saveSettings(
      const AppSettings(approvalMode: ApprovalMode.passwordDirect, launchAtLogin: true),
    );
    client.setSystemPermissions(
      const SystemPermissionStatus(applicable: true, screenRecording: true, accessibility: true),
    );
    final status = await client.unattendedStatus();
    expect(status.approvalMode, ApprovalMode.passwordDirect);
    expect(status.permissionsGranted && status.hasFixedPassword, isTrue);
    expect(status.backgroundAvailable && status.backgroundEnabled, isTrue);
  });

  test('mock uses the authenticated password kind and server requirement', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    addTearDown(client.dispose);
    const fixed = 'fixed-password';
    await client.setFixedPassword(fixed);
    for (final (mode, fixedAccepted, otpAccepted) in [
      (ApprovalMode.fixedPasswordDirect, true, false),
      (ApprovalMode.passwordDirect, true, true),
      (ApprovalMode.alwaysConfirm, false, false),
    ]) {
      await client.saveSettings(AppSettings(approvalMode: mode));
      expect(client.simulateIncomingRequest(password: fixed).approved, fixedAccepted ? true : null);
      expect(
        client.simulateIncomingRequest(password: client.oneTimePassword).approved,
        otpAccepted ? true : null,
      );
      expect(client.simulateIncomingRequest().approved, isNull);
      expect(
        client.simulateIncomingRequest(password: fixed, requireApproval: true).approved,
        isNull,
      );
    }
  });
}
