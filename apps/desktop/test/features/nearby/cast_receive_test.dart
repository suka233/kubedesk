import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/nearby/nearby_page.dart';

import '_cast_fakes.dart';
import '_nearby_env.dart';

IncomingCast _incoming({bool control = false}) {
  final session = MockRemoteSession(
    options: const MockOptions.test(),
    sessionId: 'in-1',
    peerId: 'studio-laptop',
    peerName: 'Studio Laptop',
    viewOnly: !control,
  );
  addTearDown(session.close);
  return IncomingCast(
    sessionId: 'in-1',
    fromId: 'studio-laptop',
    fromName: 'Studio Laptop',
    sourceName: 'Main Display',
    controlAllowed: control,
    session: session,
  );
}

Future<FakeCast> _page(WidgetTester tester, {Size size = const Size(1180, 860)}) async {
  final env = await NearbyEnv.create(tester);
  await pumpNearby(tester, NearbyPage(onBack: () {}), size: size);
  return env.cast!;
}

class _RemoteSessionCast extends FakeCast {
  @override
  Future<void> setReceiving(bool on) async {
    if (on) throw const KdError(KdErrorCode.remoteSession);
    await super.setReceiving(on);
  }
}

void main() {
  testWidgets('receiving is off at first, and says what that means', (tester) async {
    final fake = await _page(tester);
    expect(fake.currentReceiverState.receiving, isFalse);
    expect(find.byKey(const ValueKey('cast-code-card')), findsNothing);
    expect(find.byKey(const ValueKey('cast-trusted-switch')), findsNothing);
    expect(find.byKey(const ValueKey('cast-receive-off-note')), findsOneWidget);
    expect(find.textContaining("doesn't appear in other devices"), findsOneWidget);
  });

  testWidgets('the switch turns receiving on and shows the code and its QR code', (tester) async {
    final fake = await _page(tester);
    await tester.tap(find.byKey(const ValueKey('cast-receive-switch')));
    await flush(tester);
    await tester.pump(const Duration(milliseconds: 300));

    expect(fake.currentReceiverState.receiving, isTrue);
    expect(find.byKey(const ValueKey('cast-code-card')), findsOneWidget);
    expect(find.byType(KdPairingCode), findsOneWidget);
    expect(find.textContaining('314'), findsOneWidget);
    final qr = tester.widget<KdQrCode>(find.byType(KdQrCode));
    expect(qr.data, 'kubedesk://cast?id=me&code=314159');
    expect(find.byKey(const ValueKey('cast-receive-off-note')), findsNothing);
  });

  testWidgets('a remote desktop session shows why receiving stays off', (tester) async {
    final cast = _RemoteSessionCast();
    await NearbyEnv.create(tester, cast: cast);
    await pumpNearby(tester, NearbyPage(onBack: () {}));
    await tester.tap(find.byKey(const ValueKey('cast-receive-switch')));
    await flush(tester);
    expect(find.text('This is a Remote Desktop session'), findsOneWidget);
    expect(cast.currentReceiverState.receiving, isFalse);
    expect(find.byKey(const ValueKey('cast-code-card')), findsNothing);
  });

  testWidgets('a new code replaces the old one at once and says it is new for a moment', (
    tester,
  ) async {
    final fake = await _page(tester);
    fake.publish(receiving: true, code: '111222', qr: 'kubedesk://cast?id=me&code=111222');
    await flush(tester);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('111'), findsOneWidget);
    // The first code is not "new".
    expect(
      tester
          .widget<AnimatedOpacity>(
            find.ancestor(
              of: find.byKey(const ValueKey('cast-code-fresh')),
              matching: find.byType(AnimatedOpacity),
            ),
          )
          .opacity,
      0,
    );

    fake.publish(code: '333444', qr: 'kubedesk://cast?id=me&code=333444');
    await flush(tester);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('333'), findsOneWidget);
    expect(find.textContaining('111'), findsNothing);
    expect(tester.widget<KdQrCode>(find.byType(KdQrCode)).data, endsWith('code=333444'));
    expect(
      tester
          .widget<AnimatedOpacity>(
            find.ancestor(
              of: find.byKey(const ValueKey('cast-code-fresh')),
              matching: find.byType(AnimatedOpacity),
            ),
          )
          .opacity,
      1,
    );

    await tester.pump(const Duration(seconds: 3));
    expect(
      tester
          .widget<AnimatedOpacity>(
            find.ancestor(
              of: find.byKey(const ValueKey('cast-code-fresh')),
              matching: find.byType(AnimatedOpacity),
            ),
          )
          .opacity,
      0,
    );
  });

  testWidgets('the code and QR code stack on a narrow window', (tester) async {
    final fake = await _page(tester, size: const Size(520, 1000));
    fake.publish(receiving: true);
    await flush(tester);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(KdQrCode), findsOneWidget);
    expect(tester.takeException(), isNull);
    final code = tester.getTopLeft(find.byType(KdPairingCode));
    final qr = tester.getTopLeft(find.byType(KdQrCode));
    expect(qr.dy, greaterThan(code.dy));
  });

  testWidgets('the switch for trusted devices is set on the client', (tester) async {
    final fake = await _page(tester);
    fake.publish(receiving: true);
    await flush(tester);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const ValueKey('cast-trusted-switch')));
    await flush(tester);
    expect(fake.currentReceiverState.trustedDirect, isTrue);
    expect(find.textContaining('without a code or a confirmation'), findsOneWidget);
  });

  testWidgets('the cast that shows now is listed first, and can be stopped', (tester) async {
    final fake = await _page(tester);
    final incoming = _incoming(control: true);
    fake.publish(receiving: true, current: incoming);
    await flush(tester);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const ValueKey('cast-receiving-now')), findsOneWidget);
    // Once in the cast card's header, once in the card of the cast.
    expect(find.text('Receiving Studio Laptop'), findsNWidgets(2));
    expect(find.textContaining('You can operate it'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('cast-receiving-stop')));
    await flush(tester);
    expect(incoming.session.currentState.isClosed, isTrue);
  });

  testWidgets('switching receiving off with the mock client ends what was offered', (
    tester,
  ) async {
    final env = await NearbyEnv.create(tester, fake: false);
    await pumpNearby(tester, NearbyPage(onBack: () {}));
    await tester.tap(find.byKey(const ValueKey('cast-receive-switch')));
    await flush(tester);
    await tester.pump(const Duration(milliseconds: 300));
    expect(env.client.mockCast.currentReceiverState.receiving, isTrue);
    await tester.tap(find.byKey(const ValueKey('cast-receive-switch')));
    await flush(tester);
    await tester.pump(const Duration(milliseconds: 300));
    expect(env.client.mockCast.currentReceiverState.receiving, isFalse);
    expect(find.byKey(const ValueKey('cast-code-card')), findsNothing);
  });
}
