import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/nearby/cast_send_dialog.dart';
import 'package:kubedesk_desktop/features/nearby/nearby_page.dart';

import '_cast_fakes.dart';
import '_nearby_env.dart';

const _living = 'living-room';
const _tablet = 'tablet';
const _studio = 'studio';

Future<FakeCast> _open(
  WidgetTester tester,
  String id, {
  FakeCast? cast,
}) async {
  final env = await NearbyEnv.create(tester, cast: cast);
  await pumpNearby(tester, NearbyPage(onBack: () {}));
  final row = find.byKey(ValueKey('target-$id'));
  await tester.tap(row);
  await flush(tester);
  await tester.pump(const Duration(milliseconds: 300));
  return env.cast!;
}

Future<void> _enterCode(WidgetTester tester, String code) async {
  await tester.enterText(
    find.descendant(
      of: find.byKey(const ValueKey('cast-code-input')),
      matching: find.byType(TextField),
    ),
    code,
  );
  await tester.pump();
}

Future<void> _start(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('cast-start')));
  await flush(tester);
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  group('setting up', () {
    testWidgets('one screen and nothing else to pick is told, not asked', (tester) async {
      await _open(tester, _tablet);
      expect(find.text('Cast to Kitchen Tablet'), findsOneWidget);
      expect(find.byKey(const ValueKey('cast-source-single')), findsOneWidget);
      expect(find.text('The whole screen'), findsOneWidget);
      // The page behind the dialog draws screens of its own, so look only in the dialog.
      expect(
        find.descendant(
          of: find.byType(CastDialog),
          matching: find.textContaining('2560 × 1440'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('screens and windows are choices, and the pick is what is cast', (tester) async {
      final fake = FakeCast(
        sourceList: const [castTestScreen, castTestSecondScreen, castTestWindow],
      );
      await _open(tester, _tablet, cast: fake);
      final dialog = find.byType(CastDialog);
      expect(find.descendant(of: dialog, matching: find.text('Screens')), findsOneWidget);
      expect(find.descendant(of: dialog, matching: find.text('Windows')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('cast-source-window-window-1')));
      await tester.pump();
      await _enterCode(tester, '123456');
      await _start(tester);
      expect(fake.started.single.options.source.id, 'window-1');
      expect(fake.started.single.options.source.kind, CastSourceKind.window);
    });

    testWidgets('sound is on and control is off until the person says otherwise', (tester) async {
      final fake = await _open(tester, _tablet);
      await _start(tester);
      final options = fake.started.single.options;
      expect(options.withAudio, isTrue);
      expect(options.allowControl, isFalse);
      expect(fake.started.single.code, isNull);
    });

    testWidgets('the options go to the cast as they were set, with the code', (tester) async {
      final fake = await _open(tester, _tablet);
      await tester.tap(find.byKey(const ValueKey('cast-option-audio')));
      await tester.tap(find.byKey(const ValueKey('cast-option-control')));
      await tester.pump();
      await _enterCode(tester, '246810');
      await _start(tester);
      final started = fake.started.single;
      expect(started.target.id, _tablet);
      expect(started.options.withAudio, isFalse);
      expect(started.options.allowControl, isTrue);
      expect(started.code, '246810');
    });

    testWidgets('a code of fewer than six digits is not sent', (tester) async {
      final fake = await _open(tester, _tablet);
      await _enterCode(tester, '123');
      await _start(tester);
      expect(fake.started, isEmpty);
      expect(find.text('A cast code has 6 digits.'), findsOneWidget);

      await _enterCode(tester, '123456');
      expect(find.text('A cast code has 6 digits.'), findsNothing);
      await _start(tester);
      expect(fake.started.single.code, '123456');
    });

    testWidgets('a trusted device needs no code, and can still be given one', (tester) async {
      final fake = await _open(tester, _living);
      expect(find.byKey(const ValueKey('cast-code-trusted')), findsOneWidget);
      expect(find.byKey(const ValueKey('cast-code-input')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('cast-code-use')));
      await tester.pump();
      expect(find.byKey(const ValueKey('cast-code-input')), findsOneWidget);
      await _enterCode(tester, '135790');
      await _start(tester);
      expect(fake.started.single.code, '135790');
    });

    testWidgets('a device that does not say it receives is told so, and can still be tried', (
      tester,
    ) async {
      final fake = await _open(tester, _studio);
      expect(find.byKey(const ValueKey('cast-not-receiving')), findsOneWidget);
      await _start(tester);
      expect(fake.started.single.target.id, _studio);
    });

    testWidgets('says so when there is nothing to cast, and when the list cannot be read', (
      tester,
    ) async {
      await _open(tester, _tablet, cast: FakeCast(sourceList: const []));
      expect(find.textContaining('Nothing can be cast from this device'), findsOneWidget);
      final start = tester.widget<FilledButton>(find.byKey(const ValueKey('cast-start')));
      expect(start.onPressed, isNull);
    });

    testWidgets('Cancel closes it without starting anything', (tester) async {
      final fake = await _open(tester, _tablet);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(CastDialog), findsNothing);
      expect(fake.started, isEmpty);
    });
  });

  group('connecting', () {
    testWidgets('follows the cast from connecting to waiting to live, then Done closes', (
      tester,
    ) async {
      final fake = await _open(tester, _tablet);
      await _start(tester);
      expect(find.text('Connecting to Kitchen Tablet…'), findsWidgets);

      fake.active.last.moveTo(CastSendingPhase.waitingApproval);
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Waiting for Kitchen Tablet to accept…'), findsWidgets);
      expect(find.text('Ask them to tap Allow on their screen.'), findsWidgets);

      fake.goLive();
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Casting to Kitchen Tablet'), findsWidgets);

      await tester.tap(find.byKey(const ValueKey('cast-live-done')));
      await tester.pumpAndSettle();
      expect(find.byType(CastDialog), findsNothing);
      // The cast goes on after the dialog is closed.
      expect(fake.active, hasLength(1));
    });

    for (final (reason, message) in const [
      ('normal', 'The other device stopped the cast.'),
      (KdErrorCode.network, 'The network connection was lost.'),
    ]) {
      testWidgets('shows the cast ending with $reason while the dialog is open', (tester) async {
        final fake = await _open(tester, _tablet);
        await _start(tester);
        final sending = fake.goLive();
        await flush(tester);
        await tester.pump(const Duration(milliseconds: 300));
        final dialog = find.byType(CastDialog);
        expect(
          find.descendant(of: dialog, matching: find.text('Casting to Kitchen Tablet')),
          findsOneWidget,
        );

        sending.moveTo(CastSendingPhase.ended, reason: reason);
        await flush(tester);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.descendant(of: dialog, matching: find.text(message)), findsOneWidget);
        expect(find.text(message), findsNWidgets(2));
        expect(find.byKey(const ValueKey('cast-live-stop')), findsNothing);
        expect(find.byKey(const ValueKey('cast-live-done')), findsNothing);
        await tester.tap(find.descendant(of: dialog, matching: find.text('Close')));
        await tester.pumpAndSettle();
        expect(dialog, findsNothing);
      });
    }

    testWidgets(
      'shows the terminal snapshot when the cast stops before the start reply is handled',
      (tester) async {
        final fake = await _open(tester, _tablet);
        await _start(tester);
        fake.goLive().moveTo(CastSendingPhase.ended, reason: 'normal');
        await flush(tester);
        await tester.pump(const Duration(milliseconds: 300));
        final dialog = find.byType(CastDialog);
        expect(find.descendant(of: dialog, matching: find.text('Cast ended')), findsOneWidget);
        expect(find.byKey(const ValueKey('cast-live-stop')), findsNothing);
      },
    );

    testWidgets('while the other device is asked to allow, the security code is there to compare', (
      tester,
    ) async {
      final fake = await _open(tester, _tablet);
      await _start(tester);
      // Connecting: there is no code yet.
      expect(find.byKey(const ValueKey('safety-code')), findsNothing);

      fake.active.last.moveTo(CastSendingPhase.waitingApproval, sas: '314159');
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.widget<Text>(find.byKey(const ValueKey('safety-code'))).data, '314  159');
      // The page behind the dialog lists the cast with the code too, so look in the dialog.
      expect(
        find.descendant(of: find.byType(CastDialog), matching: find.text('Security code')),
        findsOneWidget,
      );
      expect(
        find.text(
          'Ask Kitchen Tablet to check that its screen shows the same code before it allows.',
        ),
        findsOneWidget,
      );

      // A new code replaces the old one, and the code goes when the cast does.
      fake.active.last.moveTo(CastSendingPhase.waitingApproval, sas: '271828');
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.widget<Text>(find.byKey(const ValueKey('safety-code'))).data, '271  828');

      fake.goLive();
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('safety-code')), findsNothing);
    });

    testWidgets('a cast that goes in without being allowed by a person shows no code', (
      tester,
    ) async {
      final fake = await _open(tester, _tablet);
      await _start(tester);
      fake.active.last.moveTo(CastSendingPhase.waitingApproval);
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Waiting for Kitchen Tablet to accept…'), findsWidgets);
      expect(find.byKey(const ValueKey('safety-code')), findsNothing);
      expect(find.text('Security code'), findsNothing);
    });

    testWidgets('Stop casting on the live view ends it', (tester) async {
      final fake = await _open(tester, _tablet);
      await _start(tester);
      fake.goLive();
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('cast-live-stop')));
      await flush(tester);
      expect(fake.stopAllCalls, 1);
      expect(fake.active, isEmpty);
    });

    testWidgets('Cancel while connecting gives up on the cast', (tester) async {
      final fake = await _open(tester, _tablet);
      await _start(tester);
      await tester.tap(find.text('Cancel'));
      await flush(tester);
      expect(fake.active, isEmpty);
      // Back to the form.
      expect(find.byKey(const ValueKey('cast-start')), findsOneWidget);
    });

    testWidgets('closing the dialog while it connects gives up on the cast', (tester) async {
      final fake = await _open(tester, _tablet);
      await _start(tester);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(fake.active, isEmpty);
    });
  });

  group('failing', () {
    const reasons = <String, (String, String?)>{
      KdErrorCode.castCodeWrong: ('That cast code is wrong', 'Enter the code again'),
      KdErrorCode.castCodeExpired: ('The cast code has expired', 'Enter the code again'),
      KdErrorCode.castRejected: ('The other side declined the cast', 'Try again'),
      KdErrorCode.castBusy: ('The other device is busy', 'Try again'),
      KdErrorCode.castUnsupported: ("Casting isn't supported here", 'Try again'),
      KdErrorCode.castPolicyDenied: ('Casting is turned off by policy', 'Try again'),
      KdErrorCode.castUnreachable: ("Can't reach the other device", 'Try again'),
      KdErrorCode.network: ('Network problem', 'Try again'),
      KdErrorCode.nearAppClosed: ("KubeDesk isn't open on the other computer", 'Try again'),
      // Another device's cast took the place of this one while it was still connecting.
      'replaced': ('The other device switched to another cast', 'Try again'),
    };
    for (final entry in reasons.entries) {
      testWidgets('${entry.key} is told in words, with what to do', (tester) async {
        final fake = await _open(tester, _tablet);
        await _start(tester);
        fake.fail(entry.key);
        await flush(tester);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text(entry.value.$1), findsWidgets);
        expect(find.text(entry.value.$2!), findsOneWidget);
        expect(find.text('Close'), findsOneWidget);
      });
    }

    testWidgets('after a wrong code the code can be typed again, and the cast starts anew', (
      tester,
    ) async {
      final fake = await _open(tester, _tablet);
      await _enterCode(tester, '111111');
      await _start(tester);
      fake.fail(KdErrorCode.castCodeWrong);
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));

      await tester.tap(find.byKey(const ValueKey('cast-change-code')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('cast-code-input')), findsOneWidget);
      final field = find.descendant(
        of: find.byKey(const ValueKey('cast-code-input')),
        matching: find.byType(TextField),
      );
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);

      await _enterCode(tester, '222222');
      await _start(tester);
      expect(fake.started.map((s) => s.code), ['111111', '222222']);
    });

    testWidgets('after another reason Try again goes back to the form with the same choices', (
      tester,
    ) async {
      final fake = await _open(tester, _tablet);
      await tester.tap(find.byKey(const ValueKey('cast-option-audio')));
      await tester.pump();
      await _start(tester);
      fake.fail(KdErrorCode.castBusy);
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('cast-retry')));
      await tester.pump(const Duration(milliseconds: 300));
      final audio = tester.widget<Switch>(find.byKey(const ValueKey('cast-option-audio')));
      expect(audio.value, isFalse);
    });
  });

  testWidgets('describes every code the mock can fail with', (tester) async {
    // The mock client fails a cast to a device named after the code.
    final env = await NearbyEnv.create(tester, fake: false);
    final cast = env.client.mockCast;
    for (final code in const [
      KdErrorCode.castCodeWrong,
      KdErrorCode.castCodeExpired,
      KdErrorCode.castRejected,
      KdErrorCode.castBusy,
      KdErrorCode.castUnsupported,
      KdErrorCode.castPolicyDenied,
      KdErrorCode.castUnreachable,
    ]) {
      // The mock waits on real timers.
      await tester.runAsync(() async {
        final attempt = cast.startCast(
          CastTarget(
            id: code,
            name: code,
            platform: 'windows',
            reach: CastReach.lan,
            acceptsCasts: true,
            trusted: true,
          ),
          const CastOptions(source: castTestScreen),
        );
        await expectLater(
          attempt.result,
          throwsA(isA<KdError>().having((e) => e.code, 'code', code)),
        );
      });
    }
  });
}
