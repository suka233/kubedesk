import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/features/nearby/nearby_page.dart';
import 'package:kubedesk_mobile/shell/kd_app.dart';

import '../../support/cast_fakes.dart';
import '../../support/harness.dart';

Future<FakeCast> _openHome(WidgetTester tester) async {
  final fake = FakeCast();
  await pumpMobileApp(
    tester,
    const HomePage(),
    createClient: (options) => FakeCastClient(fake, options: options),
  );
  return fake;
}

void _castTo(FakeCast fake, int index) {
  fake.startCast(castTestTargets[index], const CastOptions(source: castTestScreen));
  fake.goLive();
}

final _bar = find.byKey(const ValueKey('cast-sending-bar'));

void main() {
  testWidgets('there is no bar while nothing is cast', (tester) async {
    await _openHome(tester);
    expect(_bar, findsNothing);
  });

  testWidgets('the bar is up on top of the page while a cast is live, and goes with it', (
    tester,
  ) async {
    final fake = await _openHome(tester);
    final before = tester.getTopLeft(find.byType(HomePage)).dy;
    _castTo(fake, 0);
    await tester.pumpAndSettle();
    expect(_bar, findsOneWidget);
    expect(find.text('Casting to Living Room PC'), findsOneWidget);
    // The page lies below the bar, not under it.
    expect(tester.getTopLeft(find.byType(HomePage)).dy, greaterThan(before));
    expect(
      tester.getBottomLeft(_bar).dy,
      lessThanOrEqualTo(tester.getTopLeft(find.byType(HomePage)).dy),
    );

    await tester.tap(find.byKey(const ValueKey('cast-bar-stop')));
    await tester.pumpAndSettle();
    expect(fake.stopAllCalls, 1);
    expect(_bar, findsNothing);
    expect(tester.getTopLeft(find.byType(HomePage)).dy, before);
  });

  testWidgets('a cast that is only connecting has no bar yet', (tester) async {
    final fake = await _openHome(tester);
    fake.startCast(castTestTargets[0], const CastOptions(source: castTestScreen));
    await tester.pump();
    expect(_bar, findsNothing);
    fake.goLive();
    await tester.pumpAndSettle();
    expect(_bar, findsOneWidget);
    await fake.stopSending();
    await tester.pumpAndSettle();
  });

  testWidgets('with several casts it names the first and counts the others', (tester) async {
    final fake = await _openHome(tester);
    _castTo(fake, 0);
    _castTo(fake, 1);
    await tester.pumpAndSettle();
    expect(find.text('Casting to Living Room PC and 1 other device'), findsOneWidget);
    _castTo(fake, 2);
    await tester.pumpAndSettle();
    expect(find.text('Casting to Living Room PC and 2 other devices'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cast-bar-stop')));
    await tester.pumpAndSettle();
    expect(fake.active, isEmpty);
    expect(_bar, findsNothing);
  });

  testWidgets('a tap on the bar opens Nearby devices, once', (tester) async {
    final fake = await _openHome(tester);
    _castTo(fake, 0);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Casting to Living Room PC'));
    await tester.pumpAndSettle();
    expect(find.byType(NearbyPage), findsOneWidget);
    await tester.tap(find.text('Casting to Living Room PC').first);
    await tester.pumpAndSettle();
    expect(find.byType(NearbyPage), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(NearbyPage), findsNothing);
    await fake.stopSending();
    await tester.pumpAndSettle();
  });

  testWidgets('the pages keep their state while the bar comes and goes', (tester) async {
    final fake = await _openHome(tester);
    await tester.enterText(find.byType(TextField).first, 'abc 123');
    await tester.pump();
    _castTo(fake, 0);
    await tester.pumpAndSettle();
    expect(find.text('abc 123'), findsOneWidget);
    await fake.stopSending();
    await tester.pumpAndSettle();
    expect(find.text('abc 123'), findsOneWidget);
  });

  testWidgets('an app without a casting interface shows no bar and does not break', (tester) async {
    await pumpMobileApp(tester, const SizedBox.shrink());
    await tester.pumpWidget(const KdApp(home: Scaffold(body: Text('plain'))));
    await tester.pumpAndSettle();
    expect(find.text('plain'), findsOneWidget);
    expect(_bar, findsNothing);
  });
}
