import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/nearby/nearby_page.dart';

import '_cast_fakes.dart';
import '_nearby_env.dart';

Finder _row(String id) => find.byKey(ValueKey('target-$id'));

void main() {
  group('the way in', () {
    testWidgets('the home header browses for devices only while Nearby is open', (
      tester,
    ) async {
      final env = await NearbyEnv.create(tester);
      await pumpNearby(tester, const HomePage());

      expect(find.byKey(const ValueKey('nearby-entry')), findsOneWidget);
      expect(env.cast!.targetSubscriptions, 0);
      await tester.tap(find.byKey(const ValueKey('nearby-entry')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(HomeNavigation.route.value, HomeRoute.nearby);
      expect(find.byType(NearbyPage), findsOneWidget);
      expect(env.cast!.targetSubscriptions, 1);

      await tester.tap(find.byKey(const ValueKey('nearby-back')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(HomeNavigation.route.value, HomeRoute.home);
      expect(env.cast!.targetSubscriptions, 0);
    });

    testWidgets('a dot on the entry tells that this computer casts', (tester) async {
      final env = await NearbyEnv.create(tester);
      await pumpNearby(tester, const HomePage());
      expect(find.byKey(const ValueKey('nearby-entry-dot')), findsNothing);

      env.cast!.startCast(castTestTargets.first, const CastOptions(source: castTestScreen));
      env.cast!.goLive();
      await flush(tester);
      expect(find.byKey(const ValueKey('nearby-entry-dot')), findsOneWidget);

      await env.cast!.stopSending();
      await flush(tester);
      expect(find.byKey(const ValueKey('nearby-entry-dot')), findsNothing);
    });

    testWidgets('the card of devices on the network leads to it', (tester) async {
      await NearbyEnv.create(tester);
      await pumpNearby(tester, const HomePage());
      final link = find.byKey(const ValueKey('lan-nearby-link'));
      await tester.ensureVisible(link);
      await tester.pump();
      await tester.tap(link);
      await tester.pump();
      expect(HomeNavigation.route.value, HomeRoute.nearby);
    });

    testWidgets('Escape goes back', (tester) async {
      await NearbyEnv.create(tester);
      var back = 0;
      await pumpNearby(tester, NearbyPage(onBack: () => back++));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      expect(back, 1);
    });
  });

  group('the page', () {
    testWidgets('has a card for casting, one for second screens and one for the keyboard', (
      tester,
    ) async {
      await NearbyEnv.create(tester);
      await pumpNearby(tester, NearbyPage(onBack: () {}));

      expect(find.byKey(const ValueKey('nearby-cast')), findsOneWidget);
      expect(find.byKey(const ValueKey('nearby-second-screen')), findsOneWidget);
      expect(find.byKey(const ValueKey('nearby-keyboard')), findsOneWidget);
      // Every card has its body now: nothing is left to come.
      expect(find.text('Coming soon'), findsNothing);
      expect(find.text('Second screen'), findsOneWidget);
      expect(find.text('Keyboard and mouse across screens'), findsOneWidget);
    });

    for (final size in const [Size(1180, 860), Size(640, 900), Size(420, 900)]) {
      testWidgets('fits a window of ${size.width.round()} wide', (tester) async {
        await NearbyEnv.create(tester);
        await pumpNearby(tester, NearbyPage(onBack: () {}), size: size);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('lists the devices by where they are and tells what each one does', (
      tester,
    ) async {
      await NearbyEnv.create(tester);
      await pumpNearby(tester, NearbyPage(onBack: () {}));

      Finder inCast(Finder finder) =>
          find.descendant(of: find.byKey(const ValueKey('nearby-cast')), matching: finder);
      expect(inCast(find.text('ON THIS NETWORK')), findsOneWidget);
      expect(inCast(find.text('YOUR DEVICES')), findsOneWidget);
      expect(_row('living-room'), findsOneWidget);
      expect(inCast(find.text('Living Room PC')), findsOneWidget);
      // Ready, trusted, not receiving and offline each have their word.
      expect(inCast(find.text('Ready to receive')), findsNWidgets(2));
      expect(inCast(find.text('Trusted')), findsNWidgets(2));
      expect(inCast(find.text('Receiving is off')), findsOneWidget);
      expect(inCast(find.text('Offline')), findsOneWidget);
    });

    testWidgets('a device that is offline cannot be cast to', (tester) async {
      await NearbyEnv.create(tester);
      await pumpNearby(tester, NearbyPage(onBack: () {}));
      final cast = find.descendant(of: _row('office'), matching: find.byType(OutlinedButton));
      expect(tester.widget<OutlinedButton>(cast).onPressed, isNull);
    });

    testWidgets('tells how to make a device appear when there is none', (tester) async {
      await NearbyEnv.create(tester, cast: FakeCast(targetList: const []));
      await pumpNearby(tester, NearbyPage(onBack: () {}));
      expect(find.byKey(const ValueKey('cast-empty')), findsOneWidget);
      expect(find.text('No devices to cast to yet'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('cast-empty')),
          matching: find.textContaining('turn on “Receive casts”'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('says it is looking before the first list comes', (tester) async {
      await NearbyEnv.create(tester, cast: FakeCast(searching: true));
      await pumpNearby(tester, NearbyPage(onBack: () {}));
      // The cast card and the second screen card both look.
      expect(find.text('Looking for devices…'), findsNWidgets(2));
      expect(find.byKey(const ValueKey('cast-empty')), findsNothing);
    });

    testWidgets('lists the casts that run, with their state, and stops one', (tester) async {
      final env = await NearbyEnv.create(tester);
      await pumpNearby(tester, NearbyPage(onBack: () {}));
      final fake = env.cast!;

      fake.startCast(castTestTargets[1], const CastOptions(source: castTestScreen));
      await flush(tester);
      expect(find.text('Connecting to Kitchen Tablet…'), findsOneWidget);
      fake.active.last.moveTo(CastSendingPhase.waitingApproval);
      await flush(tester);
      expect(find.text('Waiting for Kitchen Tablet to accept…'), findsOneWidget);
      fake.goLive();
      await flush(tester);
      expect(find.text('Casting to Kitchen Tablet'), findsWidgets);
      expect(find.textContaining('Their screen: 1920 × 1080, 60 Hz'), findsOneWidget);

      await tester.tap(find.byKey(ValueKey('cast-stop-${fake.active.single.id}')));
      await flush(tester);
      expect(fake.active, isEmpty);
      expect(find.byKey(const ValueKey('cast-ended-note')), findsNothing);
    });

    testWidgets('a cast that waits to be allowed shows its security code in the list', (
      tester,
    ) async {
      final env = await NearbyEnv.create(tester);
      await pumpNearby(tester, NearbyPage(onBack: () {}));
      final fake = env.cast!;
      fake.startCast(castTestTargets[1], const CastOptions(source: castTestScreen));
      final cast = fake.active.last;
      cast.moveTo(CastSendingPhase.waitingApproval);
      await flush(tester);
      // Allowed without a person (a cast code, a trusted device): nothing to compare.
      expect(find.byKey(ValueKey('cast-sas-${cast.id}')), findsNothing);

      cast.moveTo(CastSendingPhase.waitingApproval, sas: '314159');
      await flush(tester);
      final row = find.byKey(ValueKey('cast-sas-${cast.id}'));
      expect(row, findsOneWidget);
      expect(find.descendant(of: row, matching: find.text('314  159')), findsOneWidget);

      fake.goLive();
      await flush(tester);
      expect(find.byKey(ValueKey('cast-sas-${cast.id}')), findsNothing);
    });

    testWidgets('stops all the casts at once when there are several', (tester) async {
      final env = await NearbyEnv.create(tester);
      await pumpNearby(tester, NearbyPage(onBack: () {}));
      final fake = env.cast!;
      for (var i = 0; i < 2; i++) {
        fake.startCast(castTestTargets[i], const CastOptions(source: castTestScreen));
        fake.goLive();
      }
      await flush(tester);
      await tester.tap(find.byKey(const ValueKey('cast-stop-all')));
      await flush(tester);
      expect(fake.stopAllCalls, 1);
      expect(fake.active, isEmpty);
    });

    testWidgets('says that the other device took another cast when it replaces this one', (
      tester,
    ) async {
      final env = await NearbyEnv.create(tester);
      await pumpNearby(tester, NearbyPage(onBack: () {}));
      final fake = env.cast!;
      fake.startCast(castTestTargets[0], const CastOptions(source: castTestScreen));
      final live = fake.goLive();
      await flush(tester);

      live.moveTo(CastSendingPhase.ended, reason: 'replaced');
      await flush(tester);
      expect(find.byKey(const ValueKey('cast-ended-note')), findsOneWidget);
      expect(
        find.text(
          'The other device started receiving a cast from another device, so this cast has ended.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('says each way a cast can end in its own words', (tester) async {
      final env = await NearbyEnv.create(tester);
      await pumpNearby(tester, NearbyPage(onBack: () {}));
      final fake = env.cast!;
      const ways = <String, String>{
        KdErrorCode.network: 'The network connection was lost.',
        'remote': 'The other device stopped the cast.',
        'normal': 'The other device stopped the cast.',
        KdErrorCode.castPolicyDenied: 'Casting is turned off by policy',
        KdErrorCode.nearAppClosed: "KubeDesk isn't open on the other computer",
        'something_new': 'The connection to the other device ended.',
      };
      for (final entry in ways.entries) {
        fake.startCast(castTestTargets[0], const CastOptions(source: castTestScreen));
        final live = fake.goLive();
        await flush(tester);
        live.moveTo(CastSendingPhase.ended, reason: entry.key);
        await flush(tester);
        expect(find.text(entry.value), findsOneWidget, reason: entry.key);
        await tester.tap(find.text('Dismiss'));
        await flush(tester);
      }
    });

    testWidgets('tells how a cast ended that the other side ended, until it is dismissed', (
      tester,
    ) async {
      final env = await NearbyEnv.create(tester);
      await pumpNearby(tester, NearbyPage(onBack: () {}));
      final fake = env.cast!;
      fake.startCast(castTestTargets[0], const CastOptions(source: castTestScreen));
      final live = fake.goLive();
      await flush(tester);

      live.moveTo(CastSendingPhase.ended, reason: KdErrorCode.disconnectedByHost);
      await flush(tester);
      expect(find.byKey(const ValueKey('cast-ended-note')), findsOneWidget);
      expect(find.text('The other device stopped the cast.'), findsOneWidget);

      await tester.tap(find.text('Dismiss'));
      await flush(tester);
      expect(find.byKey(const ValueKey('cast-ended-note')), findsNothing);
    });
  });
}
