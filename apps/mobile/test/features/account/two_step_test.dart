import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/account/account_settings.dart';

import '../../support/harness.dart';
import '../connect/settle.dart';
import '_account_harness.dart';

const _start = ValueKey('two-step-start');
const _row = ValueKey('account-two-step');
const _qr = ValueKey('two-step-qr');
const _secret = ValueKey('two-step-secret');
const _copyKey = ValueKey('two-step-copy-key');
const _code = ValueKey('two-step-code');
const _confirm = ValueKey('two-step-confirm');
const _error = ValueKey('two-step-error');
const _done = ValueKey('two-step-done');
const _signInAgainButton = ValueKey('two-step-sign-in-again');
const _later = ValueKey('two-step-later');
const _againNotice = ValueKey('two-step-again-notice');
const _notice = ValueKey('two-step-notice');
const _disableConfirm = ValueKey('two-step-disable-confirm');

const _goodCode = MockAccounts.totpCode;
const _badCode = '000000';

class _Section extends StatelessWidget {
  const _Section();

  @override
  Widget build(BuildContext context) => const Scaffold(
    body: SingleChildScrollView(padding: EdgeInsets.all(16), child: AccountSettingsSection()),
  );
}

Future<AccountSpyClient> _pump(
  WidgetTester tester, {
  String account = MockAccounts.plain,
  LanguageSetting language = LanguageSetting.en,
  ThemeSetting theme = ThemeSetting.light,
  Size size = kPhone,
}) => pumpAccount(
  tester,
  const _Section(),
  account: account,
  language: language,
  theme: theme,
  size: size,
);

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await settle(tester);
}

Future<void> _type(WidgetTester tester, String code) async {
  await tester.ensureVisible(find.byKey(_code));
  await tester.enterText(find.byKey(_code), code);
  await tester.pump();
}

bool _enabled(WidgetTester tester, Finder button) =>
    tester.widget<FilledButton>(button).onPressed != null;

/// Opens the setup page from the notice an administrator without two-step verification sees.
Future<AccountSpyClient> _openSetup(
  WidgetTester tester, {
  String account = MockAccounts.untrustedAdmin,
  LanguageSetting language = LanguageSetting.en,
  ThemeSetting theme = ThemeSetting.light,
  Size size = kPhone,
}) async {
  final client = await _pump(
    tester,
    account: account,
    language: language,
    theme: theme,
    size: size,
  );
  await _tap(tester, find.byKey(_start));
  return client;
}

