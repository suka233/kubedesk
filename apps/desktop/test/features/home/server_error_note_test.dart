import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/home/device_card.dart';
import 'package:kubedesk_desktop/features/home/server_error_note.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '_harness.dart';

/// A message of the kind the core gives for a failed handshake: long, English, one run of text.
const _long =
    'error sending request for url (https://rd.example.com/api/v1/devices/register): '
    'client error (Connect): tcp connect error: Connection refused (os error 111); '
    'tried 3 addresses, last attempt after 5003 ms';

const _note = ValueKey('server-error-note');
const _explanation = ValueKey('server-error-explanation');
const _full = ValueKey('server-error-full');
const _toggle = ValueKey('server-error-toggle');
const _copy = ValueKey('server-error-copy');

/// The error codes that end the automatic retries, with the words of each in English and Chinese.
const _known = <(String, String, String)>[
  (
    KdErrorCode.serverKeyMismatch,
    'The server\'s identity doesn\'t match the one this device remembers. The server may have '
        'been reinstalled, or someone may be posing as it. Check with your administrator, then '
        'trust it again in the server settings.',
    '服务器的身份和这台设备记住的不一致，可能是服务器重装过，也可能有人冒充。请向管理员确认后，在服务器设置里重新信任。',
  ),
  (
    KdErrorCode.serverProtocolIncompatible,
    'The server\'s version isn\'t compatible with this app. Update the app or the server.',
    '服务器版本和这个 App 不兼容，请更新 App 或服务器。',
  ),
  (
    KdErrorCode.rejected,
    'The server refused this device. Contact your administrator.',
    '服务器拒绝了这台设备，请联系管理员。',
  ),
  (
    KdErrorCode.invalidArgument,
    'The server address or device ID is invalid. Check the server settings.',
    '服务器地址或设备 ID 无效，请检查服务器设置。',
  ),
  (
    KdErrorCode.invalidDeviceKey,
    'The server doesn\'t accept this device\'s identity. Contact your administrator.',
    '服务器不接受这台设备的身份，请联系管理员。',
  ),
  (
    KdErrorCode.idTaken,
    'This device\'s ID is already in use. Contact your administrator.',
    '这台设备的 ID 已被占用，请联系管理员。',
  ),
  (
    KdErrorCode.blocked,
    'This device or its network has been disabled by the server, so it can\'t register. If you '
        'have questions, contact the server administrator.',
    '这台设备或所在的网络已被服务器停用，无法注册。如有疑问，请联系服务器管理员。',
  ),
  (
    KdErrorCode.rateLimited,
    'The server is limiting registrations from this network for now. Try again later, or '
        'contact the server administrator.',
    '服务器暂时限制了这个网络的注册请求。请稍后再试，或联系服务器管理员。',
  ),
];
const _generalEn =
    'Can\'t reach the server, and the app has stopped retrying. Check the network and the '
    'server settings, then try again.';
const _generalZh = '连不上服务器，应用已停止自动重试。请检查网络和服务器设置，然后重试。';

Future<TestEnv> _pump(
  WidgetTester tester, {
  LanguageSetting language = LanguageSetting.en,
  bool dark = false,
  Size size = const Size(460, 1100),
}) async {
  final env = await createEnv(tester);
  await pumpApp(tester, const SingleChildScrollView(child: DeviceCard()), size: size);
  await tester.pump();
  await tester.pump();
  if (language != LanguageSetting.en) await setLanguage(tester, env, language);
  if (dark) await setDark(tester, env);
  return env;
}

Future<void> _fail(WidgetTester tester, TestEnv env, String code, [String message = _long]) async {
  env.client.setServerStatus(ServerStatus.error(code, message));
  await tester.pump();
  await tester.pump();
}

String _explained(WidgetTester tester) => tester.widget<Text>(find.byKey(_explanation)).data!;

