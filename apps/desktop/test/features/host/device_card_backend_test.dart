import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/home/device_card.dart';

import '../home/_harness.dart' show pumpApp;
import '_host_harness.dart';

const _note =
    'Hosted by the background service '
    '(sign-in screen, administrator windows and unattended access all work)';

Future<void> _pump(WidgetTester tester, {Size size = const Size(460, 900)}) async {
  await pumpApp(tester, const SingleChildScrollView(child: DeviceCard()), size: size);
  await tester.pump();
}

void main() {
  testWidgets('says nothing about a service while the app itself hosts', (tester) async {
    await HostEnv.create(tester);
    await _pump(tester);
    expect(find.text(_note), findsNothing);
  });

  testWidgets('tells, quietly, that the background service hosts this computer', (tester) async {
    final env = await HostEnv.create(tester);
    env.client.setHostBackend(HostBackend.service);
    await _pump(tester);

    expect(find.byKey(const ValueKey('device-card-service-note')), findsOneWidget);
    expect(find.text(_note), findsOneWidget);
  });

  testWidgets('follows the service starting and stopping without a restart', (tester) async {
    final env = await HostEnv.create(tester);
    await _pump(tester);
    expect(find.text(_note), findsNothing);

    env.client.setHostBackend(HostBackend.service);
    await tester.pump();
    await tester.pump();
    expect(find.text(_note), findsOneWidget);

    env.client.setHostBackend(HostBackend.app);
    await tester.pump();
    await tester.pump();
    expect(find.text(_note), findsNothing);
  });

  testWidgets('reads in Chinese and dark without overflowing the narrow card', (tester) async {
    final env = await HostEnv.create(tester);
    await env.useChineseAndDark(tester);
    env.client.setHostBackend(HostBackend.service);
    await _pump(tester, size: const Size(360, 900));

    expect(tester.takeException(), isNull);
    expect(find.text('由后台服务托管（登录界面、管理员窗口、无人值守都可用）'), findsOneWidget);
  });
}
