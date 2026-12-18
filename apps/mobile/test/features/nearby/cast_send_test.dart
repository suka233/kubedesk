import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/nearby/cast_send_sheet.dart';
import 'package:kubedesk_mobile/features/nearby/nearby_page.dart';

import '../../support/cast_fakes.dart';
import '../../support/harness.dart';

Future<FakeCast> _open(
  WidgetTester tester, {
  FakeCast? cast,
  DevicePlatform platform = DevicePlatform.android,
}) async {
  final fake = cast ?? FakeCast();
  await pumpMobileApp(
    tester,
    const NearbyPage(),
    platform: platform,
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

/// The sheet shows a bar that goes back and forth while it connects, so it never comes to rest.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

String _phase(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('cast-phase'))).data!;

void main() {
  group('starting a cast', () {
    testWidgets('a trusted device needs no code and the whole screen needs no choice', (
      tester,
    ) async {
      final fake = await _open(tester);
      await _openSheet(tester, 'living-room');
      expect(find.text('Cast to Living Room PC'), findsOneWidget);
      expect(find.text('The whole screen'), findsOneWidget);
      expect(find.text('1080 × 2400'), findsOneWidget);
      expect(find.byKey(const ValueKey('cast-code')), findsNothing);
      expect(find.textContaining('start without a code'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('cast-start')));
      await _settle(tester);
      expect(fake.started, hasLength(1));
      final start = fake.started.single;
      expect(start.target.id, 'living-room');
      expect(start.code, isNull);
      expect(start.options.withAudio, isTrue);
      expect(start.options.allowControl, isFalse);
      expect(start.options.source.id, '1');
      expect(_phase(tester), 'Connecting to Living Room PC…');

      fake.active.single.moveTo(CastSendingPhase.waitingApproval);
      await _settle(tester);
      expect(_phase(tester), 'Waiting for Living Room PC to accept…');
      expect(find.text('Ask them to tap Allow on their screen.'), findsOneWidget);
      // Allowed by something other than a person: there is no code to compare.
      expect(find.byKey(const ValueKey('cast-sas')), findsNothing);
      expect(find.text('Security code'), findsNothing);

      fake.goLive();
      await tester.pumpAndSettle();
      expect(_phase(tester), 'Casting to Living Room PC');
      expect(find.text('Their screen: 1920 × 1080, 60 Hz'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('cast-done')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cast-start')), findsNothing);
      // The page lists the cast that is going on.
      expect(find.text('Casting to Living Room PC'), findsWidgets);
      await fake.stopSending();
      await tester.pumpAndSettle();
    });

    testWidgets('a device that does not say it is receiving is told about before the cast', (
      tester,
    ) async {
      await _open(tester);
      await _openSheet(tester, 'living-room');
      expect(find.byKey(const ValueKey('cast-not-receiving')), findsNothing);
      await tester.tapAt(const Offset(195, 40));
      await tester.pumpAndSettle();
      await _openSheet(tester, 'studio');
      expect(find.byKey(const ValueKey('cast-not-receiving')), findsOneWidget);
      expect(find.textContaining('may need “Receive casts” turned on first'), findsOneWidget);
    });

    testWidgets('the options are sent as they were set', (tester) async {
      final fake = await _open(tester);
      await _openSheet(tester, 'living-room');
      await tester.tap(find.byKey(const ValueKey('cast-option-audio')));
      await tester.tap(find.byKey(const ValueKey('cast-option-control')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('cast-start')));
      await _settle(tester);
      final options = fake.started.single.options;
      expect(options.withAudio, isFalse);
      expect(options.allowControl, isTrue);
      await tester.tap(find.byKey(const ValueKey('cast-cancel')));
      await tester.pumpAndSettle();
    });

    testWidgets('screens and windows are offered when there is a choice', (tester) async {
      final fake = await _open(
        tester,
        cast: FakeCast(
          sourceList: const [
            castTestScreen,
            CastSource(
              kind: CastSourceKind.window,
              id: 'w1',
              name: 'Notes',
              width: 800,
              height: 600,
            ),
          ],
        ),
      );
      await _openSheet(tester, 'living-room');
      final sheet = find.byType(CastSendSheet);
      expect(find.descendant(of: sheet, matching: find.text('Screens')), findsOneWidget);
      expect(find.descendant(of: sheet, matching: find.text('Windows')), findsOneWidget);
      await tester.tap(find.text('Notes'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('cast-start')));
      await _settle(tester);
      expect(fake.started.single.options.source.id, 'w1');
      await tester.tap(find.byKey(const ValueKey('cast-cancel')));
      await tester.pumpAndSettle();
    });

    testWidgets('a device that does not trust this phone takes a code of 6 digits, or none', (
      tester,
    ) async {
      final fake = await _open(tester);
      await _openSheet(tester, 'tablet');
      expect(find.byKey(const ValueKey('cast-code')), findsOneWidget);
      expect(find.textContaining('Leave it empty'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '123');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('cast-start')));
      await tester.pump();
      expect(fake.started, isEmpty);
      expect(find.text('A cast code has 6 digits.'), findsOneWidget);

      await tester.enterText(find.byType(TextField), '123456');
      await tester.pump();
      expect(find.text('A cast code has 6 digits.'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('cast-start')));
      await _settle(tester);
      expect(fake.started.single.code, '123456');
      await tester.tap(find.byKey(const ValueKey('cast-cancel')));
      await tester.pumpAndSettle();
    });

    testWidgets('no code is a request the other side has to allow', (tester) async {
      final fake = await _open(tester);
      await _openSheet(tester, 'tablet');
      await tester.tap(find.byKey(const ValueKey('cast-start')));
      await _settle(tester);
      expect(fake.started.single.code, isNull);
      await tester.tap(find.byKey(const ValueKey('cast-cancel')));
      await tester.pumpAndSettle();
    });

    testWidgets('a trusted device can still be sent a code', (tester) async {
      final fake = await _open(tester);
      await _openSheet(tester, 'living-room');
      // The sheet scrolls; the link sits below the text about trusted devices.
      await tester.ensureVisible(find.byKey(const ValueKey('cast-use-code')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('cast-use-code')));
      await tester.pump();
      await tester.enterText(find.byType(TextField), '654321');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('cast-start')));
      await _settle(tester);
      expect(fake.started.single.code, '654321');
      await tester.tap(find.byKey(const ValueKey('cast-cancel')));
      await tester.pumpAndSettle();
    });

    testWidgets(
      'a cast that a person has to allow shows its security code, in the sheet, the list and the bar',
      (
        tester,
      ) async {
        final fake = await _open(tester);
        await _openSheet(tester, 'tablet');
        await tester.tap(find.byKey(const ValueKey('cast-start')));
        await _settle(tester);
        expect(find.byKey(const ValueKey('cast-sas')), findsNothing);

        fake.active.single.moveTo(CastSendingPhase.waitingApproval, sas: '314159');
        await _settle(tester);
        expect(tester.widget<Text>(find.byKey(const ValueKey('safety-code'))).data, '314  159');
        expect(
          find.text(
            'Ask Kitchen Tablet to check that its screen shows the same code before it allows.',
          ),
          findsOneWidget,
        );
        // The page behind the sheet lists the cast with the code in a line, and the bar over every
        // page keeps it in sight.
        expect(find.byKey(const ValueKey('cast-sas-fake-1')), findsOneWidget);
        expect(find.byKey(const ValueKey('cast-bar-sas')), findsOneWidget);
        expect(find.textContaining('314  159'), findsWidgets);

        fake.goLive();
        await _settle(tester);
        expect(find.byKey(const ValueKey('safety-code')), findsNothing);
        expect(find.byKey(const ValueKey('cast-bar-sas')), findsNothing);
        expect(find.byKey(const ValueKey('cast-sas-fake-1')), findsNothing);
        await tester.tap(find.byKey(const ValueKey('cast-done')));
        await tester.pumpAndSettle();
      },
    );

    testWidgets('the bar over the pages shows a waiting cast only when there is a code', (
      tester,
    ) async {
      final fake = await _open(tester);
      final attempt = fake.startCast(
        castTestTargets[1],
        const CastOptions(source: castTestScreen),
      );
      // Giving up ends the attempt with an error that nobody here waits for.
      unawaited(attempt.result.then<void>((_) {}, onError: (Object _) {}));
      fake.active.single.moveTo(CastSendingPhase.waitingApproval);
      await _settle(tester);
      expect(find.byKey(const ValueKey('cast-sending-bar')), findsNothing);

      fake.active.single.moveTo(CastSendingPhase.waitingApproval, sas: '271828');
      await _settle(tester);
      expect(find.byKey(const ValueKey('cast-sending-bar')), findsOneWidget);
      expect(find.text('Waiting for Kitchen Tablet to accept…'), findsWidgets);
      expect(find.textContaining('Security code  271  828'), findsOneWidget);
      // Cancel on the bar gives up the cast.
      await tester.tap(find.byKey(const ValueKey('cast-bar-stop')));
      await _settle(tester);
      expect(fake.active, isEmpty);
    });

    testWidgets('giving up while it connects ends the cast and goes back to the form', (
      tester,
    ) async {
      final fake = await _open(tester);
      await _openSheet(tester, 'living-room');
      await tester.tap(find.byKey(const ValueKey('cast-start')));
      await _settle(tester);
      await tester.tap(find.byKey(const ValueKey('cast-cancel')));
      await tester.pumpAndSettle();
      expect(fake.active, isEmpty);
      expect(find.byKey(const ValueKey('cast-start')), findsOneWidget);
    });

    testWidgets('closing the sheet while it connects gives up on the cast', (tester) async {
      final fake = await _open(tester);
      await _openSheet(tester, 'living-room');
      await tester.tap(find.byKey(const ValueKey('cast-start')));
      await _settle(tester);
      expect(fake.active, hasLength(1));
      // A tap beside the sheet closes it.
      await tester.tapAt(const Offset(195, 40));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const ValueKey('cast-phase')), findsNothing);
      expect(fake.active, isEmpty);
    });
  });

  group('errors', () {
    const cases = <(String, String, bool)>[
      (KdErrorCode.castCodeWrong, 'That cast code is wrong', true),
      (KdErrorCode.castCodeExpired, 'The cast code has expired', true),
      (KdErrorCode.castRejected, 'The other side declined the cast', false),
      (KdErrorCode.castBusy, 'The other device is busy', false),
      (KdErrorCode.castReceiveDisabled, "The other device hasn't enabled receiving casts", false),
      (KdErrorCode.castUnsupported, "Casting isn't supported here", false),
      (KdErrorCode.castPolicyDenied, 'Casting is turned off by policy', false),
      (KdErrorCode.castUnreachable, "Can't reach the other device", false),
      (KdErrorCode.nearAppClosed, "KubeDesk isn't open on the other computer", false),
      // Another device's cast took the place of this one while it was still connecting.
      ('replaced', 'The other device switched to another cast', false),
    ];
    for (final (code, title, codeRelated) in cases) {
      testWidgets('$code is told, with the way on', (tester) async {
        final fake = await _open(tester);
        await _openSheet(tester, 'tablet');
        await tester.enterText(find.byType(TextField), '123456');
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('cast-start')));
        await _settle(tester);
        fake.fail(code);
        await tester.pumpAndSettle();
        expect(find.text(title), findsOneWidget);
        if (codeRelated) {
          expect(find.byKey(const ValueKey('cast-retry')), findsNothing);
          await tester.tap(find.byKey(const ValueKey('cast-type-code')));
          await tester.pumpAndSettle();
          // Back at the form with an empty code to type.
          expect(find.byKey(const ValueKey('cast-code')), findsOneWidget);
          expect(find.byKey(const ValueKey('cast-start')), findsOneWidget);
        } else {
          await tester.tap(find.byKey(const ValueKey('cast-retry')));
          await _settle(tester);
          expect(fake.started, hasLength(2));
          expect(_phase(tester), 'Connecting to Kitchen Tablet…');
          await tester.tap(find.byKey(const ValueKey('cast-cancel')));
          await tester.pumpAndSettle();
        }
      });
    }

    testWidgets('an unknown failure is told plainly', (tester) async {
      final fake = await _open(tester);
      await _openSheet(tester, 'living-room');
      await tester.tap(find.byKey(const ValueKey('cast-start')));
      await _settle(tester);
      fake.fail('something_else');
      await tester.pumpAndSettle();
      expect(find.text("Couldn't start the cast"), findsOneWidget);
    });
  });

  group('casts that go on', () {
    Future<FakeCast> live(WidgetTester tester, {int count = 1}) async {
      final fake = await _open(tester);
      for (var i = 0; i < count; i++) {
        fake.startCast(castTestTargets[i], const CastOptions(source: castTestScreen));
        fake.goLive();
      }
      await tester.pumpAndSettle();
      return fake;
    }

    testWidgets('each is listed with a stop button of its own', (tester) async {
      final fake = await live(tester, count: 2);
      expect(find.text('Casting to Living Room PC'), findsWidgets);
      expect(find.text('Casting to Kitchen Tablet'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('cast-stop-fake-1')));
      await tester.pumpAndSettle();
      expect(fake.active.map((c) => c.id), ['fake-2']);
      expect(find.byKey(const ValueKey('cast-stop-all')), findsNothing);
    });

    testWidgets('with several, one button stops them all', (tester) async {
      final fake = await live(tester, count: 2);
      await tester.tap(find.byKey(const ValueKey('cast-stop-all')));
      await tester.pumpAndSettle();
      expect(fake.stopAllCalls, 1);
      expect(fake.active, isEmpty);
    });

    testWidgets('one that the other side ended is told, and the note can be dismissed', (
      tester,
    ) async {
      final fake = await live(tester);
      fake.active.single.moveTo(CastSendingPhase.ended, reason: 'remote');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cast-end-note')), findsOneWidget);
      expect(find.text('Living Room PC: The other device stopped the cast.'), findsOneWidget);
      await tester.tap(find.text('Dismiss'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cast-end-note')), findsNothing);
    });

    testWidgets('one that another device replaced says so', (tester) async {
      final fake = await live(tester);
      fake.active.single.moveTo(CastSendingPhase.ended, reason: 'replaced');
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Living Room PC: The other device started receiving a cast from another device, so this cast has ended.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('each way a cast can end is told in its own words', (tester) async {
      final fake = await live(tester);
      const ways = <String, String>{
        'network': 'The connection to the other device ended.',
        'normal': 'The other device stopped the cast.',
        KdErrorCode.castPolicyDenied: 'Casting is turned off by policy',
        KdErrorCode.nearAppClosed: "KubeDesk isn't open on the other computer",
        'something_new': 'The connection to the other device ended.',
      };
      var first = true;
      for (final entry in ways.entries) {
        if (!first) {
          fake.startCast(castTestTargets[0], const CastOptions(source: castTestScreen));
          fake.goLive();
          await tester.pumpAndSettle();
        }
        first = false;
        fake.active.single.moveTo(CastSendingPhase.ended, reason: entry.key);
        await tester.pumpAndSettle();
        expect(find.text('Living Room PC: ${entry.value}'), findsOneWidget, reason: entry.key);
        await tester.tap(find.text('Dismiss'));
        await tester.pumpAndSettle();
      }
    });

    testWidgets('one that this phone stopped leaves no note', (tester) async {
      final fake = await live(tester);
      await fake.stopSending();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('cast-end-note')), findsNothing);
    });
  });
}
