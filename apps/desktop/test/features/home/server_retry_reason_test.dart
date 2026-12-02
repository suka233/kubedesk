import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/home/device_card.dart';

import '_harness.dart';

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

Future<TestEnv> _pump(
  WidgetTester tester, {
  LanguageSetting language = LanguageSetting.en,
  AppSettings? settings,
  Size size = const Size(460, 1100),
}) async {
  final env = await createEnv(tester, settings: settings);
  await pumpApp(tester, const SingleChildScrollView(child: DeviceCard()), size: size);
  await tester.pump();
  await tester.pump();
  if (language != LanguageSetting.en) await setLanguage(tester, env, language);
  return env;
}

ServerStatus _connecting({String? reason, bool scheduled = true}) => ServerStatus.connecting(
  retryAt: scheduled ? DateTime.now().add(const Duration(seconds: 20)) : null,
  retryReason: reason,
);

Future<void> _status(WidgetTester tester, TestEnv env, ServerStatus status) async {
  env.client.setServerStatus(status);
  await tester.pump();
  await tester.pump();
}

String _explained(WidgetTester tester) => tester.widget<Text>(find.byKey(_explanation)).data!;

void main() {
  group('while the app keeps trying to register (home card)', () {
    testWidgets('says why when the server blocked this computer', (tester) async {
      final env = await _pump(tester);
      await _status(tester, env, _connecting(reason: KdErrorCode.blocked));
      expect(find.byKey(_note), findsOneWidget);
      expect(_explained(tester), _blockedEn);
      // It is still reconnecting, and a try can still be asked for.
      expect(find.byKey(const ValueKey('home-server-reconnecting')), findsOneWidget);
      expect(find.text('Reconnecting…'), findsOneWidget);
      expect(find.byKey(const ValueKey('home-server-retry-now')), findsOneWidget);
      expect(find.byKey(const ValueKey('server-error-note')), findsNothing);
    });

    testWidgets('says why when the server limits registrations', (tester) async {
      final env = await _pump(tester);
      await _status(tester, env, _connecting(reason: KdErrorCode.rateLimited));
      expect(_explained(tester), _limitedEn);
      expect(find.byIcon(Icons.hourglass_top_rounded), findsOneWidget);
    });

    testWidgets('says the same in Chinese', (tester) async {
      final env = await _pump(tester, language: LanguageSetting.zh);
      await _status(tester, env, _connecting(reason: KdErrorCode.blocked));
      expect(_explained(tester), _blockedZh);
      await _status(tester, env, _connecting(reason: KdErrorCode.rateLimited));
      expect(_explained(tester), _limitedZh);
    });

    testWidgets('follows the status: one reason, then the other, then none', (tester) async {
      final env = await _pump(tester);
      await _status(tester, env, _connecting(reason: KdErrorCode.rateLimited));
      expect(_explained(tester), _limitedEn);
      await _status(tester, env, _connecting(reason: KdErrorCode.blocked));
      expect(_explained(tester), _blockedEn);
      await _status(tester, env, _connecting());
      expect(find.byKey(_note), findsNothing);
      expect(find.text('Reconnecting…'), findsOneWidget);
    });

    testWidgets('also shows while no retry time is known', (tester) async {
      final env = await _pump(tester);
      await _status(tester, env, _connecting(reason: KdErrorCode.blocked, scheduled: false));
      expect(find.byKey(_note), findsOneWidget);
      expect(find.byKey(const ValueKey('home-server-retry-now')), findsNothing);
    });

    testWidgets('an ordinary failed try is just "reconnecting"', (tester) async {
      final env = await _pump(tester);
      await _status(tester, env, _connecting());
      expect(find.byKey(_note), findsNothing);
      expect(find.text('Reconnecting…'), findsOneWidget);
    });

    testWidgets('a reason that is not one of the two is not shown', (tester) async {
      final env = await _pump(tester);
      await _status(tester, env, _connecting(reason: KdErrorCode.network));
      expect(find.byKey(_note), findsNothing);
    });

    testWidgets('does not stay once the computer is online', (tester) async {
      final env = await _pump(tester);
      await _status(tester, env, _connecting(reason: KdErrorCode.blocked));
      expect(find.byKey(_note), findsOneWidget);
      await _status(tester, env, const ServerStatus.online('desk-482907'));
      expect(find.byKey(_note), findsNothing);
    });

    testWidgets('when the app gives up, the error box takes over, not the note', (tester) async {
      final env = await _pump(tester);
      await _status(
        tester,
        env,
        const ServerStatus.error(KdErrorCode.blocked, 'register: refused'),
      );
      expect(find.byKey(_note), findsNothing);
      expect(find.byKey(const ValueKey('server-error-note')), findsOneWidget);
    });

    testWidgets('without a server there is nothing to explain', (tester) async {
      final env = await _pump(tester, settings: const AppSettings());
      await _status(tester, env, _connecting(reason: KdErrorCode.blocked));
      expect(find.byKey(_note), findsNothing);
    });

    for (final language in [LanguageSetting.en, LanguageSetting.zh]) {
      testWidgets('fits a narrow window (${language.name})', (tester) async {
        final env = await _pump(tester, language: language, size: const Size(360, 900));
        await _status(tester, env, _connecting(reason: KdErrorCode.blocked));
        expect(find.byKey(_note), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
