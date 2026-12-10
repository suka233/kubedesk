import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/onboarding/onboarding_page.dart';
import 'package:kubedesk_desktop/features/onboarding/permission_guide.dart';

import '_harness.dart';

Future<void> _pumpWizard(
  WidgetTester tester, {
  VoidCallback? onFinished,
  VoidCallback? onSkip,
  // Tests render with a wide placeholder font, so the default surface is tall.
  Size size = const Size(940, 1600),
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
}) async {
  setTestSize(tester, size);
  await tester.pumpWidget(
    harness(
      OnboardingPage(onFinished: onFinished ?? () {}, onSkip: onSkip),
      brightness: brightness,
      locale: locale,
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _trustExample(WidgetTester tester) async {
  await tester.enterText(find.byType(TextField), 'example.com');
  await tester.pump();
  await tester.tap(find.text('Check server'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Trust and continue'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('shows the welcome header and a two-step indicator without a permission step', (
    tester,
  ) async {
    await TestEnv.create(platform: DevicePlatform.windows);
    await _pumpWizard(tester);
    expect(find.text('Welcome to KubeDesk Dev'), findsOneWidget);
    expect(find.text('Server'), findsOneWidget);
    expect(find.text('Verify'), findsOneWidget);
    expect(find.text('Permissions'), findsNothing);
  });

  testWidgets('the first step says what the default server sees, and links to the notice', (
    tester,
  ) async {
    await TestEnv.create(platform: DevicePlatform.windows);
    await _pumpWizard(tester);
    final note = find.byKey(const ValueKey('server-privacy-note'));
    expect(note, findsOneWidget);
    expect(find.byKey(const ValueKey('privacy-link')), findsOneWidget);
    expect(find.text('Privacy notice', findRichText: true), findsOneWidget);
    // It belongs to the address step only.
    await tester.enterText(find.byType(TextField), 'example.com');
    await tester.pump();
    await tester.tap(find.text('Check server'));
    await tester.pumpAndSettle();
    expect(note, findsNothing);
  });

  testWidgets('on a system without manual permissions finishing happens right after trust', (
    tester,
  ) async {
    await TestEnv.create(platform: DevicePlatform.windows);
    var finished = 0;
    await _pumpWizard(tester, onFinished: () => finished++);
    await _trustExample(tester);
    expect(finished, 1);
    expect(find.text('Screen recording'), findsNothing);
  });

  testWidgets('a Linux desktop has no permission step, whatever the system reports', (
    tester,
  ) async {
    final env = await TestEnv.create(platform: DevicePlatform.linux);
    env.client.setSystemPermissions(const SystemPermissionStatus(applicable: true));
    var finished = 0;
    await _pumpWizard(tester, onFinished: () => finished++);
    expect(find.text('Permissions'), findsNothing);
    await _trustExample(tester);
    expect(finished, 1);
    expect(find.text('Screen recording'), findsNothing);
  });

  testWidgets('with every permission already granted the wizard finishes after trust', (
    tester,
  ) async {
    final env = await TestEnv.create();
    env.client.setSystemPermissions(
      const SystemPermissionStatus(applicable: true, screenRecording: true, accessibility: true),
    );
    var finished = 0;
    await _pumpWizard(tester, onFinished: () => finished++);
    expect(find.text('Permissions'), findsNothing);
    await _trustExample(tester);
    expect(finished, 1);
  });

  testWidgets('missing macOS permissions add a third step that follows the live status', (
    tester,
  ) async {
    final env = await TestEnv.create();
    var finished = 0;
    await _pumpWizard(tester, onFinished: () => finished++);
    expect(find.text('Permissions'), findsOneWidget);

    await _trustExample(tester);
    expect(finished, 0);
    expect(find.text('Screen recording'), findsOneWidget);
    expect(find.text('Accessibility'), findsOneWidget);
    expect(find.text('Not granted'), findsNWidgets(2));
    expect(find.text('Skip for now'), findsOneWidget);
    expect(find.text('Finish'), findsNothing);

    env.client.toggleSystemPermission(SystemPermission.screenRecording);
    await tester.pumpAndSettle();
    expect(find.text('Granted'), findsOneWidget);
    expect(find.text('Not granted'), findsOneWidget);
    expect(find.text('Skip for now'), findsOneWidget);

    env.client.toggleSystemPermission(SystemPermission.accessibility);
    await tester.pumpAndSettle();
    expect(find.text('Granted'), findsNWidgets(2));
    expect(find.text('All permissions are granted'), findsOneWidget);
    // The step stays even though nothing is missing any more.
    expect(find.text('Permissions'), findsOneWidget);
    expect(find.text('Finish'), findsOneWidget);

    await tester.tap(find.text('Finish'));
    expect(finished, 1);
  });

  testWidgets('skipping the permission step still finishes', (tester) async {
    await TestEnv.create();
    var finished = 0;
    await _pumpWizard(tester, onFinished: () => finished++);
    await _trustExample(tester);
    await tester.tap(find.text('Skip for now'));
    expect(finished, 1);
  });

  testWidgets('Open System Settings records the page and shows the restart hint', (tester) async {
    final env = await TestEnv.create();
    await _pumpWizard(tester);
    await _trustExample(tester);

    final restartHint = find.textContaining('The background agent restarts automatically.');
    expect(restartHint, findsNothing);
    await tester.tap(find.text('Open System Settings').first);
    await tester.pump();
    expect(env.client.lastOpenedSettingsPage, SystemPermission.screenRecording);
    expect(restartHint, findsOneWidget);

    await tester.tap(find.text('Open System Settings').last);
    await tester.pump();
    expect(env.client.lastOpenedSettingsPage, SystemPermission.accessibility);
  });

  testWidgets('Check again reads the permissions from the client', (tester) async {
    final env = await TestEnv.create();
    await _pumpWizard(tester);
    await _trustExample(tester);
    // Change the state without the stream noticing, as a restart would.
    env.client.setSystemPermissions(
      const SystemPermissionStatus(applicable: true, screenRecording: true),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Check again'));
    await tester.pumpAndSettle();
    expect(find.text('Granted'), findsOneWidget);
  });

  testWidgets('"Set up later" shows only on the server step', (tester) async {
    await TestEnv.create();
    var skipped = 0;
    await _pumpWizard(tester, onSkip: () => skipped++);
    expect(find.text('Set up later'), findsOneWidget);
    await tester.tap(find.text('Set up later'));
    expect(skipped, 1);

    await _trustExample(tester);
    expect(find.text('Set up later'), findsNothing);
  });

  testWidgets('without onSkip there is no skip button', (tester) async {
    await TestEnv.create();
    await _pumpWizard(tester);
    expect(find.text('Set up later'), findsNothing);
  });

  for (final dark in [false, true]) {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('fits the minimum window in ${dark ? 'dark' : 'light'} ${locale.languageCode}', (
        tester,
      ) async {
        await TestEnv.create();
        await _pumpWizard(
          tester,
          size: const Size(940, 560),
          brightness: dark ? Brightness.dark : Brightness.light,
          locale: locale,
        );
        expect(tester.takeException(), isNull);
        expect(find.byType(OnboardingPage), findsOneWidget);
      });
    }
  }

  testWidgets('the http warning view scrolls instead of overflowing at 940x520', (tester) async {
    await TestEnv.create();
    await _pumpWizard(tester, size: const Size(940, 520));
    await tester.enterText(find.byType(TextField), 'http://192.0.2.10');
    await tester.pump();
    await tester.tap(find.text('Check server'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('This address uses plain http'), findsOneWidget);
  });

  group('PermissionGuide', () {
    testWidgets('shows a neutral note where no permissions are needed', (tester) async {
      await TestEnv.create(platform: DevicePlatform.windows);
      setTestSize(tester, const Size(600, 500));
      await tester.pumpWidget(harness(const PermissionGuide()));
      await tester.pumpAndSettle();
      expect(find.text('No extra permissions are needed'), findsOneWidget);
      expect(find.text('Open System Settings'), findsNothing);
    });

    testWidgets('the dialog hosts the guide and closes with Done', (tester) async {
      await TestEnv.create();
      setTestSize(tester, const Size(900, 800));
      await tester.pumpWidget(
        harness(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showPermissionGuideDialog(context),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('System permissions'), findsOneWidget);
      expect(find.text('Screen recording'), findsOneWidget);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('System permissions'), findsNothing);
    });

    testWidgets('renders in Chinese and dark mode', (tester) async {
      await TestEnv.create();
      setTestSize(tester, const Size(600, 700));
      await tester.pumpWidget(
        harness(
          const SingleChildScrollView(child: PermissionGuide()),
          brightness: Brightness.dark,
          locale: const Locale('zh'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('屏幕录制'), findsOneWidget);
      expect(find.text('辅助功能'), findsOneWidget);
      expect(find.text('打开系统设置'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  });
}
