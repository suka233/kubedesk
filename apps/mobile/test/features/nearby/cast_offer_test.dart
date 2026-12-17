import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/home/home_gate.dart';
import 'package:kubedesk_mobile/features/host/host_approval_page.dart';
import 'package:kubedesk_mobile/features/nearby/cast_view_page.dart';

import '../../support/harness.dart';

final _page = find.byKey(const ValueKey('host-approval-page'));
final _viewer = find.byKey(const ValueKey('cast-view-page'));

void main() {
  late MockKubeDeskClient client;

  /// The home gate of the app on a mock client that receives. Turning receiving on makes the
  /// mock offer one cast by itself a moment later; that one is turned down here, so that each
  /// test offers its own.
  Future<void> open(WidgetTester tester) async {
    client = await pumpMobileApp(
      tester,
      Builder(builder: (_) => HomeGate(casts: KubeDeskClient.instance.cast)),
    );
    await client.mockCast.setReceiving(true);
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpAndSettle();
    expect(_page, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('host-reject')));
    await tester.pumpAndSettle();
    expect(_page, findsNothing);
    addTearDown(() async {
      CastViewer.dismiss();
      await client.mockCast.setReceiving(false);
    });
  }

  Future<CastOffer> offer(WidgetTester tester, {bool control = false, bool audio = true}) async {
    final o = client.mockCast.simulateOffer(allowControl: control, withAudio: audio);
    await tester.pumpAndSettle();
    return o;
  }

  /// Lets the seconds of the first-contact wait go by, and presses Allow.
  Future<void> allow(WidgetTester tester) async {
    for (var i = 0; i < kFirstContactAllowDelaySeconds; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.tap(find.byKey(const ValueKey('host-allow')));
    await tester.pumpAndSettle();
  }

  testWidgets('tells who casts what, with the sound, the control and the way to answer', (
    tester,
  ) async {
    await open(tester);
    await offer(tester);
    expect(find.text('Studio Laptop wants to cast to this device'), findsOneWidget);
    expect(find.text('Main Display'), findsOneWidget);
    expect(find.text('Plays on this device'), findsOneWidget);
    expect(find.text('View only'), findsOneWidget);
    // The sender shows the same security code, to be compared by eye.
    expect(find.byKey(const ValueKey('cast-offer-sas')), findsOneWidget);
    expect(find.text('Security code'), findsOneWidget);
    expect(find.byKey(const ValueKey('safety-code')), findsOneWidget);
    expect(
      find.text("Check that Studio Laptop's screen shows the same code. If it differs, decline."),
      findsOneWidget,
    );
    expect(find.text('ID'), findsOneWidget);
    expect(find.text('FINGERPRINT'), findsOneWidget);
    expect(find.byKey(const ValueKey('cast-offer-first-contact')), findsOneWidget);
    expect(find.byKey(const ValueKey('cast-offer-replaces')), findsNothing);
    // What a remote session asks (the permissions) is not asked about a cast.
    expect(find.text('Keyboard and mouse'), findsNothing);
    expect(find.text('Allow cast'), findsNothing);
    expect(find.text('Allow cast (5)'), findsNothing);
    expect(find.textContaining('Allow ('), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('host-reject')));
    await tester.pumpAndSettle();
    expect(_page, findsNothing);
    expect(_viewer, findsNothing);
  });

  testWidgets('says when there is no sound, and when the picture may be operated', (tester) async {
    await open(tester);
    await offer(tester, control: true, audio: false);
    expect(find.text('No sound'), findsOneWidget);
    expect(
      find.text('The sender lets you operate the picture with your keyboard and mouse.'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('host-reject')));
    await tester.pumpAndSettle();
  });

  testWidgets('allowing shows the cast full screen, which can be operated if it was allowed', (
    tester,
  ) async {
    await open(tester);
    await offer(tester, control: true);
    await allow(tester);
    expect(_page, findsNothing);
    expect(_viewer, findsOneWidget);
    expect(find.text('Can operate'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cast-viewer-stop')));
    await tester.pumpAndSettle();
    expect(_viewer, findsNothing);
    expect(client.mockCast.currentReceiverState.current, isNull);
  });

  testWidgets('a cast that comes while another shows says it replaces it', (tester) async {
    await open(tester);
    await offer(tester);
    await allow(tester);
    expect(_viewer, findsOneWidget);
    await offer(tester);
    expect(find.byKey(const ValueKey('cast-offer-replaces')), findsOneWidget);
    expect(find.text('Allowing ends the cast you are receiving now.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('host-reject')));
    await tester.pumpAndSettle();
    // Declining leaves the cast that was showing as it was.
    expect(client.mockCast.currentReceiverState.current, isNotNull);
    await client.mockCast.currentReceiverState.current!.stop();
    await tester.pumpAndSettle();
  });

  testWidgets('the wait before Allow counts down, and Decline is there all the time', (
    tester,
  ) async {
    await open(tester);
    await offer(tester);
    final allowButton = find.byKey(const ValueKey('host-allow'));
    expect(tester.widget<FilledButton>(allowButton).onPressed, isNull);
    expect(find.text('Allow (5)'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    expect(tester.widget<FilledButton>(allowButton).onPressed, isNotNull);
    expect(find.text('Allow cast'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('host-reject')));
    await tester.pumpAndSettle();
  });

  testWidgets('going back from the page is declining', (tester) async {
    await open(tester);
    final o = await offer(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(_page, findsNothing);
    await o.closed;
    expect(client.mockCast.currentReceiverState.current, isNull);
  });

  testWidgets('the page fits a small phone in a large text size', (tester) async {
    client = await pumpMobileApp(
      tester,
      Builder(builder: (_) => HomeGate(casts: KubeDeskClient.instance.cast)),
      size: kSmallPhone,
      textScale: 1.6,
    );
    await client.mockCast.setReceiving(true);
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pumpAndSettle();
    expect(_page, findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('host-reject')));
    await tester.pumpAndSettle();
    await client.mockCast.setReceiving(false);
  });
}
