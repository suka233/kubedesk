import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/account/account_settings.dart';

import '../onboarding/_harness.dart' show harness, setTestSize;
import '_account_harness.dart';

const _start = ValueKey('two-step-start');
const _enable = ValueKey('two-step-enable');
const _disable = ValueKey('two-step-disable');
const _qr = ValueKey('two-step-qr');
const _secret = ValueKey('two-step-secret');
const _copyKey = ValueKey('two-step-copy-key');
const _code = ValueKey('two-step-code');
const _confirm = ValueKey('two-step-confirm');
const _error = ValueKey('two-step-error');
const _done = ValueKey('two-step-done');
const _signInAgainButton = ValueKey('two-step-sign-in-again');
const _againNotice = ValueKey('two-step-again-notice');
const _notice = ValueKey('two-step-notice');
const _disableConfirm = ValueKey('two-step-disable-confirm');

const _goodCode = MockAccounts.totpCode;
const _badCode = '000000';

Future<AccountEnv> _pump(
  WidgetTester tester, {
  String account = MockAccounts.plain,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  Size size = const Size(900, 900),
}) async {
  final env = await AccountEnv.create(tester);
  env.client.signedInAccount = account;
  setTestSize(tester, size);
  await tester.pumpWidget(
    harness(
      const SingleChildScrollView(child: AccountSettingsSection()),
      brightness: brightness,
      locale: locale,
    ),
  );
  await tester.pumpAndSettle();
  return env;
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await _settle(tester);
}

Future<void> _type(WidgetTester tester, String code) async {
  await tester.enterText(find.byKey(_code), code);
  await tester.pump();
}

/// Opens the setup from the notice an administrator without two-step verification sees.
Future<AccountEnv> _openSetup(
  WidgetTester tester, {
  String account = MockAccounts.untrustedAdmin,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  Size size = const Size(900, 900),
}) async {
  final env = await _pump(
    tester,
    account: account,
    brightness: brightness,
    locale: locale,
    size: size,
  );
  await _tap(tester, find.byKey(_start));
  return env;
}

