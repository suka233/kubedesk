import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/nearby/nearby_page.dart';
import 'package:kubedesk_desktop/features/nearby/second_screen_dialogs.dart';
import 'package:kubedesk_desktop/features/nearby/second_screen_texts.dart';
import 'package:kubedesk_desktop/features/settings/settings_page.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '_cast_fakes.dart';
import '_nearby_env.dart';
import '_second_fakes.dart';

const _tablet = 'tablet';

Future<NearbyEnv> _page(
  WidgetTester tester, {
  FakeSecondScreen? second,
  FakeCast? cast,
  Size size = const Size(1180, 1100),
}) async {
  final env = await NearbyEnv.create(tester, second: second ?? FakeSecondScreen(), cast: cast);
  await pumpNearby(tester, NearbyPage(onBack: () {}), size: size);
  return env;
}

Finder _inDialog(Finder finder) => find.descendant(of: find.byType(Dialog), matching: finder);

Future<void> _openUse(WidgetTester tester, String id) async {
  final row = find.byKey(ValueKey('second-target-$id'));
  await tester.ensureVisible(row);
  await tester.pump();
  await tester.tap(
    find.descendant(of: row, matching: find.bySubtype<ButtonStyleButton>()),
  );
  await flush(tester);
  await tester.pump(const Duration(milliseconds: 300));
}

/// Opens the dialog for the tablet, starts it and answers: the dialog is on its live view.
Future<(FakeSecondScreen, SecondScreenSession)> _openLive(WidgetTester tester) async {
  final fake = FakeSecondScreen();
  await _page(tester, second: fake);
  await _openUse(tester, _tablet);
  await tester.tap(find.byKey(const ValueKey('second-use-start')));
  await flush(tester);
  final session = fake.connect();
  await flush(tester);
  await tester.pump(const Duration(milliseconds: 300));
  expect(_inDialog(find.text('Kitchen Tablet is now a second screen')), findsOneWidget);
  return (fake, session);
}

