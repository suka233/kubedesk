import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';

import '_connect_harness.dart';
import '_harness.dart' show pumpApp, settle, submitField, typeId;

void main() {
  group('the connect box on the home page', () {
    testWidgets('at the smallest window size the open list does not overflow', (tester) async {
      final env = await createConnectEnv(tester);
      await tester.runAsync(() async {
        await env.client.setRecentAlias('office-pc', 'Lab');
        await env.client.setRecentAlias('front-desk', 'Lab');
      });
      await pumpApp(tester, const HomePage(), size: const Size(940, 580));
      await typeId(tester, 'lab');
      await letLookupFinish(tester);
      expect(find.byKey(const ValueKey('connect-suggestions-list')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Enter connects to the one device whose name is the text typed', (tester) async {
      final env = await createConnectEnv(tester);
      await pumpApp(tester, const HomePage());
      await typeId(tester, 'Design iMac');
      await submitField(tester);
      await settle(tester);
      expect(env.client.requests.single.peerId, 'design-imac');
      expect(env.workspace.mainWindow.tabs, hasLength(2));
    });

    testWidgets('Enter on the start of a name does not connect to that device', (tester) async {
      final env = await createConnectEnv(tester);
      await pumpApp(tester, const HomePage());
      await typeId(tester, 'Design i');
      await submitField(tester);
      await settle(tester);
      expect(env.client.requests, isEmpty);
    });
  });
}
