import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/features/nearby/cast_broadcast_picker.dart';
import 'package:kubedesk_mobile/features/nearby/nearby_page.dart';

import '../../support/cast_fakes.dart';
import '../../support/harness.dart';

/// An iPhone or iPad: a cast waits for the system broadcast before it connects.
Future<FakeCast> _open(WidgetTester tester, {Size size = kPhone}) async {
  final fake = FakeCast(broadcast: true);
  await pumpMobileApp(
    tester,
    const NearbyPage(),
    platform: DevicePlatform.ios,
    size: size,
    createClient: (options) => FakeCastClient(fake, options: options),
  );
  return fake;
}

Future<void> _openSheet(WidgetTester tester, String targetId) async {
  final row = find.byKey(ValueKey('cast-target-$targetId'));
  await tester.scrollUntilVisible(row, 200, scrollable: find.byType(Scrollable).first);
  await tester.tap(row);
  await tester.pumpAndSettle();
}

Future<void> _start(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('cast-start')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

/// The steps move a bar that never comes to rest, so time is moved by hand.
Future<void> _step(WidgetTester tester) async {
  // A report is delivered after the frame that pumps it and built by the next.
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  // The step that went away is taken out of the tree by the frame after its fade.
  await tester.pump(const Duration(milliseconds: 50));
}

String _phase(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('cast-phase'))).data!;

final _bar = find.byKey(const ValueKey('cast-sending-bar'));

