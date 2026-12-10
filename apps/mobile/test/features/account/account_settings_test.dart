import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kd_ui/kd_ui.dart';
import 'package:kubedesk_mobile/features/settings/settings_page.dart';

import '../connect/settle.dart';
import '_account_harness.dart';

/// Tall enough for the whole page to be built at once.
const _tall = Size(390, 3400);

Finder get _signIn => find.byKey(const ValueKey('account-sign-in'));
Finder get _signOut => find.byKey(const ValueKey('account-sign-out'));

/// The badge under the name; the row that turns two-step verification on or off has the same words.
Finder _badge(String label) => find.widgetWithText(KdStatusPill, label);

void main() {
  testWidgets('signed out: says so and offers to sign in', (tester) async {
    await pumpAccount(tester, const SettingsPage(), size: _tall);
    expect(find.text('Account'), findsOneWidget);
    expect(find.text('Not signed in'), findsOneWidget);
    expect(
      find.text(
        'Accounts are created by the server administrator. '
        'Sign in to see your devices and create guest links.',
      ),
      findsOneWidget,
    );
    expect(_signOut, findsNothing);
    expect(_signIn, findsOneWidget);
  });

  testWidgets('restoring: says so instead of "Not signed in", then follows the result', (
    tester,
  ) async {
    final client = await pumpAccount(
      tester,
      const SettingsPage(),
      size: _tall,
      settle: false,
      setup: (client) => client.beginAccountRestore(),
    );
    await settle(tester);
    expect(find.byKey(const ValueKey('account-restoring')), findsOneWidget);
    expect(find.text('Restoring your account…'), findsOneWidget);
    expect(find.text('Not signed in'), findsNothing);
    expect(_signIn, findsNothing);

    client.signedInAccount = MockAccounts.plain;
    await settle(tester);
    expect(find.byKey(const ValueKey('account-restoring')), findsNothing);
    expect(find.text('Alex Morgan'), findsOneWidget);
    expect(_signOut, findsOneWidget);
  });

  testWidgets('the account group sits right below the server group', (tester) async {
    await pumpAccount(tester, const SettingsPage(), size: _tall);
    final server = tester.getTopLeft(find.text('Server').first).dy;
    final account = tester.getTopLeft(find.text('Account')).dy;
    final appearance = tester.getTopLeft(find.text('Appearance')).dy;
    expect(account, greaterThan(server));
    expect(account, lessThan(appearance));
  });

  testWidgets('the sign-in row opens the sheet and the group follows the new account', (
    tester,
  ) async {
    final client = await pumpAccount(tester, const SettingsPage(), size: _tall);
    await tester.tap(_signIn);
    await settle(tester);
    await fillSignIn(tester, 'alex', MockAccounts.password);
    await tester.tap(find.byKey(const ValueKey('sign-in-submit')));
    await settle(tester);
    expect(client.currentUser?.username, 'alex');
    expect(find.text('Alex Morgan'), findsOneWidget);
    expect(find.text('@alex'), findsOneWidget);
    // The row that opened the sheet is gone by now; the confirmation still shows.
    expect(find.text('Signed in as Alex Morgan'), findsOneWidget);
    expect(_signOut, findsOneWidget);
    expect(find.text('Not signed in'), findsNothing);
  });

  testWidgets('signed in: name, user name and no badges for a plain account', (tester) async {
    await pumpAccount(tester, const SettingsPage(), account: MockAccounts.plain, size: _tall);
    expect(find.text('Alex Morgan'), findsOneWidget);
    expect(find.text('@alex'), findsOneWidget);
    expect(find.text('A'), findsOneWidget); // avatar initial
    expect(find.text('Administrator'), findsNothing);
    expect(_badge('Two-step verification'), findsNothing);
    expect(find.text('Sign out'), findsOneWidget);
  });

  testWidgets('signed in: badges for two-step verification and for an administrator', (
    tester,
  ) async {
    await pumpAccount(tester, const SettingsPage(), account: MockAccounts.withTotp, size: _tall);
    expect(_badge('Two-step verification'), findsOneWidget);
    expect(find.text('Administrator'), findsNothing);

    final client = KubeDeskClient.instance as AccountSpyClient;
    client.signedInAccount = MockAccounts.admin;
    await tester.pump();
    await tester.pump();
    expect(find.text('Root Admin'), findsOneWidget);
    expect(find.text('Administrator'), findsOneWidget);
    expect(_badge('Two-step verification'), findsOneWidget);
  });

  testWidgets('sign out signs out, confirms, and the group changes at once', (tester) async {
    final client = await pumpAccount(
      tester,
      const SettingsPage(),
      account: MockAccounts.plain,
      size: _tall,
    );
    await tester.tap(_signOut);
    await settle(tester);
    expect(client.currentUser, isNull);
    expect(client.mockAccountCalls, ['signOut']);
    expect(find.text('Signed out'), findsOneWidget);
    expect(find.text('Not signed in'), findsOneWidget);
    expect(_signOut, findsNothing);
  });

  testWidgets('sign out shows a busy state and stays signed in when it fails', (tester) async {
    final client = await pumpAccount(
      tester,
      const SettingsPage(),
      account: MockAccounts.plain,
      size: _tall,
    );
    client.failNext('signOut', const KdError(KdErrorCode.network));
    await tester.tap(_signOut);
    await tester.pump();
    await settle(tester);
    expect(
      find.text('Couldn\'t sign out. Check your network and try again.'),
      findsOneWidget,
    );
    expect(client.currentUser, isNotNull);
    expect(find.text('Alex Morgan'), findsOneWidget);
    // The row is usable again.
    await tester.tap(_signOut);
    await settle(tester);
    expect(client.currentUser, isNull);
  });

  testWidgets('follows an account change made elsewhere', (tester) async {
    final client = await pumpAccount(
      tester,
      const SettingsPage(),
      account: MockAccounts.plain,
      size: _tall,
    );
    client.signedInAccount = null;
    await tester.pump();
    await tester.pump();
    expect(find.text('Not signed in'), findsOneWidget);
    client.signedInAccount = MockAccounts.withTotp;
    await tester.pump();
    await tester.pump();
    expect(find.text('Sam Rivera'), findsOneWidget);
  });

  group('look', () {
    for (final (name, size, scale, language, theme, account) in [
      (
        '360 wide, large text, signed in',
        const Size(360, 3400),
        1.3,
        LanguageSetting.en,
        ThemeSetting.light,
        MockAccounts.admin,
      ),
      (
        'small phone, Chinese, dark, signed out',
        const Size(320, 3400),
        1.0,
        LanguageSetting.zh,
        ThemeSetting.dark,
        null,
      ),
    ]) {
      testWidgets('$name: no overflow', (tester) async {
        await pumpAccount(
          tester,
          const SettingsPage(),
          account: account,
          size: size,
          textScale: scale,
          language: language,
          theme: theme,
        );
        expect(tester.takeException(), isNull);
        if (language == LanguageSetting.zh) {
          expect(find.text('账号'), findsOneWidget);
          expect(find.text('未登录'), findsOneWidget);
          expect(find.text('登录'), findsOneWidget);
        } else {
          expect(find.text('Administrator'), findsOneWidget);
        }
      });
    }

    testWidgets('the rows are at least 44 high', (tester) async {
      await pumpAccount(tester, const SettingsPage(), account: MockAccounts.plain, size: _tall);
      expect(tester.getSize(_signOut).height, greaterThanOrEqualTo(44));
    });

    testWidgets('Chinese labels of the signed-in group', (tester) async {
      await pumpAccount(
        tester,
        const SettingsPage(),
        account: MockAccounts.withTotp,
        size: _tall,
        language: LanguageSetting.zh,
      );
      expect(_badge('两步验证'), findsOneWidget);
      expect(find.text('退出登录'), findsOneWidget);
    });
  });
}
