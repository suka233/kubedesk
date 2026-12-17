import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kubedesk_mobile/features/nearby/nearby_page.dart';
import 'package:kubedesk_mobile/shell/screen_awake.dart';

import '../../support/cast_fakes.dart';
import '../../support/harness.dart';

void main() {
  final calls = <bool>[];

  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel(ScreenAwake.channelName),
      (call) async {
        calls.add((call.arguments as Map)['on'] as bool);
        return null;
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel(ScreenAwake.channelName),
      null,
    );
  });

  Future<FakeCast> open(WidgetTester tester) async {
    final fake = FakeCast();
    await pumpMobileApp(
      tester,
      const NearbyPage(),
      createClient: (options) => FakeCastClient(fake, options: options),
    );
    return fake;
  }

  testWidgets('the screen stays on while receiving is on and the code is there to read', (
    tester,
  ) async {
    final fake = await open(tester);
    expect(ScreenAwake.holders, 0);
    await fake.setReceiving(true);
    await tester.pumpAndSettle();
    expect(ScreenAwake.holders, 1);
    expect(calls, [true]);

    await fake.setReceiving(false);
    await tester.pumpAndSettle();
    expect(ScreenAwake.holders, 0);
    expect(calls, [true, false]);
  });

  testWidgets('leaving the page with receiving on lets the screen go', (tester) async {
    final fake = await open(tester);
    await fake.setReceiving(true);
    await tester.pumpAndSettle();
    expect(ScreenAwake.holders, 1);
    await tester.pumpWidget(const SizedBox());
    expect(ScreenAwake.holders, 0);
    expect(calls.last, isFalse);
  });

  testWidgets('a page opened from another has the way back, one shown alone has its margin', (
    tester,
  ) async {
    await open(tester);
    // Shown alone: no back arrow, and the title is not against the edge.
    expect(find.byType(BackButton), findsNothing);
    final alone = tester.getTopLeft(find.text('Nearby devices').first);
    expect(alone.dx, greaterThanOrEqualTo(16));
    await tester.pumpWidget(const SizedBox());

    await pumpMobileApp(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(
            context,
          ).push(MaterialPageRoute<void>(builder: (_) => const NearbyPage())),
          child: const Text('open'),
        ),
      ),
      createClient: (options) => FakeCastClient(FakeCast(), options: options),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(BackButton), findsOneWidget);
  });
}
