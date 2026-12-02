import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/main.dart';

import 'features/connect/settle.dart';
import 'support/harness.dart';

class _GuestClient extends MockKubeDeskClient {
  _GuestClient(MockOptions options) : super(options: options);
  final links = <String>[];

  @override
  Future<RemoteSession> connectGuest(
    String url, {
    String? password,
    bool acceptNewPeerKey = false,
  }) {
    links.add(url);
    return connect(ConnectRequest(peerId: Uri.parse(url).queryParameters['id']!));
  }
}

void main() {
  const link = 'kubedesk://guest?server=https%3A%2F%2Fexample.com&id=office-pc&code=Case%2BToken';
  for (final coldStart in [true, false]) {
    testWidgets('Android guest link enters the existing session flow on '
        '${coldStart ? 'cold' : 'warm'} start', (tester) async {
      if (coldStart) {
        tester.platformDispatcher.defaultRouteNameTestValue = link;
        addTearDown(tester.platformDispatcher.clearDefaultRouteNameTestValue);
      }
      final links = AndroidGuestLinks();
      addTearDown(links.dispose);
      final client =
          await pumpMobileApp(
                tester,
                const SizedBox.shrink(),
                navigatorKey: links.navigatorKey,
                createClient: _GuestClient.new,
              )
              as _GuestClient;
      addTearDown(client.dispose);
      if (coldStart) {
        links.showPending();
      } else {
        await tester.binding.handlePushRoute('https://example.com/g/CaseToken');
        expect(client.links, isEmpty);
        expect(await tester.binding.handlePushRoute(link), isTrue);
      }
      await settle(tester);
      expect(client.links, [link]);
      expect(find.byType(SessionPage), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
