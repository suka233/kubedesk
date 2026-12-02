import 'package:flutter/material.dart';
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
const _captcha = ValueKey('sign-in-captcha');
const _captchaImage = ValueKey('sign-in-captcha-image');
const _captchaRefresh = ValueKey('sign-in-captcha-refresh');

Future<({AccountEnv env, List<bool> results})> _open(
  WidgetTester tester, {
  Brightness brightness = Brightness.light,
  Locale locale = const Locale('en'),
  Size size = const Size(900, 800),
}) async {
  final env = await AccountEnv.create(tester, signedIn: false);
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

Finder _button(String label) => find.widgetWithText(FilledButton, label);

Future<void> _tap(WidgetTester tester, String label) async {
  await tester.tap(_button(label));
  await _settle(tester);
}

String _text(WidgetTester tester, Key key) =>
    tester.widget<TextField>(find.byKey(key)).controller!.text;

bool _enabled(WidgetTester tester, String label) =>
    tester.widget<FilledButton>(_button(label)).onPressed != null;

int _images(AccountEnv env) => env.client.mockAccountCalls.where((c) => c == 'loginCaptcha').length;

/// Three wrong passwords, then the attempt the server answers with "read the image".
Future<void> _reachImage(WidgetTester tester, String user, {String button = 'Sign in'}) async {
  // A wrong password empties the box, so each try types it again.
  for (var i = 0; i < 4; i++) {
    await _fill(tester, user, 'wrong');
    await _tap(tester, button);
  }
}

void main() {
  setUp(HomeNavigation.reset);

  testWidgets('the image stays out of the way until the server asks for it', (tester) async {
    final opened = await _open(tester);
    for (var i = 0; i < 2; i++) {
      await _fill(tester, 'alex', 'wrong');
      await _tap(tester, 'Sign in');
    }

    expect(find.byKey(_captcha), findsNothing);
    expect(_images(opened.env), 0);
  });

  testWidgets('after several failures the image appears and has to be answered', (tester) async {
    final opened = await _open(tester);
    await _reachImage(tester, 'alex');

    expect(find.byKey(_captcha), findsOneWidget);
    expect(find.byKey(_captchaImage), findsOneWidget);
    expect(find.text('Enter the verification image'), findsOneWidget);
    expect(_images(opened.env), 1);
    // Nothing is sent before the image is answered.
    expect(_enabled(tester, 'Sign in'), isFalse);
    // The answer box already has the cursor.
    expect(tester.widget<TextField>(find.byKey(_captcha)).focusNode!.hasFocus, isTrue);
  });

  testWidgets('the picture and "Try another" both bring a new image and empty the box', (
    tester,
  ) async {
    final opened = await _open(tester);
    await _reachImage(tester, 'alex');
    await tester.enterText(find.byKey(_captcha), 'abc');
    await tester.pump();

    await tester.tap(find.byKey(_captchaImage));
    await _settle(tester);
    expect(_images(opened.env), 2);
    expect(_text(tester, _captcha), isEmpty);

    await tester.enterText(find.byKey(_captcha), 'abc');
    await tester.tap(find.byKey(_captchaRefresh));
    await _settle(tester);
    expect(_images(opened.env), 3);
    expect(_text(tester, _captcha), isEmpty);
  });

  testWidgets('a wrong answer says so, empties the box and brings a new image', (tester) async {
    final opened = await _open(tester);
    await _reachImage(tester, 'alex');
    await _fill(tester, 'alex', MockAccounts.password);
    await tester.enterText(find.byKey(_captcha), 'WRONG');
    await tester.pump();
    await _tap(tester, 'Sign in');

    expect(find.text("That wasn't right"), findsOneWidget);
    expect(find.text('A new image is ready. Try again.'), findsOneWidget);
    expect(_text(tester, _captcha), isEmpty);
    expect(_images(opened.env), 2);
    expect(find.byType(SignInDialog), findsOneWidget);
    expect(opened.env.client.account.currentUser, isNull);
  });

  testWidgets('the right answer signs in, whatever its case', (tester) async {
    final opened = await _open(tester);
    await _reachImage(tester, 'alex');
    await _fill(tester, 'alex', MockAccounts.password);
    await tester.enterText(find.byKey(_captcha), MockAccounts.captchaAnswer.toLowerCase());
    await tester.pump();
    expect(_enabled(tester, 'Sign in'), isTrue);
    await _tap(tester, 'Sign in');

    expect(find.byType(SignInDialog), findsNothing);
    expect(opened.results, [true]);
    expect(opened.env.client.account.currentUser?.username, 'alex');
  });

  testWidgets('with two-step verification the code step brings a fresh image of its own', (
    tester,
  ) async {
    final opened = await _open(tester);
    await _reachImage(tester, 'sam');
    await _fill(tester, 'sam', MockAccounts.password);
    await tester.enterText(find.byKey(_captcha), MockAccounts.captchaAnswer);
    await tester.pump();
    await _tap(tester, 'Sign in');

    expect(find.text('Enter the verification code'), findsOneWidget);
    // The first image was used up by the password step.
    expect(_images(opened.env), 2);
    expect(find.byKey(_captcha), findsOneWidget);

    // Six digits alone do not send it: the image still has to be answered.
    await tester.enterText(find.byKey(_code), MockAccounts.totpCode);
    await _settle(tester);
    expect(find.byType(SignInDialog), findsOneWidget);
    expect(_enabled(tester, 'Verify'), isFalse);

    await tester.enterText(find.byKey(_captcha), MockAccounts.captchaAnswer);
    await tester.pump();
    await _tap(tester, 'Verify');
    expect(find.byType(SignInDialog), findsNothing);
    expect(opened.results, [true]);
  });

  testWidgets('a failed image can be asked for again', (tester) async {
    final opened = await _open(tester);
    for (var i = 0; i < 3; i++) {
      await _fill(tester, 'alex', 'wrong');
      await _tap(tester, 'Sign in');
    }
    opened.env.client.failNext('loginCaptcha', const KdError(KdErrorCode.network));
    await _fill(tester, 'alex', 'wrong');
    await _tap(tester, 'Sign in');

    expect(find.text("Couldn't load the image"), findsWidgets);
    expect(_enabled(tester, 'Sign in'), isFalse);

    await tester.tap(find.byKey(_captchaRefresh));
    await _settle(tester);
    expect(find.text("Couldn't load the image"), findsNothing);
    expect(find.byKey(_captchaImage), findsOneWidget);
  });

  group('cooldown', () {
    /// Fourth and fifth failure, each with the image answered: the fifth starts the wait.
    Future<AccountEnv> reachCooldown(WidgetTester tester) async {
      final opened = await _open(tester);
      await _reachImage(tester, 'alex');
      for (var i = 0; i < 2; i++) {
        await _fill(tester, 'alex', 'wrong');
        await tester.enterText(find.byKey(_captcha), MockAccounts.captchaAnswer);
        await tester.pump();
        await _tap(tester, 'Sign in');
      }
      return opened.env;
    }

    testWidgets('says how long to wait and keeps the button off', (tester) async {
      await reachCooldown(tester);

      expect(find.text('Too many attempts'), findsOneWidget);
      expect(find.text('Try again in 1 min 00 s.'), findsOneWidget);
      expect(_enabled(tester, 'Sign in'), isFalse);
      // The wait does not use up the image on screen.
      expect(find.byKey(_captchaImage), findsOneWidget);
    });

    testWidgets('counts down and opens the form again at the end', (tester) async {
      final env = await reachCooldown(tester);
      final calls = env.client.mockAccountCalls.length;

      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Try again in 59 seconds.'), findsOneWidget);
      await tester.pump(const Duration(seconds: 58));
      expect(find.text('Try again in 1 second.'), findsOneWidget);
      expect(_enabled(tester, 'Sign in'), isFalse);

      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Too many attempts'), findsNothing);
      expect(find.text('The wait is over. You can try again.'), findsOneWidget);
      // Nothing was sent while it lasted.
      expect(env.client.mockAccountCalls.length, calls);
      await _fill(tester, 'alex', MockAccounts.password);
      expect(_enabled(tester, 'Sign in'), isTrue);
    });

    testWidgets('speaks Chinese, in a dark window on a narrow screen', (tester) async {
      final opened = await _open(
        tester,
        brightness: Brightness.dark,
        locale: const Locale('zh'),
        size: const Size(360, 700),
      );
      await _reachImage(tester, 'alex', button: '登录');
      expect(find.text('请输入图形验证码'), findsOneWidget);
      expect(find.text('图形验证码'), findsOneWidget);
      for (var i = 0; i < 2; i++) {
        await _fill(tester, 'alex', 'wrong');
        await tester.enterText(find.byKey(_captcha), MockAccounts.captchaAnswer);
        await tester.pump();
        await _tap(tester, '登录');
      }
      expect(find.text('尝试次数过多'), findsOneWidget);
      expect(find.text('请在 1 分 00 秒 后再试。'), findsOneWidget);
      expect(tester.takeException(), isNull);
      expect(opened.env.client.account.currentUser, isNull);
    });
  });

  testWidgets('a wrong account and a wrong password read the same', (tester) async {
    await _open(tester);
    await _fill(tester, 'nobody-here', 'whatever');
    await _tap(tester, 'Sign in');
    expect(find.text('Wrong user name or password'), findsOneWidget);
    await _fill(tester, 'alex', 'whatever');
    await _tap(tester, 'Sign in');
    expect(find.text('Wrong user name or password'), findsOneWidget);
  });

  testWidgets('in Chinese the wrong-credentials message is one plain sentence', (tester) async {
    await _open(tester, locale: const Locale('zh'));
    await _fill(tester, 'nobody-here', 'whatever');
    await _tap(tester, '登录');
    expect(find.text('账号或密码错误'), findsOneWidget);
  });
}
