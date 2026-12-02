import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

import '../../support/harness.dart';
import '../connect/settle.dart';
import '_account_harness.dart';

const _username = ValueKey('sign-in-username');
const _password = ValueKey('sign-in-password');
const _submit = ValueKey('sign-in-submit');
const _verify = ValueKey('sign-in-verify');
const _code = ValueKey('sign-in-code');
const _captcha = ValueKey('sign-in-captcha');
const _captchaImage = ValueKey('sign-in-captcha-image');
const _captchaRefresh = ValueKey('sign-in-captcha-refresh');

Future<(AccountSpyClient, List<bool>)> _pumpSheet(
  WidgetTester tester, {
  Size size = kPhone,
  LanguageSetting language = LanguageSetting.en,
  ThemeSetting theme = ThemeSetting.light,
}) async {
  final results = <bool>[];
  final client = await pumpAccount(
    tester,
    SignInOpener(results: results),
    size: size,
    language: language,
    theme: theme,
  );
  await tester.tap(find.byKey(const ValueKey('open-sign-in')));
  await settle(tester);
  return (client, results);
}

Future<void> _fill(WidgetTester tester, String user, String password) async {
  await tester.enterText(find.byKey(_username), user);
  await tester.enterText(find.byKey(_password), password);
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, Key key) async {
  // On a small phone the sheet scrolls; the button may be below the fold.
  await tester.ensureVisible(find.byKey(key));
  await tester.tap(find.byKey(key));
  await settle(tester);
}

bool _enabled(WidgetTester tester, Key key) =>
    tester.widget<FilledButton>(find.byKey(key)).onPressed != null;

String _text(WidgetTester tester, Key key) =>
    tester.widget<TextField>(find.byKey(key)).controller!.text;

int _images(AccountSpyClient client) =>
    client.mockAccountCalls.where((c) => c == 'loginCaptcha').length;

/// Three wrong passwords, then the attempt the server answers with "read the image".
Future<void> _reachImage(WidgetTester tester, String user) async {
  await _fill(tester, user, 'wrong');
  for (var i = 0; i < 4; i++) {
    await _tap(tester, _submit);
  }
}

