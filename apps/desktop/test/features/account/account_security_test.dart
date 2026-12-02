import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/account/account_settings.dart';
import 'package:kubedesk_desktop/features/account/account_support.dart';

import '../onboarding/_harness.dart' show harness, setTestSize;
import '_account_harness.dart';

const _notice = ValueKey('two-step-notice');
const _start = ValueKey('two-step-start');
const _recent = ValueKey('account-recent-logins');

Future<AccountEnv> _pump(
  WidgetTester tester, {
  String? user,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  Size size = const Size(900, 900),
}) async {
  final env = await AccountEnv.create(tester);
  if (user != null) env.client.signedInAccount = user;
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

void main() {
  group('two-step reminder', () {
    testWidgets('an administrator without it is told, with a button that starts turning it on', (
      tester,
    ) async {
      await _pump(tester, user: MockAccounts.untrustedAdmin);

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

    testWidgets('an administrator who has it, and an ordinary user, are left alone', (
      tester,
    ) async {
      await _pump(tester, user: MockAccounts.admin);
      expect(find.byKey(_notice), findsNothing);

      await _pump(tester, user: MockAccounts.plain);
      expect(find.byKey(_notice), findsNothing);
    });

    testWidgets('is shown in Chinese, dark and narrow', (tester) async {
      await _pump(
        tester,
        user: MockAccounts.untrustedAdmin,
        brightness: Brightness.dark,
        locale: const Locale('zh'),
        size: const Size(360, 900),
      );
      expect(find.text('尚未开启两步验证'), findsOneWidget);
      expect(find.textContaining('开启两步验证后，才能在外网用手机批准管理登录。'), findsOneWidget);
      expect(find.text('立即开启'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('only an administrator without it needs the reminder', () {
      AccountUser user({required bool admin, required bool totp}) => AccountUser(
        id: 'u',
        username: 'u',
        displayName: 'U',
        isAdmin: admin,
        totpEnabled: totp,
      );
      expect(needsTwoStepReminder(user(admin: true, totp: false)), isTrue);
      expect(needsTwoStepReminder(user(admin: true, totp: true)), isFalse);
      expect(needsTwoStepReminder(user(admin: false, totp: false)), isFalse);
    });

    test('only an administrator whose session came before the code has to sign in again', () {
      AccountUser user({required bool admin, required bool totp, required bool trusted}) =>
          AccountUser(
            id: 'u',
            username: 'u',
            displayName: 'U',
            isAdmin: admin,
            totpEnabled: totp,
            adminTrusted: trusted,
          );
      expect(needsSignInAgain(user(admin: true, totp: true, trusted: false)), isTrue);
      expect(needsSignInAgain(user(admin: true, totp: true, trusted: true)), isFalse);
      expect(needsSignInAgain(user(admin: true, totp: false, trusted: false)), isFalse);
      expect(needsSignInAgain(user(admin: false, totp: true, trusted: false)), isFalse);
    });
  });

  group('recent sign-ins', () {
    testWidgets('lists the account\'s sign-ins with time, client, address, method and result', (
      tester,
    ) async {
      final env = await _pump(tester);
      // The failures the account itself caused, newest on top.
      await expectLater(
        env.client.signIn(username: 'alex', password: 'wrong'),
        throwsA(isA<KdError>()),
      );

      await tester.tap(find.byKey(_recent));
      await _settle(tester);

      expect(find.text('Recent sign-ins'), findsWidgets);
      expect(find.byKey(const ValueKey('recent-logins-list')), findsOneWidget);
      expect(find.text('Failed'), findsOneWidget);
      expect(find.text('Success'), findsOneWidget);
      expect(find.textContaining('Password · Preview client · 192.0.2.1'), findsOneWidget);
      expect(find.textContaining('Renewal · Preview client · 192.0.2.1'), findsOneWidget);
      // Newest first.
      expect(
        tester.getTopLeft(find.text('Failed')).dy,
        lessThan(tester.getTopLeft(find.text('Success')).dy),
      );
      expect(env.client.mockAccountCalls, contains('recentLogins'));

      await tester.tap(find.text('Close'));
      await _settle(tester);
      expect(find.byKey(const ValueKey('recent-logins-list')), findsNothing);
    });

    testWidgets('names every kind of result and method', (tester) async {
      final env = await _pump(tester);
      // The mock records these as the account tries them.
      for (var i = 0; i < 3; i++) {
        await expectLater(
          env.client.signIn(username: 'alex', password: 'wrong'),
          throwsA(isA<KdError>()),
        );
      }
      await expectLater(
        env.client.signIn(username: 'alex', password: MockAccounts.password),
        throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.captchaRequired)),
      );
      env.client.recordMockQrDecision(approved: true);
      env.client.recordMockQrDecision(approved: false);

      await tester.tap(find.byKey(_recent));
      await _settle(tester);
      for (final label in ['Failed', 'Image required', 'Scan approved', 'Scan declined']) {
        expect(find.text(label), findsWidgets, reason: label);
      }
      expect(find.textContaining('Scan ·'), findsNWidgets(2));
    });

    testWidgets('says so when there is nothing yet', (tester) async {
      await _pump(tester, user: 'someone-new');
      await tester.tap(find.byKey(_recent));
      await _settle(tester);
      expect(find.text('No sign-ins recorded yet'), findsOneWidget);
    });

    testWidgets('a failed load can be tried again', (tester) async {
      final env = await _pump(tester);
      env.client.failNext('recentLogins', const KdError(KdErrorCode.network));
      await tester.tap(find.byKey(_recent));
      await _settle(tester);

      expect(find.byKey(const ValueKey('recent-logins-error')), findsOneWidget);
      expect(find.text("Couldn't load the sign-in history"), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('recent-logins-retry')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('recent-logins-list')), findsOneWidget);
    });

    testWidgets('reads well in Chinese, dark and narrow', (tester) async {
      await _pump(
        tester,
        brightness: Brightness.dark,
        locale: const Locale('zh'),
        size: const Size(360, 900),
      );
      await tester.tap(find.byKey(_recent));
      await _settle(tester);
      expect(find.text('成功'), findsOneWidget);
      expect(find.textContaining('刷新 · Preview client · 192.0.2.1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('names the browser behind a sign-in', () {
      expect(
        loginClientLabel(
          'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) '
          'Chrome/126.0.0.0 Safari/537.36',
        ),
        'Chrome · macOS',
      );
      expect(
        loginClientLabel(
          'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 '
          '(KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1',
        ),
        'Safari · iOS',
      );
      expect(loginClientLabel('KubeDesk/0.1 (macOS)'), 'KubeDesk 0.1 (macOS)');
      expect(loginClientLabel('python-requests/2.32.3'), 'python-requests/2.32.3');
      expect(loginClientLabel(null), isEmpty);
    });
  });
}
