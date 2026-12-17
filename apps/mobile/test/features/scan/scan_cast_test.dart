import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/scan/scan_page.dart';

import '../../support/cast_fakes.dart';
import 'fake_backend.dart';
import 'scan_support.dart';

const _code = 'kubedesk://cast?id=living-room&address=192.0.2.8%3A5000&code=314159';

Future<(FakeCast, FakeScannerBackend)> _open(
  WidgetTester tester, {
  ScanIntent intent = ScanIntent.cast,
  FakeCast? cast,
}) async {
  final fake = cast ?? FakeCast();
  final backend = await openScanner(
    tester,
    intent: intent,
    createClient: (options) => FakeCastClient(fake, options: options),
  );
  return (fake, backend);
}

void main() {
  testWidgets('the scanner for casts says what to scan', (tester) async {
    await _open(tester);
    expect(find.text('Scan the code under “Receive casts” on the other device'), findsOneWidget);
  });

  testWidgets('a cast code starts a cast of the screen, with the progress under the viewfinder', (
    tester,
  ) async {
    final (fake, backend) = await _open(tester);
    backend.emit(_code);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(fake.started.single.target.id, 'living-room');
    expect(fake.started.single.options.source.id, '1');
    expect(find.text('Connecting to Living Room PC…'), findsOneWidget);
    // The camera is off while it connects.
    expect(backend.stopCalls, greaterThanOrEqualTo(1));

    fake.active.single.moveTo(CastSendingPhase.waitingApproval);
    await tester.pump();
    expect(find.text('Waiting for Living Room PC to accept…'), findsOneWidget);

    fake.goLive();
    await tester.pumpAndSettle();
    // The scanner is gone, and a note says where the cast went.
    expect(find.byType(ScanPage), findsNothing);
    expect(find.text('Casting to Living Room PC'), findsWidgets);
    await fake.stopSending();
    await tester.pumpAndSettle();
  });

  testWidgets('closing the scanner while it connects gives up on the cast', (tester) async {
    final (fake, backend) = await _open(tester);
    backend.emit(_code);
    await tester.pump(const Duration(milliseconds: 50));
    expect(fake.active, hasLength(1));
    await tester.tap(find.byTooltip('Close scanner'));
    await tester.pumpAndSettle();
    expect(fake.active, isEmpty);
  });

  for (final (code, title) in [
    (KdErrorCode.castCodeExpired, 'The cast code has expired'),
    (KdErrorCode.castRejected, 'The other side declined the cast'),
    (KdErrorCode.castBusy, 'The other device is busy'),
    (KdErrorCode.castUnsupported, "Casting isn't supported here"),
    (KdErrorCode.castPolicyDenied, 'Casting is turned off by policy'),
    (KdErrorCode.castUnreachable, "Can't reach the other device"),
    (KdErrorCode.castCodeWrong, 'That cast code is wrong'),
  ]) {
    testWidgets('$code is told in a sheet, with a way to scan again', (tester) async {
      final (fake, backend) = await _open(tester);
      backend.emit(_code);
      await tester.pump(const Duration(milliseconds: 50));
      fake.fail(code);
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      expect(find.byType(ScanPage), findsOneWidget);
      final starts = backend.startCalls;
      await tester.tap(find.byKey(const ValueKey('scan-cast-again')));
      await tester.pumpAndSettle();
      expect(find.text(title), findsNothing);
      expect(backend.startCalls, greaterThan(starts));
      // The same code is read again at once.
      backend.emit(_code);
      await tester.pump(const Duration(milliseconds: 50));
      expect(fake.started, hasLength(2));
      await tester.tap(find.byTooltip('Close scanner'));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
    });
  }

  testWidgets('a code that is not for casting is turned down', (tester) async {
    final (fake, backend) = await _open(tester);
    backend.emit('kubedesk://connect?id=123');
    await tester.pumpAndSettle();
    expect(fake.started, isEmpty);
    expect(find.textContaining("This isn't a cast code"), findsOneWidget);
  });

  testWidgets('the general scanner starts a cast too', (tester) async {
    final (fake, backend) = await _open(tester, intent: ScanIntent.any);
    backend.emit(_code);
    await tester.pump(const Duration(milliseconds: 50));
    expect(fake.started, hasLength(1));
    await tester.tap(find.byTooltip('Close scanner'));
    await tester.pumpAndSettle();
  });

  testWidgets('a phone with nothing to cast says so', (tester) async {
    final (fake, backend) = await _open(tester, cast: FakeCast(sourceList: const []));
    backend.emit(_code);
    await tester.pumpAndSettle();
    expect(fake.started, isEmpty);
    expect(find.textContaining('Nothing can be cast from this device'), findsOneWidget);
  });
}
