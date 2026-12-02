import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/account/account_settings.dart';

import '../../support/harness.dart';
import '../connect/settle.dart';
import '_account_harness.dart';

const _notice = ValueKey('two-step-notice');
const _start = ValueKey('two-step-start');
const _recent = ValueKey('account-recent-logins');
const _list = ValueKey('recent-logins-list');

class _Section extends StatelessWidget {
  const _Section();

  @override
  Widget build(BuildContext context) => const Scaffold(
    body: SingleChildScrollView(
      padding: EdgeInsets.all(16),
      child: AccountSettingsSection(),
    ),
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

void main() {
  group('two-step reminder', () {
    testWidgets('an administrator without it is told, with a button that starts turning it on', (
      tester,
    ) async {
      await _pump(tester, account: MockAccounts.untrustedAdmin);

      expect(find.byKey(_notice), findsOneWidget);
      expect(find.text('Two-step verification is off'), findsOneWidget);
      expect(
        find.textContaining(
          'Two-step verification must be on before your phone can approve admin sign-ins from '
          'outside your network.',
        ),
        findsOneWidget,
      );
      // Nothing to copy or open elsewhere: the button starts the setup in the app.
      expect(find.byKey(_start), findsOneWidget);
      expect(find.textContaining('Copy the page address'), findsNothing);
    });

    testWidgets('an administrator who has it is left alone', (
      tester,
    ) async {
      await _pump(tester, account: MockAccounts.admin);
      expect(find.byKey(_notice), findsNothing);
    });

    testWidgets('an ordinary user is left alone', (tester) async {
      await _pump(tester);
      expect(find.byKey(_notice), findsNothing);
    });

    testWidgets('is shown in Chinese, dark, on a small phone', (tester) async {
      await _pump(
        tester,
        account: MockAccounts.untrustedAdmin,
        language: LanguageSetting.zh,
        theme: ThemeSetting.dark,
        size: kSmallPhone,
      );
      expect(find.text('尚未开启两步验证'), findsOneWidget);
      expect(find.textContaining('开启两步验证后，才能在外网用手机批准管理登录。'), findsOneWidget);
      expect(find.text('立即开启'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('recent sign-ins', () {
    testWidgets('opens a page with the account\'s sign-ins, newest first', (tester) async {
      final client = await _pump(tester);
      await expectLater(
        client.signIn(username: 'alex', password: 'wrong'),
        throwsA(isA<KdError>()),
      );

      await tester.tap(find.byKey(_recent));
      await settle(tester);

      expect(find.byKey(_list), findsOneWidget);
      expect(find.text('Failed'), findsOneWidget);
      expect(find.text('Success'), findsOneWidget);
      expect(find.textContaining('Password · Preview client · 192.0.2.1'), findsOneWidget);
      expect(find.textContaining('Renewal · Preview client · 192.0.2.1'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('Failed')).dy,
        lessThan(tester.getTopLeft(find.text('Success')).dy),
      );
      expect(client.mockAccountCalls, contains('recentLogins'));

      await tester.pageBack();
      await settle(tester);
      expect(find.byKey(_list), findsNothing);
    });

    testWidgets('names every kind of result and method', (tester) async {
      final client = await _pump(tester);
      for (var i = 0; i < 3; i++) {
        await expectLater(
          client.signIn(username: 'alex', password: 'wrong'),
          throwsA(isA<KdError>()),
        );
      }
      await expectLater(
        client.signIn(username: 'alex', password: MockAccounts.password),
        throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.captchaRequired)),
      );
      client.recordMockQrDecision(approved: true);
      client.recordMockQrDecision(approved: false);

      await tester.tap(find.byKey(_recent));
      await settle(tester);
      await tester.dragUntilVisible(
        find.text('Scan declined'),
        find.byType(SingleChildScrollView).last,
        const Offset(0, -80),
      );
      for (final label in ['Failed', 'Image required', 'Scan approved', 'Scan declined']) {
        expect(find.text(label), findsWidgets, reason: label);
      }
    });

    testWidgets('says so when there is nothing yet', (tester) async {
      await _pump(tester, account: MockAccounts.plain);
      final client = KubeDeskClient.instance as AccountSpyClient;
      client.signedInAccount = 'someone-new';
      await settle(tester);
      await tester.tap(find.byKey(_recent));
      await settle(tester);
      expect(find.text('No sign-ins recorded yet'), findsOneWidget);
    });

    testWidgets('a failed load can be tried again', (tester) async {
      final client = await _pump(tester);
      client.failNext('recentLogins', const KdError(KdErrorCode.network));
      await tester.tap(find.byKey(_recent));
      await settle(tester);

      expect(find.byKey(const ValueKey('recent-logins-error')), findsOneWidget);
      expect(find.text("Couldn't load the sign-in history"), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('recent-logins-retry')));
      await settle(tester);
      expect(find.byKey(_list), findsOneWidget);
    });

    testWidgets('reads well in Chinese, dark, on a small phone', (tester) async {
      await _pump(
        tester,
        language: LanguageSetting.zh,
        theme: ThemeSetting.dark,
        size: kSmallPhone,
      );
      await tester.tap(find.byKey(_recent));
      await settle(tester);
      expect(find.text('成功'), findsOneWidget);
      expect(find.textContaining('刷新 · Preview client · 192.0.2.1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
