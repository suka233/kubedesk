import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/features/nearby/nearby_page.dart';

import '../../support/cast_fakes.dart';
import '../../support/harness.dart';

Future<FakeCast> _openNearby(
  WidgetTester tester, {
  FakeCast? cast,
  Size size = kPhone,
  double textScale = 1,
  bool settle = true,
}) async {
  final fake = cast ?? FakeCast();
  await pumpMobileApp(
    tester,
    const NearbyPage(),
    size: size,
    textScale: textScale,
    settle: settle,
    createClient: (options) => FakeCastClient(fake, options: options),
  );
  return fake;
}

void main() {
  group('entry', () {
    testWidgets('the home page opens Nearby devices from the header and from its row', (
      tester,
    ) async {
      await pumpMobileApp(tester, const HomePage());
      expect(find.byKey(const ValueKey('home-nearby')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('home-nearby-button')));
      await tester.pumpAndSettle();
      expect(find.byType(NearbyPage), findsOneWidget);
      expect(find.text('Nearby devices'), findsWidgets);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(NearbyPage), findsNothing);
      await tester.ensureVisible(find.byKey(const ValueKey('home-nearby')));
      await tester.tap(find.byKey(const ValueKey('home-nearby')));
      await tester.pumpAndSettle();
      expect(find.byType(NearbyPage), findsOneWidget);
    });

    testWidgets('the row tells when this phone receives or casts', (tester) async {
      final fake = FakeCast();
      await pumpMobileApp(
        tester,
        const HomePage(),
        createClient: (options) => FakeCastClient(fake, options: options),
      );
      expect(find.byKey(const ValueKey('home-nearby-status')), findsNothing);
      fake.publish(receiving: true);
      await tester.pumpAndSettle();
      expect(find.text('Receiving on'), findsOneWidget);
      fake.startCast(
        castTestTargets.first,
        const CastOptions(source: castTestScreen),
      );
      fake.goLive();
      await tester.pumpAndSettle();
      expect(find.text('Casting'), findsOneWidget);
      expect(find.text('Receiving on'), findsNothing);
      await fake.stopSending();
      await tester.pumpAndSettle();
    });
  });

  group('page', () {
    testWidgets(
      'has the cast card, the second screen card and the card of keyboard and mouse sharing',
      (tester) async {
        await _openNearby(tester);
        expect(find.byKey(const ValueKey('nearby-cast')), findsOneWidget);
        expect(find.byKey(const ValueKey('nearby-second-screen')), findsOneWidget);
        expect(find.byKey(const ValueKey('nearby-keyboard')), findsOneWidget);
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('nearby-keyboard')),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        // Nothing on the page is still to come: the one is set up here, the other on a computer.
        expect(find.text('Coming soon'), findsNothing);
        expect(find.text('Desktop only'), findsOneWidget);
      },
    );

    testWidgets('lists the devices in groups with what they say about receiving', (tester) async {
      await _openNearby(tester);
      expect(find.text('On this network'), findsWidgets);
      expect(find.byKey(const ValueKey('cast-target-living-room')), findsOneWidget);
      expect(find.text('Living Room PC'), findsOneWidget);
      expect(find.text('Trusted'), findsWidgets);
      expect(find.text('Receiving is off'), findsWidgets);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('cast-target-office')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      // A device that is offline has no way to start a cast.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('cast-target-office')),
          matching: find.byType(FilledButton),
        ),
        findsNothing,
      );
      expect(find.text('Offline'), findsOneWidget);
    });

    testWidgets('says how to make a device show up when there is none', (tester) async {
      await _openNearby(tester, cast: FakeCast(targetList: const []));
      expect(find.byKey(const ValueKey('cast-empty')), findsOneWidget);
      expect(find.text('No devices to cast to yet'), findsOneWidget);
      expect(find.textContaining('turn on “Receive casts”'), findsOneWidget);
    });

    testWidgets('shows that it is looking while the list has not come', (tester) async {
      // The bar that goes back and forth never comes to rest.
      await _openNearby(tester, cast: FakeCast(searching: true), settle: false);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Looking for devices…'), findsOneWidget);
    });

    testWidgets('lays sending and receiving side by side on a wide screen', (tester) async {
      await _openNearby(tester, size: kPhoneLandscape);
      final send = tester.getTopLeft(find.text('CAST TO ANOTHER DEVICE'));
      final receive = tester.getTopLeft(find.text('RECEIVE FROM ANOTHER DEVICE'));
      expect(receive.dx, greaterThan(send.dx + 200));
      expect((receive.dy - send.dy).abs(), lessThan(4));
    });

    testWidgets('holds on a small phone with large text', (tester) async {
      await _openNearby(tester, size: kSmallPhone, textScale: 1.6);
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('nearby-keyboard')),
        400,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('receiving', () {
    testWidgets('the switch turns receiving on and shows a big code and a QR code', (
      tester,
    ) async {
      final fake = await _openNearby(tester);
      expect(find.byKey(const ValueKey('cast-code-panel')), findsNothing);
      expect(find.byKey(const ValueKey('cast-receive-off-note')), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('cast-receive-switch')),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const ValueKey('cast-receive-switch')));
      await tester.pumpAndSettle();
      expect(fake.currentReceiverState.receiving, isTrue);
      expect(find.byKey(const ValueKey('cast-code-panel')), findsOneWidget);
      expect(find.textContaining('314'), findsOneWidget);
      expect(find.byType(KdQrCode), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('cast-receive-switch')));
      await tester.pumpAndSettle();
      expect(fake.currentReceiverState.receiving, isFalse);
      expect(find.byKey(const ValueKey('cast-code-panel')), findsNothing);
    });

    testWidgets('a new code replaces the old one and says it changed', (tester) async {
      final fake = FakeCast()..publish(receiving: true);
      await _openNearby(tester, cast: fake);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('cast-code-panel')),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      double noteOpacity() => tester
          .widget<AnimatedOpacity>(
            find.ancestor(
              of: find.byKey(const ValueKey('cast-code-fresh')),
              matching: find.byType(AnimatedOpacity),
            ),
          )
          .opacity;
      expect(noteOpacity(), 0);
      fake.publish(code: '271828', qr: 'kubedesk://cast?id=me&code=271828');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('271'), findsOneWidget);
      expect(find.textContaining('314'), findsNothing);
      expect(noteOpacity(), 1);
      // The note goes by itself.
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(noteOpacity(), 0);
    });

    testWidgets('the trusted switch is saved', (tester) async {
      final fake = FakeCast()..publish(receiving: true);
      await _openNearby(tester, cast: fake);
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('cast-trusted-switch')),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const ValueKey('cast-trusted-switch')));
      await tester.pumpAndSettle();
      expect(fake.currentReceiverState.trustedDirect, isTrue);
    });

    testWidgets('the cast being received is listed, with the way to stop it', (tester) async {
      final fake = FakeCast()..publish(receiving: true);
      await _openNearby(tester, cast: fake);
      final session = MockRemoteSession(
        options: const MockOptions.test(),
        sessionId: 'in-1',
        peerId: 'studio-laptop',
        peerName: 'Studio Laptop',
      );
      addTearDown(session.close);
      fake.publish(
        current: IncomingCast(
          sessionId: 'in-1',
          fromId: 'studio-laptop',
          fromName: 'Studio Laptop',
          sourceName: 'Main Display',
          controlAllowed: true,
          session: session,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Receiving Studio Laptop'), findsOneWidget);
      expect(find.textContaining('Can operate'), findsOneWidget);
      expect(find.byKey(const ValueKey('cast-receiving-show')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('cast-receiving-stop')));
      await tester.pumpAndSettle();
      expect(session.currentState.isClosed, isTrue);
    });
  });
}
