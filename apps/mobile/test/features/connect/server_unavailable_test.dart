import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_mobile/features/connect/connect_errors.dart';
import 'package:kubedesk_mobile/features/connect/connect_flow.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/settings/settings_page.dart';
import 'package:kubedesk_mobile/l10n/l10n.dart';

import '../../support/harness.dart';
import '../account/_account_harness.dart';
import 'settle.dart';

class _Host extends StatelessWidget {
  const _Host();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: FilledButton(
        onPressed: () =>
            unawaited(ConnectFlow.run(context, const ConnectRequest(peerId: 'office-pc'))),
        child: const Text('go'),
      ),
    ),
  );
}

Future<AccountSpyClient> _pump(
  WidgetTester tester, {
  Size size = kPhone,
  double textScale = 1,
  LanguageSetting language = LanguageSetting.en,
  ThemeSetting theme = ThemeSetting.light,
}) async {
  final client =
      await pumpMobileApp(
            tester,
            const _Host(),
            settings: AppSettings(serverAddress: kTestServer, language: language, theme: theme),
            size: size,
            textScale: textScale,
            createClient: (options) => AccountSpyClient(options: options),
          )
          as AccountSpyClient;
  client.failNextConnect(const KdError(KdErrorCode.serverUnavailable, 'down'));
  return client;
}

Future<void> _go(WidgetTester tester) async {
  await tester.tap(find.text('go'));
  await settle(tester);
}

void main() {
  setUp(() => ConnectFlow.running.value = false);

  group('describeConnectError for our own server being down', () {
    for (final locale in const ['en', 'zh']) {
      test('says the server cannot be reached, not that the device is offline ($locale)', () {
        final l = lookupAppLocalizations(Locale(locale));
        final down = describeConnectError(
          l,
          const KdError(KdErrorCode.serverUnavailable),
          peerId: 'office-pc',
        );
        final offline = describeConnectError(
          l,
          const KdError(KdErrorCode.offline),
          peerId: 'office-pc',
        );
        expect(down.title, isNotEmpty);
        expect(down.body, contains('office-pc'));
        expect(down.hint, isNotEmpty);
        expect(down.title, isNot(offline.title));
        expect(down.body, isNot(offline.body));
        expect(down.retryable, isTrue);
        expect(down.tone.name, 'warning');
        expect(down.code, KdErrorCode.serverUnavailable);
      });
    }

    test('the words', () {
      final en = lookupAppLocalizations(const Locale('en'));
      final zh = lookupAppLocalizations(const Locale('zh'));
      const error = KdError(KdErrorCode.serverUnavailable);
      expect(describeConnectError(en, error, peerId: 'x').title, 'Can\'t reach the server');
      expect(describeConnectError(zh, error, peerId: 'x').title, '连不上服务器');
      expect(describeConnectError(zh, error, peerId: 'x').title, isNot(contains('不在线')));
    });
  });

  group('connecting while our server is down', () {
    testWidgets('the sheet blames the server, and offers Retry and Server settings', (
      tester,
    ) async {
      await _pump(tester);
      await _go(tester);
      expect(find.text('Can\'t reach the server'), findsOneWidget);
      expect(find.text('Device is offline'), findsNothing);
      expect(find.textContaining('office-pc'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Server settings'), findsOneWidget);
      expect(find.text('Close'), findsOneWidget);
    });

    testWidgets('Retry tries the server again and runs the attempt again', (tester) async {
      final client = await _pump(tester);
      await _go(tester);
      expect(client.reconnectCalls, 0);
      await tester.tap(find.text('Retry'));
      await settle(tester);
      expect(client.reconnectCalls, 1);
      expect(find.byType(SessionPage), findsOneWidget);
      expect(client.mockSessions, hasLength(1));
    });

    testWidgets('Server settings opens the settings and ends the attempt', (tester) async {
      await _pump(tester);
      await _go(tester);
      await tester.tap(find.text('Server settings'));
      await settle(tester);
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(ConnectFlow.running.value, isFalse);
    });

    testWidgets('Close ends it without touching the server', (tester) async {
      final client = await _pump(tester);
      await _go(tester);
      await tester.tap(find.text('Close'));
      await settle(tester);
      expect(client.reconnectCalls, 0);
      expect(find.text('Can\'t reach the server'), findsNothing);
      expect(ConnectFlow.running.value, isFalse);
    });

    testWidgets('a device that is offline still says so and has no Server settings', (
      tester,
    ) async {
      final client = await _pump(tester);
      client.failNextConnect(const KdError(KdErrorCode.offline));
      await _go(tester);
      expect(find.text('Device is offline'), findsOneWidget);
      expect(find.text('Server settings'), findsNothing);
    });

    testWidgets('fits a small phone with large text, in Chinese and dark', (tester) async {
      await _pump(
        tester,
        size: kSmallPhone,
        textScale: 1.3,
        language: LanguageSetting.zh,
        theme: ThemeSetting.dark,
      );
      await _go(tester);
      expect(find.text('连不上服务器'), findsOneWidget);
      expect(find.text('服务器设置'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
