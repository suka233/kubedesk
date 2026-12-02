import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/home/recent_list.dart';

import '_harness.dart';
import '_lan_harness.dart';

const _wake = 'Wake up (Wake-on-LAN)';

/// Tall enough for every recent entry below the account and LAN cards.
const _size = Size(1100, 1400);

/// Opens the "more actions" menu of the recent entry called [name]. [index] is
/// the position of its row in the list (the menu buttons exist for every row).
Future<void> _openMenu(
  WidgetTester tester,
  String name,
  int index, {
  String more = 'More actions',
}) async {
  await hover(tester, find.text(name));
  await tester.tap(find.byTooltip(more).at(index));
  await settleMenu(tester);
}

Future<void> _wakeFrom(WidgetTester tester, String name, int index) async {
  await _openMenu(tester, name, index);
  await tester.tap(find.text(_wake));
  await tester.pump();
  await tester.pump();
}

void main() {
  testWidgets('a wake-up is sent and confirmed in a toast', (tester) async {
    final (_, client) = await createLanEnv(tester);
    await pumpApp(tester, const HomePage(), size: _size);

    await _wakeFrom(tester, 'Office PC', 0);
    expect(client.mockWakeRequests, ['office-pc']);
    expect(
      find.text('Wake-up signal sent to Office PC. It may take a minute to come online.'),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('a device never connected before explains what to do first', (tester) async {
    final (_, client) = await createLanEnv(tester);
    await pumpApp(tester, const HomePage(), size: _size);

    await _wakeFrom(tester, 'Front desk PC', 4);
    expect(client.mockWakeRequests, isEmpty);
    expect(find.text("Can't wake Front desk PC"), findsOneWidget);
    expect(
      find.text(
        "Its network address isn't known yet. Connect to it successfully once, then wake-up will work.",
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text("Can't wake Front desk PC"), findsNothing);
  });

  testWidgets('another failure is a short toast, not a dialog', (tester) async {
    final (_, client) = await createLanEnv(tester);
    client.wakeError = const KdError(KdErrorCode.network);
    await pumpApp(tester, const HomePage(), size: _size);

    await _wakeFrom(tester, 'Build box', 2);
    expect(
      find.text("Couldn't send the wake-up signal to Build box. Check the network and try again."),
      findsOneWidget,
    );
    expect(find.text("Can't wake Build box"), findsNothing);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('while the signal is going out the entry is disabled', (tester) async {
    final (_, client) = await createLanEnv(tester);
    client.wakeGate = Completer<void>();
    await pumpApp(tester, const HomePage(), size: _size);

    await _wakeFrom(tester, 'Office PC', 0);
    await _openMenu(tester, 'Office PC', 0);
    final busy = find.widgetWithText(MenuItemButton, 'Sending wake-up signal…');
    expect(busy, findsOneWidget);
    expect(tester.widget<MenuItemButton>(busy).onPressed, isNull);
    expect(find.text(_wake), findsNothing);

    client.wakeGate!.complete();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(client.mockWakeRequests, ['office-pc']);
  });

  testWidgets('an offline entry lists the wake-up first, an online one after the connect items', (
    tester,
  ) async {
    await createLanEnv(tester);
    await pumpApp(tester, const HomePage(), size: _size);

    await _openMenu(tester, 'Build box', 2);
    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(top(_wake), lessThan(top('Connect (view only)')));
    await tester.tapAt(const Offset(5, 5));
    await settleMenu(tester);

    await _openMenu(tester, 'Office PC', 0);
    expect(top(_wake), greaterThan(top('Use this ID')));
    expect(top(_wake), lessThan(top('Remove from list')));
  });

  testWidgets('the entry is not offered by a client that cannot wake devices', (tester) async {
    await createEnv(tester);
    KubeDeskClient.instance = BareClient([
      RecentConnection(
        peerId: 'office-pc',
        name: 'Office PC',
        platform: DevicePlatform.windows,
        lastConnectedAt: DateTime.now(),
        online: false,
      ),
    ]);
    await pumpApp(
      tester,
      RecentCard(onFill: (_) {}, onConnect: (_, {viewOnly = false}) {}),
      size: const Size(900, 500),
    );

    await _openMenu(tester, 'Office PC', 0);
    expect(find.text('Connect (view only)'), findsOneWidget);
    expect(find.text(_wake), findsNothing);
  });

  testWidgets('the wake-up texts read in Chinese', (tester) async {
    final (env, _) = await createLanEnv(tester);
    await setLanguage(tester, env, LanguageSetting.zh);
    await pumpApp(tester, const HomePage(), size: _size);

    await _openMenu(tester, 'Front desk PC', 4, more: '更多操作');
    await tester.tap(find.text('唤醒（局域网唤醒）'));
    await tester.pump();
    await tester.pump();
    expect(find.text('无法唤醒 Front desk PC'), findsOneWidget);
    expect(find.text('还不知道它的网络地址。请先成功连接它一次，之后就可以唤醒了。'), findsOneWidget);
  });
}
