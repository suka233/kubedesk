import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/brand.dart';
import 'package:kubedesk_desktop/features/settings/settings_errors.dart';
import 'package:kubedesk_desktop/features/settings/unattended_background.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '../onboarding/_harness.dart';
import '_background_harness.dart';
import '_settings_harness.dart';

const _granted = SystemPermissionStatus(
  applicable: true,
  screenRecording: true,
  accessibility: true,
);

Finder _action(String kind) => find.byKey(ValueKey('wizard-action-$kind'));
Finder _key(String key) => find.byKey(ValueKey(key));

void main() {
  late LoginItem item;
  late TestEnv env;

  BackgroundClient client() => env.client as BackgroundClient;

  Future<void> open(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
    Brightness brightness = Brightness.light,
    Size size = const Size(940, 3000),
  }) async {
    item = LoginItem();
    env = await TestEnv.create(
      initial: settingsConfigured,
      createClient: (options) => BackgroundClient(options, item),
    );
    await pumpSettingsPage(tester, locale: locale, brightness: brightness, size: size);
    await tester.ensureVisible(_key('settings-unattended-open'));
    await tester.pumpAndSettle();
    await tester.tap(_key('settings-unattended-open'));
    await tester.pumpAndSettle();
  }

  Future<void> turnOn(WidgetTester tester) async {
    await tester.tap(_action('background'));
    await tester.pumpAndSettle();
  }

  group('before', () {
    testWidgets('says what the background item is for, in the words of the permission guide', (
      tester,
    ) async {
      await open(tester);
      expect(
        find.text(
          'Keeps this Mac reachable when the screen is locked or the ${Brand.productName} window is closed. Without it, nobody can connect then.',
        ),
        findsOneWidget,
      );
      expect(_action('background'), findsOneWidget);
      expect(_key('background-working'), findsNothing);
    });

    testWidgets('says it in Chinese', (tester) async {
      await open(tester, locale: const Locale('zh'));
      expect(
        find.text(
          '让这台 Mac 在锁屏、或你关掉 ${Brand.productName} 窗口后，对方也能连上来；不开的话，这些时候就连不上。',
        ),
        findsOneWidget,
      );
    });
  });

  group('turning it on', () {
    testWidgets('shows that it is working, then that it worked', (tester) async {
      await open(tester);
      client().hold = Completer<void>();
      await tester.tap(_action('background'));
      await tester.pump();
      expect(find.text('Turning on background running…'), findsOneWidget);
      // Nothing can be started twice while it runs.
      expect(tester.widget<OutlinedButton>(_action('background')).onPressed, isNull);
      expect(find.byType(CircularProgressIndicator), findsWidgets);

      client().hold!.complete();
      await tester.pumpAndSettle();
      expect(find.text('Turning on background running…'), findsNothing);
      expect(find.text('Background running is on'), findsOneWidget);
      expect(
        find.text(
          'People can still connect after the screen is locked or the ${Brand.productName} window is closed.',
        ),
        findsOneWidget,
      );
      expect(
        find.text('Next, turn on Screen Recording and Accessibility for the background agent.'),
        findsOneWidget,
      );
      expect(find.textContaining('On. This Mac stays reachable'), findsOneWidget);
      expect(_action('background'), findsNothing);
      expect(env.settings.value.launchAtLogin, isTrue);
    });

    testWidgets('has no next step when the permissions are on already', (tester) async {
      await open(tester);
      env.client.setSystemPermissions(_granted);
      await turnOn(tester);
      expect(find.text('Background running is on'), findsOneWidget);
      expect(find.textContaining('Next, turn on'), findsNothing);
    });

    testWidgets('says it in Chinese', (tester) async {
      await open(tester, locale: const Locale('zh'));
      await turnOn(tester);
      expect(find.text('后台运行已开启'), findsOneWidget);
      expect(find.text('接下来，请给后台代理开启屏幕录制和辅助功能。'), findsOneWidget);
    });

    testWidgets('going back from the PIN leaves things as they were', (tester) async {
      await open(tester);
      await lockSettings(env);
      await tester.tap(_action('background'));
      // The PIN field keeps its cursor blinking, so the page never settles while it is open.
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(env.settings.value.launchAtLogin, isFalse);
      expect(_key('background-working'), findsNothing);
      expect(_key('background-done'), findsNothing);
      expect(_key('background-failed'), findsNothing);
      expect(_action('background'), findsOneWidget);
    });

    testWidgets('a wrong PIN is told as such, not as a failure of the background item', (
      tester,
    ) async {
      await open(tester);
      client().failWith = const KdError(KdErrorCode.wrongPassword, 'wrong');
      await turnOn(tester);
      expect(find.text('That PIN is not correct'), findsOneWidget);
      expect(_key('background-failed'), findsNothing);
      expect(find.byKey(const ValueKey('background-details-toggle')), findsNothing);
    });
  });

  group('needs approval', () {
    testWidgets('says where to go and what to press, step by step', (tester) async {
      await open(tester);
      client().failWith = needsApproval(item);
      await turnOn(tester);
      expect(find.text('One more step: allow it in System Settings'), findsOneWidget);
      expect(
        find.text(
          'macOS needs you to approve this yourself before ${Brand.productName} can run in the background.',
        ),
        findsOneWidget,
      );
      expect(find.text('Choose “Open Login Items settings” below.'), findsOneWidget);
      expect(
        find.text(
          'Under General › Login Items & Extensions, turn on “${Brand.productName} Agent”.',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'Come back here. It checks again by itself, or choose “I’ve allowed it, check again”.',
        ),
        findsOneWidget,
      );
      expect(_key('background-approval-open'), findsOneWidget);
      expect(_key('background-approval-recheck'), findsOneWidget);
      // The two buttons of the note lead; the row's own one steps aside.
      expect(_action('background'), findsNothing);
      expect(_key('background-still-waiting'), findsNothing);
      expect(env.settings.value.launchAtLogin, isFalse);
    });

    testWidgets('says it in Chinese', (tester) async {
      await open(tester, locale: const Locale('zh'));
      client().failWith = needsApproval(item);
      await turnOn(tester);
      expect(find.text('还差一步：请在系统设置里允许'), findsOneWidget);
      expect(find.text('在「通用 › 登录项与扩展」里，打开「${Brand.productName} Agent」的开关。'), findsOneWidget);
      expect(find.text('打开登录项设置'), findsOneWidget);
      expect(find.text('我已允许，重新检查'), findsOneWidget);
    });

    testWidgets('opens the Login Items pane', (tester) async {
      await open(tester);
      client().failWith = needsApproval(item);
      await turnOn(tester);
      await tester.tap(_key('background-approval-open'));
      await tester.pumpAndSettle();
      expect(item.opened, 1);
      // Still waiting for the person to come back.
      expect(_key('background-approval'), findsOneWidget);
    });

    testWidgets('a check that finds it not allowed says so, and one that finds it allowed finishes', (
      tester,
    ) async {
      await open(tester);
      client().failWith = needsApproval(item);
      await turnOn(tester);

      await tester.tap(_key('background-approval-recheck'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Not allowed yet. Make sure the switch for “${Brand.productName} Agent” is on, then check again.',
        ),
        findsOneWidget,
      );
      expect(_key('background-approval'), findsOneWidget);

      client().failWith = null;
      await tester.tap(_key('background-approval-recheck'));
      await tester.pumpAndSettle();
      expect(_key('background-approval'), findsNothing);
      expect(find.text('Background running is on'), findsOneWidget);
      expect(env.settings.value.launchAtLogin, isTrue);
    });

    Future<void> comeBack(WidgetTester tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
    }

    testWidgets('checks by itself when the person comes back, and carries on if it was allowed', (
      tester,
    ) async {
      await open(tester);
      client().failWith = needsApproval(item);
      await turnOn(tester);

      // Back from System Settings with nothing changed: nothing happens, and no nagging.
      await comeBack(tester);
      expect(_key('background-approval'), findsOneWidget);
      expect(_key('background-still-waiting'), findsNothing);
      expect(env.settings.value.launchAtLogin, isFalse);

      // Allowed this time.
      item.registration = 'enabled';
      client().failWith = null;
      await comeBack(tester);
      expect(_key('background-approval'), findsNothing);
      expect(find.text('Background running is on'), findsOneWidget);
      expect(env.settings.value.launchAtLogin, isTrue);
    });

    testWidgets('coming back means nothing while no approval is asked for', (tester) async {
      await open(tester);
      item.registration = 'enabled';
      await comeBack(tester);
      expect(env.settings.value.launchAtLogin, isFalse);
      expect(_key('background-done'), findsNothing);
    });
  });

  group('needs a server', () {
    testWidgets('says what to do first', (tester) async {
      await open(tester);
      client().failWith = const HostServiceChangeException(
        HostServiceChangeResult.requiresTrustedServer(),
      );
      await turnOn(tester);
      expect(find.text('Connect to a trusted server first'), findsOneWidget);
      expect(
        find.text(
          'Background running needs the server you set up. In Settings, connect to the server and confirm you trust it, then come back and turn this on.',
        ),
        findsOneWidget,
      );
      // It can be tried again once that is done.
      expect(_action('background'), findsOneWidget);
    });
  });

  group('failed', () {
    final systemError = PlatformException(
      code: 'agent',
      message: 'Operation could not be completed',
      details: {'domain': 'BTMErrorDomain', 'code': -95},
    );

    testWidgets('says what happened and what to do, with the system words behind a click', (
      tester,
    ) async {
      await open(tester);
      client().failWith = HostServiceChangeException(HostServiceChangeResult.failed(systemError));
      await turnOn(tester);
      expect(find.text('Couldn’t turn on background running'), findsOneWidget);
      expect(
        find.text(
          'macOS didn’t accept the request, so background running is still off. Try again. If it keeps failing, open the technical details and send us a screenshot.',
        ),
        findsOneWidget,
      );
      expect(find.text('That didn’t work. Please try again.'), findsNothing);
      // The system's words are there, but out of the way.
      expect(find.text('Technical details'), findsOneWidget);
      expect(_key('background-details-text'), findsNothing);

      await tester.tap(_key('background-details-toggle'));
      await tester.pumpAndSettle();
      final text = tester.widget<SelectableText>(_key('background-details-text')).data;
      expect(text, 'Operation could not be completed\ndomain: BTMErrorDomain\ncode: -95');
      expect(_key('background-details-copy'), findsOneWidget);

      await tester.tap(_key('background-details-toggle'));
      await tester.pumpAndSettle();
      expect(_key('background-details-text'), findsNothing);
    });

    testWidgets('says it in Chinese', (tester) async {
      await open(tester, locale: const Locale('zh'));
      client().failWith = HostServiceChangeException(HostServiceChangeResult.failed(systemError));
      await turnOn(tester);
      expect(find.text('没能开启后台运行'), findsOneWidget);
      expect(
        find.text('macOS 没有接受这次请求，后台运行还没有开。可以先重试；如果一直失败，请展开技术细节，截图发给我们。'),
        findsOneWidget,
      );
      expect(find.text('技术细节'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('打开登录项设置'), findsOneWidget);
    });

    testWidgets('a failure that is not the system\'s says so and still has details', (
      tester,
    ) async {
      await open(tester);
      client().failWith = const HostServiceChangeException(
        HostServiceChangeResult.failed(KdError('agent', 'The agent did not answer')),
      );
      await turnOn(tester);
      expect(
        find.textContaining(
          'The background agent didn’t start, so background running is still off.',
        ),
        findsOneWidget,
      );
      await tester.tap(_key('background-details-toggle'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<SelectableText>(_key('background-details-text')).data,
        'agent: The agent did not answer',
      );
    });

    testWidgets('an error nobody expected is shown as a failure with its details, never bare', (
      tester,
    ) async {
      await open(tester);
      client().failWith = StateError('no helper');
      await turnOn(tester);
      expect(find.text('Couldn’t turn on background running'), findsOneWidget);
      expect(find.text('That didn’t work. Please try again.'), findsNothing);
      await tester.tap(_key('background-details-toggle'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<SelectableText>(_key('background-details-text')).data,
        'Bad state: no helper',
      );
    });

    testWidgets('can be tried again, and then it works', (tester) async {
      await open(tester);
      client().failWith = HostServiceChangeException(HostServiceChangeResult.failed(systemError));
      await turnOn(tester);
      // The retry button of the note leads; the row's own one steps aside.
      expect(_action('background'), findsNothing);
      client().failWith = null;
      await tester.tap(_key('background-retry'));
      await tester.pumpAndSettle();
      expect(_key('background-failed'), findsNothing);
      expect(find.text('Background running is on'), findsOneWidget);
      expect(env.settings.value.launchAtLogin, isTrue);
    });

    testWidgets('offers the Login Items pane, in case it was switched off there', (tester) async {
      await open(tester);
      client().failWith = HostServiceChangeException(HostServiceChangeResult.failed(systemError));
      await turnOn(tester);
      await tester.tap(_key('background-failed-open'));
      await tester.pumpAndSettle();
      expect(item.opened, 1);
    });
  });

  group('technical details', () {
    test('keep the system words, its error domain and its number', () {
      expect(
        technicalDetails(
          PlatformException(
            code: 'agent',
            message: 'Operation could not be completed',
            details: {'domain': 'ExampleService', 'code': 42},
          ),
        ),
        'Operation could not be completed\ndomain: ExampleService\ncode: 42',
      );
    });

    test('keep the code of an error that has no domain', () {
      expect(technicalDetails(PlatformException(code: 'agent', message: 'No')), 'No\ncode: agent');
      expect(technicalDetails(const KdError('network', 'Offline')), 'network: Offline');
      expect(technicalDetails(StateError('x')), 'Bad state: x');
    });

    test('tell the system from the rest', () {
      expect(
        isSystemError(PlatformException(code: 'a', details: {'domain': 'd', 'code': 1})),
        isTrue,
      );
      expect(isSystemError(PlatformException(code: 'a')), isFalse);
      expect(isSystemError(const KdError('a', 'b')), isFalse);
      expect(isSystemError(null), isFalse);
    });
  });

  group('looks', () {
    testWidgets('every state fits, in both languages and themes, in a narrow window', (
      tester,
    ) async {
      final states = <Object?>[
        null,
        needsApproval(LoginItem()),
        const HostServiceChangeException(HostServiceChangeResult.requiresTrustedServer()),
        HostServiceChangeException(
          HostServiceChangeResult.failed(
            PlatformException(
              code: 'agent',
              message: 'A long sentence from the system that goes on and on about what happened',
              details: {'domain': 'BTMErrorDomain', 'code': -95},
            ),
          ),
        ),
      ];
      for (final dark in [false, true]) {
        for (final locale in const [Locale('en'), Locale('zh')]) {
          for (final state in states) {
            await open(
              tester,
              locale: locale,
              brightness: dark ? Brightness.dark : Brightness.light,
              size: const Size(480, 9000),
            );
            client().failWith = state;
            await turnOn(tester);
            if (state is HostServiceChangeException &&
                state.result.status == HostServiceChangeStatus.failed) {
              await tester.tap(_key('background-details-toggle'));
              await tester.pumpAndSettle();
            }
            expect(tester.takeException(), isNull, reason: '$dark $locale $state');
            await tester.pumpWidget(const SizedBox.shrink());
          }
        }
      }
    });
  });

  group('the sentence of the settings page', () {
    Future<AppLocalizations> words(String language) =>
        AppLocalizations.delegate.load(Locale(language));

    test('names the login item and where it is, when approval is needed', () async {
      final l = await words('en');
      expect(
        hostServiceChangeText(l, HostServiceChangeResult.requiresApproval(() async {})),
        'One more step: in System Settings › General › Login Items & Extensions, turn on “${Brand.productName} Agent”, then come back and turn background running on again.',
      );
      final zh = await words('zh');
      expect(
        hostServiceChangeText(zh, HostServiceChangeResult.requiresApproval(() async {})),
        '还差一步：请在「系统设置 › 通用 › 登录项与扩展」里打开「${Brand.productName} Agent」，再回来重新开启后台运行。',
      );
    });

    test('keeps the system words, with their domain and number, after what happened', () async {
      final l = await words('en');
      expect(
        hostServiceChangeText(
          l,
          HostServiceChangeResult.failed(
            PlatformException(
              code: 'agent',
              message: 'Operation could not be completed',
              details: {'domain': 'ExampleService', 'code': 42},
            ),
          ),
        ),
        'Couldn’t turn on background running: Operation could not be completed (ExampleService 42)',
      );
    });

    test('asks for a trusted server first', () async {
      final l = await words('en');
      expect(
        hostServiceChangeText(l, const HostServiceChangeResult.requiresTrustedServer()),
        'Connect to a trusted server in Settings before turning on background running.',
      );
    });
  });
}
