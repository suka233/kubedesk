import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/home/device_card.dart';
import 'package:kubedesk_desktop/features/host/share_dialog.dart';

import '../home/_harness.dart' show pumpApp;
import '_host_harness.dart';

void main() {
  testWidgets('the device card offers a guest link and opens the dialog', (tester) async {
    await HostEnv.create(tester);
    await pumpApp(
      tester,
      const SingleChildScrollView(child: DeviceCard()),
      size: const Size(460, 900),
    );
    await tester.pump();

    expect(find.text('Invite a guest'), findsOneWidget);
    expect(find.text('Create a one-time link with limited access'), findsOneWidget);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Create link'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(GuestShareDialog), findsOneWidget);
  });

  testWidgets('the row reads in Chinese without overflowing the narrow card', (tester) async {
    final env = await HostEnv.create(tester);
    await env.useChineseAndDark(tester);
    await pumpApp(
      tester,
      const SingleChildScrollView(child: DeviceCard()),
      size: const Size(380, 900),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('邀请访客'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, '生成链接'), findsOneWidget);
  });
}
