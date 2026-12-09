import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/l10n/gen/app_localizations_en.dart';
import 'package:kubedesk_desktop/l10n/gen/app_localizations_zh.dart';
import 'package:kubedesk_desktop/util/labels.dart';

import '../account/_card_harness.dart' show pumpAccountCard;
import '_harness.dart';
import '_recent_helpers.dart';

void main() {
  group('a Linux device', () {
    testWidgets('has its own icon and name in the recent list', (tester) async {
      await createEnv(tester);
      await pumpRecents(tester);

      expect(find.text('Build box'), findsOneWidget);
      // Only this entry is a Linux one, and the icon is on its own row.
      final icon = find.byIcon(Icons.terminal_rounded);
      expect(icon, findsOneWidget);
      final rowGap = (tester.getCenter(icon).dy - tester.getCenter(find.text('Build box')).dy)
          .abs();
      expect(rowGap, lessThan(30));
      // The same icon is not given to the Mac or Windows entries.
      expect(find.byIcon(Icons.laptop_mac_rounded), findsWidgets);
      expect(find.byIcon(Icons.window_rounded), findsWidgets);
    });

    testWidgets('is listed as Linux in My devices', (tester) async {
      await pumpAccountCard(tester);

      expect(find.text('Build box'), findsOneWidget);
      expect(find.text('Linux'), findsOneWidget);
      expect(find.byIcon(Icons.terminal_rounded), findsOneWidget);
    });

    testWidgets('is listed as Linux in Chinese too, in the dark', (tester) async {
      final (env, _) = await pumpAccountCard(tester);
      await env.useChineseAndDark(tester);
      await tester.pump();
      expect(find.text('Linux'), findsOneWidget);
      expect(find.byIcon(Icons.terminal_rounded), findsOneWidget);
    });

    test('is named Linux, and called a Linux device when it has no name', () {
      final en = AppLocalizationsEn();
      final zh = AppLocalizationsZh();
      expect(platformName(en, DevicePlatform.linux), 'Linux');
      expect(platformName(zh, DevicePlatform.linux), 'Linux');
      expect(
        deviceDisplayName(en, name: '482113906', id: '482113906', platform: DevicePlatform.linux),
        'Linux device',
      );
      expect(
        deviceDisplayName(zh, name: '', id: '482113906', platform: DevicePlatform.linux),
        'Linux 设备',
      );
      expect(platformIcon(DevicePlatform.linux), Icons.terminal_rounded);
    });
  });

  test('every platform has an icon of its own', () {
    final icons = {for (final p in DevicePlatform.values) platformIcon(p)};
    expect(icons, hasLength(DevicePlatform.values.length));
  });
}
