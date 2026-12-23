import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '_connect_harness.dart';
import '_harness.dart' show hover, settleMenu;
import '_lan_harness.dart' show BareClient;
import '_recent_helpers.dart';

Finder _field() => find.byType(TextField);

void main() {
  group('alias', () {
    testWidgets('the alias becomes the title; the name and ID stay underneath', (tester) async {
      final env = await createConnectEnv(tester);
      await pumpRecents(tester);
      await openRecentMenu(tester, 'Office PC');
      await tester.tap(find.text('Set alias…'));
      await settleMenu(tester);

      expect(find.text('Alias'), findsWidgets);
      expect(find.textContaining('Only kept on this computer'), findsOneWidget);
      await tester.enterText(_field(), 'Reception desk');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Alias saved'), findsOneWidget);
      expect(find.text('Reception desk'), findsOneWidget);
      // The device's own name is still shown, next to its ID.
      expect(find.text('Office PC'), findsOneWidget);
      expect(find.text('office-pc'), findsOneWidget);
      expect(
        env.client.currentRecentConnections.firstWhere((r) => r.peerId == 'office-pc').alias,
        'Reception desk',
      );
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('Enter saves and an empty alias removes it', (tester) async {
      final env = await createConnectEnv(tester);
      await tester.runAsync(() => env.client.setRecentAlias('office-pc', 'Reception desk'));
      await pumpRecents(tester);
      expect(find.text('Reception desk'), findsOneWidget);

      await openRecentMenu(tester, 'Reception desk');
      await tester.tap(find.text('Edit alias…'));
      await settleMenu(tester);
      expect(tester.widget<TextField>(_field()).controller!.text, 'Reception desk');
      await tester.enterText(_field(), '');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Alias removed'), findsOneWidget);
      expect(find.text('Reception desk'), findsNothing);
      expect(find.text('Office PC'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('an alias is cut at 64 characters', (tester) async {
      await createConnectEnv(tester);
      await pumpRecents(tester);
      await openRecentMenu(tester, 'Office PC');
      await tester.tap(find.text('Set alias…'));
      await settleMenu(tester);
      await tester.enterText(_field(), 'x' * 90);
      expect(tester.widget<TextField>(_field()).controller!.text.length, 64);
    });

    testWidgets('a failure is explained in the dialog, which stays open', (tester) async {
      final env = await createConnectEnv(tester);
      env.client.aliasError = const KdError(KdErrorCode.invalidArgument, 'raw diagnostic');
      await pumpRecents(tester);
      await openRecentMenu(tester, 'Office PC');
      await tester.tap(find.text('Set alias…'));
      await settleMenu(tester);
      await tester.enterText(_field(), 'Desk');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pump();
      await tester.pump();

      expect(find.text("This alias can't be used."), findsOneWidget);
      expect(find.textContaining('raw diagnostic'), findsNothing);
      expect(find.widgetWithText(FilledButton, 'Save'), findsOneWidget);

      env.client.aliasError = const KdError(KdErrorCode.network);
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pump();
      await tester.pump();
      expect(find.text("Couldn't save the alias. Try again."), findsOneWidget);
    });

    testWidgets('Cancel leaves the alias alone', (tester) async {
      final env = await createConnectEnv(tester);
      await pumpRecents(tester);
      await openRecentMenu(tester, 'Office PC');
      await tester.tap(find.text('Set alias…'));
      await settleMenu(tester);
      await tester.enterText(_field(), 'Desk');
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(env.client.currentRecentConnections.every((r) => r.alias.isEmpty), isTrue);
    });
  });

  group('pin', () {
    const names = ['Office PC', 'Mac mini (living room)', 'Build box', 'Design iMac'];

    testWidgets('the menu pins an entry to the top and the label flips', (tester) async {
      await createConnectEnv(tester);
      await pumpRecents(tester);
      expect(rowOrder(tester, names), names);

      await openRecentMenu(tester, 'Build box');
      await tester.tap(find.text('Pin to top'));
      await settleMenu(tester);

      expect(rowOrder(tester, names).first, 'Build box');
      expect(find.byTooltip('Pinned'), findsOneWidget);
      await openRecentMenu(tester, 'Build box');
      expect(find.text('Unpin'), findsWidgets);
      await tester.tap(find.text('Unpin').last);
      await settleMenu(tester);
      expect(rowOrder(tester, names), names);
      expect(find.byTooltip('Pinned'), findsNothing);
    });

    testWidgets('the hover button toggles the pin', (tester) async {
      final env = await createConnectEnv(tester);
      await pumpRecents(tester);
      await hover(tester, find.text('Design iMac'));
      await tester.tap(find.byTooltip('Pin to top').at(3));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(rowOrder(tester, names).first, 'Design iMac');
      expect(
        env.client.currentRecentConnections.firstWhere((r) => r.peerId == 'design-imac').pinned,
        isTrue,
      );
      expect(find.byTooltip('Unpin'), findsOneWidget);
    });

    testWidgets('pinned entries stay first even if the data arrives unsorted', (tester) async {
      await createConnectEnv(tester);
      final now = DateTime.now();
      KubeDeskClient.instance = BareClient([
        RecentConnection(
          peerId: 'a',
          name: 'Alpha',
          platform: DevicePlatform.linux,
          lastConnectedAt: now,
        ),
        RecentConnection(
          peerId: 'b',
          name: 'Bravo',
          platform: DevicePlatform.linux,
          lastConnectedAt: now.subtract(const Duration(days: 3)),
          pinned: true,
        ),
      ]);
      await pumpRecents(tester);
      expect(rowOrder(tester, ['Alpha', 'Bravo']), ['Bravo', 'Alpha']);
    });

    testWidgets('a failure shows a short toast', (tester) async {
      final env = await createConnectEnv(tester);
      env.client.pinError = const KdError(KdErrorCode.notFound, 'gone');
      await pumpRecents(tester);
      await openRecentMenu(tester, 'Office PC');
      await tester.tap(find.text('Pin to top'));
      await settleMenu(tester);
      expect(find.text('This entry is no longer in the list.'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('without the operations', () {
    testWidgets('a client that cannot store aliases or pins hides them', (tester) async {
      await createConnectEnv(tester);
      KubeDeskClient.instance = BareClient([
        RecentConnection(
          peerId: 'office-pc',
          name: 'Office PC',
          platform: DevicePlatform.windows,
          lastConnectedAt: DateTime.now(),
        ),
      ]);
      await pumpRecents(tester);
      await openRecentMenu(tester, 'Office PC');
      expect(find.text('Set alias…'), findsNothing);
      expect(find.text('Pin to top'), findsNothing);
      expect(find.text('Add to address book…'), findsNothing);
      expect(find.byTooltip('Pin to top'), findsNothing);
      expect(find.text('Remove from list'), findsOneWidget);
    });
  });

  group('looks', () {
    testWidgets('Chinese, dark and narrow: no overflow with an alias and a pin', (tester) async {
      final env = await createConnectEnv(
        tester,
        settings: const AppSettings(
          serverAddress: 'https://example.com',
          theme: ThemeSetting.dark,
          language: LanguageSetting.zh,
        ),
      );
      await tester.runAsync(() async {
        await env.client.setRecentAlias('mac-mini', '客厅里那台很长名字的电脑，用来放资料库和备份');
        await env.client.setRecentPinned('mac-mini', true);
      });
      await pumpRecents(tester, size: const Size(440, 700));
      expect(tester.takeException(), isNull);
      expect(find.byTooltip('已置顶'), findsOneWidget);
      await openRecentMenu(tester, '客厅里那台很长名字的电脑，用来放资料库和备份', more: '更多操作');
      expect(find.text('修改别名…'), findsOneWidget);
      expect(find.text('取消置顶'), findsWidgets);
      expect(find.text('加入地址簿…'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
