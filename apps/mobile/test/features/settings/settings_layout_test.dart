import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/home/device_card.dart';

import '../../support/harness.dart';
import '_settings_support.dart';

/// The smallest phone the app targets, in Chinese, dark, with larger text.
const _small = Size(320, 568);
const _zhDark = AppSettings(
  serverAddress: kTestServer,
  language: LanguageSetting.zh,
  theme: ThemeSetting.dark,
);

Finder _key(String key) => find.byKey(ValueKey(key));

/// Fails the test on a layout overflow or any other framework error.
void _noErrors(WidgetTester tester) => expect(tester.takeException(), isNull);

void main() {
  group('a 320 x 568 phone, Chinese, dark, text scale 1.3', () {
    testWidgets('every row of the page fits the width', (tester) async {
      // Tall surface: the whole page is built, so no row escapes the check.
      await pumpSettings(
        tester,
        settings: _zhDark,
        size: const Size(320, 9000),
        textScale: 1.3,
      );
      expect(find.text('设置锁'), findsOneWidget);
      expect(find.text('被控端安全'), findsOneWidget);
      expect(find.text('接受连接的方式'), findsOneWidget);
      _noErrors(tester);
    });

    testWidgets('the locked page with its banner fits', (tester) async {
      final client = await pumpSettings(
        tester,
        settings: _zhDark,
        size: const Size(320, 9000),
        textScale: 1.3,
      );
      await lockWithPin(client, tester);
      expect(find.text('设置已锁定'), findsWidgets);
      _noErrors(tester);
    });

    testWidgets('administrator-fixed rows fit', (tester) async {
      final client = await pumpSettings(
        tester,
        settings: _zhDark,
        size: const Size(320, 9000),
        textScale: 1.3,
      );
      client.simulateHostSecurity(
        const HostSecuritySettings(
          idleDisconnectMinutes: 15,
          ipAllowlist: ['192.0.2.0/24'],
          managed: {'approvalMode', 'idleDisconnectMinutes', 'ipAllowlist'},
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('由管理员要求'), findsOneWidget);
      expect(find.text('由管理员设置'), findsNWidgets(2));
      _noErrors(tester);
    });

    testWidgets('every sheet fits, with its errors showing', (tester) async {
      final client = await pumpSettings(
        tester,
        settings: _zhDark,
        size: _small,
        textScale: 1.3,
      );
      client.simulateHostSecurity(
        const HostSecuritySettings(
          idleDisconnectMinutes: 60,
          serverIdleDisconnectMinutes: 30,
          ipAllowlist: ['192.0.2.0/24', '2001:db8::/32', '198.51.100.7'],
        ),
      );
      await tester.pumpAndSettle();

      Future<void> closeSheet() async {
        await tester.tapAt(const Offset(160, 20));
        await tester.pumpAndSettle();
      }

      await tapKey(tester, 'settings-accept-mode');
      expect(find.text('推荐'), findsOneWidget);
      _noErrors(tester);
      await closeSheet();

      await tapKey(tester, 'settings-idle');
      await tester.enterText(_key('idle-minutes'), '2000');
      await tester.pump();
      expect(find.text('请输入 0 到 1440 之间的整数。'), findsOneWidget);
      _noErrors(tester);
      await closeSheet();

      await tapKey(tester, 'settings-allowlist');
      await tester.enterText(_key('allowlist-field'), 'banana');
      await tester.pump();
      await tester.tap(_key('allowlist-add'));
      await tester.pump();
      expect(find.textContaining('格式不对'), findsOneWidget);
      _noErrors(tester);
      await closeSheet();

      await tapKey(tester, 'settings-proxy');
      await tester.tap(find.descendant(of: _key('proxy-kind'), matching: find.text('SOCKS5')));
      await tester.pump();
      await tester.tap(_key('proxy-save'));
      await tester.pumpAndSettle();
      expect(find.text('请填写代理地址。'), findsOneWidget);
      _noErrors(tester);
      await closeSheet();

      await tapKey(tester, 'settings-device-name');
      await tester.enterText(_key('device-name'), '名' * 50);
      await tester.pump();
      _noErrors(tester);
      await closeSheet();

      await lockWithPin(client, tester);
      await tapKey(tester, 'settings-lock-change');
      await tester.enterText(_key('unlock-pin'), '1');
      await tester.pump();
      await tester.tap(_key('unlock-submit'), warnIfMissed: false);
      await tester.pump();
      _noErrors(tester);
      await unlockWith(tester, '0000');
      expect(find.text('PIN 不对，请再试一次。'), findsOneWidget);
      _noErrors(tester);
    });

    testWidgets('the device card with its rename button fits', (tester) async {
      await pumpMobileApp(
        tester,
        const Scaffold(body: SingleChildScrollView(child: DeviceCard())),
        settings: _zhDark,
        size: _small,
        textScale: 1.3,
      );
      expect(find.byTooltip('重命名设备'), findsOneWidget);
      _noErrors(tester);
    });
  });

  testWidgets('English on the same small phone also fits', (tester) async {
    final client = await pumpSettings(
      tester,
      settings: const AppSettings(serverAddress: kTestServer, theme: ThemeSetting.dark),
      size: const Size(320, 9000),
      textScale: 1.3,
    );
    client.simulateHostSecurity(
      const HostSecuritySettings(
        idleDisconnectMinutes: 15,
        managed: {'approvalMode', 'idleDisconnectMinutes', 'ipAllowlist'},
      ),
    );
    await tester.pumpAndSettle();
    _noErrors(tester);
  });
}
