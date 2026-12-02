import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';

import '../../support/harness.dart';

const _note = ValueKey('server-retry-note');
const _explanation = ValueKey('server-retry-explanation');

const _blockedEn =
    'This device or its network has been disabled by the server, so it can\'t register. If you '
    'have questions, contact the server administrator.';
const _blockedZh = '这台设备或所在的网络已被服务器停用，无法注册。如有疑问，请联系服务器管理员。';
const _limitedEn =
    'The server is limiting registrations from this network for now. Try again later, or '
    'contact the server administrator.';
const _limitedZh = '服务器暂时限制了这个网络的注册请求。请稍后再试，或联系服务器管理员。';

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

ServerStatus _connecting({String? reason, bool scheduled = true}) => ServerStatus.connecting(
  retryAt: scheduled ? DateTime.now().add(const Duration(seconds: 20)) : null,
  retryReason: reason,
);

String _explained(WidgetTester tester) => tester.widget<Text>(find.byKey(_explanation)).data!;

void main() {
  group('while the app keeps trying to register', () {
    testWidgets('says why when the server blocked this device', (tester) async {
      final client = await _home(tester);
      client.setServerStatus(_connecting(reason: KdErrorCode.blocked));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(_note), findsOneWidget);
      expect(_explained(tester), _blockedEn);
      // It is still reconnecting, and the person can still ask for another try.
      expect(find.byKey(const ValueKey('server-reconnecting-spinner')), findsOneWidget);
      expect(find.text('Reconnecting…'), findsOneWidget);
      expect(find.byKey(const ValueKey('server-retry-now')), findsOneWidget);
      expect(find.byKey(const ValueKey('server-error-detail')), findsNothing);
    });

    testWidgets('says why when the server limits registrations', (tester) async {
      final client = await _home(tester);
      client.setServerStatus(_connecting(reason: KdErrorCode.rateLimited));
      await tester.pump(const Duration(milliseconds: 50));
      expect(_explained(tester), _limitedEn);
      expect(find.byIcon(Icons.hourglass_top_rounded), findsOneWidget);
    });

    testWidgets('says the same in Chinese', (tester) async {
      final client = await _home(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      client.setServerStatus(_connecting(reason: KdErrorCode.blocked));
      await tester.pump(const Duration(milliseconds: 50));
      expect(_explained(tester), _blockedZh);
      client.setServerStatus(_connecting(reason: KdErrorCode.rateLimited));
      await tester.pump(const Duration(milliseconds: 50));
      expect(_explained(tester), _limitedZh);
    });

    testWidgets('the note follows the status: one reason, then the other, then none', (
      tester,
    ) async {
      final client = await _home(tester);
      client.setServerStatus(_connecting(reason: KdErrorCode.rateLimited));
      await tester.pump(const Duration(milliseconds: 50));
      expect(_explained(tester), _limitedEn);

      client.setServerStatus(_connecting(reason: KdErrorCode.blocked));
      await tester.pump(const Duration(milliseconds: 50));
      expect(_explained(tester), _blockedEn);

      client.setServerStatus(_connecting());
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(_note), findsNothing);
      expect(find.text('Reconnecting…'), findsOneWidget);
    });

    testWidgets('also shows while no retry time is known', (tester) async {
      final client = await _home(tester);
      client.setServerStatus(_connecting(reason: KdErrorCode.blocked, scheduled: false));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(_note), findsOneWidget);
      expect(find.byKey(const ValueKey('server-retry-now')), findsNothing);
    });

    testWidgets('an ordinary failed try is just "reconnecting"', (tester) async {
      final client = await _home(tester);
      client.setServerStatus(_connecting());
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(_note), findsNothing);
      expect(find.text('Reconnecting…'), findsOneWidget);
    });

    testWidgets('a reason that is not one of the two is not shown', (tester) async {
      final client = await _home(tester);
      client.setServerStatus(_connecting(reason: KdErrorCode.network));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(_note), findsNothing);
    });

    testWidgets('the reason of an earlier try does not stay once the device is online', (
      tester,
    ) async {
      final client = await _home(tester);
      client.setServerStatus(_connecting(reason: KdErrorCode.blocked));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(_note), findsOneWidget);
      client.setServerStatus(const ServerStatus.online('a40552016'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(_note), findsNothing);
    });

    testWidgets('when the app gives up, the error box takes over, not the note', (tester) async {
      final client = await _home(tester);
      client.setServerStatus(const ServerStatus.error(KdErrorCode.blocked, 'register: refused'));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(_note), findsNothing);
      expect(find.byKey(const ValueKey('server-error-detail')), findsOneWidget);
    });

    testWidgets('without a server there is nothing to retry and nothing to explain', (
      tester,
    ) async {
      final client = await _home(tester, settings: const AppSettings());
      client.setServerStatus(_connecting(reason: KdErrorCode.blocked));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(_note), findsNothing);
    });

    for (final language in [LanguageSetting.en, LanguageSetting.zh]) {
      testWidgets('fits a small phone with large text (${language.name})', (tester) async {
        final client = await _home(
          tester,
          settings: AppSettings(serverAddress: kTestServer, language: language),
          size: kSmallPhone,
          textScale: 1.5,
        );
        client.setServerStatus(_connecting(reason: KdErrorCode.blocked));
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(_note), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
