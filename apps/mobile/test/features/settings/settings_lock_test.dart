import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/settings/settings_lock.dart';

import '_settings_support.dart';

/// A core from before unlock deadlines were reported: it says only whether the
/// settings are locked.
class _NoDeadlineClient extends MockKubeDeskClient {
  _NoDeadlineClient({required super.options});

  bool _open = false;

  @override
  DateTime? get settingsUnlockedUntil => null;

  @override
  bool get settingsLocked => hasSettingsPin && !_open;

  @override
  Future<void> unlockSettings(String pin) async {
    await super.unlockSettings(pin);
    _open = true;
  }
}

void main() {
  group('setting a PIN', () {
    testWidgets('a section offers to set one and validates it', (tester) async {
      final client = await pumpSettings(tester);
      expect(find.text('Settings lock'), findsOneWidget);
      expect(find.text('No PIN set'), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-lock-banner')), findsNothing);

      await tapKey(tester, 'settings-lock-set');
      FilledButton save() => tester.widget<FilledButton>(find.byKey(const ValueKey('pin-save')));
      expect(save().onPressed, isNull);

      await tester.enterText(find.byKey(const ValueKey('new-pin')), '12');
      await tester.pump();
      expect(find.text('Use 4 to 12 digits.'), findsOneWidget);
      expect(save().onPressed, isNull);

      // Only digits can be typed.
      await tester.enterText(find.byKey(const ValueKey('new-pin')), '12ab34');
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byKey(const ValueKey('new-pin'))).controller!.text,
        '1234',
      );

      await tester.enterText(find.byKey(const ValueKey('confirm-pin')), '4321');
      await tester.pump();
      expect(find.text('The two PINs do not match.'), findsOneWidget);
      expect(save().onPressed, isNull);

      await tester.enterText(find.byKey(const ValueKey('confirm-pin')), '1234');
      await tester.pump();
      expect(save().onPressed, isNotNull);
      await tester.tap(find.byKey(const ValueKey('pin-save')));
      await tester.pumpAndSettle();

      expect(client.hasSettingsPin, isTrue);
      expect(find.text('PIN saved'), findsOneWidget);
      // The lock closes at once, which the page shows.
      expect(find.byKey(const ValueKey('settings-lock-banner')), findsOneWidget);
      expect(find.text('Settings are locked'), findsOneWidget);
      expect(find.byKey(const ValueKey('locked-badge')), findsWidgets);
    });

    testWidgets('the PIN keypad is numeric and the entry is hidden until shown', (tester) async {
      await pumpSettings(tester);
      await tapKey(tester, 'settings-lock-set');
      final field = tester.widget<TextField>(find.byKey(const ValueKey('new-pin')));
      expect(field.keyboardType, TextInputType.number);
      expect(field.obscureText, isTrue);
      await tester.tap(find.byTooltip('Show').first);
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byKey(const ValueKey('new-pin'))).obscureText,
        isFalse,
      );
    });
  });

  group('locked settings', () {
    testWidgets('show a banner and a lock on every protected group', (tester) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);
      expect(find.text('Settings are locked'), findsOneWidget);
      expect(find.text('Enter the PIN to change protected settings.'), findsOneWidget);
      // Server, Share this phone and Host security.
      expect(find.byKey(const ValueKey('locked-badge')), findsNWidgets(3));
      expect(find.text('Locked'), findsWidgets);
    });

    testWidgets('a protected row asks for the PIN, then carries on', (tester) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);

      await tapKey(tester, 'settings-proxy');
      expect(unlockSheet, findsOneWidget);
      expect(find.byKey(const ValueKey('proxy-save')), findsNothing);
      // The button waits for a complete PIN.
      expect(
        tester.widget<FilledButton>(find.byKey(const ValueKey('unlock-submit'))).onPressed,
        isNull,
      );

      await unlockWith(tester, '1234');
      expect(client.settingsLocked, isFalse);
      expect(unlockSheet, findsNothing);
      // The proxy editor opens without a second tap.
      expect(find.byKey(const ValueKey('proxy-save')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-lock-banner')), findsNothing);
    });

    testWidgets('a wrong PIN is explained and the sheet stays open', (tester) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);
      await tapKey(tester, 'settings-proxy');
      await unlockWith(tester, '0000');
      expect(find.text('That PIN is not right.'), findsOneWidget);
      expect(unlockSheet, findsOneWidget);
      expect(client.settingsLocked, isTrue);
      // The field is cleared for the next try.
      expect(tester.widget<TextField>(unlockSheet).controller!.text, isEmpty);
    });

    testWidgets('too many wrong PINs are reported as a wait', (tester) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);
      await tapKey(tester, 'settings-proxy');
      for (var i = 0; i < 5; i++) {
        await unlockWith(tester, '0000');
      }
      expect(find.text('Too many wrong attempts. Try again in about a minute.'), findsOneWidget);
      // The right PIN is refused during the wait, then accepted.
      await unlockWith(tester, '1234');
      expect(client.settingsLocked, isTrue);
      client.advanceSettingsClock(const Duration(seconds: 61));
      await unlockWith(tester, '1234');
      expect(client.settingsLocked, isFalse);
    });

    testWidgets('cancelling the unlock changes nothing and shows no error', (tester) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);
      await tapKey(tester, 'settings-accept-mode');
      expect(unlockSheet, findsNothing, reason: 'picking opens the sheet first');
      await tester.tap(find.byKey(const ValueKey('accept-mode-alwaysConfirm')));
      await tester.pumpAndSettle();
      expect(unlockSheet, findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(currentSettings.approvalMode, ApprovalMode.fixedPasswordDirect);
      expect(find.text('The settings are locked. Enter the PIN first.'), findsNothing);
    });

    testWidgets('unlocking lets the pending change through', (tester) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);
      await tapKey(tester, 'settings-accept-mode');
      await tester.tap(find.byKey(const ValueKey('accept-mode-alwaysConfirm')));
      await tester.pumpAndSettle();
      await unlockWith(tester, '1234');
      expect(currentSettings.approvalMode, ApprovalMode.alwaysConfirm);
      expect((await client.loadSettings()).approvalMode, ApprovalMode.alwaysConfirm);
    });

    testWidgets('the fixed password needs the PIN too', (tester) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);
      await tapKey(tester, 'settings-fixed-password');
      await tester.enterText(find.byKey(const ValueKey('fixed-password')), 'secret1');
      await tester.enterText(find.byKey(const ValueKey('fixed-password-confirm')), 'secret1');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('fixed-password-save')));
      await tester.pumpAndSettle();
      expect(unlockSheet, findsOneWidget);
      expect(client.hasFixedPassword, isFalse);
      await unlockWith(tester, '1234');
      expect(client.hasFixedPassword, isTrue);
      expect(find.text('Fixed password saved'), findsOneWidget);
    });

    testWidgets('settings that are not protected change without a PIN', (tester) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('settings-theme')),
          matching: find.text('Dark'),
        ),
      );
      await tester.pumpAndSettle();
      expect(currentSettings.theme, ThemeSetting.dark);
      expect(unlockSheet, findsNothing);
    });
  });

  group('unlocked settings', () {
    // The pretend core counts from the real clock plus its own offset; the page
    // reads SettingsLockClock. After an unlock that clock is set to exactly five
    // minutes before the core's deadline, so the countdown is exact whatever
    // the machine's speed.
    var start = DateTime.now();
    var elapsed = Duration.zero;

    tearDown(() => SettingsLockClock.now = DateTime.now);

    Future<void> alignClock(WidgetTester tester, MockKubeDeskClient client) async {
      start = client.settingsUnlockedUntil!.subtract(const Duration(minutes: 5));
      elapsed = Duration.zero;
      SettingsLockClock.now = () => start.add(elapsed);
      await tester.pump(const Duration(seconds: 1));
    }

    Future<void> pass(WidgetTester tester, MockKubeDeskClient client, Duration by) async {
      elapsed += by;
      client.advanceSettingsClock(by);
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('show the time left from the core and count down, then lock on request', (
      tester,
    ) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);
      await tapKey(tester, 'settings-lock-unlock');
      await unlockWith(tester, '1234');
      await alignClock(tester, client);

      expect(find.byKey(const ValueKey('settings-lock-banner')), findsNothing);
      expect(find.text('Unlocked, 5:00 left'), findsOneWidget);
      await pass(tester, client, const Duration(seconds: 95));
      expect(find.text('Unlocked, 3:25 left'), findsOneWidget);

      await tapKey(tester, 'settings-lock-now');
      expect(client.settingsLocked, isTrue);
      expect(find.text('Settings locked'), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-lock-banner')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-lock-now')), findsNothing);
    });

    testWidgets('an unlock made before the page opened shows the time left too', (tester) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);
      // Unlocked behind the page's back, the way another screen or the service does.
      await client.unlockSettings('1234');
      await deliverLockEvents(tester);
      await alignClock(tester, client);
      await pass(tester, client, const Duration(minutes: 2));
      expect(find.text('Unlocked, 3:00 left'), findsOneWidget);
    });

    testWidgets('a core that reports no deadline shows the state without a time', (tester) async {
      final client = await pumpSettings(
        tester,
        createClient: (options) => _NoDeadlineClient(options: options),
      );
      await lockWithPin(client, tester);
      await client.unlockSettings('1234');
      await deliverLockEvents(tester);
      expect(find.text('Unlocked'), findsOneWidget);
      expect(find.textContaining(RegExp(r'\d:\d\d left')), findsNothing);
      expect(find.byKey(const ValueKey('settings-lock-banner')), findsNothing);
    });

    testWidgets('the lock comes back by itself when the time runs out', (tester) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);
      await tapKey(tester, 'settings-lock-unlock');
      await unlockWith(tester, '1234');
      await alignClock(tester, client);
      expect(find.byKey(const ValueKey('settings-lock-banner')), findsNothing);

      await pass(tester, client, const Duration(minutes: 4, seconds: 50));
      expect(find.text('Unlocked, 0:10 left'), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-lock-banner')), findsNothing);

      await pass(tester, client, const Duration(seconds: 15));
      await deliverLockEvents(tester);
      expect(find.byKey(const ValueKey('settings-lock-banner')), findsOneWidget);
      expect(find.text('Locked'), findsWidgets);
      expect(find.textContaining(RegExp(r'\d:\d\d left')), findsNothing);
    });

    testWidgets('a PIN set or removed elsewhere is followed without any manual refresh', (
      tester,
    ) async {
      final client = await pumpSettings(tester);
      expect(find.text('No PIN set'), findsOneWidget);
      await client.setSettingsPin('1234');
      await deliverLockEvents(tester);
      expect(find.text('Locked'), findsWidgets);
      expect(find.byKey(const ValueKey('settings-lock-banner')), findsOneWidget);

      await client.unlockSettings('1234');
      await deliverLockEvents(tester);
      expect(find.byKey(const ValueKey('settings-lock-banner')), findsNothing);
      await client.setSettingsPin(null);
      await deliverLockEvents(tester);
      expect(find.text('No PIN set'), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-lock-banner')), findsNothing);
    });

    testWidgets('a change whose unlock ran out meanwhile asks again and retries', (tester) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);
      await tapKey(tester, 'settings-lock-unlock');
      await unlockWith(tester, '1234');
      // Fixed password sheet opens while unlocked, then the unlock expires.
      await tapKey(tester, 'settings-fixed-password');
      await tester.enterText(find.byKey(const ValueKey('fixed-password')), 'secret1');
      await tester.enterText(find.byKey(const ValueKey('fixed-password-confirm')), 'secret1');
      await tester.pump();
      client.advanceSettingsClock(const Duration(minutes: 6));
      await deliverLockEvents(tester);
      await tester.tap(find.byKey(const ValueKey('fixed-password-save')));
      await tester.pumpAndSettle();
      expect(unlockSheet, findsOneWidget);
      await unlockWith(tester, '1234');
      expect(client.hasFixedPassword, isTrue);
    });
  });

  group('changing and removing the PIN', () {
    testWidgets('changing needs the old PIN first, then the new one works', (tester) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);
      await tapKey(tester, 'settings-lock-change');
      expect(unlockSheet, findsOneWidget);
      await unlockWith(tester, '1234');
      expect(find.byKey(const ValueKey('new-pin')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('new-pin')), '567890');
      await tester.enterText(find.byKey(const ValueKey('confirm-pin')), '567890');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('pin-save')));
      await tester.pumpAndSettle();
      expect(find.text('PIN saved'), findsOneWidget);
      await expectLater(client.unlockSettings('1234'), throwsA(isA<KdError>()));
      await client.unlockSettings('567890');
      expect(client.settingsLocked, isFalse);
    });

    testWidgets('removing asks to confirm, then the lock is gone', (tester) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);
      await tapKey(tester, 'settings-lock-remove');
      await unlockWith(tester, '1234');
      expect(find.text('Remove the PIN?'), findsOneWidget);
      expect(
        find.text('Anyone who can open the app will be able to change these settings.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('pin-remove-confirm')));
      await tester.pumpAndSettle();
      expect(client.hasSettingsPin, isFalse);
      expect(find.text('PIN removed'), findsOneWidget);
      expect(find.text('No PIN set'), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-lock-banner')), findsNothing);
    });

    testWidgets('keeping the PIN leaves it in place', (tester) async {
      final client = await pumpSettings(tester);
      await lockWithPin(client, tester);
      await tapKey(tester, 'settings-lock-remove');
      await unlockWith(tester, '1234');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(client.hasSettingsPin, isTrue);
    });
  });

  testWidgets('an iPhone has the lock too, without the host groups', (tester) async {
    final client = await pumpSettings(tester, platform: DevicePlatform.ios);
    expect(find.text('Settings lock'), findsOneWidget);
    expect(find.text('Host security'), findsNothing);
    await lockWithPin(client, tester);
    // Server group only.
    expect(find.byKey(const ValueKey('locked-badge')), findsOneWidget);
  });
}
