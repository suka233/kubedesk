import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/brand.dart';
import 'package:kubedesk_desktop/features/onboarding/mac_permission_guide.dart';
import 'package:kubedesk_desktop/features/onboarding/onboarding_page.dart';
import 'package:kubedesk_desktop/features/onboarding/permission_guide.dart';
import 'package:kubedesk_desktop/windowing/workspace.dart';

import '_harness.dart';
import '_native_guide.dart';

/// The permission guide as it runs on a Mac: the state comes from the native side.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late FakeNativeGuide native;
  late TestEnv env;

  setUp(() async {
    native = FakeNativeGuide(binding.defaultBinaryMessenger);
    env = await TestEnv.create();
    await installIdleWorkspace();
  });
  tearDown(() => native.dispose());

  /// The pages loop an animation, so they never settle: let a moment pass instead.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pumpStep(
    WidgetTester tester, {
    Size size = const Size(940, 1400),
    Brightness brightness = Brightness.light,
    Locale locale = const Locale('en'),
  }) async {
    setTestSize(tester, size);
    await tester.pumpWidget(
      harness(
        OnboardingPage(startAtPermissions: true, onFinished: () {}),
        brightness: brightness,
        locale: locale,
      ),
    );
    await settle(tester);
  }

  Future<void> pumpGuide(
    WidgetTester tester, {
    bool forService = false,
    ValueChanged<bool>? onRestartPendingChanged,
    Size size = const Size(700, 1000),
    Brightness brightness = Brightness.light,
    Locale locale = const Locale('en'),
  }) async {
    setTestSize(tester, size);
    await tester.pumpWidget(
      harness(
        SingleChildScrollView(
          child: PermissionGuide(
            forService: forService,
            inOnboarding: !forService,
            onRestartPendingChanged: onRestartPendingChanged,
          ),
        ),
        brightness: brightness,
        locale: locale,
      ),
    );
    await settle(tester);
  }

  Future<void> leave(WidgetTester tester) => tester.pumpWidget(const SizedBox.shrink());

  Finder filled(String label) => find.widgetWithText(FilledButton, label);
  Finder outlined(String label) => find.widgetWithText(OutlinedButton, label);

  group('first-run step', () {
    testWidgets('offers both permissions and leads with the first one that is missing', (
      tester,
    ) async {
      await pumpStep(tester);
      expect(find.text('Screen recording'), findsOneWidget);
      expect(find.text('Accessibility'), findsOneWidget);
      expect(find.text('Not granted'), findsNWidgets(2));
      expect(filled('Open System Settings'), findsOneWidget);
      expect(outlined('Open System Settings'), findsOneWidget);
      // The step already says why; the page says what happens next.
      expect(
        find.text('Choose Open System Settings and a small guide appears beside the window.'),
        findsOneWidget,
      );
      expect(find.textContaining('Turn on both'), findsNothing);
      expect(native.called('getStatus').first.arguments, {'target': 'desktop'});
      await leave(tester);
    });

    testWidgets('starts the guide for the chosen permission and follows its phases', (
      tester,
    ) async {
      await pumpStep(tester);
      await tester.tap(outlined('Open System Settings'));
      await settle(tester);
      expect(native.called('start').single.arguments, {
        'page': 'onboarding',
        'permission': 'accessibility',
      });

      await native.push(
        PermissionGuidePhase.dragIntoList,
        permission: SystemPermission.accessibility,
        viewId: 9,
      );
      await settle(tester);
      expect(find.text('Waiting to turn on'), findsOneWidget);
      expect(find.text('Follow the guide beside System Settings.'), findsOneWidget);
      expect(outlined('Open again'), findsOneWidget);
      // The other permission stays available, and now leads.
      expect(filled('Open System Settings'), findsOneWidget);

      await native.push(
        PermissionGuidePhase.granted,
        permission: SystemPermission.accessibility,
        viewId: 9,
        withStatus: FakeNativeGuide.status(accessibility: true),
      );
      await settle(tester);
      expect(find.text('Granted'), findsOneWidget);
      expect(find.text('Waiting to turn on'), findsNothing);
      expect(find.text('Open again'), findsNothing);
      await leave(tester);
    });

    testWidgets('says so when System Settings was closed before the switch was turned on', (
      tester,
    ) async {
      await pumpStep(tester);
      await tester.tap(filled('Open System Settings'));
      await settle(tester);
      await native.push(PermissionGuidePhase.settingsClosed);
      await settle(tester);
      expect(
        find.text('System Settings was closed. Open it again when you are ready.'),
        findsOneWidget,
      );
      expect(find.text('Waiting to turn on'), findsNothing);
      expect(filled('Open System Settings'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('picks up a switch turned on while the page is open', (tester) async {
      await pumpStep(tester);
      native.desktop = FakeNativeGuide.status(screenRecording: true);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(find.text('Granted'), findsOneWidget);
      expect(find.text('Not granted'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('all granted: a done line and a Finish button', (tester) async {
      env.client.setSystemPermissions(
        const SystemPermissionStatus(applicable: true, screenRecording: true, accessibility: true),
      );
      native.desktop = FakeNativeGuide.status(screenRecording: true, accessibility: true);
      await pumpStep(tester);
      expect(find.text('All permissions are granted'), findsOneWidget);
      expect(find.text('Open System Settings'), findsNothing);
      expect(filled('Finish'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('a permission that waits for a reopen is not finished', (tester) async {
      env.client.setSystemPermissions(
        const SystemPermissionStatus(applicable: true, screenRecording: true, accessibility: true),
      );
      native.desktop = FakeNativeGuide.status(
        screenRecording: true,
        accessibility: true,
        screenRecordingNeedsRestart: true,
      );
      await pumpStep(tester);
      expect(find.text('All permissions are granted'), findsNothing);
      expect(find.text('Reopen to apply'), findsOneWidget);
      expect(filled('Reopen app'), findsOneWidget);
      expect(filled('Finish'), findsNothing);
      expect(outlined('Skip for now'), findsOneWidget);
      await leave(tester);
    });
  });

  group('what each permission is for', () {
    testWidgets('says what Screen recording does and what is lost without it', (tester) async {
      await pumpStep(tester);
      expect(find.text('Lets the other person see your screen.'), findsOneWidget);
      expect(
        find.text('Without it, they only see a black screen or your wallpaper.'),
        findsOneWidget,
      );
      await leave(tester);
    });

    testWidgets('says what Accessibility does and what is lost without it', (tester) async {
      await pumpStep(tester);
      expect(
        find.text(
          'Lets the other person use your mouse and keyboard to help you. Clicking and typing in a remote app depend on it too.',
        ),
        findsOneWidget,
      );
      expect(find.text('Without it, they can only watch, not control.'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('says the same in Chinese', (tester) async {
      await pumpStep(tester, locale: const Locale('zh'));
      expect(find.text('让对方看到你的屏幕。'), findsOneWidget);
      expect(find.text('不开的话，对方只能看到黑屏或壁纸。'), findsOneWidget);
      expect(find.text('让对方用鼠标、键盘帮你操作；在远程应用里点按钮、输入文字，也靠它。'), findsOneWidget);
      expect(find.text('不开的话，对方只能看，不能操作。'), findsOneWidget);
      expect(find.text('没有你的密码或批准，别人连不上这台 Mac。'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('stops saying what is lost for a permission that is on', (tester) async {
      native.desktop = FakeNativeGuide.status(screenRecording: true);
      await pumpStep(tester);
      expect(find.text('Lets the other person see your screen.'), findsOneWidget);
      expect(find.textContaining('black screen'), findsNothing);
      expect(find.text('Without it, they can only watch, not control.'), findsOneWidget);

      // Also while it waits for the app to reopen.
      native.desktop = FakeNativeGuide.status(
        screenRecording: true,
        accessibility: true,
        accessibilityNeedsRestart: true,
      );
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(find.textContaining('Without it'), findsNothing);
      await leave(tester);
    });

    testWidgets('reassures that nobody gets in by these permissions alone', (tester) async {
      await pumpStep(tester);
      expect(
        find.text('Nobody can connect without your password or your approval.'),
        findsOneWidget,
      );
      // It stays once everything is on, as the last word of the page.
      native.desktop = FakeNativeGuide.status(screenRecording: true, accessibility: true);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(
        find.text('Nobody can connect without your password or your approval.'),
        findsOneWidget,
      );
      await leave(tester);
    });

    testWidgets('is left out while the app has to be moved first', (tester) async {
      native.desktop = FakeNativeGuide.status(location: 'mountedVolume', canInstall: true);
      await pumpStep(tester);
      expect(find.textContaining('Nobody can connect'), findsNothing);
      await leave(tester);
    });

    Future<void> openDialog(WidgetTester tester, {required bool forService}) async {
      setTestSize(tester, const Size(900, 1000));
      await tester.pumpWidget(
        harness(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showPermissionGuideDialog(context, forService: forService),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await settle(tester);
    }

    testWidgets('the app dialog does not talk about a second round of permissions', (
      tester,
    ) async {
      await openDialog(tester, forService: false);
      expect(find.text('Why ask for permissions again?'), findsNothing);
      expect(find.textContaining('Lets the other person see your screen.'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('the agent dialog explains why it asks again and what it is for', (tester) async {
      await openDialog(tester, forService: true);
      expect(find.text('Why ask for permissions again?'), findsOneWidget);
      expect(
        find.text(
          'The background agent is a separate small program, so the system treats it as another app and asks again. It keeps this Mac reachable when the screen is locked or the ${Brand.productName} window is closed. Without it, nobody can connect then.',
        ),
        findsOneWidget,
      );
      expect(
        find.text('In the System Settings list it is called “${Brand.productName} Agent”.'),
        findsOneWidget,
      );
      // Each permission is explained there as well.
      expect(find.text('Lets the other person see your screen.'), findsOneWidget);
      expect(find.text('Without it, they can only watch, not control.'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('the agent dialog explains it in Chinese', (tester) async {
      setTestSize(tester, const Size(900, 1000));
      await tester.pumpWidget(
        harness(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showPermissionGuideDialog(context, forService: true),
              child: const Text('open'),
            ),
          ),
          locale: const Locale('zh'),
        ),
      );
      await tester.tap(find.text('open'));
      await settle(tester);
      expect(find.text('为什么要再授权一次？'), findsOneWidget);
      expect(
        find.text(
          '后台代理是一个单独的小程序，系统把它当作另一个 App，所以要再授权一次。它让这台 Mac 在锁屏、或你关掉 ${Brand.productName} 窗口后，对方也能连上来；不开的话，这些时候就连不上。',
        ),
        findsOneWidget,
      );
      await leave(tester);
    });
  });

  group('reopen', () {
    testWidgets('waits behind the permission that is still missing', (tester) async {
      var pending = false;
      native.desktop = FakeNativeGuide.status(
        screenRecording: true,
        screenRecordingNeedsRestart: true,
      );
      await pumpGuide(tester, onRestartPendingChanged: (value) => pending = value);
      expect(pending, isTrue);
      expect(find.text('Reopen to apply'), findsOneWidget);
      expect(find.text('Reopen the app to apply this permission.'), findsOneWidget);
      expect(outlined('Reopen app'), findsOneWidget);
      expect(filled('Open System Settings'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('leads once nothing is missing, and quits and restores the same page', (
      tester,
    ) async {
      native.desktop = FakeNativeGuide.status(
        screenRecording: true,
        accessibility: true,
        screenRecordingNeedsRestart: true,
      );
      await pumpGuide(tester);
      expect(filled('Reopen app'), findsOneWidget);
      await tester.tap(filled('Reopen app'));
      await settle(tester);
      expect(native.called('restartAndResume').single.arguments, {
        'page': 'onboarding',
        'permission': 'screenRecording',
      });
      expect(native.called('start'), isEmpty);
      await leave(tester);
    });

    testWidgets('does not quit while a session is running', (tester) async {
      Workspace.instance.hostSessionCount = () => 1;
      native.desktop = FakeNativeGuide.status(
        screenRecording: true,
        accessibility: true,
        accessibilityNeedsRestart: true,
      );
      await pumpGuide(tester);
      await tester.tap(filled('Reopen app'));
      await settle(tester);
      expect(find.text('End the active sessions and try again.'), findsOneWidget);
      expect(native.called('restartAndResume'), isEmpty);
      await leave(tester);
    });

    testWidgets('tells when the native side no longer needs a reopen, and checks again', (
      tester,
    ) async {
      native.desktop = FakeNativeGuide.status(
        screenRecording: true,
        accessibility: true,
        screenRecordingNeedsRestart: true,
      );
      await pumpGuide(tester);
      native.desktop = FakeNativeGuide.status(screenRecording: true, accessibility: true);
      native.restartError = PlatformException(code: 'restartUnavailable');
      await tester.tap(filled('Reopen app'));
      await settle(tester);
      expect(find.text('Nothing needs a reopen right now.'), findsOneWidget);
      expect(find.text('Reopen to apply'), findsNothing);
      expect(find.text('Granted'), findsNWidgets(2));
      await leave(tester);
    });
  });

  group('run from a disk image', () {
    testWidgets('offers to copy the app to Applications before anything else', (tester) async {
      native.desktop = FakeNativeGuide.status(location: 'mountedVolume', canInstall: true);
      await pumpStep(tester);
      expect(find.text('Move ${Brand.productName} to Applications first'), findsOneWidget);
      expect(
        find.text(
          "Permissions follow the app's location. We will copy it to Applications and reopen it from there.",
        ),
        findsOneWidget,
      );
      expect(filled('Copy to Applications & Open'), findsOneWidget);
      // The steps are shown, but wait for the move.
      expect(find.text('Not granted'), findsNWidgets(2));
      for (final button in tester.widgetList<OutlinedButton>(
        find.widgetWithText(OutlinedButton, 'Open System Settings'),
      )) {
        expect(button.onPressed, isNull);
      }
      expect(find.byType(FilledButton).evaluate().length, 1);
      expect(
        find.text('Choose Open System Settings and a small guide appears beside the window.'),
        findsNothing,
      );

      await tester.tap(filled('Copy to Applications & Open'));
      await settle(tester);
      expect(native.called('installAndRelaunch').single.arguments, {
        'page': 'onboarding',
        'permission': 'screenRecording',
      });
      expect(native.called('start'), isEmpty);
      await leave(tester);
    });

    testWidgets('sends to Finder when the copy cannot be made by the app', (tester) async {
      native.desktop = FakeNativeGuide.status(location: 'mountedVolume');
      await pumpStep(tester);
      expect(
        find.text(
          'In Finder, drag ${Brand.productName} from the disk image into Applications, then open it from there.',
        ),
        findsOneWidget,
      );
      expect(find.text('Copy to Applications & Open'), findsNothing);
      await leave(tester);
    });

    testWidgets('asks to move a quarantined copy in Finder', (tester) async {
      native.desktop = FakeNativeGuide.status(location: 'translocated', canInstall: true);
      await pumpStep(tester);
      expect(
        find.text(
          'Quit ${Brand.productName}. In Finder, drag the original app into Applications, then open it from there.',
        ),
        findsOneWidget,
      );
      expect(find.text('Copy to Applications & Open'), findsNothing);
      await leave(tester);
    });

    testWidgets('shows up as soon as the native side asks for it', (tester) async {
      await pumpStep(tester);
      expect(find.textContaining('to Applications first'), findsNothing);
      await tester.tap(filled('Open System Settings'));
      await settle(tester);
      await native.push(
        PermissionGuidePhase.installRequired,
        location: 'mountedVolume',
        canInstall: true,
      );
      await settle(tester);
      expect(find.text('Move ${Brand.productName} to Applications first'), findsOneWidget);
      expect(filled('Copy to Applications & Open'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('does not copy while a session is running', (tester) async {
      Workspace.instance.hostSessionCount = () => 1;
      native.desktop = FakeNativeGuide.status(location: 'mountedVolume', canInstall: true);
      await pumpStep(tester);
      await tester.tap(filled('Copy to Applications & Open'));
      await settle(tester);
      expect(find.text('End the active sessions and try again.'), findsOneWidget);
      expect(native.called('installAndRelaunch'), isEmpty);
      await leave(tester);
    });

    testWidgets('the agent dialog copies the app and comes back to the same dialog', (
      tester,
    ) async {
      native.agent = FakeNativeGuide.status(location: 'mountedVolume', canInstall: true);
      setTestSize(tester, const Size(900, 1000));
      await tester.pumpWidget(
        harness(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showPermissionGuideDialog(context, forService: true),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await settle(tester);
      expect(find.text('Move ${Brand.productName} to Applications first'), findsOneWidget);
      expect(
        find.text('The background agent lives inside ${Brand.productName}, so it moves with it.'),
        findsOneWidget,
      );
      for (final button in tester.widgetList<OutlinedButton>(
        find.widgetWithText(OutlinedButton, 'Open System Settings'),
      )) {
        expect(button.onPressed, isNull);
      }

      await tester.tap(filled('Copy to Applications & Open'));
      await settle(tester);
      // The page that is restored after the copy is the agent dialog, not the first-run step.
      expect(native.called('installAndRelaunch').single.arguments, {
        'page': 'agentDialog',
        'permission': 'screenRecording',
      });
      expect(native.called('start'), isEmpty);
      await leave(tester);
    });

    testWidgets('the app itself does not mention the agent', (tester) async {
      native.desktop = FakeNativeGuide.status(location: 'mountedVolume', canInstall: true);
      await pumpStep(tester);
      expect(find.textContaining('background agent'), findsNothing);
      await leave(tester);
    });

    testWidgets('fits a narrow window', (tester) async {
      native.desktop = FakeNativeGuide.status(location: 'mountedVolume', canInstall: true);
      await pumpGuide(tester, size: const Size(420, 1200));
      expect(tester.takeException(), isNull);
      expect(find.text('Copy to Applications & Open'), findsOneWidget);
      await leave(tester);
    });
  });

  group('background agent', () {
    testWidgets('asks about the agent and starts the guide for it', (tester) async {
      native.agent = FakeNativeGuide.status(accessibility: true);
      setTestSize(tester, const Size(900, 900));
      await tester.pumpWidget(
        harness(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showPermissionGuideDialog(context, forService: true),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await settle(tester);
      expect(find.text('Background agent permissions'), findsOneWidget);
      expect(find.textContaining('${Brand.productName} Agent'), findsOneWidget);
      expect(find.text('Granted'), findsOneWidget);
      expect(native.called('getStatus').first.arguments, {'target': 'agent'});

      await tester.tap(filled('Open System Settings'));
      await settle(tester);
      expect(native.called('start').single.arguments, {
        'page': 'agentDialog',
        'permission': 'screenRecording',
      });
      await native.push(
        PermissionGuidePhase.dragIntoList,
        page: PermissionGuidePage.agentDialog,
        viewId: 4,
      );
      await settle(tester);
      expect(find.text('Waiting to turn on'), findsOneWidget);
      await leave(tester);
    });

    testWidgets('the app dialog keeps its own title', (tester) async {
      setTestSize(tester, const Size(900, 900));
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
      await settle(tester);
      expect(find.text('System permissions'), findsOneWidget);
      expect(
        find.textContaining('Turn on both for ${Brand.productName} so others'),
        findsOneWidget,
      );
      await tester.tap(find.text('Done'));
      await settle(tester);
      expect(find.text('System permissions'), findsNothing);
      await leave(tester);
    });
  });

  group('errors', () {
    testWidgets('says that System Settings is still opening', (tester) async {
      native.startError = PlatformException(code: 'guideBusy', message: 'Opening.');
      await pumpStep(tester);
      await tester.tap(filled('Open System Settings'));
      await settle(tester);
      expect(find.text('System Settings is still opening. Try again in a moment.'), findsOneWidget);
      expect(find.textContaining('PlatformException'), findsNothing);
      // The button works again.
      native.startError = null;
      await tester.tap(filled('Open System Settings'));
      await settle(tester);
      expect(find.textContaining('still opening'), findsNothing);
      await leave(tester);
    });

    testWidgets('a failed start shows a message of the app and the detail below it', (
      tester,
    ) async {
      await pumpStep(tester);
      await tester.tap(filled('Open System Settings'));
      await settle(tester);
      await native.push(PermissionGuidePhase.failed, message: 'Detail from the system');
      await settle(tester);
      expect(find.text('Could not open System Settings. Try again.'), findsOneWidget);
      expect(find.text('Detail from the system'), findsOneWidget);
      await leave(tester);
    });
  });

  group('looks', () {
    for (final dark in [false, true]) {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        testWidgets('every state fits in ${dark ? 'dark' : 'light'} ${locale.languageCode}', (
          tester,
        ) async {
          final states = [
            FakeNativeGuide.status(),
            FakeNativeGuide.status(screenRecording: true, screenRecordingNeedsRestart: true),
            FakeNativeGuide.status(
              screenRecording: true,
              accessibility: true,
              accessibilityNeedsRestart: true,
            ),
            FakeNativeGuide.status(screenRecording: true, accessibility: true),
            FakeNativeGuide.status(location: 'mountedVolume', canInstall: true),
            FakeNativeGuide.status(location: 'translocated'),
          ];
          for (final status in states) {
            native.desktop = status;
            await pumpStep(
              tester,
              size: const Size(940, 560),
              brightness: dark ? Brightness.dark : Brightness.light,
              locale: locale,
            );
            expect(tester.takeException(), isNull, reason: '$status');
            await leave(tester);
          }
        });
      }
    }

    testWidgets('speaks Chinese', (tester) async {
      native.desktop = FakeNativeGuide.status(
        screenRecording: true,
        screenRecordingNeedsRestart: true,
      );
      await pumpGuide(tester, locale: const Locale('zh'));
      expect(find.text('重开后生效'), findsOneWidget);
      expect(find.text('重新打开应用'), findsOneWidget);
      expect(find.text('打开系统设置'), findsOneWidget);
      await tester.tap(find.text('打开系统设置'));
      await settle(tester);
      await native.push(
        PermissionGuidePhase.enableToggle,
        permission: SystemPermission.accessibility,
        viewId: 3,
      );
      await settle(tester);
      expect(find.text('等待开启'), findsOneWidget);
      expect(find.text('再次打开设置'), findsOneWidget);
      await leave(tester);
    });
  });
}
