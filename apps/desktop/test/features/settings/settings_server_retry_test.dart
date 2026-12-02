import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../onboarding/_harness.dart';
import '_settings_harness.dart';

const _note = ValueKey('server-retry-note');
const _explanation = ValueKey('server-retry-explanation');

Future<void> _status(WidgetTester tester, TestEnv env, ServerStatus status) async {
  env.client.setServerStatus(status);
  await tester.pump();
  await tester.pump();
}

void main() {
  group('the server tile, while the app keeps trying to register', () {
    testWidgets('says why the server keeps turning this computer away', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      expect(find.byKey(_note), findsNothing);

      await _status(
        tester,
        env,
        ServerStatus.connecting(
          retryAt: DateTime.now().add(const Duration(seconds: 30)),
          retryReason: KdErrorCode.blocked,
        ),
      );
      expect(find.byKey(_note), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(_explanation)).data,
        'This device or its network has been disabled by the server, so it can\'t register. If '
        'you have questions, contact the server administrator.',
      );
      // It is still reconnecting, and a try can still be asked for.
      expect(find.byKey(const ValueKey('settings-server-reconnect')), findsOneWidget);

      await _status(
        tester,
        env,
        ServerStatus.connecting(
          retryAt: DateTime.now().add(const Duration(seconds: 30)),
          retryReason: KdErrorCode.rateLimited,
        ),
      );
      expect(
        tester.widget<Text>(find.byKey(_explanation)).data,
        'The server is limiting registrations from this network for now. Try again later, or '
        'contact the server administrator.',
      );

      await _status(tester, env, const ServerStatus.online('desk-482907'));
      expect(find.byKey(_note), findsNothing);
    });

    testWidgets('an ordinary failed try shows no note', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester);
      await _status(
        tester,
        env,
        ServerStatus.connecting(retryAt: DateTime.now().add(const Duration(seconds: 30))),
      );
      expect(find.byKey(_note), findsNothing);
    });

    testWidgets('reads in Chinese', (tester) async {
      final env = await TestEnv.create(initial: settingsConfigured);
      await pumpSettingsPage(tester, locale: const Locale('zh'));
      await _status(
        tester,
        env,
        const ServerStatus.connecting(retryReason: KdErrorCode.rateLimited),
      );
      expect(
        tester.widget<Text>(find.byKey(_explanation)).data,
        '服务器暂时限制了这个网络的注册请求。请稍后再试，或联系服务器管理员。',
      );
    });
  });
}
