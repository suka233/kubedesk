import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/settings/settings_lock.dart';
import 'package:kubedesk_mobile/features/settings/settings_page.dart';
import 'package:kubedesk_mobile/shell/settings_controller.dart';

import '../../support/harness.dart';

export '../../support/harness.dart' show kTestServer;

/// Tall enough that every row of the page is built at once.
const kTallPhone = Size(390, 6000);

AppSettings get currentSettings => SettingsController.instance.value;

/// Opens the settings page on a mock client. The settings lock starts closed
/// with no PIN, and the countdown clock is the real one.
Future<MockKubeDeskClient> pumpSettings(
  WidgetTester tester, {
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
  DevicePlatform platform = DevicePlatform.android,
  Size size = kTallPhone,
  double textScale = 1,
  MockKubeDeskClient Function(MockOptions options)? createClient,
}) {
  SettingsLockClock.now = DateTime.now;
  return pumpMobileApp(
    tester,
    const SettingsPage(),
    settings: settings,
    platform: platform,
    size: size,
    textScale: textScale,
    createClient: createClient,
  );
}

/// Sets a PIN and leaves the settings locked, as the real flow does.
Future<void> lockWithPin(
  MockKubeDeskClient client,
  WidgetTester tester, [
  String pin = '1234',
]) async {
  await client.setSettingsPin(pin);
  await tester.pumpAndSettle();
}

/// Taps the widget with [key] (scrolling it into view first) and waits for the
/// sheet or route it opens.
Future<void> tapKey(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  if (finder.evaluate().isEmpty) {
    // A short screen builds only the rows near the viewport: start from the top.
    final scrollable = find.byType(Scrollable).first;
    tester.state<ScrollableState>(scrollable).position.jumpTo(0);
    await tester.pump();
    await tester.scrollUntilVisible(finder, 300, scrollable: scrollable);
  }
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> tapText(WidgetTester tester, String text) async {
  final finder = find.text(text);
  await tester.ensureVisible(finder.first);
  await tester.tap(finder.first);
  await tester.pumpAndSettle();
}

/// Types [pin] into the unlock sheet and submits it.
Future<void> unlockWith(WidgetTester tester, String pin) async {
  await tester.enterText(find.byKey(const ValueKey('unlock-pin')), pin);
  await tester.pump();
  await tester.tap(find.byKey(const ValueKey('unlock-submit')));
  await tester.pumpAndSettle();
}

Finder get unlockSheet => find.byKey(const ValueKey('unlock-pin'));

/// Lets a lock event that the mock queued reach the page.
Future<void> deliverLockEvents(WidgetTester tester) async {
  await tester.idle();
  await tester.pumpAndSettle();
}