void main() {
  group('serverErrorExplanation', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final zh = lookupAppLocalizations(const Locale('zh'));

    for (final (code, english, chinese) in _known) {
      test('$code has its own words in both languages', () {
        expect(serverErrorExplanation(en, code), english);
        expect(serverErrorExplanation(zh, code), chinese);
        expect(serverErrorExplanation(en, code), isNot(_generalEn));
        // The Chinese words have no English sentence in them (the product word "App" aside).
        expect(
          serverErrorExplanation(zh, code).replaceAll('App', '').replaceAll('ID', ''),
          isNot(matches(RegExp(r'[A-Za-z]'))),
        );
      });
    }

    test('anything else gets the general sentence, never an empty one', () {
      for (final code in [null, '', 'network', 'something_new', KdErrorCode.timeout]) {
        expect(serverErrorExplanation(en, code), _generalEn);
        expect(serverErrorExplanation(zh, code), _generalZh);
      }
    });
  });

  group('why the server connection failed (home card)', () {
    for (final (code, english, chinese) in _known) {
      testWidgets('$code: the main text is the explanation, in English', (tester) async {
        final env = await _pump(tester);
        await _fail(tester, env, code);
        expect(find.text('Can\'t reach the server'), findsOneWidget);
        expect(_explained(tester), english);
        // The core's message is not the main text: it waits behind "Show details".
        expect(find.text(_long), findsNothing);
      });

      testWidgets('$code: and in Chinese, with no English message in sight', (tester) async {
        final env = await _pump(tester, language: LanguageSetting.zh);
        await _fail(tester, env, code);
        expect(find.text('连不上服务器'), findsOneWidget);
        expect(_explained(tester), chinese);
        expect(find.text(_long), findsNothing);
        expect(find.text('查看详情'), findsOneWidget);
      });
    }

    testWidgets('an unknown code gets the general sentence, and the message stays as detail', (
      tester,
    ) async {
      final env = await _pump(tester);
      await _fail(tester, env, 'something_new');
      expect(_explained(tester), _generalEn);
      expect(find.text(_long), findsNothing);
      await tester.tap(find.byKey(_toggle));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text(_long), findsOneWidget);
    });

    testWidgets('an unknown code in Chinese gets the general sentence too', (tester) async {
      final env = await _pump(tester, language: LanguageSetting.zh);
      await _fail(tester, env, 'something_new');
      expect(_explained(tester), _generalZh);
      expect(find.text(_long), findsNothing);
    });

    testWidgets(
      '"Show details" opens the core\'s message, selectable, and "Hide details" closes it',
      (
        tester,
      ) async {
        final env = await _pump(tester);
        await _fail(tester, env, KdErrorCode.serverKeyMismatch);
        expect(find.text('Show details'), findsOneWidget);
        expect(find.byKey(_full), findsNothing);

        await tester.tap(find.byKey(_toggle));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(_full), findsOneWidget);
        expect(tester.widget(find.byKey(_full)), isA<SelectableText>());
        expect(find.text(_long), findsOneWidget);
        expect(find.text('Hide details'), findsOneWidget);
        expect(_explained(tester), _known.first.$2);

        await tester.tap(find.text('Hide details'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(_full), findsNothing);
        expect(find.text('Show details'), findsOneWidget);
      },
    );

    testWidgets('the copy button takes the core\'s whole message', (tester) async {
      final copied = captureClipboard(tester);
      final env = await _pump(tester);
      await _fail(tester, env, KdErrorCode.network);
      await tester.tap(find.byKey(_copy));
      await tester.pump();
      expect(copied, [_long]);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('no message: the explanation alone, with nothing to open or copy', (tester) async {
      final env = await _pump(tester);
      await _fail(tester, env, KdErrorCode.rejected, '   ');
      expect(find.text('Can\'t reach the server'), findsOneWidget);
      expect(_explained(tester), _known[2].$2);
      expect(find.byKey(_toggle), findsNothing);
      expect(find.byKey(_copy), findsNothing);
    });

    testWidgets('an online server has no note, and the note goes when the connection comes back', (
      tester,
    ) async {
      final env = await _pump(tester);
      expect(find.byKey(_note), findsNothing);
      await _fail(tester, env, KdErrorCode.network);
      expect(find.byKey(_note), findsOneWidget);
      env.client.setServerStatus(const ServerStatus.online('desk-482907'));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(_note), findsNothing);
    });

    for (final (name, language, dark, size) in [
      ('English, light, narrow', LanguageSetting.en, false, const Size(340, 1100)),
      ('Chinese, dark, narrow', LanguageSetting.zh, true, const Size(340, 1100)),
    ]) {
      testWidgets('nothing overflows: $name', (tester) async {
        final env = await _pump(tester, language: language, dark: dark, size: size);
        await _fail(tester, env, KdErrorCode.serverKeyMismatch);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(_toggle));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);
        expect(find.text(_long), findsOneWidget);
      });
    }
  });
}
