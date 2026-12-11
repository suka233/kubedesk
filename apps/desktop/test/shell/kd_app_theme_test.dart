import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/shell/kd_app.dart';

import '../features/onboarding/_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<Brightness> pump(
    WidgetTester tester, {
    required ThemeSetting chosen,
    required Brightness system,
    required bool followSystemTheme,
  }) async {
    final env = await TestEnv.create(initial: AppSettings(theme: chosen));
    addTearDown(env.settings.dispose);
    tester.platformDispatcher.platformBrightnessTestValue = system;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    late BuildContext inside;
    // A new tree each time, or the theme would fade from the one before.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      KdApp(
        followSystemTheme: followSystemTheme,
        home: Builder(
          builder: (context) {
            inside = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    return inside.kd.brightness;
  }

  testWidgets('follows the theme chosen in the settings', (tester) async {
    expect(
      await pump(
        tester,
        chosen: ThemeSetting.dark,
        system: Brightness.light,
        followSystemTheme: false,
      ),
      Brightness.dark,
    );
    expect(
      await pump(
        tester,
        chosen: ThemeSetting.light,
        system: Brightness.dark,
        followSystemTheme: false,
      ),
      Brightness.light,
    );
  });

  testWidgets('can follow the system instead, whatever the settings say', (tester) async {
    expect(
      await pump(
        tester,
        chosen: ThemeSetting.dark,
        system: Brightness.light,
        followSystemTheme: true,
      ),
      Brightness.light,
    );
    expect(
      await pump(
        tester,
        chosen: ThemeSetting.light,
        system: Brightness.dark,
        followSystemTheme: true,
      ),
      Brightness.dark,
    );
  });
}
