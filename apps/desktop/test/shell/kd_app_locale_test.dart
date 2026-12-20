import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/shell/kd_app.dart';

import '../features/onboarding/_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<Locale> pump(
    WidgetTester tester, {
    required List<Locale> system,
    LanguageSetting chosen = LanguageSetting.system,
  }) async {
    final env = await TestEnv.create(initial: AppSettings(language: chosen));
    addTearDown(env.settings.dispose);
    tester.platformDispatcher.localesTestValue = system;
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    late BuildContext inside;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      KdApp(
        home: Builder(
          builder: (context) {
            inside = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    return Localizations.localeOf(inside);
  }

  testWidgets('follows a Chinese or English system', (tester) async {
    expect(await pump(tester, system: const [Locale('zh', 'CN')]), const Locale('zh'));
    expect(await pump(tester, system: const [Locale('zh', 'TW')]), const Locale('zh'));
    expect(await pump(tester, system: const [Locale('en', 'GB')]), const Locale('en'));
  });

  testWidgets('falls back to English for any other language', (tester) async {
    expect(await pump(tester, system: const [Locale('de', 'DE')]), const Locale('en'));
    expect(await pump(tester, system: const [Locale('ja')]), const Locale('en'));
    // What a Linux system with the C locale reports.
    expect(await pump(tester, system: const [Locale('C')]), const Locale('en'));
  });

  testWidgets('the language chosen in the settings wins', (tester) async {
    expect(
      await pump(tester, system: const [Locale('de')], chosen: LanguageSetting.zh),
      const Locale('zh'),
    );
  });
}
