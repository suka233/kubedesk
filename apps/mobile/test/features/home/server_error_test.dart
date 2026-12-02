import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/features/home/server_error_detail.dart';
import 'package:kubedesk_mobile/features/settings/settings_page.dart';
import 'package:kubedesk_mobile/l10n/l10n.dart';

import '../../support/harness.dart';

const _short = 'Cannot reach the server';

/// A message of the kind the core gives for a failed handshake: long, English,
/// one run of text.
const _long =
    'error sending request for url (https://rd.example.com/api/v1/devices/register): '
    'client error (Connect): tcp connect error: Connection refused (os error 111); '
    'tried 3 addresses, last attempt after 5003 ms';

const _box = ValueKey('server-error-detail');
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

Future<MockKubeDeskClient> _home(
  WidgetTester tester, {
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
  Size size = kPhone,
  double textScale = 1,
}) => pumpMobileApp(
  tester,
  const HomePage(),
  settings: settings,
  size: size,
  textScale: textScale,
);

/// Records what the app puts on the system clipboard.
List<String> _captureClipboard(WidgetTester tester) {
  final copied = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (
    call,
  ) async {
    if (call.method == 'Clipboard.setData') {
      copied.add((call.arguments as Map<Object?, Object?>)['text']! as String);
    }
    return null;
  });
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    ),
  );
  return copied;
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

  group('why the server connection failed (home)', () {
    for (final (code, english, _) in _known) {
      testWidgets('$code: the main text is the explanation, in English', (tester) async {
        final client = await _home(tester);
        client.setServerStatus(ServerStatus.error(code, _long));
        await tester.pumpAndSettle();
        expect(find.text('Can\'t reach the server'), findsOneWidget);
        expect(_explained(tester), english);
        // The core's message is not the main text: it waits behind "Show details".
        expect(find.text(_long), findsNothing);
      });

      testWidgets('$code: and in Chinese, with no English message in sight', (tester) async {
        final client = await _home(
          tester,
          settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
        );
        client.setServerStatus(ServerStatus.error(code, _long));
        await tester.pumpAndSettle();
        expect(find.text('连不上服务器'), findsOneWidget);
        expect(_explained(tester), _known.firstWhere((k) => k.$1 == code).$3);
        expect(find.text(_long), findsNothing);
        expect(find.text('查看详情'), findsOneWidget);
      });
    }

    testWidgets('an unknown code gets the general sentence, and the message stays as detail', (
      tester,
    ) async {
      final client = await _home(tester);
      client.setServerStatus(const ServerStatus.error('something_new', _long));
      await tester.pumpAndSettle();
      expect(_explained(tester), _generalEn);
      expect(find.text(_long), findsNothing);
      await tester.tap(find.byKey(_toggle));
      await tester.pumpAndSettle();
      expect(find.text(_long), findsOneWidget);
    });

    testWidgets('an unknown code in Chinese gets the general sentence too', (tester) async {
      final client = await _home(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      client.setServerStatus(const ServerStatus.error('something_new', _long));
      await tester.pumpAndSettle();
      expect(_explained(tester), _generalZh);
      expect(find.text(_long), findsNothing);
    });

    testWidgets(
      '"Show details" opens the core\'s message, selectable, and "Hide details" closes it',
      (
        tester,
      ) async {
        final client = await _home(tester);
        client.setServerStatus(const ServerStatus.error(KdErrorCode.serverKeyMismatch, _long));
        await tester.pumpAndSettle();
        expect(find.text('Show details'), findsOneWidget);
        expect(find.byKey(_full), findsNothing);

        await tester.tap(find.byKey(_toggle));
        await tester.pumpAndSettle();
        expect(find.byKey(_full), findsOneWidget);
        expect(find.byType(SelectableText), findsOneWidget);
        expect(find.text(_long), findsOneWidget);
        expect(find.text('Hide details'), findsOneWidget);
        // The explanation stays the main text while the details are open.
        expect(_explained(tester), _known.first.$2);

        await tester.tap(find.text('Hide details'));
        await tester.pumpAndSettle();
        expect(find.byKey(_full), findsNothing);
        expect(find.text('Show details'), findsOneWidget);
      },
    );

    testWidgets('the copy button takes the core\'s whole message, open or not', (tester) async {
      final copied = _captureClipboard(tester);
      final client = await _home(tester);
      client.setServerStatus(const ServerStatus.error(KdErrorCode.network, _long));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_copy));
      await tester.pump();
      expect(copied, [_long]);
      expect(find.text('Copied'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    });

    testWidgets('no message: the explanation alone, with nothing to open or copy', (tester) async {
      final client = await _home(tester);
      client.setServerStatus(const ServerStatus.error(KdErrorCode.rejected));
      await tester.pumpAndSettle();
      expect(find.text('Can\'t reach the server'), findsOneWidget);
      expect(_explained(tester), _known[2].$2);
      expect(find.byKey(_toggle), findsNothing);
      expect(find.byKey(_copy), findsNothing);
      client.setServerStatus(const ServerStatus.error(KdErrorCode.rejected, '   '));
      await tester.pumpAndSettle();
      expect(find.byKey(_toggle), findsNothing);
      expect(find.byKey(_copy), findsNothing);
    });

    testWidgets('an online server has no box, and the box goes when the connection comes back', (
      tester,
    ) async {
      final client = await _home(tester);
      expect(find.byKey(_box), findsNothing);
      client.setServerStatus(const ServerStatus.error(KdErrorCode.network, _short));
      await tester.pumpAndSettle();
      expect(find.byKey(_box), findsOneWidget);
      client.setServerStatus(const ServerStatus.online('desk-1'));
      await tester.pumpAndSettle();
      expect(find.byKey(_box), findsNothing);
    });

    testWidgets('a server that is not set shows no box', (tester) async {
      final client = await _home(tester, settings: const AppSettings());
      client.setServerStatus(const ServerStatus.error(KdErrorCode.network, _short));
      await tester.pumpAndSettle();
      expect(find.byKey(_box), findsNothing);
    });

    testWidgets('the settings page says the same under the server', (tester) async {
      final client = await pumpMobileApp(tester, const SettingsPage(), size: const Size(390, 3000));
      client.setServerStatus(
        const ServerStatus.error(KdErrorCode.serverProtocolIncompatible, _long),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(_box), findsOneWidget);
      expect(_explained(tester), _known[1].$2);
      expect(find.text(_long), findsNothing);
      await tester.tap(find.byKey(_toggle));
      await tester.pumpAndSettle();
      expect(find.text(_long), findsOneWidget);
      client.setServerStatus(const ServerStatus.online('desk-1'));
      await tester.pumpAndSettle();
      expect(find.byKey(_box), findsNothing);
    });

    final looks = <(String, Size, double, bool, bool)>[
      ('phone, light, English', kPhone, 1, false, false),
      ('320 x 568, dark, Chinese', const Size(320, 568), 1, true, true),
      ('320 wide, large text, Chinese', const Size(320, 640), 1.3, false, true),
    ];
    for (final (name, size, scale, dark, zh) in looks) {
      testWidgets('nothing overflows: $name', (tester) async {
        final client = await _home(
          tester,
          size: size,
          textScale: scale,
          settings: AppSettings(
            serverAddress: kTestServer,
            theme: dark ? ThemeSetting.dark : ThemeSetting.light,
            language: zh ? LanguageSetting.zh : LanguageSetting.en,
          ),
        );
        client.setServerStatus(const ServerStatus.error(KdErrorCode.serverKeyMismatch, _long));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text(zh ? '查看详情' : 'Show details'), findsOneWidget);
        await tester.tap(find.byKey(_toggle));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text(zh ? '收起' : 'Hide details'), findsOneWidget);
        expect(find.text(_long), findsOneWidget);
      });
    }
  });
}
