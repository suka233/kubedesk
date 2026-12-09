import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

import '../../support/harness.dart';
import '../connect/settle.dart';
import '_account_harness.dart';

Finder get _open => find.byKey(const ValueKey('open-sign-in'));
Finder get _submit => find.byKey(const ValueKey('sign-in-submit'));
Finder get _code => find.byKey(const ValueKey('sign-in-code'));
Finder get _error => find.byKey(const ValueKey('sign-in-error'));

Future<(AccountSpyClient, List<bool>)> _pumpSheet(
  WidgetTester tester, {
  String server = kTestServer,
  Size size = kPhone,
  double textScale = 1,
  LanguageSetting language = LanguageSetting.en,
  ThemeSetting theme = ThemeSetting.light,
}) async {
  final results = <bool>[];
  final client = await pumpAccount(
    tester,
    SignInOpener(results: results),
    server: server,
    size: size,
    textScale: textScale,
    language: language,
    theme: theme,
  );
  await tester.tap(_open);
  await settle(tester);
  return (client, results);
}

bool _enabled(WidgetTester tester, Finder button) =>
    tester.widget<FilledButton>(button).onPressed != null;

void main() {
  group('password step', () {
    testWidgets('shows the server from the settings and needs both fields', (tester) async {
      await _pumpSheet(tester);
      expect(find.text('Sign in'), findsNWidgets(2)); // title and button
      expect(find.byKey(const ValueKey('sign-in-server')), findsOneWidget);
      expect(find.text(kTestServer), findsOneWidget);
      // The address is shown, not editable.
      expect(find.byType(TextField), findsNWidgets(2));
      expect(_enabled(tester, _submit), isFalse);
      await tester.enterText(find.byKey(const ValueKey('sign-in-username')), 'alex');
      await tester.pump();
      expect(_enabled(tester, _submit), isFalse);
      await tester.enterText(find.byKey(const ValueKey('sign-in-password')), 'x');
      await tester.pump();
      expect(_enabled(tester, _submit), isTrue);
      // A blank user name does not count.
      await tester.enterText(find.byKey(const ValueKey('sign-in-username')), '   ');
      await tester.pump();
      expect(_enabled(tester, _submit), isFalse);
    });

    testWidgets('the eye shows and hides the password', (tester) async {
      await _pumpSheet(tester);
      EditableText field() => tester.widget<EditableText>(
        find.descendant(
          of: find.byKey(const ValueKey('sign-in-password')),
          matching: find.byType(EditableText),
        ),
      );
      expect(field().obscureText, isTrue);
      await tester.tap(find.byTooltip('Show'));
      await tester.pump();
      expect(field().obscureText, isFalse);
      await tester.tap(find.byTooltip('Hide'));
      await tester.pump();
      expect(field().obscureText, isTrue);
    });

    testWidgets('signs in, closes the sheet and confirms', (tester) async {
      final (client, results) = await _pumpSheet(tester);
      await fillSignIn(tester, 'alex', MockAccounts.password);
      await tester.tap(_submit);
      await settle(tester);
      expect(client.currentUser?.username, 'alex');
      expect(results, [true]);
      expect(find.byKey(const ValueKey('sign-in-username')), findsNothing);
      expect(find.text('Signed in as Alex Morgan'), findsOneWidget);
      expect(client.mockAccountCalls, ['signIn:alex']);
    });

    testWidgets('the keyboard "done" action signs in too', (tester) async {
      final (client, results) = await _pumpSheet(tester);
      await fillSignIn(tester, 'alex', MockAccounts.password);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      expect(client.currentUser, isNotNull);
      expect(results, [true]);
    });

    testWidgets('a wrong password is explained and the sheet stays open for another try', (
      tester,
    ) async {
      final (client, results) = await _pumpSheet(tester);
      await fillSignIn(tester, 'alex', 'wrong');
      await tester.tap(_submit);
      await settle(tester);
      expect(_error, findsOneWidget);
      expect(find.text('Couldn\'t sign in'), findsOneWidget);
      expect(
        find.text('The user name or password is wrong. Check them and try again.'),
        findsOneWidget,
      );
      expect(client.currentUser, isNull);
      expect(results, isEmpty);
      // The fields keep what was typed.
      expect(find.text('alex'), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('sign-in-password')), MockAccounts.password);
      await tester.tap(_submit);
      await settle(tester);
      expect(client.currentUser?.username, 'alex');
      expect(results, [true]);
    });

    testWidgets('cancel closes without signing in', (tester) async {
      final (client, results) = await _pumpSheet(tester);
      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(results, [false]);
      expect(client.currentUser, isNull);
      expect(find.byKey(const ValueKey('sign-in-username')), findsNothing);
    });

    for (final (name, user, expected) in [
      (
        'the network',
        MockAccounts.unreachable,
        'Can\'t reach the server. Check your network and try again.',
      ),
      (
        'a forbidden account',
        MockAccounts.forbidden,
        'This account isn\'t allowed to sign in on this server.',
      ),
    ]) {
      testWidgets('$name shows its own message', (tester) async {
        await _pumpSheet(tester);
        await fillSignIn(tester, user, MockAccounts.password);
        await tester.tap(_submit);
        await settle(tester);
        expect(find.text(expected), findsOneWidget);
        expect(_enabled(tester, _submit), isTrue);
      });
    }

    testWidgets('an unknown error code is shown as it is', (tester) async {
      final (client, _) = await _pumpSheet(tester);
      client.failNext('signIn', const KdError('rate_limited'));
      await fillSignIn(tester, 'alex', MockAccounts.password);
      await tester.tap(_submit);
      await settle(tester);
      expect(find.text('Sign-in failed (rate_limited). Try again.'), findsOneWidget);
    });

    testWidgets('plain http outside a private network is refused with an explanation', (
      tester,
    ) async {
      final (client, _) = await _pumpSheet(tester, server: 'http://example.com');
      await fillSignIn(tester, 'alex', MockAccounts.password);
      await tester.tap(_submit);
      await settle(tester);
      expect(
        find.textContaining('uses http outside a local or private network'),
        findsOneWidget,
      );
      expect(client.currentUser, isNull);
    });

    testWidgets('no server: it says so and offers nothing to type', (tester) async {
      await _pumpSheet(tester, server: '');
      expect(find.text('No server set'), findsOneWidget);
      expect(find.text('Set a server in Settings before you sign in.'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(_enabled(tester, _submit), isFalse);
    });
  });

  group('note about accounts', () {
    const note =
        "Don't have an account? KubeDesk servers don't offer self-service sign-up. "
        'Accounts are created by the server administrator. '
        'You can still connect with an ID and password without signing in.';

    testWidgets('sits under the form and says there is no sign-up', (tester) async {
      await _pumpSheet(tester);
      final text = find.byKey(const ValueKey('sign-in-no-account-note'));
      expect(find.text(note), findsOneWidget);
      expect(tester.getTopLeft(text).dy, greaterThan(tester.getBottomLeft(_submit).dy));
    });

    testWidgets('speaks Chinese', (tester) async {
      await _pumpSheet(tester, language: LanguageSetting.zh);
      expect(
        find.text('没有账号？KubeDesk 服务器不提供自助注册，账号由服务器管理员创建。不登录也能用 ID 和密码连接。'),
        findsOneWidget,
      );
    });

    testWidgets('is left out when there is no server to sign in to', (tester) async {
      await _pumpSheet(tester, server: '');
      expect(find.byKey(const ValueKey('sign-in-no-account-note')), findsNothing);
    });
  });

  group('http notice', () {
    const notice = 'This connection does not use https. Use it only on a local or private network.';

    testWidgets('is shown for an http address', (tester) async {
      final (client, _) = await _pumpSheet(tester, server: 'http://127.0.0.1:21114');
      expect(find.byKey(const ValueKey('sign-in-http')), findsOneWidget);
      expect(find.text(notice), findsOneWidget);
      // On a private network the sign-in itself works.
      await fillSignIn(tester, 'alex', MockAccounts.password);
      await tester.tap(_submit);
      await settle(tester);
      expect(client.currentUser, isNotNull);
    });

    testWidgets('is absent for https', (tester) async {
      await _pumpSheet(tester);
      expect(find.byKey(const ValueKey('sign-in-http')), findsNothing);
      expect(find.text(notice), findsNothing);
    });

    testWidgets('speaks Chinese', (tester) async {
      await _pumpSheet(tester, server: 'http://127.0.0.1:8080', language: LanguageSetting.zh);
      expect(find.text('当前连接未使用 https，仅限局域网或组网内使用。'), findsOneWidget);
      expect(find.text('用户名'), findsOneWidget);
    });
  });

  group('verification code', () {
    Future<(AccountSpyClient, List<bool>)> toCodeStep(WidgetTester tester) async {
      final r = await _pumpSheet(tester);
      await fillSignIn(tester, 'sam', MockAccounts.password);
      await tester.tap(_submit);
      await settle(tester);
      return r;
    }

    testWidgets('a two-step account moves on to the code field', (tester) async {
      final (client, results) = await toCodeStep(tester);
      expect(client.currentUser, isNull);
      expect(results, isEmpty);
      expect(find.text('Two-step verification'), findsOneWidget);
      expect(
        find.text(
          'Enter the 6-digit code from your authenticator app to finish signing in as sam.',
        ),
        findsOneWidget,
      );
      expect(_code, findsOneWidget);
      expect(find.byKey(const ValueKey('sign-in-username')), findsNothing);
      expect(_error, findsNothing);
      // The code is shown large, in a monospaced face with even digits.
      final style = tester.widget<TextField>(_code).style!;
      expect(style.fontSize, greaterThanOrEqualTo(24));
      expect(style.fontFeatures, contains(const FontFeature.tabularFigures()));
    });

    testWidgets('only digits are accepted, six at most, and Verify waits for all six', (
      tester,
    ) async {
      await toCodeStep(tester);
      final verify = find.byKey(const ValueKey('sign-in-verify'));
      await tester.enterText(_code, '12a3-4 5678');
      await tester.pump();
      // Auto-submit needs the sixth digit; eight typed keep the first six only.
      expect(tester.widget<TextField>(_code).controller!.text.length, lessThanOrEqualTo(6));
      await tester.enterText(_code, '12345');
      await tester.pump();
      expect(tester.widget<FilledButton>(verify).onPressed, isNull);
    });

    testWidgets('the sixth digit submits by itself and signs in', (tester) async {
      final (client, results) = await toCodeStep(tester);
      await tester.enterText(_code, MockAccounts.totpCode);
      await settle(tester);
      expect(client.currentUser?.username, 'sam');
      expect(results, [true]);
      expect(find.text('Signed in as Sam Rivera'), findsOneWidget);
      expect(client.mockAccountCalls, ['signIn:sam', 'signIn:sam']);
    });

    testWidgets('a wrong code is explained, cleared, and the right one then works', (tester) async {
      final (client, results) = await toCodeStep(tester);
      await tester.enterText(_code, '000000');
      await settle(tester);
      expect(
        find.text('That code is wrong or has expired. Enter the current code.'),
        findsOneWidget,
      );
      expect(tester.widget<TextField>(_code).controller!.text, isEmpty);
      expect(client.currentUser, isNull);
      expect(results, isEmpty);

      await tester.enterText(_code, MockAccounts.totpCode);
      await settle(tester);
      expect(results, [true]);
    });

    testWidgets('the note about accounts is left out of this step', (tester) async {
      await toCodeStep(tester);
      expect(find.byKey(const ValueKey('sign-in-no-account-note')), findsNothing);
    });

    testWidgets('Back returns to the password step', (tester) async {
      await toCodeStep(tester);
      await tester.tap(find.byKey(const ValueKey('sign-in-back')));
      await settle(tester);
      expect(_code, findsNothing);
      expect(find.byKey(const ValueKey('sign-in-username')), findsOneWidget);
      expect(find.text('sam'), findsOneWidget);
      expect(_error, findsNothing);
    });

    testWidgets('a network failure while verifying keeps the step and says so', (tester) async {
      final (client, _) = await toCodeStep(tester);
      client.failNext('signIn', const KdError(KdErrorCode.network));
      await tester.enterText(_code, MockAccounts.totpCode);
      await settle(tester);
      expect(
        find.text('Can\'t reach the server. Check your network and try again.'),
        findsOneWidget,
      );
      expect(_code, findsOneWidget);
    });
  });

  group('look', () {
    for (final (name, size, scale, language, theme) in [
      ('360 wide, large text', const Size(360, 740), 1.3, LanguageSetting.en, ThemeSetting.light),
      ('small phone, Chinese, dark', kSmallPhone, 1.0, LanguageSetting.zh, ThemeSetting.dark),
    ]) {
      testWidgets('$name: both steps fit with the keyboard open', (tester) async {
        final (client, _) = await _pumpSheet(
          tester,
          size: size,
          textScale: scale,
          language: language,
          theme: theme,
        );
        tester.view.viewInsets = FakeViewPadding(bottom: 300 * tester.view.devicePixelRatio);
        addTearDown(tester.view.resetViewInsets);
        await tester.pump();
        expect(tester.takeException(), isNull);
        // Wrong password: the error banner joins the form.
        await fillSignIn(tester, 'alex', 'wrong');
        await tester.tap(_submit, warnIfMissed: false);
        await settle(tester);
        expect(tester.takeException(), isNull);
        // Second step.
        await fillSignIn(tester, 'sam', MockAccounts.password);
        await tester.ensureVisible(_submit);
        await tester.tap(_submit);
        await settle(tester);
        expect(_code, findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.enterText(_code, '000000');
        await settle(tester);
        expect(tester.takeException(), isNull);
        expect(client.currentUser, isNull);
      });
    }

    testWidgets('the buttons are at least 44 high', (tester) async {
      await _pumpSheet(tester);
      for (final finder in [_submit, find.widgetWithText(OutlinedButton, 'Cancel')]) {
        expect(tester.getSize(finder).height, greaterThanOrEqualTo(44));
      }
    });
  });
}
