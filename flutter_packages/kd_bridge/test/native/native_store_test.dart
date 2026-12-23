import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/src/native/native_store.dart';

void main() {
  for (final (legacy, mode) in [
    (true, ApprovalMode.fixedPasswordDirect),
    (false, ApprovalMode.passwordDirect),
  ]) {
    test('migrates the legacy confirmation preference $legacy', () async {
      final directory = await Directory.systemTemp.createTemp('native-preferences-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/desktop.json');
      await file.writeAsString(
        jsonEncode({
          'settings': {'requireConfirm': legacy},
          'recent': [
            {'id': 'device-one', 'name': 'Example', 'at': '2026-01-01'},
          ],
        }),
      );
      final store = NativeStore(directory);
      await store.load();
      expect(store.settings.approvalMode, mode);
      expect(store.settings.macShortcutMapping, isTrue);
      expect(store.recent.single.alias, isEmpty);
      expect(store.recent.single.pinned, isFalse);
      expect(store.recent.single.platform, DevicePlatform.unknown);
      final rewritten = jsonDecode(await file.readAsString()) as Map;
      expect(rewritten['settings']['approvalMode'], mode.name);
      expect(rewritten['settings'].containsKey('requireConfirm'), isFalse);
    });
  }

  test(
    'preferences, pins and recent peers survive serialized atomic writes',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'native-preferences-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final store = NativeStore(directory);
      await store.load();
      expect(store.settings.proxy, const ProxySettings());
      const proxy = ProxySettings(
        kind: ProxyKind.http,
        host: 'example.com',
        port: 3128,
        username: 'user',
        password: 'proxy-password',
      );
      store.settings = const AppSettings(
        serverAddress: 'https://example.com',
        proxy: proxy,
        language: LanguageSetting.en,
        theme: ThemeSetting.dark,
        tabBarPosition: TabBarPosition.left,
        otpLength: 12,
        defaultQuality: QualityPreset.custom(fps: 24, kbps: 2000),
        macShortcutMapping: false,
        defaultPermissions: {Permission.view},
        approvalMode: ApprovalMode.alwaysConfirm,
      );
      store.pins['https://example.com'] = 'public-key';
      store.aliases['device-one'] = 'Workstation';
      store.recent.add(
        RecentConnection(
          peerId: 'device-one',
          name: 'Example device',
          platform: DevicePlatform.windows,
          lastConnectedAt: DateTime.utc(2026),
          pinned: true,
        ),
      );
      final first = store.save();
      store.hasFixedPassword = true;
      await Future.wait([first, store.save()]);
      final restored = NativeStore(directory);
      await restored.load();
      expect(restored.recent.single.platform, DevicePlatform.windows);
      expect(
        restored.settings.defaultQuality,
        const QualityPreset.custom(fps: 24, kbps: 2000),
      );
      expect(restored.settings.defaultPermissions, {Permission.view});
      expect(restored.settings.macShortcutMapping, isFalse);
      expect(restored.settings.copyWith(macShortcutMapping: true).macShortcutMapping, isTrue);
      expect(restored.settings.language, LanguageSetting.en);
      expect(restored.settings.otpLength, 12);
      expect(restored.settings.proxy, proxy);
      expect(restored.settings.approvalMode, ApprovalMode.alwaysConfirm);
      expect(restored.pins, store.pins);
      expect(restored.recent.single.peerId, 'device-one');
      expect(restored.recent.single.alias, 'Workstation');
      expect(restored.recent.single.pinned, isTrue);
      expect(restored.hasFixedPassword, isTrue);
      expect(
        await File('${directory.path}/.desktop.json.tmp').exists(),
        isFalse,
      );
    },
  );

  test('the flags of one-time notices are off until set, and are kept once they are', () async {
    final directory = await Directory.systemTemp.createTemp('native-preferences-');
    addTearDown(() => directory.delete(recursive: true));
    await File('${directory.path}/desktop.json').writeAsString(
      jsonEncode({
        'settings': {'serverAddress': 'https://example.com'},
      }),
    );
    final store = NativeStore(directory);
    await store.load();
    expect(store.settings.privacyNoticeDismissed, isFalse);
    expect(const AppSettings().privacyNoticeDismissed, isFalse);

    expect(store.settings.remoteDesktopExplained, isFalse);

    store.settings = store.settings.copyWith(
      privacyNoticeDismissed: true,
      remoteDesktopExplained: true,
    );
    await store.save();
    final restored = NativeStore(directory);
    await restored.load();
    expect(restored.settings.privacyNoticeDismissed, isTrue);
    expect(restored.settings.remoteDesktopExplained, isTrue);
    // Other changes keep it.
    expect(restored.settings.copyWith(theme: ThemeSetting.dark).privacyNoticeDismissed, isTrue);
    expect(restored.settings.serverAddress, 'https://example.com');
  });
}