void main() {
  group('turning it on', () {
    testWidgets('the reminder button gets a key and shows it as a code and as text', (
      tester,
    ) async {
      final env = await _openSetup(tester);

      expect(env.client.mockAccountCalls, contains('totpSetup'));
      expect(find.text('Turn on two-step verification'), findsOneWidget);
      expect(find.byKey(_qr), findsOneWidget);
      expect(find.byKey(_secret), findsOneWidget);
      expect(find.text('JBSW Y3DP EHPK 3PXP'), findsOneWidget);
      expect(find.text('Add it to your authenticator app'), findsOneWidget);
      expect(find.text('Enter the code to confirm'), findsOneWidget);
      // Nothing is sent until the code is complete.
      expect(tester.widget<FilledButton>(find.byKey(_confirm)).onPressed, isNull);
      await _type(tester, '123');
      expect(tester.widget<FilledButton>(find.byKey(_confirm)).onPressed, isNull);
      await _type(tester, _goodCode);
      expect(tester.widget<FilledButton>(find.byKey(_confirm)).onPressed, isNotNull);
      expect(env.client.mockAccountCalls, isNot(contains('totpEnable')));
    });

    testWidgets('the key can be copied as it is, without the gaps', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
        call,
      ) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await _openSetup(tester);

      await _tap(tester, find.byKey(_copyKey));
      expect(copied, 'JBSWY3DPEHPK3PXP');
    });

    testWidgets('a wrong code is refused and the key stays on screen for another try', (
      tester,
    ) async {
      final env = await _openSetup(tester);

      await _type(tester, _badCode);
      await _tap(tester, find.byKey(_confirm));

      expect(find.byKey(_error), findsOneWidget);
      expect(find.text("That code didn't work"), findsOneWidget);
      expect(find.textContaining('wait for the next one'), findsOneWidget);
      expect(tester.widget<TextField>(find.byKey(_code)).controller!.text, isEmpty);
      expect(find.byKey(_qr), findsOneWidget);
      expect(env.client.currentUser!.totpEnabled, isFalse);

      // Writing again takes the message away.
      await _type(tester, '1');
      expect(find.byKey(_error), findsNothing);
    });

    testWidgets('the right code turns it on; an administrator is asked to sign in again', (
      tester,
    ) async {
      final env = await _openSetup(tester);

      await _type(tester, _goodCode);
      await _tap(tester, find.byKey(_confirm));

      expect(env.client.mockAccountCalls, containsAllInOrder(['totpSetup', 'totpEnable']));
      expect(env.client.currentUser!.totpEnabled, isTrue);
      expect(find.byKey(_done), findsOneWidget);
      expect(find.text('Turned on'), findsOneWidget);
      expect(
        find.textContaining(
          'Sign out and sign in again with “password + verification code”. Only then can your '
          'phone approve admin sign-ins from outside your network.',
        ),
        findsOneWidget,
      );
      expect(find.text('Sign in again now'), findsWidgets);
      expect(find.text('Later'), findsOneWidget);
      // The key and the box for the code are gone.
      expect(find.byKey(_qr), findsNothing);
      expect(find.byKey(_code), findsNothing);
    });

    testWidgets('"Later" leaves a reminder behind that asks again', (tester) async {
      await _openSetup(tester);
      await _type(tester, _goodCode);
      await _tap(tester, find.byKey(_confirm));

      await _tap(tester, find.text('Later'));

      expect(find.byKey(_done), findsNothing);
      expect(find.byKey(_notice), findsNothing);
      expect(find.byKey(_againNotice), findsOneWidget);
      expect(find.text('Sign in again to finish'), findsOneWidget);
    });

    testWidgets('"Sign in again now" signs out and opens the sign-in for the same name', (
      tester,
    ) async {
      final env = await _openSetup(tester);
      await _type(tester, _goodCode);
      await _tap(tester, find.byKey(_confirm));

      await _tap(tester, find.byKey(_signInAgainButton));

      expect(env.client.mockAccountCalls, contains('signOut'));
      expect(env.client.currentUser, isNull);
      expect(find.text('Sign in'), findsWidgets);
      expect(
        tester.widget<TextField>(find.byKey(const ValueKey('sign-in-username'))).controller!.text,
        MockAccounts.untrustedAdmin,
      );

      // Password and code, as the account asks for them now.
      await tester.enterText(
        find.byKey(const ValueKey('sign-in-password')),
        MockAccounts.password,
      );
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);
      expect(find.byKey(const ValueKey('sign-in-code')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('sign-in-code')), _goodCode);
      await _settle(tester);

      final user = env.client.currentUser!;
      expect(user.username, MockAccounts.untrustedAdmin);
      expect(user.totpEnabled, isTrue);
      expect(user.adminTrusted, isTrue);
      expect(find.byKey(_againNotice), findsNothing);
      expect(find.byKey(_notice), findsNothing);
    });

    testWidgets('an ordinary user is only told how signing in changes', (tester) async {
      final env = await _pump(tester);

      await _tap(tester, find.byKey(_enable));
      await _type(tester, _goodCode);
      await _tap(tester, find.byKey(_confirm));

      expect(env.client.currentUser!.totpEnabled, isTrue);
      expect(find.text('Turned on'), findsOneWidget);
      expect(
        find.textContaining('From now on, signing in needs your password and the 6-digit code'),
        findsOneWidget,
      );
      expect(find.byKey(_signInAgainButton), findsNothing);
      expect(find.text('Later'), findsNothing);

      await _tap(tester, find.text('Done'));
      expect(find.byKey(_done), findsNothing);
      expect(find.byKey(_againNotice), findsNothing);
      expect(find.byKey(_disable), findsOneWidget);
    });

    testWidgets('the Enter key sends the code too', (tester) async {
      final env = await _openSetup(tester);
      await _type(tester, _goodCode);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);
      expect(env.client.currentUser!.totpEnabled, isTrue);
    });

    testWidgets('closing without a code turns nothing on', (tester) async {
      final env = await _openSetup(tester);
      await _tap(tester, find.text('Cancel'));
      expect(find.byKey(_qr), findsNothing);
      expect(env.client.currentUser!.totpEnabled, isFalse);
      expect(env.client.mockAccountCalls, isNot(contains('totpEnable')));
      expect(find.byKey(_notice), findsOneWidget);
    });
  });

  group('when something goes wrong', () {
    testWidgets('a key that could not be fetched says why and can be asked for again', (
      tester,
    ) async {
      final env = await _pump(tester, account: MockAccounts.untrustedAdmin);
      env.client.failNext('totpSetup', const KdError(KdErrorCode.network));
      await _tap(tester, find.byKey(_start));

      expect(find.text("Couldn't start setup"), findsOneWidget);
      expect(find.text("Can't reach the server"), findsOneWidget);
      expect(find.byKey(_qr), findsNothing);

      await _tap(tester, find.byKey(const ValueKey('two-step-retry')));
      expect(find.byKey(_qr), findsOneWidget);
    });

    testWidgets(
      'an administrator refused from outside is told where to turn it on, and can retry',
      (tester) async {
        final env = await _pump(tester, account: MockAccounts.untrustedAdmin);
        env.client.failNext('totpSetup', const KdError('two_step_setup_untrusted'));
        await _tap(tester, find.byKey(_start));

        expect(find.text("Couldn't start setup"), findsOneWidget);
        expect(find.text('Not available from this network'), findsOneWidget);
        expect(
          find.text(
            'An administrator account has to turn on two-step verification from your home or '
            'office network, or ask your server administrator to allow it once.',
          ),
          findsOneWidget,
        );
        // The way to allow it is for the server's operator; the screen names no command.
        expect(find.textContaining('allow-two-step-setup'), findsNothing);
        expect(find.byKey(_qr), findsNothing);

        // Once it is allowed, asking again gets a key.
        await _tap(tester, find.byKey(const ValueKey('two-step-retry')));
        expect(find.text('Not available from this network'), findsNothing);
        expect(find.byKey(_qr), findsOneWidget);
      },
    );

    testWidgets('the same refusal in Chinese, dark, in a narrow window', (tester) async {
      final env = await _pump(
        tester,
        account: MockAccounts.untrustedAdmin,
        brightness: Brightness.dark,
        locale: const Locale('zh'),
        size: const Size(360, 900),
      );
      env.client.failNext('totpSetup', const KdError('two_step_setup_untrusted'));
      await _tap(tester, find.byKey(_start));

      expect(find.text('当前网络不能开启两步验证'), findsOneWidget);
      expect(find.text('管理员账号要在家里或公司内网开启两步验证，或者请服务器管理员放行一次。'), findsOneWidget);
      expect(find.byKey(const ValueKey('two-step-retry')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('an account that already has it is told so, with nothing to retry', (
      tester,
    ) async {
      final env = await _pump(tester, account: MockAccounts.untrustedAdmin);
      env.client.failNext('totpSetup', const KdError('conflict'));
      await _tap(tester, find.byKey(_start));

      expect(find.text('Already turned on'), findsOneWidget);
      expect(find.byKey(const ValueKey('two-step-retry')), findsNothing);
    });

    testWidgets('a lost session at the start has nothing to retry', (tester) async {
      final env = await _pump(tester, account: MockAccounts.untrustedAdmin);
      env.client.failNext('totpSetup', const KdError(KdErrorCode.notSignedIn));
      await _tap(tester, find.byKey(_start));

      expect(find.text("You've been signed out"), findsOneWidget);
      expect(find.byKey(const ValueKey('two-step-retry')), findsNothing);
    });

    testWidgets('a key that has expired can be swapped for a new one', (tester) async {
      final env = await _openSetup(tester);
      env.client.failNext('totpEnable', const KdError('invalid_request'));

      await _type(tester, _goodCode);
      await _tap(tester, find.byKey(_confirm));
      expect(find.text('The key has expired'), findsOneWidget);

      await _tap(tester, find.byKey(const ValueKey('two-step-new-key')));
      expect(find.text('The key has expired'), findsNothing);
      expect(find.byKey(_qr), findsOneWidget);
      expect(env.client.mockAccountCalls.where((c) => c == 'totpSetup'), hasLength(2));
    });

    testWidgets('too many attempts, a lost session and an outage each get their own words', (
      tester,
    ) async {
      final env = await _openSetup(tester);
      final cases = {
        const KdError(KdErrorCode.rateLimited): 'Too many attempts',
        const KdError(KdErrorCode.notSignedIn): "You've been signed out",
        const KdError(KdErrorCode.network): "Can't reach the server",
        const KdError('boom'): 'Something went wrong',
      };
      for (final entry in cases.entries) {
        env.client.failNext('totpEnable', entry.key);
        await _type(tester, _goodCode);
        await _tap(tester, find.byKey(_confirm));
        expect(find.text(entry.value), findsOneWidget, reason: entry.key.code);
        expect(find.byKey(_qr), findsOneWidget);
      }
      expect(find.textContaining('(boom)'), findsOneWidget);
    });
  });

  group('turning it off', () {
    testWidgets('an account that has it sees it is on, and asks for a code to turn it off', (
      tester,
    ) async {
      final env = await _pump(tester, account: MockAccounts.withTotp);
      expect(find.byKey(_enable), findsNothing);
      expect(find.textContaining('On. Signing in needs your password'), findsOneWidget);

      await _tap(tester, find.byKey(_disable));
      expect(find.text('Turn off two-step verification'), findsOneWidget);
      expect(
        find.textContaining('After this, signing in needs only your password'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('two-step-disable-admin')), findsNothing);
      expect(tester.widget<FilledButton>(find.byKey(_disableConfirm)).onPressed, isNull);

      await _type(tester, _badCode);
      await _tap(tester, find.byKey(_disableConfirm));
      expect(find.text("That code didn't work"), findsOneWidget);
      expect(env.client.currentUser!.totpEnabled, isTrue);

      await _type(tester, _goodCode);
      await _tap(tester, find.byKey(_disableConfirm));
      expect(env.client.mockAccountCalls, contains('totpDisable'));
      expect(env.client.currentUser!.totpEnabled, isFalse);
      expect(find.text('Turn off two-step verification'), findsNothing);
      expect(find.text('Two-step verification is off'), findsOneWidget);
      expect(find.byKey(_enable), findsOneWidget);
      expect(find.byKey(_disable), findsNothing);
    });

    testWidgets('an administrator is warned about what it costs, and gets the reminder back', (
      tester,
    ) async {
      final env = await _pump(tester, account: MockAccounts.admin);
      expect(find.byKey(_notice), findsNothing);

      await _tap(tester, find.byKey(_disable));
      expect(find.byKey(const ValueKey('two-step-disable-admin')), findsOneWidget);
      expect(
        find.textContaining('no longer be able to approve admin sign-ins'),
        findsOneWidget,
      );

      await _type(tester, _goodCode);
      await _tap(tester, find.byKey(_disableConfirm));
      expect(env.client.currentUser!.totpEnabled, isFalse);
      expect(find.byKey(_notice), findsOneWidget);
    });

    testWidgets('closing without a code leaves it on', (tester) async {
      final env = await _pump(tester, account: MockAccounts.withTotp);
      await _tap(tester, find.byKey(_disable));
      await _tap(tester, find.text('Cancel'));
      expect(find.text('Turn off two-step verification'), findsNothing);
      expect(env.client.currentUser!.totpEnabled, isTrue);
      expect(env.client.mockAccountCalls, isNot(contains('totpDisable')));
    });

    testWidgets('a refused request explains itself and keeps the dialog open', (tester) async {
      final env = await _pump(tester, account: MockAccounts.withTotp);
      await _tap(tester, find.byKey(_disable));
      env.client.failNext('totpDisable', const KdError(KdErrorCode.rateLimited));
      await _type(tester, _goodCode);
      await _tap(tester, find.byKey(_disableConfirm));

      expect(find.text('Too many attempts'), findsOneWidget);
      expect(find.text('Turn off two-step verification'), findsOneWidget);
      expect(env.client.currentUser!.totpEnabled, isTrue);
    });
  });

  group('looks', () {
    testWidgets('the setup reads well in Chinese, dark, in a narrow window', (tester) async {
      await _openSetup(
        tester,
        brightness: Brightness.dark,
        locale: const Locale('zh'),
        size: const Size(360, 900),
      );
      expect(find.text('开启两步验证'), findsWidgets);
      expect(find.text('添加到验证器应用'), findsOneWidget);
      expect(find.text('输入验证码确认'), findsOneWidget);
      expect(find.byKey(_qr), findsOneWidget);
      expect(find.text('确认开启'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await _type(tester, _goodCode);
      await _tap(tester, find.byKey(_confirm));
      expect(
        find.textContaining('请退出后用「密码 + 验证码」重新登录，之后才能在外网用手机批准管理登录。'),
        findsWidgets,
      );
      expect(find.text('现在重新登录'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('turning it off reads well in Chinese, dark, in a narrow window', (tester) async {
      await _pump(
        tester,
        account: MockAccounts.admin,
        brightness: Brightness.dark,
        locale: const Locale('zh'),
        size: const Size(360, 900),
      );
      await _tap(tester, find.byKey(_disable));
      expect(find.text('关闭两步验证'), findsWidgets);
      expect(find.text('手机批准将停用'), findsOneWidget);
      expect(find.text('确认关闭'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
