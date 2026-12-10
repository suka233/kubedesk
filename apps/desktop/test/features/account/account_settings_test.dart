import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/account/account_settings.dart';
import 'package:kubedesk_desktop/features/account/sign_in_dialog.dart';
import 'package:kubedesk_desktop/features/settings/settings_page.dart';

import '../onboarding/_harness.dart' show harness, setTestSize;
import '_account_harness.dart';

const _signIn = ValueKey('account-sign-in');
const _signOut = ValueKey('account-sign-out');

class _Bare implements KubeDeskClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<AccountEnv> _pump(
  WidgetTester tester, {
  bool signedIn = true,
  String? user,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  Size size = const Size(900, 700),
}) async {
  final env = await AccountEnv.create(tester, signedIn: signedIn);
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
  testWidgets('signed out: who makes accounts, what signing in gives, and a Sign in button', (
    tester,
  ) async {
    await _pump(tester, signedIn: false);
    expect(find.text('Account'), findsOneWidget);
    expect(find.text('Not signed in'), findsOneWidget);
    expect(
      find.text(
        'Accounts are created by the server administrator. Sign in to see your devices and '
        'address books on the home page, and to create guest links.',
      ),
      findsOneWidget,
    );
    expect(find.byKey(_signIn), findsOneWidget);
    expect(find.byKey(_signOut), findsNothing);
  });

  testWidgets('restoring: says so instead of "Not signed in", then follows the result', (
    tester,
  ) async {
    final env = await AccountEnv.create(tester);
    env.client.beginAccountRestore();
    setTestSize(tester, const Size(900, 700));
    await tester.pumpWidget(harness(const SingleChildScrollView(child: AccountSettingsSection())));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('account-restoring')), findsOneWidget);
    expect(find.text('Restoring your account…'), findsOneWidget);
    expect(find.text('Not signed in'), findsNothing);
    expect(find.byKey(_signIn), findsNothing);

    env.client.signedInAccount = MockAccounts.plain;
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('account-restoring')), findsNothing);
    expect(find.byKey(_signOut), findsOneWidget);
  });

  testWidgets('signing in from the section shows the account and a toast', (tester) async {
    final env = await _pump(tester, signedIn: false);
    await tester.tap(find.byKey(_signIn));
    await tester.pumpAndSettle();
    expect(find.byType(SignInDialog), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('sign-in-username')), 'alex');
    await tester.enterText(find.byKey(const ValueKey('sign-in-password')), MockAccounts.password);
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in').last);
    await _settle(tester);

    expect(find.byType(SignInDialog), findsNothing);
    expect(find.text('Signed in as Alex Morgan'), findsOneWidget);
    expect(find.text('Alex Morgan'), findsOneWidget);
    expect(find.text('@alex'), findsOneWidget);
    expect(find.byKey(_signOut), findsOneWidget);
    expect(find.byKey(_signIn), findsNothing);
    expect(env.client.account.currentUser, isNotNull);
  });

  testWidgets('signed in: name, user name and the status pills of the account', (tester) async {
    await _pump(tester);
    expect(find.text('Alex Morgan'), findsOneWidget);
    expect(find.text('@alex'), findsOneWidget);
    // The plain account has neither status.
    expect(find.text('Administrator'), findsNothing);
    expect(find.text('Two-step verification on'), findsNothing);
  });

  testWidgets('an administrator with two-step verification shows both statuses', (tester) async {
    final env = await _pump(tester, user: MockAccounts.admin);
    expect(env.client.account.currentUser?.isAdmin, isTrue);
    expect(find.text('Root Admin'), findsOneWidget);
    expect(find.text('Administrator'), findsOneWidget);
    expect(find.text('Two-step verification on'), findsOneWidget);
  });

  testWidgets('a change of account elsewhere updates the section', (tester) async {
    final env = await _pump(tester);
    env.client.signedInAccount = null;
    await tester.pump();
    await tester.pump();
    expect(find.text('Not signed in'), findsOneWidget);
    env.client.signedInAccount = MockAccounts.withTotp;
    await tester.pump();
    await tester.pump();
    expect(find.text('Sam Rivera'), findsOneWidget);
    expect(find.text('Two-step verification on'), findsOneWidget);
  });

  testWidgets('Sign out signs out and says so', (tester) async {
    final env = await _pump(tester);
    await tester.tap(find.byKey(_signOut));
    await _settle(tester);
    expect(env.client.account.currentUser, isNull);
    expect(env.client.mockAccountCalls, contains('signOut'));
    expect(find.text('Signed out'), findsOneWidget);
    expect(find.text('Not signed in'), findsOneWidget);
    expect(find.byKey(_signIn), findsOneWidget);
  });

  testWidgets('a failed sign-out stays signed in, tells why and can be tried again', (
    tester,
  ) async {
    final env = await _pump(tester);
    env.client.failNext('signOut', const KdError(KdErrorCode.network));
    await tester.tap(find.byKey(_signOut));
    await _settle(tester);
    expect(find.textContaining("Couldn't sign out"), findsOneWidget);
    expect(env.client.account.currentUser, isNotNull);
    expect(find.text('Alex Morgan'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(find.byKey(_signOut)).onPressed, isNotNull);

    await tester.tap(find.byKey(_signOut));
    await _settle(tester);
    expect(env.client.account.currentUser, isNull);
  });

  testWidgets('a client without accounts shows no section and no gap', (tester) async {
    await _pump(tester, signedIn: false);
    await tester.pumpWidget(const SizedBox());
    KubeDeskClient.instance = _Bare();
    await tester.pumpWidget(
      harness(const SingleChildScrollView(child: AccountSettingsSection())),
    );
    await tester.pumpAndSettle();
    expect(find.text('Account'), findsNothing);
    expect(tester.getSize(find.byType(AccountSettingsSection)), Size.zero);
  });

  testWidgets('the settings page lists the section right after the server', (tester) async {
    await AccountEnv.create(tester);
    setTestSize(tester, const Size(940, 3200));
    await tester.pumpWidget(harness(SettingsPage(onBack: () {})));
    await tester.pumpAndSettle();
    final server = tester.getTopLeft(find.text('Server').first).dy;
    final account = tester.getTopLeft(find.text('Account').first).dy;
    final appearance = tester.getTopLeft(find.text('Appearance').first).dy;
    expect(account, greaterThan(server));
    expect(account, lessThan(appearance));
    expect(find.text('Alex Morgan'), findsOneWidget);
  });

  testWidgets('Chinese and dark read well, signed out and signed in', (tester) async {
    final env = await _pump(
      tester,
      signedIn: false,
      brightness: Brightness.dark,
      locale: const Locale('zh'),
    );
    expect(find.text('账号'), findsOneWidget);
    expect(find.text('未登录'), findsOneWidget);
    expect(
      find.text('账号由服务器管理员创建。登录后可以在主页看到你的设备和地址簿，也可以创建访客链接。'),
      findsOneWidget,
    );
    expect(find.text('登录'), findsOneWidget);
    env.client.signedInAccount = MockAccounts.admin;
    await tester.pump();
    await tester.pump();
    expect(find.text('管理员'), findsOneWidget);
    expect(find.text('已开启两步验证'), findsOneWidget);
    expect(find.text('退出登录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final signedIn in [false, true]) {
    testWidgets('at 360 px wide the section stacks without overflow (signed in: $signedIn)', (
      tester,
    ) async {
      await _pump(
        tester,
        signedIn: signedIn,
        user: signedIn ? MockAccounts.admin : null,
        size: const Size(360, 700),
      );
      expect(find.byKey(signedIn ? _signOut : _signIn), findsOneWidget);
      // The button sits under the text, inside the card.
      final text = tester.getTopLeft(find.text(signedIn ? 'Root Admin' : 'Not signed in')).dy;
      final button = tester.getTopLeft(find.byKey(signedIn ? _signOut : _signIn)).dy;
      expect(button, greaterThan(text));
      expect(tester.takeException(), isNull);
    });
  }
}
