import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';

import '../../support/harness.dart';

/// A client whose recent list holds devices that never reported a name.
class _NamelessRecents extends MockKubeDeskClient {
  _NamelessRecents(MockOptions options) : super(options: options);

  @override
  List<RecentConnection> get currentRecentConnections => [
    RecentConnection(
      peerId: '482907133',
      name: '',
      platform: DevicePlatform.windows,
      lastConnectedAt: DateTime(2026, 11, 16, 9),
    ),
    RecentConnection(
      peerId: '731520649',
      name: '731 520 649',
      platform: DevicePlatform.unknown,
      lastConnectedAt: DateTime(2026, 11, 15, 9),
    ),
  ];
}

void main() {
  testWidgets('a recent device without a name of its own is described, not shown as its ID twice', (
    tester,
  ) async {
    await pumpMobileApp(tester, const HomePage(), createClient: _NamelessRecents.new);
    final first = find.byKey(const ValueKey('recent-482907133'));
    final second = find.byKey(const ValueKey('recent-731520649'));
    await tester.ensureVisible(first);

    expect(find.descendant(of: first, matching: find.text('Windows device')), findsOneWidget);
    expect(find.descendant(of: second, matching: find.text('Unnamed device')), findsOneWidget);
    expect(find.descendant(of: second, matching: find.text('731 520 649')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reads in Chinese', (tester) async {
    await pumpMobileApp(
      tester,
      const HomePage(),
      settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      createClient: _NamelessRecents.new,
    );
    final first = find.byKey(const ValueKey('recent-482907133'));
    await tester.ensureVisible(first);
    expect(find.descendant(of: first, matching: find.text('Windows 设备')), findsOneWidget);
  });
}
