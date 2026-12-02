import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/session/session_page.dart';

import '_harness.dart';

void main() {
  testWidgets('the page works with the mock client session', (tester) async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    await client.start(dataDir: '.');
    final session = await tester.runAsync(
      () => client.connect(const ConnectRequest(peerId: 'demo')),
    );
    expect(session, isA<MockRemoteSession>());
    addTearDown(() => session!.close());

    await pumpSession(
      tester,
      SessionPage(session: session!),
      controls: FakeWindowControls(),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    // Move over the picture: the mock moves its remote cursor.
    final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: const Offset(500, 300));
    addTearDown(g.removePointer);
    await g.moveTo(const Offset(520, 310));
    await tester.pump();
    await tester.pump();
    final p = session.currentCursor.position;
    // 1920 wide picture shown 1000 wide: 520 / 1000 * 1920.
    expect(p.dx, closeTo(520 / (1000 / 1920), 2));
    expect(p.dy, closeTo((310 - 18.75) / (1000 / 1920), 2));
  });
}
