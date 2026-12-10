import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_desktop/features/account/sign_in_dialog.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';

import '../onboarding/_harness.dart' show harness, setTestSize;
import '_account_harness.dart';

const _username = ValueKey('sign-in-username');
const _password = ValueKey('sign-in-password');
const _code = ValueKey('sign-in-code');
const _noAccountNote = ValueKey('sign-in-no-account-note');

/// Results the dialog reported to its opener.
typedef _Opened = ({AccountEnv env, List<bool> results});

Future<_Opened> _open(
  WidgetTester tester, {
  String server = 'https://example.com',
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  Size size = const Size(900, 800),
}) async {
  final env = await AccountEnv.create(tester, signedIn: false, serverAddress: server);
  setTestSize(tester, size);
  final results = <bool>[];
  await tester.pumpWidget(
    harness(
      Builder(
        builder: (context) => Center(
          child: FilledButton(
            onPressed: () async => results.add(await showSignInDialog(context)),
            child: const Text('open'),
          ),
        ),
      ),
      brightness: brightness,
      locale: locale,
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return (env: env, results: results);
}

/// Lets the (instant) mock answer and the dialog animate.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pumpAndSettle();
}

Future<void> _fill(WidgetTester tester, String user, String password) async {
  await tester.enterText(find.byKey(_username), user);
  await tester.enterText(find.byKey(_password), password);
  await tester.pump();
}

Future<void> _tapSignIn(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
  await _settle(tester);
}

String _text(WidgetTester tester, Key key) =>
    tester.widget<TextField>(find.byKey(key)).controller!.text;

void main() {
  setUp(HomeNavigation.reset);

  testWidgets('a correct user name and password signs in and closes the dialog', (tester) async {
    final opened = await _open(tester);
    expect(find.byType(SignInDialog), findsOneWidget);
    expect(find.text('https://example.com'), findsOneWidget);
    expect(find.text('This connection does not use https'), findsNothing);
    // Nothing to send yet.
    expect(
      tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Sign in')).onPressed,
      isNull,
    );

    await _fill(tester, 'alex', MockAccounts.password);
    await _tapSignIn(tester);

    expect(find.byType(SignInDialog), findsNothing);
    expect(opened.results, [true]);
    expect(opened.env.client.account.currentUser?.username, 'alex');
  });

  testWidgets('Enter in the user name moves on, Enter in the password signs in', (tester) async {
    final opened = await _open(tester);
    await tester.enterText(find.byKey(_username), 'alex');
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pump();
    await tester.enterText(find.byKey(_password), MockAccounts.password);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(find.byType(SignInDialog), findsNothing);
    expect(opened.results, [true]);
  });

  testWidgets('a wrong password keeps the dialog and the user name, and clears the password', (
    tester,
  ) async {
    final opened = await _open(tester);
    await _fill(tester, 'alex', 'not-it');
    await _tapSignIn(tester);

    expect(find.byType(SignInDialog), findsOneWidget);
    expect(find.text('Wrong user name or password'), findsOneWidget);
    expect(_text(tester, _username), 'alex');
    expect(_text(tester, _password), isEmpty);
    expect(opened.results, isEmpty);

    // Typing again takes the error away; the right password signs in.
    await tester.enterText(find.byKey(_password), MockAccounts.password);
    await tester.pump();
    expect(find.text('Wrong user name or password'), findsNothing);
    await _tapSignIn(tester);
    expect(opened.results, [true]);
  });

  testWidgets('the eye button shows and hides the password', (tester) async {
    await _open(tester);
    bool obscured() => tester.widget<TextField>(find.byKey(_password)).obscureText;
    expect(obscured(), isTrue);
    await tester.tap(find.byTooltip('Show'));
    await tester.pump();
    expect(obscured(), isFalse);
    await tester.tap(find.byTooltip('Hide'));
    await tester.pump();
    expect(obscured(), isTrue);
  });

  testWidgets('two-step accounts get a second step with auto-submit and a way back', (
    tester,
  ) async {
    final opened = await _open(tester);
    await _fill(tester, 'sam', MockAccounts.password);
    await _tapSignIn(tester);

    // Step two replaces the fields.
    expect(find.text('Enter the verification code'), findsOneWidget);
    expect(find.byKey(_code), findsOneWidget);
    expect(find.byKey(_username), findsNothing);
    expect(find.text('Verify'), findsOneWidget);
    expect(opened.results, isEmpty);

    // Letters are not accepted; nothing is sent before six digits.
    await tester.enterText(find.byKey(_code), 'ab12');
    await tester.pump();
    expect(_text(tester, _code), '12');
    expect(
      tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Verify')).onPressed,
      isNull,
    );

    // The sixth digit sends the code on its own; a wrong code is explained and cleared.
    await tester.enterText(find.byKey(_code), '000000');
    await _settle(tester);
    expect(find.text('The code is wrong or has expired'), findsOneWidget);
    expect(_text(tester, _code), isEmpty);
    expect(find.byType(SignInDialog), findsOneWidget);

    // Back to the first step keeps what was typed.
    await tester.tap(find.text('Back'));
    await _settle(tester);
    expect(find.byKey(_username), findsOneWidget);
    expect(find.text('The code is wrong or has expired'), findsNothing);
    expect(_text(tester, _username), 'sam');
    expect(_text(tester, _password), MockAccounts.password);

    await _tapSignIn(tester);
    await tester.enterText(find.byKey(_code), MockAccounts.totpCode);
    await _settle(tester);
    expect(find.byType(SignInDialog), findsNothing);
    expect(opened.results, [true]);
    expect(opened.env.client.account.currentUser?.totpEnabled, isTrue);
    // Both sign-in calls carried the same credentials; the last one the code.
    expect(opened.env.client.mockAccountCalls.where((c) => c == 'signIn:sam'), hasLength(4));
  });

  testWidgets('a code that could not be sent stays, and the Verify button sends it again', (
    tester,
  ) async {
    final opened = await _open(tester);
    await _fill(tester, 'sam', MockAccounts.password);
    await _tapSignIn(tester);

    opened.env.client.failNext('signIn', const KdError(KdErrorCode.network));
    await tester.enterText(find.byKey(_code), MockAccounts.totpCode);
    await _settle(tester);
    expect(find.text("Can't reach the server"), findsOneWidget);
    expect(_text(tester, _code), MockAccounts.totpCode);
    expect(opened.results, isEmpty);

    await tester.tap(find.widgetWithText(FilledButton, 'Verify'));
    await _settle(tester);
    expect(find.byType(SignInDialog), findsNothing);
    expect(opened.results, [true]);
  });

  testWidgets('plain http shows the notice', (tester) async {
    await _open(tester, server: 'http://127.0.0.1:21114');
    expect(find.text('This connection does not use https'), findsOneWidget);
    expect(find.text('Use it only on a local or private network.'), findsOneWidget);
    expect(find.text('http://127.0.0.1:21114'), findsOneWidget);
  });

  testWidgets('a public http server is refused with a way to change it', (tester) async {
    final opened = await _open(tester, server: 'http://example.com');
    expect(find.text('This connection does not use https'), findsOneWidget);
    await _fill(tester, 'alex', MockAccounts.password);
    await _tapSignIn(tester);

    expect(find.text('Signing in over plain http is refused'), findsOneWidget);
    expect(find.byType(SignInDialog), findsOneWidget);
    // The password stays; it was right.
    expect(_text(tester, _password), MockAccounts.password);

    // The dialog got taller with the option to add this computer; it scrolls.
    await tester.ensureVisible(find.text('Change server in Settings'));
    await tester.pump();
    await tester.tap(find.text('Change server in Settings'));
    await _settle(tester);
    expect(find.byType(SignInDialog), findsNothing);
    expect(HomeNavigation.route.value, HomeRoute.settings);
    expect(opened.results, [false]);
  });

  testWidgets('an unreachable server and a refused account are explained', (tester) async {
    await _open(tester);
    await _fill(tester, MockAccounts.unreachable, MockAccounts.password);
    await _tapSignIn(tester);
    expect(find.text("Can't reach the server"), findsOneWidget);
    expect(find.byType(SignInDialog), findsOneWidget);

    await _fill(tester, MockAccounts.forbidden, MockAccounts.password);
    await _tapSignIn(tester);
    expect(find.text("Can't reach the server"), findsNothing);
    expect(find.text("This account can't sign in here"), findsOneWidget);
    expect(find.byType(SignInDialog), findsOneWidget);
  });

  testWidgets('an unknown error names its code', (tester) async {
    final opened = await _open(tester);
    opened.env.client.failNext('signIn', const KdError('strange_failure'));
    await _fill(tester, 'alex', MockAccounts.password);
    await _tapSignIn(tester);
    expect(find.text("Couldn't sign in"), findsOneWidget);
    expect(find.textContaining('strange_failure'), findsOneWidget);
    // The request can simply be sent again.
    await _tapSignIn(tester);
    expect(opened.results, [true]);
  });

  testWidgets('under the form: no self-service sign-up, and no account needed to connect', (
    tester,
  ) async {
    await _open(tester);
    expect(
      find.text(
        "Don't have an account? KubeDesk servers don't offer self-service sign-up. Accounts are "
        'created by the server administrator. You can still connect with an ID and password '
        'without signing in.',
      ),
      findsOneWidget,
    );
    // Below the fields, so the form is read first.
    expect(
      tester.getTopLeft(find.byKey(_noAccountNote)).dy,
      greaterThan(tester.getBottomLeft(find.byKey(_password)).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('the sign-up note is in Chinese and stays when a wrong password is explained', (
    tester,
  ) async {
    await _open(tester, locale: const Locale('zh'), brightness: Brightness.dark);
    expect(
      find.text(
        '没有账号？KubeDesk 服务器不提供自助注册，账号由服务器管理员创建。不登录也能用 ID 和密码连接。',
      ),
      findsOneWidget,
    );
    await _fill(tester, 'alex', 'not-it');
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await _settle(tester);
    expect(find.text('账号或密码错误'), findsOneWidget);
    expect(find.byKey(_noAccountNote), findsOneWidget);
  });

  testWidgets('the sign-up note is for the first step only', (tester) async {
    await _open(tester);
    expect(find.byKey(_noAccountNote), findsOneWidget);
    await _fill(tester, 'sam', MockAccounts.password);
    await _tapSignIn(tester);
    expect(find.text('Enter the verification code'), findsOneWidget);
    expect(find.byKey(_noAccountNote), findsNothing);

    await tester.tap(find.text('Back'));
    await _settle(tester);
    expect(find.byKey(_noAccountNote), findsOneWidget);
  });

  testWidgets('without a server address there is nothing to sign in to', (tester) async {
    final opened = await _open(tester, server: '');
    expect(find.text('Set up a server first'), findsOneWidget);
    expect(find.byKey(_username), findsNothing);
    expect(find.byKey(_noAccountNote), findsNothing);
    expect(
      tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Sign in')).onPressed,
      isNull,
    );

    await tester.tap(find.text('Open settings'));
    await _settle(tester);
    expect(find.byType(SignInDialog), findsNothing);
    expect(HomeNavigation.route.value, HomeRoute.settings);
    expect(opened.results, [false]);
  });

  testWidgets('Cancel and Escape close the dialog without signing in', (tester) async {
    final opened = await _open(tester);
    await tester.tap(find.text('Cancel'));
    await _settle(tester);
    expect(find.byType(SignInDialog), findsNothing);
    expect(opened.results, [false]);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(find.byType(SignInDialog), findsNothing);
    expect(opened.results, [false, false]);
    expect(opened.env.client.account.currentUser, isNull);
  });

  testWidgets('Chinese and dark: both steps and an error read correctly', (tester) async {
    await _open(
      tester,
      server: 'http://127.0.0.1',
      brightness: Brightness.dark,
      locale: const Locale('zh'),
    );
    expect(find.text('登录'), findsWidgets);
    expect(find.text('用户名'), findsOneWidget);
    expect(find.text('当前连接未使用 https'), findsOneWidget);
    expect(find.text('仅限局域网或组网内使用。'), findsOneWidget);

    await _fill(tester, 'sam', 'wrong');
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await _settle(tester);
    expect(find.text('账号或密码错误'), findsOneWidget);

    await _fill(tester, 'sam', MockAccounts.password);
    await tester.tap(find.widgetWithText(FilledButton, '登录'));
    await _settle(tester);
    expect(find.text('输入验证码'), findsOneWidget);
    expect(find.textContaining('sam'), findsOneWidget);
    await tester.enterText(find.byKey(_code), '111111');
    await _settle(tester);
    expect(find.text('验证码不正确或已过期'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('at 360 px wide the notice and the longest error fit', (tester) async {
    await _open(tester, server: 'http://example.com', size: const Size(360, 640));
    await _fill(tester, 'alex', MockAccounts.password);
    await _tapSignIn(tester);
    expect(find.text('Signing in over plain http is refused'), findsOneWidget);
    expect(find.text('Change server in Settings'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('at 360 px wide the verification step fits too', (tester) async {
    await _open(tester, size: const Size(360, 640));
    await _fill(tester, 'sam', MockAccounts.password);
    await _tapSignIn(tester);
    await tester.enterText(find.byKey(_code), '000000');
    await _settle(tester);
    expect(find.text('The code is wrong or has expired'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
