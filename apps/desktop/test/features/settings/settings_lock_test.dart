import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/settings/settings_lock.dart';
import 'package:kubedesk_desktop/util/second_clock.dart';

import '../onboarding/_harness.dart';
import '_settings_harness.dart';

const _pin = ValueKey('settings-unlock-pin');
const _submit = ValueKey('settings-unlock-submit');
const _banner = ValueKey('settings-lock-banner');
const _status = ValueKey('settings-lock-status');
const _acceptPassword = ValueKey('settings-accept-passwordDirect');

Future<void> _unlockWith(WidgetTester tester, String pin) async {
  await typeInto(tester, _pin, pin);
  await tester.tap(find.byKey(_submit));
  await tester.pumpAndSettle();
}

String _statusLabel(WidgetTester tester) => tester
    .widget<Text>(find.descendant(of: find.byKey(_status), matching: find.byType(Text)))
    .data!;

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
  tearDown(() => SecondClock.source = DateTime.now);

  group('without a PIN', () {
    testWidgets('nothing is locked and the status says so', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(find.byKey(_banner), findsNothing);
      expect(_statusLabel(tester), 'No PIN set');
      expect(find.byKey(const ValueKey('settings-lock-set')), findsOneWidget);
      expect(find.byKey(const ValueKey('settings-lock-now')), findsNothing);
    });

    testWidgets('setting a PIN checks length, digits and the confirmation', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      await tester.tap(find.byKey(const ValueKey('settings-lock-set')));
      await tester.pumpAndSettle();
      expect(find.text('Set a PIN'), findsOneWidget);

      FilledButton save() => tester.widget(find.byKey(const ValueKey('settings-pin-save')));
      expect(save().onPressed, isNull);

      await typeInto(tester, const ValueKey('settings-pin-new'), '12');
      expect(find.text('The PIN needs 4 to 12 digits'), findsOneWidget);
      // Letters are dropped as they are typed.
      await typeInto(tester, const ValueKey('settings-pin-new'), '12ab34');
      expect(
        tester.widget<TextField>(find.byKey(const ValueKey('settings-pin-new'))).controller!.text,
        '1234',
      );
      await typeInto(tester, const ValueKey('settings-pin-confirm'), '4321');
      expect(find.text('The PINs do not match'), findsOneWidget);
      expect(save().onPressed, isNull);

      await typeInto(tester, const ValueKey('settings-pin-confirm'), '1234');
      expect(save().onPressed, isNotNull);
      await tester.tap(find.byKey(const ValueKey('settings-pin-save')));
      await tester.pumpAndSettle();

      expect(env.client.hasSettingsPin, isTrue);
      expect(env.client.settingsLocked, isTrue);
      expect(find.text('PIN saved. Settings are now locked.'), findsOneWidget);
      expect(find.byKey(_banner), findsOneWidget);
      expect(_statusLabel(tester), 'Locked');
    });
  });

  group('locked', () {
    testWidgets('the page shows a banner, a lock status and lock marks', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);
      expect(find.byKey(_banner), findsOneWidget);
      expect(find.text('Settings are locked'), findsOneWidget);
      expect(_statusLabel(tester), 'Locked');
      expect(find.byType(ProtectedMark), findsWidgets);
      expect(find.byIcon(Icons.lock_outline_rounded), findsWidgets);
      // Lock now is for an unlocked state only.
      expect(find.byKey(const ValueKey('settings-lock-now')), findsNothing);
    });

    testWidgets('changing a protected setting asks for the PIN and then goes through', (
      tester,
    ) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);

      await tester.tap(find.byKey(_acceptPassword));
      await tester.pumpAndSettle();
      expect(find.text('Enter your PIN to unlock settings'), findsOneWidget);
      expect(env.settings.value.approvalMode, ApprovalMode.fixedPasswordDirect);

      await _unlockWith(tester, '1234');
      expect(find.text('Enter your PIN to unlock settings'), findsNothing);
      expect(env.settings.value.approvalMode, ApprovalMode.passwordDirect);
      expect(find.byKey(_banner), findsNothing);
      expect(env.client.settingsLocked, isFalse);
    });

    testWidgets('a wrong PIN is explained and the change does not happen', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);
      await tester.tap(find.byKey(_acceptPassword));
      await tester.pumpAndSettle();

      await _unlockWith(tester, '0000');
      expect(find.text('That PIN is not correct'), findsOneWidget);
      expect(find.text('Enter your PIN to unlock settings'), findsOneWidget);
      expect(env.settings.value.approvalMode, ApprovalMode.fixedPasswordDirect);
    });

    testWidgets('five wrong PINs end in the rate limit text', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);
      await tester.tap(find.byKey(_acceptPassword));
      await tester.pumpAndSettle();

      for (var i = 0; i < 4; i++) {
        await _unlockWith(tester, '000$i');
        expect(find.text('That PIN is not correct'), findsOneWidget);
      }
      await _unlockWith(tester, '0009');
      expect(
        find.text('Too many wrong attempts. Please wait about a minute and try again.'),
        findsOneWidget,
      );
      expect(env.client.settingsLocked, isTrue);
    });

    testWidgets('Enter submits the PIN and Cancel leaves everything as it was', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);
      await tester.tap(find.byKey(_acceptPassword));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(env.settings.value.approvalMode, ApprovalMode.fixedPasswordDirect);
      expect(env.client.settingsLocked, isTrue);

      await tester.tap(find.byKey(_acceptPassword));
      await tester.pumpAndSettle();
      await typeInto(tester, _pin, '1234');
      await submitField(tester);
      expect(env.client.settingsLocked, isFalse);
      expect(env.settings.value.approvalMode, ApprovalMode.passwordDirect);
    });

    testWidgets('the banner button unlocks without changing anything', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);
      await tester.tap(find.descendant(of: find.byKey(_banner), matching: find.text('Unlock')));
      await tester.pumpAndSettle();
      await _unlockWith(tester, '1234');
      expect(find.byKey(_banner), findsNothing);
      expect(env.settings.value.approvalMode, ApprovalMode.fixedPasswordDirect);
    });

    testWidgets('a setting that is not protected changes without asking', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);
      await tester.tap(find.byKey(const ValueKey('settings-display-cursor')));
      await tester.pump();
      expect(find.text('Enter your PIN to unlock settings'), findsNothing);
      expect(env.settings.value.showRemoteCursor, isFalse);
    });

    testWidgets('the fixed password dialog asks for the PIN before it opens', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);
      await tester.tap(find.text('Set password…'));
      await tester.pumpAndSettle();
      expect(find.text('Enter your PIN to unlock settings'), findsOneWidget);
      expect(find.byKey(const ValueKey('fixed-password')), findsNothing);
      await _unlockWith(tester, '1234');
      expect(find.byKey(const ValueKey('fixed-password')), findsOneWidget);
    });
  });

  group('unlocked', () {
    // The pretend core counts from the real clock plus its own offset; the
    // interface reads the shared clock. After an unlock the shared clock is
    // set to exactly five minutes before the core's deadline, so the
    // countdown is exact whatever the machine's speed.
    var start = DateTime.now();
    var elapsed = Duration.zero;

    setUp(() {
      start = DateTime.now();
      elapsed = Duration.zero;
      SecondClock.source = () => start.add(elapsed);
    });

    Future<void> alignClock(WidgetTester tester, TestEnv env) async {
      start = env.client.settingsUnlockedUntil!.subtract(const Duration(minutes: 5));
      elapsed = Duration.zero;
      await tester.pump(const Duration(seconds: 1));
    }

    Future<void> pass(WidgetTester tester, TestEnv env, Duration by) async {
      elapsed += by;
      env.client.advanceSettingsClock(by);
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('shows the time left from the deadline of the core and counts down', (
      tester,
    ) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);
      await tester.tap(find.byKey(_acceptPassword));
      await tester.pumpAndSettle();
      await _unlockWith(tester, '1234');
      await alignClock(tester, env);

      expect(_statusLabel(tester), 'Unlocked · 5:00 left');
      await pass(tester, env, const Duration(seconds: 95));
      expect(_statusLabel(tester), 'Unlocked · 3:25 left');
      expect(find.byKey(const ValueKey('settings-lock-now')), findsOneWidget);
    });

    testWidgets('a page opened while already unlocked shows the time left too', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await env.client.unlockSettings('1234');
      await alignClock(tester, env);
      await pass(tester, env, const Duration(minutes: 2));
      await pumpSettingsPage(tester);

      expect(find.byKey(_banner), findsNothing);
      expect(_statusLabel(tester), 'Unlocked · 3:00 left');
    });

    testWidgets('a core that reports no deadline shows the state without a time', (tester) async {
      final env = await TestEnv.create(
        initial: settingsConfigured,
        createClient: (options) => _NoDeadlineClient(options: options),
      );
      await lockSettings(env);
      await env.client.unlockSettings('1234');
      await pumpSettingsPage(tester);
      expect(_statusLabel(tester), 'Unlocked');
      expect(find.byKey(_banner), findsNothing);
      expect(find.byKey(const ValueKey('settings-lock-now')), findsOneWidget);
    });

    testWidgets('Lock now locks at once and the banner comes back', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await env.client.unlockSettings('1234');
      await pumpSettingsPage(tester);

      await tester.tap(find.byKey(const ValueKey('settings-lock-now')));
      await tester.pumpAndSettle();
      expect(env.client.settingsLocked, isTrue);
      expect(find.byKey(_banner), findsOneWidget);
      expect(_statusLabel(tester), 'Locked');
      expect(find.text('Settings locked'), findsOneWidget);
    });

    testWidgets('expiry returns the page to locked without a reload', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await env.client.unlockSettings('1234');
      await alignClock(tester, env);
      await pumpSettingsPage(tester);
      expect(find.byKey(_banner), findsNothing);

      await pass(tester, env, const Duration(minutes: 4, seconds: 50));
      expect(_statusLabel(tester), 'Unlocked · 0:10 left');
      expect(find.byKey(_banner), findsNothing);

      await pass(tester, env, const Duration(seconds: 15));
      await tester.pumpAndSettle();
      expect(find.byKey(_banner), findsOneWidget);
      expect(_statusLabel(tester), 'Locked');
      expect(find.byKey(const ValueKey('settings-lock-now')), findsNothing);
    });

    testWidgets('a new PIN or none is shown without any manual refresh', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(_statusLabel(tester), 'No PIN set');

      // The PIN is set from somewhere else (another window, the background
      // service); the page follows the core's notice.
      await env.client.setSettingsPin('1234');
      await tester.pumpAndSettle();
      expect(_statusLabel(tester), 'Locked');
      expect(find.byKey(_banner), findsOneWidget);

      await env.client.unlockSettings('1234');
      await tester.pump();
      expect(_statusLabel(tester), startsWith('Unlocked'));
      await env.client.setSettingsPin(null);
      await tester.pumpAndSettle();
      expect(_statusLabel(tester), 'No PIN set');
      expect(find.byKey(_banner), findsNothing);
    });

    testWidgets('changing the PIN needs the old one first, and removing it clears the lock', (
      tester,
    ) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      await pumpSettingsPage(tester);

      await tester.tap(find.byKey(const ValueKey('settings-lock-change')));
      await tester.pumpAndSettle();
      expect(find.text('Enter your PIN to unlock settings'), findsOneWidget);
      await _unlockWith(tester, '1234');
      expect(find.text('Change the PIN'), findsOneWidget);
      await typeInto(tester, const ValueKey('settings-pin-new'), '987654');
      await typeInto(tester, const ValueKey('settings-pin-confirm'), '987654');
      await tester.tap(find.byKey(const ValueKey('settings-pin-save')));
      await tester.pumpAndSettle();
      expect(env.client.settingsLocked, isTrue);

      // The new PIN works, the old one does not.
      await tester.tap(find.byKey(const ValueKey('settings-lock-clear')));
      await tester.pumpAndSettle();
      await _unlockWith(tester, '1234');
      expect(find.text('That PIN is not correct'), findsOneWidget);
      await _unlockWith(tester, '987654');
      expect(find.text('Remove the PIN?'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('settings-lock-clear-confirm')));
      await tester.pumpAndSettle();
      expect(env.client.hasSettingsPin, isFalse);
      expect(_statusLabel(tester), 'No PIN set');
      expect(find.text('PIN removed'), findsOneWidget);
    });
  });

  group('runUnlocked', () {
    testWidgets('returns false when the user gives up, and does not run the action twice', (
      tester,
    ) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await lockSettings(env);
      setTestSize(tester, const Size(800, 600));
      late BuildContext context;
      await tester.pumpWidget(
        harness(
          Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      );
      var calls = 0;
      final result = runUnlocked(context, () async {
        calls++;
        throw const KdError(KdErrorCode.settingsLocked);
      });
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(await result, isFalse);
      expect(calls, 1);
    });

    testWidgets('passes other errors through untouched', (tester) async {
      await TestEnv.create(initial: settingsConfigured);
      setTestSize(tester, const Size(800, 600));
      late BuildContext context;
      await tester.pumpWidget(
        harness(
          Builder(
            builder: (c) {
              context = c;
              return const SizedBox();
            },
          ),
        ),
      );
      expect(
        () => runUnlocked(context, () async => throw const KdError(KdErrorCode.network)),
        throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.network)),
      );
    });
  });

  testWidgets('the lock reads in Chinese and dark on a narrow window without overflow', (
    tester,
  ) async {
    final env = await TestEnv.create(initial: settingsConfigured);
    await lockSettings(env);
    await pumpSettingsPage(
      tester,
      size: const Size(480, 7000),
      brightness: Brightness.dark,
      locale: const Locale('zh'),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('设置已锁定'), findsWidgets);
    await tester.tap(find.byKey(_acceptPassword));
    await tester.pumpAndSettle();
    expect(find.text('输入 PIN 解锁设置'), findsOneWidget);
    await _unlockWith(tester, '0000');
    expect(find.text('PIN 不正确'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