void main() {
  group('what this computer can host', () {
    testWidgets('lists the devices that could be a second screen when it can host', (tester) async {
      await _page(tester);
      expect(find.byKey(const ValueKey('second-host-support')), findsNothing);
      expect(find.text('Use another device as a second screen'), findsOneWidget);
      for (final id in ['living-room', _tablet, 'studio', 'office']) {
        expect(find.byKey(ValueKey('second-target-$id')), findsOneWidget);
      }
      expect(find.byKey(const ValueKey('second-open')), findsOneWidget);
    });

    const reasons = <String, (String, bool)>{
      'noDriver': ('The virtual display driver is not installed', true),
      KdErrorCode.remoteSession: ('This is a Remote Desktop session', false),
      'osTooOld': ('This system is too old', false),
      'disabledInSettings': ('Virtual displays are turned off in Settings', true),
      'unsupportedPlatform': ("This system can't host second screens yet", false),
      'policyDenied': ('Second screens are turned off by policy', false),
    };
    for (final entry in reasons.entries) {
      testWidgets('${entry.key} is told, with the next step where there is one', (tester) async {
        await _page(
          tester,
          second: FakeSecondScreen(
            support: SecondScreenHostSupport(supported: false, reason: entry.key),
          ),
        );
        expect(find.byKey(const ValueKey('second-host-support')), findsOneWidget);
        expect(find.text(entry.value.$1), findsOneWidget);
        // Nothing to pick while it cannot host; being a second screen is still offered.
        expect(find.byKey(const ValueKey('second-target-$_tablet')), findsNothing);
        expect(find.byKey(const ValueKey('second-open')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('second-open-settings')),
          entry.value.$2 ? findsOneWidget : findsNothing,
        );
      });
    }

    testWidgets('the step for a missing driver or a switch that is off leads to Settings', (
      tester,
    ) async {
      await _page(
        tester,
        second: FakeSecondScreen(
          support: const SecondScreenHostSupport(supported: false, reason: 'disabledInSettings'),
        ),
      );
      await tester.ensureVisible(find.byKey(const ValueKey('second-open-settings')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('second-open-settings')));
      await tester.pump();
      expect(HomeNavigation.route.value, HomeRoute.settings);
    });

    group('from the home page', () {
      const virtualSwitch = ValueKey('settings-remote-virtual-displays');
      final windows = TargetPlatformVariant.only(TargetPlatform.windows);

      Finder settingsScroll() =>
          find.descendant(of: find.byType(SettingsPage), matching: find.byType(Scrollable)).first;

      double marker(WidgetTester tester) {
        final box = tester.widget<DecoratedBox>(
          find.byKey(const ValueKey('settings-anchor-marker')),
        );
        return (box.decoration as BoxDecoration).color!.a;
      }

      /// Nearby is open, with the banner that says virtual displays are off.
      Future<void> openNearby(WidgetTester tester, {String reason = 'disabledInSettings'}) async {
        await NearbyEnv.create(
          tester,
          second: FakeSecondScreen(
            support: SecondScreenHostSupport(supported: false, reason: reason),
          ),
        );
        await pumpNearby(tester, const HomePage(), size: const Size(1180, 700));
        await tester.tap(find.byKey(const ValueKey('nearby-entry')));
        await tester.pumpAndSettle();
      }

      Future<void> pressOpenSettings(WidgetTester tester) async {
        final button = find.byKey(const ValueKey('second-open-settings'));
        await tester.ensureVisible(button);
        await tester.pump();
        await tester.tap(button);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }

      testWidgets('the switch that is off is brought into view and marked for a moment', (
        tester,
      ) async {
        await openNearby(tester);
        await pressOpenSettings(tester);

        expect(HomeNavigation.route.value, HomeRoute.settings);
        expect(find.byType(SettingsPage), findsOneWidget);
        final view = tester.view.physicalSize;
        final rect = tester.getRect(find.byKey(virtualSwitch));
        expect(rect.top, greaterThan(0));
        expect(rect.bottom, lessThan(view.height));
        // It sits far down the page: the page has moved there.
        expect(tester.state<ScrollableState>(settingsScroll()).position.pixels, greaterThan(0));
        await tester.pump(const Duration(milliseconds: 300));
        expect(marker(tester), greaterThan(0.5));
        // The request was taken: nothing is left to fire again.
        expect(HomeNavigation.settingsTarget.value, isNull);

        await tester.pump(const Duration(seconds: 3));
        expect(marker(tester), 0);
      }, variant: windows);

      testWidgets('Back goes to Nearby, where the button was', (tester) async {
        await openNearby(tester);
        await pressOpenSettings(tester);
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(HomeNavigation.route.value, HomeRoute.nearby);
        expect(find.byType(NearbyPage), findsOneWidget);
        expect(find.byType(SettingsPage), findsNothing);

        // Back from Nearby is still the home page.
        await tester.tap(find.byKey(const ValueKey('nearby-back')));
        await tester.pumpAndSettle();
        expect(HomeNavigation.route.value, HomeRoute.home);
      }, variant: windows);

      testWidgets('a missing driver opens the settings too, with nothing to scroll to', (
        tester,
      ) async {
        await openNearby(tester, reason: 'noDriver');
        await pressOpenSettings(tester);
        await tester.pumpAndSettle();

        expect(find.byType(SettingsPage), findsOneWidget);
        expect(tester.state<ScrollableState>(settingsScroll()).position.pixels, 0);
        expect(HomeNavigation.settingsTarget.value, isNull);

        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(HomeNavigation.route.value, HomeRoute.nearby);
      }, variant: windows);
    });

    testWidgets('follows the support when it changes', (tester) async {
      final fake = FakeSecondScreen();
      await _page(tester, second: fake);
      expect(find.byKey(const ValueKey('second-host-support')), findsNothing);
      fake.simulateSupport('noDriver');
      await flush(tester);
      expect(find.byKey(const ValueKey('second-host-support')), findsOneWidget);
      fake.simulateSupport(null);
      await flush(tester);
      expect(find.byKey(const ValueKey('second-host-support')), findsNothing);
    });

    testWidgets('has no empty look while the devices are not known and one when there are none', (
      tester,
    ) async {
      await _page(tester, cast: FakeCast(targetList: const []));
      expect(find.byKey(const ValueKey('second-use-empty')), findsOneWidget);
      expect(find.text('No devices to use as a screen yet'), findsOneWidget);
    });

    for (final size in const [Size(1180, 1100), Size(640, 1200), Size(420, 1200)]) {
      testWidgets('fits a window of ${size.width.round()} wide', (tester) async {
        final fake = FakeSecondScreen();
        await _page(tester, second: fake, size: size);
        fake.useAsSecondScreen(castTestTargets[1]);
        fake.connect(name: 'A device with a rather long name that has to be cut');
        await flush(tester);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('using another device as a second screen', () {
    testWidgets('picks the side, starts with the code and follows the phases to live', (
      tester,
    ) async {
      final fake = FakeSecondScreen();
      await _page(tester, second: fake);
      await _openUse(tester, _tablet);
      expect(find.text('Use Kitchen Tablet as a second screen'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('side-top')));
      await tester.pump();
      await tester.enterText(
        _inDialog(find.byType(TextField)),
        '246810',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('second-use-start')));
      await flush(tester);
      final used = fake.used.single;
      expect(used.target.id, _tablet);
      expect(used.side, SecondScreenSide.top);
      expect(used.code, '246810');
      expect(find.text('Connecting to Kitchen Tablet…'), findsOneWidget);

      fake.connect();
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Kitchen Tablet is now a second screen'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('second-live-done')));
      await tester.pumpAndSettle();
      expect(find.byType(UseAsSecondScreenDialog), findsNothing);
      expect(find.text('Kitchen Tablet is a second screen of this computer'), findsOneWidget);
    });

    testWidgets('leaves the code empty for the other side to accept', (tester) async {
      final fake = FakeSecondScreen();
      await _page(tester, second: fake);
      await _openUse(tester, _tablet);
      await tester.tap(find.byKey(const ValueKey('second-use-start')));
      await flush(tester);
      expect(fake.used.single.code, isNull);
      expect(fake.used.single.side, SecondScreenSide.right);
    });

    testWidgets('a code of fewer than six digits is not sent', (tester) async {
      final fake = FakeSecondScreen();
      await _page(tester, second: fake);
      await _openUse(tester, _tablet);
      await tester.enterText(_inDialog(find.byType(TextField)), '12');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('second-use-start')));
      await flush(tester);
      expect(fake.used, isEmpty);
      expect(find.text('A cast code has 6 digits.'), findsOneWidget);
    });

    testWidgets('a trusted device needs no code', (tester) async {
      final fake = FakeSecondScreen();
      await _page(tester, second: fake);
      await _openUse(tester, 'living-room');
      expect(find.byKey(const ValueKey('second-code-trusted')), findsOneWidget);
      expect(find.byKey(const ValueKey('second-code-input')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('second-use-start')));
      await flush(tester);
      expect(fake.used.single.code, isNull);
    });

    testWidgets('starts on the side the device had last time', (tester) async {
      final fake = FakeSecondScreen()..preferred['fp-1'] = SecondScreenSide.left;
      await _page(
        tester,
        second: fake,
        cast: FakeCast(
          targetList: const [
            CastTarget(
              id: 'tablet',
              name: 'Kitchen Tablet',
              platform: 'android',
              reach: CastReach.lan,
              acceptsCasts: true,
              trusted: false,
              online: true,
              fingerprint: 'fp-1',
            ),
          ],
        ),
      );
      await _openUse(tester, _tablet);
      await tester.pump();
      expect(tester.widget<KdSidePicker>(find.byType(KdSidePicker)).value, KdSide.left);
      // What the person chooses stays over what was saved.
      await tester.tap(find.byKey(const ValueKey('side-bottom')));
      await tester.pump();
      expect(tester.widget<KdSidePicker>(find.byType(KdSidePicker)).value, KdSide.bottom);
    });

    testWidgets('waiting for the other side to accept is told', (tester) async {
      final fake = FakeSecondScreen();
      await _page(tester, second: fake);
      await _openUse(tester, _tablet);
      await tester.tap(find.byKey(const ValueKey('second-use-start')));
      await flush(tester);
      fake.connect();
      fake.setPhase(fake.current.single.id, SecondScreenPhase.waitingApproval);
      await flush(tester);
      // The attempt answered, so the dialog is on its live view; the list tells the phase.
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const ValueKey('second-live-done')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Waiting for the other side to accept'), findsOneWidget);
    });

    testWidgets('while the other side is asked to allow, the security code is there to compare', (
      tester,
    ) async {
      final fake = FakeSecondScreen();
      await _page(tester, second: fake);
      await _openUse(tester, _tablet);
      await tester.tap(find.byKey(const ValueKey('second-use-start')));
      await flush(tester);
      expect(find.byKey(const ValueKey('safety-code')), findsNothing);

      fake.waitForApproval(sas: '314159');
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        tester.widget<Text>(_inDialog(find.byKey(const ValueKey('safety-code'))).first).data,
        '314  159',
      );
      expect(
        _inDialog(
          find.text(
            'Ask Kitchen Tablet to check that its screen shows the same code before it allows.',
          ),
        ),
        findsOneWidget,
      );
      // The list behind the dialog has it too, in a line.
      expect(find.byKey(ValueKey('second-sas-${fake.current.single.id}')), findsOneWidget);

      fake.connect();
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('safety-code')), findsNothing);
    });

    testWidgets('a second screen that goes in without being allowed by a person shows no code', (
      tester,
    ) async {
      final fake = FakeSecondScreen();
      await _page(tester, second: fake);
      await _openUse(tester, _tablet);
      await tester.tap(find.byKey(const ValueKey('second-use-start')));
      await flush(tester);
      fake.waitForApproval();
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Waiting for Kitchen Tablet to accept…'), findsWidgets);
      expect(find.byKey(const ValueKey('safety-code')), findsNothing);
      expect(find.textContaining('Security code'), findsNothing);
    });

    testWidgets('Cancel while connecting gives up and goes back to the form', (tester) async {
      final fake = FakeSecondScreen();
      await _page(tester, second: fake);
      await _openUse(tester, _tablet);
      await tester.tap(find.byKey(const ValueKey('second-use-start')));
      await flush(tester);
      await tester.tap(find.text('Cancel'));
      await flush(tester);
      expect(fake.cancelled, 1);
      expect(find.byKey(const ValueKey('second-use-start')), findsOneWidget);
    });

    group('and the second screen ends while the dialog is open', () {
      // How each way of ending is told, in the dialog and on the card behind it.
      const endings = <(String, String?, String)>[
        (
          'the other device ends it',
          KdErrorCode.disconnectedByHost,
          'The other device ended the second screen.',
        ),
        ('the network drops', KdErrorCode.network, 'The network connection was lost.'),
        ('it is stopped from elsewhere', 'local', 'You stopped the second screen.'),
        ('it goes away without a word', null, 'The connection to the other device ended.'),
      ];
      for (final (name, reason, message) in endings) {
        testWidgets('$name: the dialog says it ended and no longer says it is live', (
          tester,
        ) async {
          final (fake, session) = await _openLive(tester);
          final dialog = find.byType(UseAsSecondScreenDialog);

          if (reason != null) fake.setPhase(session.id, SecondScreenPhase.ended, reason: reason);
          fake.remove(session.id);
          await flush(tester);
          await tester.pump(const Duration(milliseconds: 300));

          expect(dialog, findsOneWidget);
          expect(find.text('Kitchen Tablet is now a second screen'), findsNothing);
          expect(find.byKey(const ValueKey('second-live-stop')), findsNothing);
          expect(find.byKey(const ValueKey('second-live-done')), findsNothing);
          expect(
            find.descendant(of: dialog, matching: find.text('The second screen has ended')),
            findsOneWidget,
          );
          expect(find.descendant(of: dialog, matching: find.text(message)), findsOneWidget);
          // The card behind the dialog says the same.
          expect(find.text(message), findsNWidgets(2));

          await tester.tap(find.descendant(of: dialog, matching: find.text('Close')));
          await tester.pumpAndSettle();
          expect(dialog, findsNothing);
          expect(find.byKey(const ValueKey('second-end-note')), findsOneWidget);
        });
      }

      testWidgets('a second screen that ended before its start was handled is seen too', (
        tester,
      ) async {
        final fake = FakeSecondScreen();
        await _page(tester, second: fake);
        await _openUse(tester, _tablet);
        await tester.tap(find.byKey(const ValueKey('second-use-start')));
        await flush(tester);
        final session = fake.connect();
        fake.setPhase(session.id, SecondScreenPhase.ended, reason: 'remote');
        fake.remove(session.id);
        await flush(tester);
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const ValueKey('second-live-stop')), findsNothing);
        expect(
          _inDialog(find.text('The other device ended the second screen.')),
          findsOneWidget,
        );
      });

      testWidgets('another second screen ending leaves the live view alone', (tester) async {
        final (fake, session) = await _openLive(tester);
        fake.useAsSecondScreen(castTestTargets[0]);
        final other = fake.connect(name: 'Living Room PC');
        fake.setPhase(other.id, SecondScreenPhase.ended, reason: 'remote');
        fake.remove(other.id);
        await flush(tester);
        await tester.pump(const Duration(milliseconds: 300));
        expect(fake.current.single.id, session.id);
        expect(_inDialog(find.text('Kitchen Tablet is now a second screen')), findsOneWidget);
        expect(find.byKey(const ValueKey('second-live-stop')), findsOneWidget);
      });

      testWidgets('Done only closes, and the second screen goes on', (tester) async {
        final (fake, _) = await _openLive(tester);
        await tester.tap(find.byKey(const ValueKey('second-live-done')));
        await tester.pumpAndSettle();
        expect(find.byType(UseAsSecondScreenDialog), findsNothing);
        expect(fake.current, hasLength(1));
        expect(fake.current.single.currentPhase, SecondScreenPhase.live);
      });

      testWidgets('Stop stops it and closes, without the dialog turning to an end notice', (
        tester,
      ) async {
        final (fake, _) = await _openLive(tester);
        await tester.tap(find.byKey(const ValueKey('second-live-stop')));
        await flush(tester);
        expect(fake.current, isEmpty);
        // The dialog is on its way out; it does not report the end it was asked for.
        expect(_inDialog(find.text('The second screen has ended')), findsNothing);
        await tester.pumpAndSettle();
        expect(find.byType(UseAsSecondScreenDialog), findsNothing);
      });
    });

    group('and what goes wrong', () {
      const reasons = <String, String>{
        KdErrorCode.secondScreenNoDriver: 'No virtual display driver',
        KdErrorCode.secondScreenDisabled: 'Virtual displays are turned off',
        KdErrorCode.secondScreenPolicyDenied: 'Second screens are turned off by policy',
        KdErrorCode.secondScreenBusy: 'Already in use',
        KdErrorCode.secondScreenDisplayFailed: "Couldn't add a virtual display",
        KdErrorCode.castReceiveDisabled: "The other device hasn't enabled receiving casts",
        KdErrorCode.secondScreenRejected: 'The other side declined',
        KdErrorCode.nearAppClosed: "KubeDesk isn't open on the other computer",
        KdErrorCode.secondScreenUnsupported: 'Second screens are not supported here',
        KdErrorCode.castCodeWrong: 'That cast code is wrong',
        KdErrorCode.castCodeExpired: 'The cast code has expired',
        KdErrorCode.castUnreachable: "Can't reach the other device",
        KdErrorCode.network: 'Network problem',
        'something_else': 'Could not connect',
      };
      for (final entry in reasons.entries) {
        testWidgets('${entry.key} is told in words', (tester) async {
          final fake = FakeSecondScreen();
          await _page(tester, second: fake);
          await _openUse(tester, _tablet);
          await tester.tap(find.byKey(const ValueKey('second-use-start')));
          await flush(tester);
          fake.fail(entry.key);
          await flush(tester);
          await tester.pump(const Duration(milliseconds: 300));
          expect(_inDialog(find.text(entry.value)), findsOneWidget);
        });
      }

      testWidgets('after a wrong code the code can be typed again', (tester) async {
        final fake = FakeSecondScreen();
        await _page(tester, second: fake);
        await _openUse(tester, _tablet);
        await tester.enterText(_inDialog(find.byType(TextField)), '111111');
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('second-use-start')));
        await flush(tester);
        fake.fail(KdErrorCode.castCodeWrong);
        await flush(tester);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const ValueKey('second-change-code')));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.enterText(_inDialog(find.byType(TextField)), '222222');
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('second-use-start')));
        await flush(tester);
        expect(fake.used.map((u) => u.code), ['111111', '222222']);
      });
    });
  });

  group('the second screens that are set up', () {
    Future<(FakeSecondScreen, SecondScreenSession)> live(WidgetTester tester) async {
      final fake = FakeSecondScreen();
      await _page(tester, second: fake);
      fake.useAsSecondScreen(castTestTargets[1], side: SecondScreenSide.left);
      final session = fake.connect();
      await flush(tester);
      return (fake, session);
    }

    testWidgets('tells whose it is, where it sits and its size, and moves it', (tester) async {
      final (fake, session) = await live(tester);
      expect(find.text('Kitchen Tablet is a second screen of this computer'), findsOneWidget);
      expect(find.textContaining('Left · 2560 × 1440'), findsOneWidget);
      expect(find.text('In use'), findsOneWidget);

      await tester.tap(find.byKey(ValueKey('second-side-${session.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('side-top')));
      await tester.pumpAndSettle();
      expect(fake.sideOf(session.id), SecondScreenSide.top);
    });

    testWidgets('says the refresh rate after the size when the computer reports it', (
      tester,
    ) async {
      final fake = FakeSecondScreen();
      await _page(tester, second: fake);
      fake.useAsSecondScreen(castTestTargets[1], side: SecondScreenSide.right);
      fake.connect(width: 2732, height: 2048, refreshHz: 120);
      await flush(tester);
      expect(
        find.textContaining('Right · 2732 × 2048 · 120 Hz'),
        findsOneWidget,
      );
    });

    testWidgets('has no rate where the computer does not say one', (tester) async {
      final (_, _) = await live(tester);
      expect(find.textContaining('Left · 2560 × 1440'), findsOneWidget);
      expect(find.textContaining(' Hz'), findsNothing);
    });

    testWidgets('stops it', (tester) async {
      final (fake, session) = await live(tester);
      await tester.tap(find.byKey(ValueKey('second-stop-${session.id}')));
      await flush(tester);
      expect(fake.current, isEmpty);
      expect(find.text('You stopped the second screen.'), findsOneWidget);
    });

    testWidgets('says when the link is coming back', (tester) async {
      final (fake, session) = await live(tester);
      fake.setPhase(session.id, SecondScreenPhase.reconnecting);
      await flush(tester);
      expect(find.textContaining('Reconnecting…'), findsOneWidget);
      fake.setPhase(session.id, SecondScreenPhase.live);
      await flush(tester);
      expect(find.text('In use'), findsOneWidget);
    });

    testWidgets('a second screen the other side ended leaves a note that can be dismissed', (
      tester,
    ) async {
      final (fake, session) = await live(tester);
      fake.setPhase(session.id, SecondScreenPhase.ended, reason: KdErrorCode.disconnectedByHost);
      fake.remove(session.id);
      await flush(tester);
      expect(find.byKey(const ValueKey('second-end-note')), findsOneWidget);
      expect(find.text('The other device ended the second screen.'), findsOneWidget);
      await tester.tap(find.text('Dismiss'));
      await flush(tester);
      expect(find.byKey(const ValueKey('second-end-note')), findsNothing);
    });
  });

  group('being the second screen of a computer', () {
    Future<FakeSecondScreen> open(WidgetTester tester) async {
      final fake = FakeSecondScreen();
      await _page(tester, second: fake);
      final button = find.byKey(const ValueKey('second-open'));
      await tester.ensureVisible(button);
      await tester.pump();
      await tester.tap(button);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      return fake;
    }

    testWidgets('lists the computers found on this network, and connects directly to one', (
      tester,
    ) async {
      final fake = await open(tester);
      expect(find.text('Found on this network'), findsOneWidget);
      expect(find.text('Example desktop'), findsOneWidget);
      await tester.tap(find.text('Example desktop'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('side-left')));
      await tester.pump();
      await tester.enterText(find.byKey(const ValueKey('second-password')), 'secret');
      await tester.tap(find.byKey(const ValueKey('second-connect')));
      await flush(tester);

      final request = fake.became.single.request;
      expect(request.peerId, '192.0.2.1:5000');
      expect(request.password, 'secret');
      expect(request.path, ConnectPath.direct);
      expect(fake.became.single.side, SecondScreenSide.left);
      expect(find.text('Connecting to Example desktop…'), findsOneWidget);
      fake.stage(SessionStateKind.waitingApproval);
      await flush(tester);
      expect(find.text('Waiting for Example desktop to accept…'), findsOneWidget);

      fake.connect();
      await tester.pumpAndSettle();
      expect(find.byType(BecomeSecondScreenDialog), findsNothing);
      expect(find.text('This device is a second screen of Example desktop'), findsNothing);
      expect(find.textContaining('second screen of'), findsWidgets);
    });

    testWidgets('a typed ID connects through the server', (tester) async {
      final fake = await open(tester);
      await tester.enterText(find.byKey(const ValueKey('second-id')), '482 113 906');
      await tester.tap(find.byKey(const ValueKey('second-connect')));
      await flush(tester);
      expect(fake.became.single.request.peerId, '482 113 906');
      expect(fake.became.single.request.path, ConnectPath.auto);
      expect(fake.became.single.request.password, isNull);
    });

    testWidgets('asks for a computer when there is none', (tester) async {
      final fake = await open(tester);
      await tester.tap(find.byKey(const ValueKey('second-connect')));
      await flush(tester);
      expect(find.text('Pick a computer or type its ID.'), findsOneWidget);
      expect(fake.became, isEmpty);
    });

    testWidgets('a wrong password is told in the words of any connection', (tester) async {
      final fake = await open(tester);
      await tester.enterText(find.byKey(const ValueKey('second-id')), '482 113 906');
      await tester.tap(find.byKey(const ValueKey('second-connect')));
      await flush(tester);
      fake.fail(KdErrorCode.wrongPassword);
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(_inDialog(find.byKey(const ValueKey('second-retry'))), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('second-retry')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const ValueKey('second-connect')), findsOneWidget);
    });

    testWidgets('a second screen error is told as one', (tester) async {
      final fake = await open(tester);
      await tester.enterText(find.byKey(const ValueKey('second-id')), '482 113 906');
      await tester.tap(find.byKey(const ValueKey('second-connect')));
      await flush(tester);
      fake.fail(KdErrorCode.secondScreenNoDriver);
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(_inDialog(find.text('No virtual display driver')), findsOneWidget);
    });

    testWidgets('shows the code that the computer shows too, while it is asked to allow', (
      tester,
    ) async {
      final fake = await open(tester);
      await tester.enterText(find.byKey(const ValueKey('second-id')), '482 113 906');
      await tester.tap(find.byKey(const ValueKey('second-connect')));
      await flush(tester);
      fake.stage(SessionStateKind.authenticating);
      await flush(tester);
      expect(find.byKey(const ValueKey('safety-code')), findsNothing);

      fake.stage(SessionStateKind.waitingApproval);
      fake.sas('271828');
      await flush(tester);
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        tester.widget<Text>(_inDialog(find.byKey(const ValueKey('safety-code')))).data,
        '271  828',
      );
      expect(
        _inDialog(find.textContaining('to check that its screen shows the same code')),
        findsOneWidget,
      );
    });

    testWidgets('Cancel while connecting gives up', (tester) async {
      final fake = await open(tester);
      await tester.enterText(find.byKey(const ValueKey('second-id')), '482 113 906');
      await tester.tap(find.byKey(const ValueKey('second-connect')));
      await flush(tester);
      await tester.tap(find.text('Cancel'));
      await flush(tester);
      expect(fake.cancelled, 1);
    });
  });

  test('describes every host reason and every second screen error', () {
    final l = lookupAppLocalizations(const Locale('en'));
    for (final reason in [
      'noDriver',
      'osTooOld',
      'disabledInSettings',
      'unsupportedPlatform',
      'policyDenied',
      null,
    ]) {
      expect(describeHostSupport(l, reason).title, isNotEmpty);
    }
    for (final code in [
      KdErrorCode.secondScreenNoDriver,
      KdErrorCode.secondScreenDisabled,
      KdErrorCode.secondScreenPolicyDenied,
      KdErrorCode.secondScreenBusy,
      KdErrorCode.secondScreenDisplayFailed,
      KdErrorCode.secondScreenRejected,
      KdErrorCode.secondScreenUnsupported,
      KdErrorCode.nearAppClosed,
    ]) {
      expect(describeSecondError(l, KdError(code), peer: 'x').title, isNotEmpty);
    }
  });
}
