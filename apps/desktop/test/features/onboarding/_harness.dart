import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';
import 'package:kubedesk_desktop/shell/settings_controller.dart';

/// A mock client and a settings controller wired up as the app does.
class TestEnv {
  TestEnv._(this.client, this.settings);

  final MockKubeDeskClient client;
  final SettingsController settings;

  /// Creates the environment and installs it as the process-wide instances.
  static Future<TestEnv> create({
    DevicePlatform platform = DevicePlatform.macos,
    AppSettings initial = const AppSettings(),
    MockKubeDeskClient Function(MockOptions options)? createClient,
  }) async {
    final options = MockOptions.test(platform: platform, initialSettings: initial);
    final client = createClient?.call(options) ?? MockKubeDeskClient(options: options);
    KubeDeskClient.instance = client;
    await client.start(dataDir: 'test');
    final settings = SettingsController(client);
    SettingsController.instance = settings;
    await settings.load();
    return TestEnv._(client, settings);
  }
}

/// Hosts [child] with the real theme and localisations.
Widget harness(
  Widget child, {
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: KdTheme.light(),
    darkTheme: KdTheme.dark(),
    themeMode: brightness == Brightness.dark ? ThemeMode.dark : ThemeMode.light,
    locale: locale,
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    home: Scaffold(body: child),
  );
}

/// Sets the logical window size of a widget test.
void setTestSize(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}
