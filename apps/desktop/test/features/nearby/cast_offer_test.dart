import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/host/cast_offer_page.dart';
import 'package:kubedesk_desktop/features/host/host_coordinator.dart';

import '_nearby_env.dart';

class _Clock {
  DateTime value = DateTime.now();
  DateTime call() => value;
}

/// Pumps the page that asks about [offer], with the clock at 28 seconds before it runs out.
Future<_Clock> _pump(
  WidgetTester tester,
  CastOffer offer, {
  VoidCallback? onClose,
  Size size = const Size(440, 740),
}) async {
  final clock = _Clock()..value = offer.expiresAt.subtract(const Duration(seconds: 28));
  await pumpNearby(
    tester,
    CastOfferPage(request: offer, offer: offer, onClose: onClose ?? () {}, now: clock.call),
    size: size,
  );
  return clock;
}

void main() {
  group('the question', () {
    testWidgets('says who casts what, with the sound and whether it can be operated', (
      tester,
    ) async {
      final env = await NearbyEnv.create(tester, fake: false);
      final cast = env.client.mockCast;
      await cast.setReceiving(true);
      final offer = cast.simulateOffer();
      await _pump(tester, offer);

      expect(find.text('Studio Laptop wants to cast to this device'), findsOneWidget);
      expect(find.text('Main Display'), findsOneWidget);
      expect(find.text('Plays on this device'), findsOneWidget);
      expect(find.text('View only'), findsOneWidget);
      // The sender shows the same security code, to be compared by eye.
      expect(find.byKey(const ValueKey('cast-offer-sas')), findsOneWidget);
      expect(find.text('Security code'), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('safety-code'))).data,
        '${offer.sas.substring(0, 3)}  ${offer.sas.substring(3)}',
      );
      expect(
        find.text("Check that Studio Laptop's screen shows the same code. If it differs, decline."),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('cast-offer-first-contact')), findsOneWidget);
      expect(find.byKey(const ValueKey('cast-offer-replaces')), findsNothing);
      await cast.setReceiving(false);
    });

    testWidgets('says when the sender lets the picture be operated, and when there is no sound', (
      tester,
    ) async {
      final env = await NearbyEnv.create(tester, fake: false);
      final cast = env.client.mockCast;
      await cast.setReceiving(true);
      await _pump(tester, cast.simulateOffer(allowControl: true, withAudio: false));

      expect(find.textContaining('lets you operate the picture'), findsOneWidget);
      expect(find.text('No sound'), findsOneWidget);
      await cast.setReceiving(false);
    });

    testWidgets('says that allowing ends the cast that shows now', (tester) async {
      final env = await NearbyEnv.create(tester, fake: false);
      final cast = env.client.mockCast;
      await cast.setReceiving(true);
      await tester.runAsync(() => cast.simulateOffer().accept());
      await _pump(tester, cast.simulateOffer());

      expect(find.byKey(const ValueKey('cast-offer-replaces')), findsOneWidget);
      expect(find.text('Allowing ends the cast you are receiving now.'), findsOneWidget);
      await cast.setReceiving(false);
    });

    testWidgets('Allow lets the cast in and closes the window', (tester) async {
      final env = await NearbyEnv.create(tester, fake: false);
      final cast = env.client.mockCast;
      await cast.setReceiving(true);
      var closed = 0;
      await _pump(tester, cast.simulateOffer(), onClose: () => closed++);

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('cast-offer-allow')));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(closed, 1);
      expect(cast.currentReceiverState.current?.fromName, 'Studio Laptop');
      await cast.setReceiving(false);
    });

    testWidgets('Decline refuses and closes the window', (tester) async {
      final env = await NearbyEnv.create(tester, fake: false);
      final cast = env.client.mockCast;
      await cast.setReceiving(true);
      var closed = 0;
      await _pump(tester, cast.simulateOffer(), onClose: () => closed++);

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('cast-offer-reject')));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(closed, 1);
      expect(cast.currentReceiverState.current, isNull);
      await cast.setReceiving(false);
    });

    testWidgets('an answer that does not come in time is a refusal', (tester) async {
      final env = await NearbyEnv.create(tester, fake: false);
      final cast = env.client.mockCast;
      await cast.setReceiving(true);
      var closed = 0;
      final clock = await _pump(tester, cast.simulateOffer(), onClose: () => closed++);
      expect(find.text('Auto-rejects in 28 s'), findsOneWidget);

      clock.value = clock.value.add(const Duration(seconds: 40));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 1100));
      });
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(closed, 1);
      expect(cast.currentReceiverState.current, isNull);
      await cast.setReceiving(false);
    });
  });

  group('the windows', () {
    testWidgets('a cast offer opens its own window, and what is allowed opens the picture', (
      tester,
    ) async {
      final env = await NearbyEnv.create(tester, fake: false);
      final cast = env.client.mockCast;
      final coordinator = HostCoordinator(
        client: env.client,
        workspace: env.workspace,
        casts: cast,
        sessionPanel: false,
      )..start();
      addTearDown(coordinator.dispose);
      await cast.setReceiving(true);

      final offer = cast.simulateOffer(allowControl: true);
      await tester.pump();
      await tester.pump();
      final aux = env.workspace.auxWindows.values.single;
      expect(aux.title, 'Incoming cast');

      await tester.runAsync(() async {
        await offer.accept();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      await tester.pump();

      // The picture is a tab that is a cast, in a window of its own that is full screen and
      // has no tab strip.
      final tab = env.workspace.windows.expand((w) => w.tabs).singleWhere((t) => t.cast != null);
      expect(tab.cast!.fromName, 'Studio Laptop');
      expect(tab.title, 'Main Display');
      final window = env.workspace.windowOfTab(tab.id)!;
      expect(window.isMain, isFalse);
      expect(window.immersive, isTrue);
      expect(env.host.calls, contains('fullscreen:${window.viewId}:true'));

      await tester.runAsync(() async {
        await cast.setReceiving(false);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await flush(tester);
      expect(env.workspace.windows.expand((w) => w.tabs).where((t) => t.cast != null), isEmpty);
    });

    testWidgets('a cast that was closed and is asked for again comes back as a cast', (
      tester,
    ) async {
      final env = await NearbyEnv.create(tester, fake: false);
      final cast = env.client.mockCast;
      await cast.setReceiving(true);
      await tester.runAsync(() => cast.simulateOffer().accept());
      final incoming = cast.currentReceiverState.current!;
      final tab = env.workspace.openCast(incoming);
      expect(tab.cast, same(incoming));
      // Closed and asked for again, it comes back as a cast.
      await env.workspace.closeTab(tab.id);
      env.workspace.showSessionTab(incoming.session);
      expect(
        env.workspace.windows.expand((w) => w.tabs).where((t) => t.cast == incoming),
        hasLength(1),
      );
      await cast.setReceiving(false);
    });
  });
}
