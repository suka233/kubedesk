import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_bridge/src/native/native_host_security.dart';
import 'package:kd_bridge/src/native/native_store.dart';

Matcher code(String value) => isA<KdError>().having((error) => error.code, 'code', value);

void main() {
  test('host settings and display preferences round trip with legacy defaults', () {
    const settings = HostSecuritySettings(
      idleDisconnectMinutes: 2,
      ipAllowlist: ['192.0.2.0/24', '2001:db8::/32'],
      lockOnSessionEnd: true,
      keepAwake: true,
      autoRecord: true,
      recordingDirectory: 'recordings',
      serverIdleDisconnectMinutes: 3,
      managed: {'deviceId', 'keepAwake'},
    );
    final restored = HostSecuritySettings.fromJson(
      jsonDecode(jsonEncode(settings.toJson())) as Map<String, dynamic>,
    );
    expect(restored, settings);
    expect(restored.hashCode, settings.hashCode);
    expect(HostSecuritySettings.fromJson({}), const HostSecuritySettings());
    for (final scale in DisplayScale.values) {
      final app = AppSettings(
        defaultScale: scale,
        showRemoteCursor: false,
        swapMouseButtons: true,
        openDisplayTabs: false,
      );
      final decoded = decodeSettings(encodeSettings(app));
      expect(decoded.defaultScale, scale);
      expect(decoded.showRemoteCursor, false);
      expect(decoded.swapMouseButtons, true);
      expect(decoded.openDisplayTabs, false);
      expect(app.copyWith(theme: ThemeSetting.dark).defaultScale, scale);
    }
    expect(decodeSettings({}).defaultScale, DisplayScale.fit);
    expect(decodeSettings({}).showRemoteCursor, true);
    expect(decodeSettings({}).swapMouseButtons, false);
    expect(decodeSettings({}).openDisplayTabs, true);
  });

  test('toolbar preferences round trip, default to centred, and stay within range', () {
    final decoded = decodeSettings(
      encodeSettings(const AppSettings(toolbarPinned: true, toolbarPosition: 0.2)),
    );
    expect(decoded.toolbarPinned, true);
    expect(decoded.toolbarPosition, 0.2);
    expect(decodeSettings({}).toolbarPinned, false);
    expect(decodeSettings({}).toolbarPosition, 0.5);
    expect(decodeSettings({'toolbarPosition': 3}).toolbarPosition, 1);
    expect(decodeSettings({'toolbarPosition': -1}).toolbarPosition, 0);
    final changed = decoded.copyWith(theme: ThemeSetting.dark);
    expect(changed.toolbarPinned, true);
    expect(changed.copyWith(toolbarPosition: 0.9).toolbarPosition, 0.9);
  });

  test('mock protects mutations, expires unlocks and enforces retry delay', () async {
    final client = MockKubeDeskClient(
      options: const MockOptions.test(
        initialSettings: AppSettings(serverAddress: 'https://example.com'),
      ),
    );
    addTearDown(client.dispose);
    await client.start(dataDir: 'unused');
    final lockEvents = <SettingsLockState>[];
    final subscription = client.settingsLockStateChanges.listen(lockEvents.add);
    addTearDown(subscription.cancel);
    await client.setSettingsPin('1234');
    expect(client.hasSettingsPin, true);
    expect(client.settingsLocked, true);
    final settings = await client.loadSettings();
    for (final mutation in <Future<void> Function()>[
      () => client.saveSettings(settings.copyWith(serverAddress: 'https://example.org')),
      () => client.saveSettings(settings.copyWith(approvalMode: ApprovalMode.passwordDirect)),
      () => client.saveSettings(
        settings.copyWith(
          proxy: const ProxySettings(kind: ProxyKind.http, host: 'example.com', port: 3128),
        ),
      ),
      () => client.saveSettings(settings.copyWith(defaultPermissions: {})),
      () => client.saveSettings(settings.copyWith(otpLength: 8)),
      () => client.setHostSecurity(const HostSecuritySettings(keepAwake: true)),
      () => client.setFixedPassword('example-password'),
      () => client.setAgentEnabled(true),
      () => client.setDeviceId('new-device'),
      () => client.setSettingsPin(null),
    ]) {
      await expectLater(mutation(), throwsA(code(KdErrorCode.settingsLocked)));
    }
    await client.saveSettings(
      settings.copyWith(defaultScale: DisplayScale.stretch, theme: ThemeSetting.dark),
    );
    expect((await client.loadSettings()).defaultScale, DisplayScale.stretch);
    for (var i = 0; i < 4; i++) {
      await expectLater(client.unlockSettings('0000'), throwsA(code(KdErrorCode.wrongPassword)));
    }
    await expectLater(client.unlockSettings('0000'), throwsA(code(KdErrorCode.rateLimited)));
    await expectLater(client.unlockSettings('1234'), throwsA(code(KdErrorCode.rateLimited)));
    client.advanceSettingsClock(const Duration(seconds: 60));
    await client.unlockSettings('1234');
    expect(client.settingsLocked, false);
    expect(client.settingsUnlockedUntil, isNotNull);
    expect(lockEvents.last.unlockedUntil, client.settingsUnlockedUntil);
    await client.setHostSecurity(const HostSecuritySettings(idleDisconnectMinutes: 1));
    client.advanceSettingsClock(const Duration(minutes: 5));
    expect(client.settingsLocked, true);
    await client.unlockSettings('1234');
    client.lockSettings();
    expect(client.settingsLocked, true);
    await client.unlockSettings('1234');
    await client.setSettingsPin(null);
    expect(client.hasSettingsPin, false);
    expect(client.settingsUnlockedUntil, isNull);
    await Future<void>.delayed(Duration.zero);
    expect(lockEvents.map((event) => (event.hasPin, event.locked)), [
      (true, true),
      (true, false),
      (true, true),
      (true, false),
      (true, true),
      (true, false),
      (false, false),
    ]);
  });

  test(
    'mock validates proxy fields and keeps the last valid settings',
    () async {
      final client = MockKubeDeskClient(options: const MockOptions.test());
      addTearDown(client.dispose);
      await client.start(dataDir: 'unused');
      final initial = await client.loadSettings();
      expect(initial.proxy, const ProxySettings());
      const configured = ProxySettings(
        kind: ProxyKind.socks5,
        host: '::1',
        port: 1080,
        username: 'user@example.com',
        password: 'proxy:password',
      );
      final saved = initial.copyWith(proxy: configured);
      await client.saveSettings(saved);
      expect((await client.loadSettings()).proxy, configured.copyWith());
      expect(configured.copyWith().hashCode, configured.hashCode);
      for (final invalid in [
        configured.copyWith(host: ''),
        configured.copyWith(host: 'example.com:1080'),
        configured.copyWith(port: 0),
        configured.copyWith(port: 65536),
        configured.copyWith(username: ''),
        configured.copyWith(password: ''),
      ]) {
        await expectLater(
          client.saveSettings(saved.copyWith(proxy: invalid)),
          throwsA(code(KdErrorCode.invalidArgument)),
        );
      }
      expect((await client.loadSettings()).proxy, configured);
      await client.saveSettings(saved.copyWith(proxy: const ProxySettings()));
      expect((await client.loadSettings()).proxy, const ProxySettings());
    },
  );

  test('mock simulates managed values, validation and ID registration failures', () async {
    final client = MockKubeDeskClient(
      options: const MockOptions.test(
        initialSettings: AppSettings(serverAddress: 'https://example.com'),
      ),
    );
    addTearDown(client.dispose);
    await client.start(dataDir: 'unused');
    client.simulateHostSecurity(
      const HostSecuritySettings(
        keepAwake: true,
        serverIdleDisconnectMinutes: 3,
        managed: {'keepAwake', 'deviceId', 'approvalMode'},
      ),
    );
    await expectLater(
      client.setHostSecurity(const HostSecuritySettings()),
      throwsA(code(KdErrorCode.managed)),
    );
    await expectLater(client.setDeviceId('new-device'), throwsA(code(KdErrorCode.managed)));
    final settings = await client.loadSettings();
    await expectLater(
      client.saveSettings(settings.copyWith(approvalMode: ApprovalMode.alwaysConfirm)),
      throwsA(code(KdErrorCode.managed)),
    );
    await client.setHostSecurity(
      client.hostSecurity.copyWith(
        idleDisconnectMinutes: 1,
        managed: {},
        serverIdleDisconnectMinutes: 0,
      ),
    );
    expect(client.hostSecurity.managed, {'keepAwake', 'deviceId', 'approvalMode'});
    expect(client.hostSecurity.serverIdleDisconnectMinutes, 3);
    client.simulateHostSecurity(const HostSecuritySettings());
    await expectLater(client.setDeviceId('TAKEN'), throwsA(code(KdErrorCode.idTaken)));
    await expectLater(client.setDeviceId('1a'), throwsA(code(KdErrorCode.invalidArgument)));
    await client.setDeviceId('New-Device');
    expect(client.localDevice.id, 'new-device');
    for (final invalid in [
      const HostSecuritySettings(idleDisconnectMinutes: 1441),
      const HostSecuritySettings(ipAllowlist: ['192.0.2.1/33']),
      const HostSecuritySettings(ipAllowlist: ['example.com']),
      const HostSecuritySettings(ipAllowlist: ['::/129']),
    ]) {
      await expectLater(
        client.setHostSecurity(invalid),
        throwsA(code(KdErrorCode.invalidArgument)),
      );
    }
    await client.setHostSecurity(const HostSecuritySettings(ipAllowlist: ['192.0.2.0/24', '::1']));
    await expectLater(client.setSettingsPin('12ab'), throwsA(code(KdErrorCode.invalidArgument)));
  });

  test('native adapter consumes authoritative state and queues synchronous locks', () async {
    var hasPin = false;
    var locked = false;
    var settings = const HostSecuritySettings();
    final calls = <String>[];
    final native = NativeHostSecurity(
      call: (payload) async {
        final request = jsonDecode(payload) as Map<String, dynamic>;
        final kind = request['kind'] as String;
        calls.add(kind);
        switch (kind) {
          case 'settings_pin':
            hasPin = request['password'] != null;
            locked = hasPin;
          case 'settings_unlock':
            locked = false;
          case 'settings_lock':
            locked = hasPin;
          case 'settings_check':
            if (locked) throw const KdError(KdErrorCode.settingsLocked);
          case 'host_security':
            settings = HostSecuritySettings.fromJson(
              request['host_security'] as Map<String, dynamic>,
            );
        }
        return jsonEncode({
          'hostSecurity': settings.toJson(),
          'hasSettingsPin': hasPin,
          'settingsLocked': locked,
        });
      },
    );
    addTearDown(native.dispose);
    await native.refresh();
    expect(native.hostSecurity.fraudWarnings, true);
    await expectLater(
      native.setHostSecurity(const HostSecuritySettings(idleDisconnectMinutes: -1)),
      throwsA(
        isA<KdError>()
            .having((error) => error.code, 'code', KdErrorCode.invalidArgument)
            .having((error) => error.message, 'field', contains('idleDisconnectMinutes')),
      ),
    );
    await native.setSettingsPin('1234');
    expect(native.settingsLocked, true);
    await native.unlockSettings('1234');
    expect(native.settingsLocked, false);
    final changes = native.hostSecurityChanges.first;
    await native.setHostSecurity(
      native.hostSecurity.copyWith(keepAwake: true, fraudWarnings: false),
    );
    expect(native.hostSecurity.keepAwake, true);
    expect((await changes).fraudWarnings, false);
    expect(settings.toJson()['fraudWarnings'], false);
    await native.setHostSecurity(native.hostSecurity.copyWith(fraudWarnings: true));
    expect(native.hostSecurity.fraudWarnings, true);
    native.lockSettings();
    expect(native.settingsLocked, true);
    await expectLater(native.checkUnlocked(), throwsA(code(KdErrorCode.settingsLocked)));
    expect(calls.sublist(calls.length - 2), ['settings_lock', 'settings_check']);
  });

  testWidgets('native emits the deadline and one event for every successful PIN write', (
    tester,
  ) async {
    var hasPin = false;
    var locked = false;
    var revision = 0;
    DateTime? deadline;
    final events = <SettingsLockState>[];
    final flags = <bool>[];
    late NativeHostSecurity native;
    native = NativeHostSecurity(
      call: (payload) async {
        final request = jsonDecode(payload) as Map<String, dynamic>;
        switch (request['kind']) {
          case 'settings_pin':
            hasPin = request['password'] != null;
            locked = hasPin;
            deadline = null;
            revision++;
          case 'settings_unlock':
            locked = false;
            deadline = DateTime.fromMillisecondsSinceEpoch(
              DateTime.now().add(const Duration(seconds: 10)).millisecondsSinceEpoch,
              isUtc: true,
            );
        }
        final state = jsonEncode({
          'hostSecurity': const HostSecuritySettings().toJson(),
          'hasSettingsPin': hasPin,
          'settingsLocked': locked,
          'settingsUnlockedUntilMs': deadline?.millisecondsSinceEpoch,
          'settingsPinRevision': revision,
        });
        // A background service also broadcasts the same state.
        native.receive(state);
        return state;
      },
    );
    final stateSubscription = native.settingsLockStateChanges.listen(events.add);
    final flagSubscription = native.settingsLockChanges.listen(flags.add);
    addTearDown(() async {
      await stateSubscription.cancel();
      await flagSubscription.cancel();
      await native.dispose();
    });
    await native.setSettingsPin('1234');
    await native.unlockSettings('1234');
    expect(native.settingsUnlockedUntil, deadline);
    expect(events.last.unlockedUntil, deadline);
    await tester.pump(const Duration(seconds: 11));
    expect(native.settingsLocked, isTrue);
    expect(native.settingsUnlockedUntil, isNull);
    await native.unlockSettings('1234');
    await native.setSettingsPin('5678');
    await native.unlockSettings('5678');
    await native.setSettingsPin(null);
    await native.setSettingsPin(null);
    expect(events.map((event) => (event.hasPin, event.locked)), [
      (true, true),
      (true, false),
      (true, true),
      (true, false),
      (true, true),
      (true, false),
      (false, false),
      (false, false),
    ]);
    expect(flags, events.map((event) => event.locked));
  });
}