void main() {
  group('turning it on', () {
    testWidgets('the reminder button gets a key and shows it as text to copy and as a code', (
      tester,
    ) async {
      final client = await _openSetup(tester);

      expect(client.mockAccountCalls, contains('totpSetup'));
      expect(find.text('Turn on two-step verification'), findsOneWidget);
      expect(find.byKey(_secret), findsOneWidget);
      expect(find.text('JBSW Y3DP EHPK 3PXP'), findsOneWidget);
      expect(find.byKey(_copyKey), findsOneWidget);
      expect(find.byKey(_qr), findsOneWidget);
      // On a phone the authenticator is usually on the same device: say how to use the key.
      expect(find.textContaining('Is your authenticator app on this phone?'), findsOneWidget);
      expect(find.textContaining('Enter a setup key'), findsOneWidget);
      // Nothing is sent until the code is complete.
      expect(_enabled(tester, find.byKey(_confirm)), isFalse);
      await _type(tester, '123');
      expect(_enabled(tester, find.byKey(_confirm)), isFalse);
      await _type(tester, _goodCode);
      expect(_enabled(tester, find.byKey(_confirm)), isTrue);
      expect(client.mockAccountCalls, isNot(contains('totpEnable')));
    });

    testWidgets('the key is copied as it is, without the gaps, with a word that it was', (
      tester,
    ) async {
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
      expect(find.text('Key copied'), findsWidgets);
    });

    testWidgets('a wrong code is refused and the key stays for another try', (tester) async {
      final client = await _openSetup(tester);

      await _type(tester, _badCode);
      await _tap(tester, find.byKey(_confirm));

      expect(find.byKey(_error), findsOneWidget);
      expect(find.text("That code didn't work"), findsOneWidget);
      expect(find.textContaining('wait for the next one'), findsOneWidget);
      expect(tester.widget<TextField>(find.byKey(_code)).controller!.text, isEmpty);
      expect(find.byKey(_qr), findsOneWidget);
      expect(client.currentUser!.totpEnabled, isFalse);

      // Writing again takes the message away.
      await _type(tester, '1');
      expect(find.byKey(_error), findsNothing);
    });

    testWidgets('the right code turns it on; an administrator is asked to sign in again', (
      tester,
    ) async {
      final client = await _openSetup(tester);

      await _type(tester, _goodCode);
      await _tap(tester, find.byKey(_confirm));

      expect(client.mockAccountCalls, containsAllInOrder(['totpSetup', 'totpEnable']));
      expect(client.currentUser!.totpEnabled, isTrue);
      expect(find.byKey(_done), findsOneWidget);
      expect(find.text('Turned on'), findsOneWidget);
      expect(
        find.textContaining(
          'Sign out and sign in again with “password + verification code”. Only then can your '
          'phone approve admin sign-ins from outside your network.',
        ),
        findsOneWidget,
      );
      expect(find.byKey(_signInAgainButton), findsOneWidget);
      expect(find.text('Sign in again now'), findsOneWidget);
      expect(find.text('Later'), findsOneWidget);
      expect(find.byKey(_qr), findsNothing);
      expect(find.byKey(_code), findsNothing);
    });

    testWidgets('"Later" leaves a reminder behind that asks again', (tester) async {
      await _openSetup(tester);
      await _type(tester, _goodCode);
      await _tap(tester, find.byKey(_confirm));

      await _tap(tester, find.byKey(_later));

      expect(find.byKey(_done), findsNothing);
      expect(find.byKey(_notice), findsNothing);
      expect(find.byKey(_againNotice), findsOneWidget);
      expect(find.text('Sign in again to finish'), findsOneWidget);
    });

    testWidgets('"Sign in again now" signs out and opens the sign-in for the same name', (
      tester,
    ) async {
      final client = await _openSetup(tester);
      await _type(tester, _goodCode);
      await _tap(tester, find.byKey(_confirm));

      await _tap(tester, find.byKey(_signInAgainButton));

      expect(client.mockAccountCalls, contains('signOut'));
      expect(client.currentUser, isNull);
      expect(
        tester.widget<TextField>(find.byKey(const ValueKey('sign-in-username'))).controller!.text,
        MockAccounts.untrustedAdmin,
      );

      await tester.enterText(
        find.byKey(const ValueKey('sign-in-password')),
        MockAccounts.password,
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('sign-in-submit')));
      await settle(tester);
      expect(find.byKey(const ValueKey('sign-in-code')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('sign-in-code')), _goodCode);
      await settle(tester);

      final user = client.currentUser!;
      expect(user.username, MockAccounts.untrustedAdmin);
      expect(user.totpEnabled, isTrue);
      expect(user.adminTrusted, isTrue);
      expect(find.byKey(_againNotice), findsNothing);
      expect(find.byKey(_notice), findsNothing);
    });

    testWidgets('an ordinary user is only told how signing in changes', (tester) async {
      final client = await _pump(tester);
      expect(find.text('Turn on'), findsOneWidget);

      await _tap(tester, find.byKey(_row));
      await _type(tester, _goodCode);
      await _tap(tester, find.byKey(_confirm));

      expect(client.currentUser!.totpEnabled, isTrue);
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
      expect(find.text('Turn off'), findsOneWidget);
    });

    testWidgets('leaving the page without a code turns nothing on', (tester) async {
      final client = await _openSetup(tester);
      await tester.pageBack();
      await settle(tester);
      expect(find.byKey(_qr), findsNothing);
      expect(client.currentUser!.totpEnabled, isFalse);
      expect(client.mockAccountCalls, isNot(contains('totpEnable')));
      expect(find.byKey(_notice), findsOneWidget);
    });
  });

  group('when something goes wrong', () {
    testWidgets('a key that could not be fetched says why and can be asked for again', (
      tester,
    ) async {
      final client = await _pump(tester, account: MockAccounts.untrustedAdmin);
      client.failNext('totpSetup', const KdError(KdErrorCode.network));
      await _tap(tester, find.byKey(_start));

      expect(find.text("Couldn't start setup"), findsOneWidget);
      expect(find.text("Can't reach the server"), findsOneWidget);
      expect(find.byKey(_qr), findsNothing);

      await _tap(tester, find.byKey(const ValueKey('two-step-retry')));
      expect(find.byKey(_qr), findsOneWidget);
    });

    testWidgets(
      'an administrator refused from outside is told where to turn it on, and can retry',
      (
        tester,
      ) async {
        final client = await _pump(tester, account: MockAccounts.untrustedAdmin);
        client.failNext('totpSetup', const KdError('two_step_setup_untrusted'));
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

    testWidgets('the same refusal in Chinese', (tester) async {
      final client = await _pump(
        tester,
        account: MockAccounts.untrustedAdmin,
        language: LanguageSetting.zh,
      );
      client.failNext('totpSetup', const KdError('two_step_setup_untrusted'));
      await _tap(tester, find.byKey(_start));

      expect(find.text('当前网络不能开启两步验证'), findsOneWidget);
      expect(find.text('管理员账号要在家里或公司内网开启两步验证，或者请服务器管理员放行一次。'), findsOneWidget);
    });

    testWidgets('an account that already has it is told so, with nothing to retry', (
      tester,
    ) async {
      final client = await _pump(tester, account: MockAccounts.untrustedAdmin);
      client.failNext('totpSetup', const KdError('conflict'));
      await _tap(tester, find.byKey(_start));

      expect(find.text('Already turned on'), findsOneWidget);
      expect(find.byKey(const ValueKey('two-step-retry')), findsNothing);
    });

    testWidgets('a lost session at the start has nothing to retry', (tester) async {
      final client = await _pump(tester, account: MockAccounts.untrustedAdmin);
      client.failNext('totpSetup', const KdError(KdErrorCode.notSignedIn));
      await _tap(tester, find.byKey(_start));

      expect(find.text("You've been signed out"), findsOneWidget);
      expect(find.byKey(const ValueKey('two-step-retry')), findsNothing);
    });

    testWidgets('a key that has expired can be swapped for a new one', (tester) async {
      final client = await _openSetup(tester);
      client.failNext('totpEnable', const KdError('invalid_request'));

      await _type(tester, _goodCode);
      await _tap(tester, find.byKey(_confirm));
      expect(find.text('The key has expired'), findsOneWidget);

      await _tap(tester, find.byKey(const ValueKey('two-step-new-key')));
      expect(find.text('The key has expired'), findsNothing);
      expect(find.byKey(_qr), findsOneWidget);
      expect(client.mockAccountCalls.where((c) => c == 'totpSetup'), hasLength(2));
    });

    testWidgets('too many attempts, a lost session and an outage each get their own words', (
      tester,
    ) async {
      final client = await _openSetup(tester);
      final cases = {
        const KdError(KdErrorCode.rateLimited): 'Too many attempts',
        const KdError(KdErrorCode.notSignedIn): "You've been signed out",
        const KdError(KdErrorCode.network): "Can't reach the server",
        const KdError('boom'): 'Something went wrong',
      };
      for (final entry in cases.entries) {
        client.failNext('totpEnable', entry.key);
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
      final client = await _pump(tester, account: MockAccounts.withTotp);
      expect(find.textContaining('On. Signing in needs your password'), findsOneWidget);
      expect(find.text('Turn off'), findsOneWidget);

      await _tap(tester, find.byKey(_row));
      expect(find.text('Turn off two-step verification'), findsOneWidget);
      expect(
        find.textContaining('After this, signing in needs only your password'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('two-step-disable-admin')), findsNothing);
      expect(_enabled(tester, find.byKey(_disableConfirm)), isFalse);

      await _type(tester, _badCode);
      await _tap(tester, find.byKey(_disableConfirm));
      expect(find.text("That code didn't work"), findsOneWidget);
      expect(client.currentUser!.totpEnabled, isTrue);

      await _type(tester, _goodCode);
      await _tap(tester, find.byKey(_disableConfirm));
      expect(client.mockAccountCalls, contains('totpDisable'));
      expect(client.currentUser!.totpEnabled, isFalse);
      expect(find.text('Turn off two-step verification'), findsNothing);
      expect(find.text('Two-step verification is off'), findsOneWidget);
      expect(find.text('Turn on'), findsOneWidget);
    });

    testWidgets('an administrator is warned about what it costs, and gets the reminder back', (
      tester,
    ) async {
      final client = await _pump(tester, account: MockAccounts.admin);
      expect(find.byKey(_notice), findsNothing);

      await _tap(tester, find.byKey(_row));
      expect(find.byKey(const ValueKey('two-step-disable-admin')), findsOneWidget);
      expect(find.textContaining('no longer be able to approve admin sign-ins'), findsOneWidget);

      await _type(tester, _goodCode);
      await _tap(tester, find.byKey(_disableConfirm));
      expect(client.currentUser!.totpEnabled, isFalse);
      expect(find.byKey(_notice), findsOneWidget);
    });

    testWidgets('closing without a code leaves it on', (tester) async {
      final client = await _pump(tester, account: MockAccounts.withTotp);
      await _tap(tester, find.byKey(_row));
      await _tap(tester, find.byKey(const ValueKey('two-step-disable-cancel')));
      expect(find.text('Turn off two-step verification'), findsNothing);
      expect(client.currentUser!.totpEnabled, isTrue);
      expect(client.mockAccountCalls, isNot(contains('totpDisable')));
    });

    testWidgets('a refused request explains itself and keeps the sheet open', (tester) async {
      final client = await _pump(tester, account: MockAccounts.withTotp);
      await _tap(tester, find.byKey(_row));
      client.failNext('totpDisable', const KdError(KdErrorCode.rateLimited));
      await _type(tester, _goodCode);
      await _tap(tester, find.byKey(_disableConfirm));

      expect(find.text('Too many attempts'), findsOneWidget);
      expect(find.text('Turn off two-step verification'), findsOneWidget);
      expect(client.currentUser!.totpEnabled, isTrue);
    });
  });

  group('looks', () {
    testWidgets('the setup reads well in Chinese, dark, on a small phone', (tester) async {
      await _openSetup(
        tester,
        language: LanguageSetting.zh,
        theme: ThemeSetting.dark,
        size: kSmallPhone,
      );
      expect(find.text('开启两步验证'), findsOneWidget);
      expect(find.text('添加到验证器应用'), findsOneWidget);
      expect(find.text('复制密钥'), findsOneWidget);
      expect(find.textContaining('验证器应用就在这台手机上？'), findsOneWidget);
      expect(find.text('确认开启'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await _type(tester, _goodCode);
      await _tap(tester, find.byKey(_confirm));
      expect(
        find.textContaining('请退出后用「密码 + 验证码」重新登录，之后才能在外网用手机批准管理登录。'),
        findsOneWidget,
      );
      expect(find.text('现在重新登录'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('turning it off reads well in Chinese, dark, on a small phone', (tester) async {
      await _pump(
        tester,
        account: MockAccounts.admin,
        language: LanguageSetting.zh,
        theme: ThemeSetting.dark,
        size: kSmallPhone,
      );
      await _tap(tester, find.byKey(_row));
      expect(find.text('关闭两步验证'), findsOneWidget);
      expect(find.text('手机批准将停用'), findsOneWidget);
      expect(find.text('确认关闭'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
