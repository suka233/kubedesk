import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/session/open_sessions.dart';
import 'package:kubedesk_mobile/shell/kd_app.dart';
import 'package:kubedesk_mobile/shell/mobile_prefs.dart';
import 'package:kubedesk_mobile/shell/settings_controller.dart';

/// A server address so that tests start past the first-run flow.
const kTestServer = 'https://rd.example.com';

/// Typical phone: 390 x 844 logical pixels.
const kPhone = Size(390, 844);

/// Narrow phone in landscape.
const kPhoneLandscape = Size(844, 390);

/// Small phone: 320 x 640.
const kSmallPhone = Size(320, 640);

/// Creates the mock client and the process-wide controllers the way
/// `main()` does, and shows [home] inside the real [KdApp] (theme, language,
/// localisation delegates).
///
/// Every timer of the mock is off. Returns the client so the test can script
/// it and inspect what it received. [account] is the mock account that is
/// signed in at the start (none when null); [createClient] builds a subclass
/// of the mock instead.
Future<MockKubeDeskClient> pumpMobileApp(
  WidgetTester tester,
  Widget home, {
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
  DevicePlatform platform = DevicePlatform.android,
  Size size = kPhone,
  double devicePixelRatio = 3,
  double textScale = 1,
  bool settle = true,
  GlobalKey<NavigatorState>? navigatorKey,
  MobilePrefs? prefs,
  String? account = MockAccounts.plain,
  MockKubeDeskClient Function(MockOptions options)? createClient,
}) async {
  tester.view
    ..physicalSize = size * devicePixelRatio
    ..devicePixelRatio = devicePixelRatio;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(() {
    tester.view.reset();
    tester.platformDispatcher.clearTextScaleFactorTestValue();
  });

  final options = MockOptions.test(
    platform: platform,
    initialSettings: settings,
    initialAccount: account,
  );
  final client = createClient?.call(options) ?? MockKubeDeskClient(options: options);
  KubeDeskClient.instance = client;
  await client.start(dataDir: 'unused');
  SettingsController.instance = SettingsController(client);
  await SettingsController.instance.load();
  MobilePrefs.instance = prefs ?? MobilePrefs();
  OpenSessions.instance = OpenSessions();

  await tester.pumpWidget(KdApp(home: home, navigatorKey: navigatorKey, casts: client.cast));
  if (settle) await tester.pumpAndSettle();
  return client;
}

/// Brings the mock to the state of an administrator who turned two-step verification on during a
/// session that did not use a code: signed in as [MockAccounts.untrustedAdmin], the account has
/// it on, and the session still does not count for administrator sign-ins.
Future<void> turnOnTwoStepKeepingSession(MockKubeDeskClient client) async {
  client.signedInAccount = MockAccounts.untrustedAdmin;
  await client.totpSetup();
  await client.totpEnable(MockAccounts.totpCode);
}