void main() {
  testWidgets('the image stays out of the way until the server asks for it', (tester) async {
    final (client, _) = await _pumpSheet(tester);
    await _fill(tester, 'alex', 'wrong');
    await _tap(tester, _submit);
    await _tap(tester, _submit);

    expect(find.byKey(_captcha), findsNothing);
    expect(_images(client), 0);
  });

  testWidgets('after several failures the image appears and has to be answered', (tester) async {
    final (client, _) = await _pumpSheet(tester);
    await _reachImage(tester, 'alex');

    expect(find.byKey(_captcha), findsOneWidget);
    expect(find.byKey(_captchaImage), findsOneWidget);
    expect(find.text('Enter the verification image'), findsOneWidget);
    expect(_images(client), 1);
    // Nothing is sent before the image is answered.
    expect(_enabled(tester, _submit), isFalse);
    expect(tester.widget<TextField>(find.byKey(_captcha)).focusNode!.hasFocus, isTrue);
  });

  testWidgets('the picture and "Try another" both bring a new image and empty the box', (
    tester,
  ) async {
    final (client, _) = await _pumpSheet(tester);
    await _reachImage(tester, 'alex');
    await tester.enterText(find.byKey(_captcha), 'abc');
    await tester.pump();

    await tester.tap(find.byKey(_captchaImage));
    await settle(tester);
    expect(_images(client), 2);
    expect(_text(tester, _captcha), isEmpty);

    await tester.enterText(find.byKey(_captcha), 'abc');
    await tester.ensureVisible(find.byKey(_captchaRefresh));
    await tester.tap(find.byKey(_captchaRefresh));
    await settle(tester);
    expect(_images(client), 3);
    expect(_text(tester, _captcha), isEmpty);
  });

  testWidgets('a wrong answer says so, empties the box and brings a new image', (tester) async {
    final (client, results) = await _pumpSheet(tester);
    await _reachImage(tester, 'alex');
    await _fill(tester, 'alex', MockAccounts.password);
    await tester.enterText(find.byKey(_captcha), 'WRONG');
    await tester.pump();
    await _tap(tester, _submit);

    expect(find.text("That wasn't right"), findsOneWidget);
    expect(find.text('A new image is ready. Try again.'), findsOneWidget);
    expect(_text(tester, _captcha), isEmpty);
    expect(_images(client), 2);
    expect(results, isEmpty);
    expect(client.currentUser, isNull);
  });

  testWidgets('the right answer signs in, whatever its case', (tester) async {
    final (client, results) = await _pumpSheet(tester);
    await _reachImage(tester, 'alex');
    await _fill(tester, 'alex', MockAccounts.password);
    await tester.enterText(find.byKey(_captcha), MockAccounts.captchaAnswer.toLowerCase());
    await tester.pump();
    expect(_enabled(tester, _submit), isTrue);
    await _tap(tester, _submit);

    expect(results, [true]);
    expect(client.currentUser?.username, 'alex');
  });

  testWidgets('with two-step verification the code step brings a fresh image of its own', (
    tester,
  ) async {
    final (client, results) = await _pumpSheet(tester);
    await _reachImage(tester, 'sam');
    await _fill(tester, 'sam', MockAccounts.password);
    await tester.enterText(find.byKey(_captcha), MockAccounts.captchaAnswer);
    await tester.pump();
    await _tap(tester, _submit);

    expect(find.text('Two-step verification'), findsOneWidget);
    // The first image was used up by the password step.
    expect(_images(client), 2);
    expect(find.byKey(_captcha), findsOneWidget);

    // Six digits alone do not send it: the image still has to be answered.
    await tester.enterText(find.byKey(_code), MockAccounts.totpCode);
    await settle(tester);
    expect(results, isEmpty);
    expect(_enabled(tester, _verify), isFalse);

    await tester.enterText(find.byKey(_captcha), MockAccounts.captchaAnswer);
    await tester.pump();
    await _tap(tester, _verify);
    expect(results, [true]);
  });

  testWidgets('a failed image can be asked for again', (tester) async {
    final (client, _) = await _pumpSheet(tester);
    await _fill(tester, 'alex', 'wrong');
    for (var i = 0; i < 3; i++) {
      await _tap(tester, _submit);
    }
    client.failNext('loginCaptcha', const KdError(KdErrorCode.network));
    await _tap(tester, _submit);

    expect(find.text("Couldn't load the image"), findsWidgets);
    expect(_enabled(tester, _submit), isFalse);

    await tester.ensureVisible(find.byKey(_captchaRefresh));
    await tester.tap(find.byKey(_captchaRefresh));
    await settle(tester);
    expect(find.text("Couldn't load the image"), findsNothing);
    expect(find.byKey(_captchaImage), findsOneWidget);
  });

  group('cooldown', () {
    /// Fourth and fifth failure, each with the image answered: the fifth starts the wait.
    Future<AccountSpyClient> reachCooldown(WidgetTester tester) async {
      final (client, _) = await _pumpSheet(tester);
      await _reachImage(tester, 'alex');
      for (var i = 0; i < 2; i++) {
        await tester.enterText(find.byKey(_captcha), MockAccounts.captchaAnswer);
        await tester.pump();
        await _tap(tester, _submit);
      }
      return client;
    }

    testWidgets('says how long to wait and keeps the button off', (tester) async {
      await reachCooldown(tester);

      expect(find.text('Too many attempts'), findsOneWidget);
      expect(
        find.textContaining(RegExp(r'Try again in (1 min 00 s|59 seconds)\.')),
        findsOneWidget,
      );
      expect(_enabled(tester, _submit), isFalse);
      // The wait does not use up the image on screen.
      expect(find.byKey(_captchaImage), findsOneWidget);
    });

    testWidgets('counts down and opens the form again at the end', (tester) async {
      final client = await reachCooldown(tester);
      final calls = client.mockAccountCalls.length;

      await tester.pump(const Duration(seconds: 30));
      expect(find.textContaining(RegExp(r'Try again in (2\d|3\d) seconds\.')), findsOneWidget);
      await tester.pump(const Duration(seconds: 28));
      expect(find.textContaining(RegExp(r'Try again in [1-3] seconds?\.')), findsOneWidget);
      expect(_enabled(tester, _submit), isFalse);

      await tester.pump(const Duration(seconds: 5));
      expect(find.text('Too many attempts'), findsNothing);
      expect(find.text('The wait is over. You can try again.'), findsOneWidget);
      // Nothing was sent while it lasted.
      expect(client.mockAccountCalls.length, calls);
      expect(_enabled(tester, _submit), isTrue);
    });

    testWidgets('speaks Chinese, in a dark window on a small phone', (tester) async {
      final (_, _) = await _pumpSheet(
        tester,
        size: kSmallPhone,
        language: LanguageSetting.zh,
        theme: ThemeSetting.dark,
      );
      await _reachImage(tester, 'alex');
      expect(find.text('请输入图形验证码'), findsOneWidget);
      expect(find.text('图形验证码'), findsOneWidget);
      for (var i = 0; i < 2; i++) {
        await tester.enterText(find.byKey(_captcha), MockAccounts.captchaAnswer);
        await tester.pump();
        await _tap(tester, _submit);
      }
      expect(find.text('尝试次数过多'), findsOneWidget);
      expect(find.textContaining('请在 '), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('a wrong account and a wrong password read the same', (tester) async {
    await _pumpSheet(tester);
    await _fill(tester, 'nobody-here', 'whatever');
    await _tap(tester, _submit);
    const sentence = 'The user name or password is wrong. Check them and try again.';
    expect(find.text(sentence), findsOneWidget);
    await _fill(tester, 'alex', 'whatever');
    await _tap(tester, _submit);
    expect(find.text(sentence), findsOneWidget);
  });

  testWidgets('in Chinese the wrong-credentials message is one plain sentence', (tester) async {
    await _pumpSheet(tester, language: LanguageSetting.zh);
    await _fill(tester, 'nobody-here', 'whatever');
    await _tap(tester, _submit);
    expect(find.text('账号或密码错误，请检查后重试。'), findsOneWidget);
  });
}
