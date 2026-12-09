import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/account/account_header.dart';
import 'package:kubedesk_desktop/features/account/sign_in_dialog.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';

import '../onboarding/_harness.dart' show harness, setTestSize;
import '_account_harness.dart';

class _Bare implements KubeDeskClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The entry in a row like the home header, right-aligned.
Widget _header() => const Padding(
  padding: EdgeInsets.all(16),
  child: Row(children: [Spacer(), AccountHeaderEntry(), SizedBox(width: 8), Icon(Icons.settings)]),
);

Future<AccountEnv> _pump(
  WidgetTester tester, {
  bool signedIn = true,
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  Size size = const Size(940, 600),
}) async {
  final env = await AccountEnv.create(tester, signedIn: signedIn);
  setTestSize(tester, size);
  await tester.pumpWidget(harness(_header(), brightness: brightness, locale: locale));
  await tester.pumpAndSettle();
  return env;
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pumpAndSettle();
}

void main() {
  setUp(HomeNavigation.reset);

  testWidgets('signed out: a quiet Sign in text button that opens the dialog', (tester) async {
    await _pump(tester, signedIn: false);
    expect(find.widgetWithText(TextButton, 'Sign in'), findsOneWidget);
    // Signing in is optional, so no frame and no fill.
    expect(find.byType(OutlinedButton), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
    expect(tester.getSize(find.widgetWithText(TextButton, 'Sign in')).height, 36);

    await tester.tap(find.widgetWithText(TextButton, 'Sign in'));
    await tester.pumpAndSettle();
    expect(find.byType(SignInDialog), findsOneWidget);
  });

  testWidgets('restoring: a quiet spinner, not the Sign in button, until the account is back', (
    tester,
  ) async {
    final env = await AccountEnv.create(tester);
    env.client.beginAccountRestore();
    setTestSize(tester, const Size(940, 600));
    await tester.pumpWidget(harness(_header()));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('header-restoring')), findsOneWidget);
    expect(find.bySemanticsLabel('Restoring your account…'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Sign in'), findsNothing);
    expect(find.text('Alex Morgan'), findsNothing);

    env.client.signedInAccount = MockAccounts.plain;
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('header-restoring')), findsNothing);
    expect(find.text('Alex Morgan'), findsOneWidget);
  });

  testWidgets('signing in turns the button into the user, with a toast', (tester) async {
    await _pump(tester, signedIn: false);
    await tester.tap(find.widgetWithText(TextButton, 'Sign in'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('sign-in-username')), 'alex');
    await tester.enterText(find.byKey(const ValueKey('sign-in-password')), MockAccounts.password);
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await _settle(tester);

    expect(find.byType(SignInDialog), findsNothing);
    expect(find.widgetWithText(TextButton, 'Sign in'), findsNothing);
    expect(find.text('Alex Morgan'), findsOneWidget);
    expect(find.text('Signed in as Alex Morgan'), findsOneWidget);
  });

  testWidgets('signed in: avatar and name, the menu has the user and two actions', (tester) async {
    await _pump(tester);
    expect(find.text('Alex Morgan'), findsOneWidget);
    expect(find.text('A'), findsOneWidget);
    expect(find.byTooltip('Account: Alex Morgan'), findsOneWidget);
    expect(find.text('@alex'), findsNothing);

    await tester.tap(find.text('Alex Morgan'));
    await tester.pumpAndSettle();
    expect(find.text('@alex'), findsOneWidget);
    expect(find.text('Account settings'), findsOneWidget);
    expect(find.text('Sign out'), findsOneWidget);
    // The header block is not a menu item.
    expect(find.widgetWithText(MenuItemButton, '@alex'), findsNothing);
  });

  testWidgets('Account settings opens the settings page', (tester) async {
    await _pump(tester);
    await tester.tap(find.text('Alex Morgan'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Account settings'));
    await tester.pumpAndSettle();
    expect(HomeNavigation.route.value, HomeRoute.settings);
    expect(find.text('Account settings'), findsNothing);
  });

  testWidgets('Sign out in the menu signs out, says so, and the button comes back', (tester) async {
    final env = await _pump(tester);
    await tester.tap(find.text('Alex Morgan'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign out'));
    await _settle(tester);
    expect(env.client.account.currentUser, isNull);
    expect(find.text('Signed out'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Sign in'), findsOneWidget);
  });

  testWidgets('a failed sign-out in the menu keeps the user and shows a toast', (tester) async {
    final env = await _pump(tester);
    env.client.failNext('signOut', const KdError(KdErrorCode.network));
    await tester.tap(find.text('Alex Morgan'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign out'));
    await _settle(tester);
    expect(find.textContaining("Couldn't sign out"), findsOneWidget);
    expect(find.text('Alex Morgan'), findsOneWidget);
  });

  testWidgets('the menu opens and closes from the keyboard', (tester) async {
    await _pump(tester);
    final chip = find.byTooltip('Account: Alex Morgan');
    expect(chip, findsOneWidget);
    // Tab reaches the entry; Enter opens the menu, Escape closes it again.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Account settings'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Account settings'), findsNothing);
  });

  testWidgets('a client without accounts shows nothing', (tester) async {
    await _pump(tester, signedIn: false);
    await tester.pumpWidget(const SizedBox());
    KubeDeskClient.instance = _Bare();
    await tester.pumpWidget(harness(_header()));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextButton, 'Sign in'), findsNothing);
    expect(tester.getSize(find.byType(AccountHeaderEntry)), Size.zero);
  });

  testWidgets('a narrow window keeps the avatar and the button as icons', (tester) async {
    final env = await _pump(tester, size: const Size(400, 600));
    expect(find.text('Alex Morgan'), findsNothing);
    expect(find.text('A'), findsOneWidget);
    env.client.signedInAccount = null;
    await tester.pump();
    await tester.pump();
    expect(find.widgetWithText(TextButton, 'Sign in'), findsNothing);
    expect(find.byTooltip('Sign in'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a long name is cut instead of overflowing', (tester) async {
    final env = await _pump(tester, size: const Size(940, 600));
    env.client.signedInAccount = 'a-very-long-account-name-that-keeps-going-and-going-and-going';
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(AccountHeaderEntry)).width, lessThan(240));
  });

  testWidgets('Chinese and dark', (tester) async {
    final env = await _pump(
      tester,
      signedIn: false,
      brightness: Brightness.dark,
      locale: const Locale('zh'),
    );
    expect(find.widgetWithText(TextButton, '登录'), findsOneWidget);

    env.client.signedInAccount = MockAccounts.admin;
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('Root Admin'));
    await tester.pumpAndSettle();
    expect(find.text('账号设置'), findsOneWidget);
    expect(find.text('退出登录'), findsOneWidget);
    expect(find.byTooltip('账号：Root Admin'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
