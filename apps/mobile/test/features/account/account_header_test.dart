import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/features/settings/settings_page.dart';

import '../../support/harness.dart';
import '../connect/settle.dart';
import '_account_harness.dart';

Finder get _signedOut => find.byKey(const ValueKey('header-sign-in'));
Finder get _avatar => find.byKey(const ValueKey('header-account'));

void main() {
  testWidgets('signed out: a sign-in button opens the sheet', (tester) async {
    final client = await pumpAccount(tester, const HomePage());
    expect(_signedOut, findsOneWidget);
    expect(find.byTooltip('Sign in'), findsOneWidget);
    expect(_avatar, findsNothing);
    await tester.tap(_signedOut);
    await settle(tester);
    expect(find.byKey(const ValueKey('sign-in-username')), findsOneWidget);
    await fillSignIn(tester, 'alex', MockAccounts.password);
    await tester.tap(find.byKey(const ValueKey('sign-in-submit')));
    await settle(tester);
    expect(client.currentUser, isNotNull);
    // The header follows at once.
    expect(_signedOut, findsNothing);
    expect(_avatar, findsOneWidget);
  });

  testWidgets('signed in: the avatar carries the initial and names the account', (tester) async {
    await pumpAccount(tester, const HomePage(), account: MockAccounts.plain);
    expect(_avatar, findsOneWidget);
    expect(find.descendant(of: _avatar, matching: find.text('A')), findsOneWidget);
    expect(find.byTooltip('Account: Alex Morgan'), findsOneWidget);
    expect(_signedOut, findsNothing);
    expect(tester.getSize(_avatar).height, greaterThanOrEqualTo(44));
  });

  testWidgets('restoring: a quiet spinner stands in until the account is back', (tester) async {
    final client = await pumpAccount(
      tester,
      const HomePage(),
      account: MockAccounts.plain,
      settle: false,
      setup: (client) => client.beginAccountRestore(),
    );
    await settle(tester);
    expect(find.byKey(const ValueKey('header-restoring')), findsOneWidget);
    expect(find.bySemanticsLabel('Restoring your account…'), findsOneWidget);
    expect(_signedOut, findsNothing);
    expect(_avatar, findsNothing);

    client.signedInAccount = MockAccounts.plain;
    await settle(tester);
    expect(find.byKey(const ValueKey('header-restoring')), findsNothing);
    expect(_avatar, findsOneWidget);
  });

  testWidgets('the avatar menu signs out', (tester) async {
    final client = await pumpAccount(tester, const HomePage(), account: MockAccounts.plain);
    await tester.tap(_avatar);
    await settle(tester);
    expect(find.text('Account settings'), findsOneWidget);
    expect(find.text('Sign out'), findsOneWidget);
    await tester.tap(find.text('Sign out'));
    await settle(tester);
    expect(client.currentUser, isNull);
    expect(find.text('Signed out'), findsOneWidget);
    expect(_signedOut, findsOneWidget);
  });

  testWidgets('the avatar menu opens the settings page', (tester) async {
    await pumpAccount(tester, const HomePage(), account: MockAccounts.plain);
    await tester.tap(_avatar);
    await settle(tester);
    await tester.tap(find.text('Account settings'));
    await settle(tester);
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.text('@alex'), findsOneWidget);
  });

  testWidgets('a phone-sized header holds the account button next to the others', (tester) async {
    await pumpAccount(tester, const HomePage(), size: kSmallPhone, textScale: 1.3);
    expect(tester.takeException(), isNull);
    expect(_signedOut, findsOneWidget);
    expect(find.byTooltip('Settings'), findsOneWidget);
    expect(find.byTooltip('Scan a QR code'), findsOneWidget);
  });

  testWidgets('Chinese, dark: the tooltip and the menu', (tester) async {
    await pumpAccount(
      tester,
      const HomePage(),
      account: MockAccounts.plain,
      language: LanguageSetting.zh,
      theme: ThemeSetting.dark,
    );
    expect(find.byTooltip('账号：Alex Morgan'), findsOneWidget);
    await tester.tap(_avatar);
    await settle(tester);
    expect(find.text('账号设置'), findsOneWidget);
    expect(find.text('退出登录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
