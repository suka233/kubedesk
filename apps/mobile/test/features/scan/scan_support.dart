import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/scan/scan_page.dart';

import '../../support/harness.dart';
import 'fake_backend.dart';

/// Opens the scanner from a launcher page, so that closing it can be seen.
Future<FakeScannerBackend> openScanner(
  WidgetTester tester, {
  ScanIntent intent = ScanIntent.any,
  FakeScannerBackend? backend,
  List<ConnectRequest>? connects,
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
  Size size = kPhone,
  double textScale = 1,
  MockKubeDeskClient Function(MockOptions options)? createClient,
}) async {
  tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
    disableAnimations: true,
  );
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  final fake = backend ?? FakeScannerBackend();
  await pumpMobileApp(
    tester,
    Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                fullscreenDialog: true,
                builder: (_) => ScanPage(
                  intent: intent,
                  backendFactory: () => fake,
                  connectRunner: (context, request) async => connects?.add(request),
                ),
              ),
            ),
            child: const Text('open scanner'),
          ),
        ),
      ),
    ),
    settings: settings,
    size: size,
    textScale: textScale,
    createClient: createClient,
  );
  await tester.tap(find.text('open scanner'));
  await tester.pumpAndSettle();
  return fake;
}

/// Lets animations and microtasks run. The sign-in sheet has a ticking
/// countdown, so `pumpAndSettle` would never see it come to rest.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Plays [text] on the fake scanner and lets the result sheet appear.
Future<void> scan(WidgetTester tester, FakeScannerBackend fake, String text) async {
  fake.emit(text);
  await settle(tester);
}
