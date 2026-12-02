import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/settings/settings_page.dart';

import '../onboarding/_harness.dart';

const settingsConfigured = AppSettings(serverAddress: 'https://example.com');

/// The settings page in a tall window, so that every section is on screen.
Future<void> pumpSettingsPage(
  WidgetTester tester, {
  Size size = const Size(940, 7000),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  setTestSize(tester, size);
  await tester.pumpWidget(
    harness(
      SettingsPage(onBack: () {}),
      brightness: brightness,
      locale: locale,
    ),
  );
  await tester.pumpAndSettle();
}

/// A PIN is set and the settings are locked.
Future<void> lockSettings(TestEnv env, {String pin = '1234'}) async {
  await env.client.setSettingsPin(pin);
}

Future<void> typeInto(WidgetTester tester, Key key, String text) async {
  await tester.enterText(find.byKey(key), text);
  await tester.pump();
}

/// Presses the "done" key of the focused text field.
Future<void> submitField(WidgetTester tester) async {
  await tester.testTextInput.receiveAction(TextInputAction.done);
  await tester.pumpAndSettle();
}