void main() {
  testWidgets('the cast waits for the system broadcast, with its button and what to do', (
    tester,
  ) async {
    final fake = await _open(tester);
    await _openSheet(tester, 'living-room');
    await _start(tester);

    expect(fake.started.single.target.id, 'living-room');
    expect(_phase(tester), 'Waiting for the broadcast to start…');
    expect(
      find.text('Tap Start Broadcast to begin. You can stop it any time from Control Center.'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('cast-broadcast-picker')), findsOneWidget);
    // Nothing is live yet, and nothing to finish.
    expect(find.byKey(const ValueKey('cast-done')), findsNothing);
    expect(find.byKey(const ValueKey('cast-broadcast-cancel')), findsOneWidget);
    await fake.stopSending();
    await tester.pumpAndSettle();
  });

  testWidgets('once the broadcast starts the sheet follows the cast to live', (tester) async {
    final fake = await _open(tester);
    await _openSheet(tester, 'living-room');
    await _start(tester);

    fake.active.single.moveTo(CastSendingPhase.connecting);
    await _step(tester);
    expect(_phase(tester), 'Connecting to Living Room PC…');
    expect(find.byKey(const ValueKey('cast-broadcast-picker')), findsNothing);

    fake.active.single.moveTo(CastSendingPhase.waitingApproval);
    await _step(tester);
    expect(_phase(tester), 'Waiting for Living Room PC to accept…');

    fake.goLive();
    await tester.pumpAndSettle();
    expect(_phase(tester), 'Casting to Living Room PC');
    await tester.tap(find.byKey(const ValueKey('cast-done')));
    await tester.pumpAndSettle();
    // The cast goes on after the sheet is closed.
    expect(fake.active, hasLength(1));
    await fake.stopSending();
    await tester.pumpAndSettle();
  });

  testWidgets('cancelling the broadcast stops the prepared cast and goes back to the form', (
    tester,
  ) async {
    final fake = await _open(tester);
    await _openSheet(tester, 'living-room');
    await _start(tester);
    await tester.tap(find.byKey(const ValueKey('cast-broadcast-cancel')));
    await tester.pumpAndSettle();
    expect(fake.active, isEmpty);
    expect(find.byKey(const ValueKey('cast-start')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cast-start')).first);
    await _step(tester);
    await fake.stopSending();
    await tester.pumpAndSettle();
  });

  testWidgets('a cast that ends from the system while the sheet is open says so', (tester) async {
    final fake = await _open(tester);
    await _openSheet(tester, 'living-room');
    await _start(tester);
    fake.active.single.moveTo(CastSendingPhase.live);
    await tester.pumpAndSettle();
    // The person stops the broadcast from Control Center.
    fake.active.single.moveTo(CastSendingPhase.ended, reason: 'normal');
    await tester.pumpAndSettle();
    // Once in the sheet, once in the note the page keeps.
    expect(find.text('Cast ended'), findsWidgets);
    expect(find.text('The screen broadcast ended.'), findsOneWidget);
    expect(find.byKey(const ValueKey('cast-retry')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('cast-close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('cast-close')), findsNothing);
  });

  testWidgets('a refusal after the broadcast started is told like any other', (tester) async {
    final fake = await _open(tester);
    await _openSheet(tester, 'living-room');
    await _start(tester);
    fake.active.single.moveTo(CastSendingPhase.connecting);
    await _step(tester);
    fake.active.single.moveTo(CastSendingPhase.ended, reason: KdErrorCode.castRejected);
    await tester.pumpAndSettle();
    expect(find.text('The other side declined the cast'), findsOneWidget);
    expect(find.byKey(const ValueKey('cast-retry')), findsOneWidget);
  });

  group('when the sheet is closed before the broadcast started', () {
    Future<FakeCast> prepared(WidgetTester tester) async {
      final fake = await _open(tester);
      await _openSheet(tester, 'living-room');
      await _start(tester);
      // Swiped away, with the cast prepared.
      await tester.tapAt(const Offset(195, 60));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cast-broadcast-cancel')), findsNothing);
      return fake;
    }

    testWidgets('the cast is still prepared, the page lists it and the bar tells it', (
      tester,
    ) async {
      final fake = await prepared(tester);
      expect(fake.active, hasLength(1));
      expect(_bar, findsOneWidget);
      expect(
        find.descendant(
          of: _bar,
          matching: find.text('Waiting to start the broadcast · Living Room PC'),
        ),
        findsOneWidget,
      );
      expect(find.descendant(of: _bar, matching: find.text('Cancel')), findsOneWidget);
      expect(find.text('Waiting for the broadcast to start…'), findsOneWidget);
      await fake.stopSending();
      await tester.pumpAndSettle();
      expect(_bar, findsNothing);
    });

    testWidgets('a tap on the bar brings the broadcast step back', (tester) async {
      final fake = await prepared(tester);
      await tester.tap(
        find.descendant(of: _bar, matching: find.textContaining('Waiting to start')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cast-broadcast-picker')), findsOneWidget);
      expect(_phase(tester), 'Waiting for the broadcast to start…');
      // The step is the one that was left, so a broadcast that starts now goes on from there.
      fake.active.single.moveTo(CastSendingPhase.connecting);
      await _step(tester);
      expect(_phase(tester), 'Connecting to Living Room PC…');
      fake.goLive();
      await tester.pumpAndSettle();
      expect(_phase(tester), 'Casting to Living Room PC');
      await tester.tap(find.byKey(const ValueKey('cast-done')));
      await tester.pumpAndSettle();
      await fake.stopSending();
      await tester.pumpAndSettle();
    });

    testWidgets('a tap on its row in the page brings it back too, and Cancel there closes it', (
      tester,
    ) async {
      final fake = await prepared(tester);
      final row = find.text('Waiting for the broadcast to start…');
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cast-broadcast-picker')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('cast-broadcast-cancel')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cast-broadcast-cancel')), findsNothing);
      expect(fake.active, isEmpty);
    });

    testWidgets('Cancel on the bar stops the prepared cast', (tester) async {
      final fake = await prepared(tester);
      await tester.tap(find.byKey(const ValueKey('cast-bar-stop')));
      await tester.pumpAndSettle();
      expect(fake.active, isEmpty);
      expect(_bar, findsNothing);
    });
  });

  testWidgets('the row of the home page tells that a cast waits for the broadcast', (tester) async {
    final fake = FakeCast(broadcast: true);
    await pumpMobileApp(
      tester,
      const HomePage(),
      platform: DevicePlatform.ios,
      createClient: (options) => FakeCastClient(fake, options: options),
    );
    expect(find.byKey(const ValueKey('home-nearby-status')), findsNothing);
    fake.startCast(castTestTargets.first, const CastOptions(source: castTestScreen));
    await _step(tester);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('home-nearby-status')),
        matching: find.text('Waiting'),
      ),
      findsOneWidget,
    );
    fake.active.single.moveTo(CastSendingPhase.live);
    await _step(tester);
    expect(find.text('Casting'), findsWidgets);
    await fake.stopSending();
    await tester.pumpAndSettle();
  });

  testWidgets('the system button is only drawn where the system has one', (tester) async {
    await _open(tester);
    // Tests run as another platform than iOS, so the stand-in is what is there.
    expect(CastBroadcastPicker.standIn, isFalse);
    expect(defaultTargetPlatform, isNot(TargetPlatform.iOS));
  });

  testWidgets('the step fits a tablet, a small phone and a phone on its side', (tester) async {
    for (final size in [kPhone, kSmallPhone, kPhoneLandscape, const Size(820, 1180)]) {
      final fake = await _open(tester, size: size);
      await _openSheet(tester, 'living-room');
      await _start(tester);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('cast-broadcast-picker')), findsOneWidget);
      await fake.stopSending();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    }
  });
}
