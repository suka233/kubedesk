import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/home/device_card.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';

import '_harness.dart';

Future<void> _pump(WidgetTester tester, {Size size = const Size(460, 1100)}) async {
  await pumpApp(tester, const SingleChildScrollView(child: DeviceCard()), size: size);
  await tester.pump();
  await tester.pump();
}

/// A change the client announces reaches the card one frame later.
Future<void> _next(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

Finder get _statusLine => find.byKey(const ValueKey('home-server-status'));
Finder get _retryNow => find.byKey(const ValueKey('home-server-retry-now'));
Finder get _retry => find.byKey(const ValueKey('home-server-retry'));
Finder get _reconnecting => find.byKey(const ValueKey('home-server-reconnecting'));

void main() {
  group('the state of the server connection', () {
    testWidgets('online: the pill alone', (tester) async {
      await createEnv(tester);
      await _pump(tester);
      expect(find.text('Server connected'), findsOneWidget);
      expect(_reconnecting, findsNothing);
      expect(_retryNow, findsNothing);
      expect(_retry, findsNothing);
      expect(find.text('Server settings'), findsNothing);
    });

    testWidgets('trying right now: a small spinner and the words, no way to hurry', (
      tester,
    ) async {
      final env = await createEnv(tester);
      await _pump(tester);
      env.client.setServerStatus(const ServerStatus.connecting());
      await _next(tester);

      expect(find.text('Reconnecting…'), findsOneWidget);
      expect(
        find.descendant(of: _reconnecting, matching: find.byType(CircularProgressIndicator)),
        findsOneWidget,
      );
      expect(_retryNow, findsNothing);
      expect(find.textContaining(RegExp(r'\d+ ?s')), findsNothing);
    });

    testWidgets('waiting for the next try: "Retry now" asks the client to reconnect', (
      tester,
    ) async {
      final env = await createEnv(tester);
      await _pump(tester);
      env.client.simulateServerDisconnect(retryDelay: const Duration(seconds: 30));
      await _next(tester);

      expect(find.text('Reconnecting…'), findsOneWidget);
      expect(_retryNow, findsOneWidget);
      expect(find.text('Retry now'), findsOneWidget);
      // No countdown, and no window.
      expect(find.textContaining(RegExp(r'\b\d{1,2}\b ?s\b')), findsNothing);
      expect(find.byType(Dialog), findsNothing);

      await tester.tap(_retryNow);
      await tester.pump();
      await tester.pump();
      expect(env.client.reconnects, 1);
      // The mock answers by connecting again, and the link comes back.
      expect(find.text('Server connected'), findsOneWidget);
      expect(_retryNow, findsNothing);
    });

    testWidgets('a lost link recovers by itself: online, reconnecting, online again', (
      tester,
    ) async {
      final env = await createEnv(tester);
      await _pump(tester);
      expect(find.text('Server connected'), findsOneWidget);

      env.client.simulateServerDisconnect(retryDelay: const Duration(seconds: 5));
      await _next(tester);
      expect(find.text('Reconnecting…'), findsOneWidget);
      expect(find.text('Server connected'), findsNothing);

      await tester.pump(const Duration(seconds: 6));
      await tester.pump();
      expect(find.text('Server connected'), findsOneWidget);
      expect(find.text('Reconnecting…'), findsNothing);
      expect(env.client.reconnects, 0);
    });

    testWidgets('stopped: "Can\'t reach the server" with Retry and Server settings', (
      tester,
    ) async {
      final env = await createEnv(tester);
      await _pump(tester);
      env.client.setServerStatus(
        const ServerStatus.error(KdErrorCode.serverKeyMismatch, 'Server key changed'),
      );
      await _next(tester);

      expect(find.text("Can't reach the server"), findsOneWidget);
      expect(_retry, findsOneWidget);
      expect(find.text('Server settings'), findsOneWidget);
      // The core's own message stays behind "Show details"; the main text is the explanation.
      expect(find.text('Server key changed'), findsNothing);
      expect(find.byKey(const ValueKey('server-error-toggle')), findsOneWidget);

      await tester.tap(_retry);
      await tester.pump();
      await tester.pump();
      expect(env.client.reconnects, 1);
      expect(find.text('Server connected'), findsOneWidget);
    });

    testWidgets('Server settings opens the settings', (tester) async {
      final env = await createEnv(tester);
      await _pump(tester);
      env.client.setServerStatus(const ServerStatus.error(KdErrorCode.network));
      await _next(tester);
      await tester.tap(find.text('Server settings'));
      await tester.pump();
      expect(HomeNavigation.route.value, HomeRoute.settings);
    });

    testWidgets('no server: the old words and Server settings, no retry', (tester) async {
      await createEnv(tester, settings: const AppSettings());
      await _pump(tester);
      expect(find.text('No server set'), findsOneWidget);
      expect(find.text('Server settings'), findsOneWidget);
      expect(_retry, findsNothing);
      expect(_retryNow, findsNothing);
    });

    testWidgets('the line keeps its height in every state', (tester) async {
      final env = await createEnv(tester);
      // Wide enough that no state needs a second line, whatever the font.
      await _pump(tester, size: const Size(1000, 1100));
      final online = tester.getSize(_statusLine).height;
      final states = [
        const ServerStatus.connecting(),
        ServerStatus.connecting(retryAt: DateTime(2030)),
        const ServerStatus.error(KdErrorCode.network),
        const ServerStatus.offline(),
      ];
      for (final status in states) {
        env.client.setServerStatus(status);
        await _next(tester);
        expect(tester.getSize(_statusLine).height, online, reason: '$status');
      }
    });

    testWidgets('reads in Chinese and dark without overflow, even in a narrow card', (
      tester,
    ) async {
      final env = await createEnv(tester);
      await setLanguage(tester, env, LanguageSetting.zh);
      await setDark(tester, env);
      await _pump(tester, size: const Size(380, 1100));
      env.client.simulateServerDisconnect(retryDelay: const Duration(seconds: 30));
      await _next(tester);
      expect(find.text('正在重新连接…'), findsOneWidget);
      expect(find.text('立即重试'), findsOneWidget);

      env.client.setServerStatus(const ServerStatus.error(KdErrorCode.network));
      await _next(tester);
      expect(find.text('连不上服务器'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('服务器设置'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('the background service serves another login', () {
    Future<SpyClient> pumpWith(WidgetTester tester, HostServiceConnection connection) async {
      final env = await createEnv(tester);
      env.client.setHostServiceConnection(connection);
      await _pump(tester);
      return env.client;
    }

    testWidgets('says why, and shows neither the old words nor the ID and password', (
      tester,
    ) async {
      final client = await pumpWith(tester, HostServiceConnection.otherSession);

      expect(find.text('Hosted by the background service'), findsOneWidget);
      expect(find.textContaining('signed in through Remote Desktop'), findsOneWidget);
      expect(find.text('Not registered'), findsNothing);
      expect(find.text('Not connected'), findsNothing);
      expect(find.text('Server connected'), findsNothing);
      expect(find.text('YOUR ID'), findsNothing);
      expect(find.text('ONE-TIME PASSWORD'), findsNothing);
      expect(find.text('Fixed password'), findsNothing);
      expect(find.byKey(const ValueKey('home-unattended-row')), findsNothing);
      // The name and platform of this computer stay.
      expect(find.text(client.localDevice.name), findsOneWidget);
    });

    testWidgets('keeps the card to a short note, and Learn more opens the rest in a dialog', (
      tester,
    ) async {
      await pumpWith(tester, HostServiceConnection.otherSession);
      final learnMore = find.byKey(const ValueKey('device-card-learn-more'));
      final dialog = find.byKey(const ValueKey('device-card-service-dialog'));
      expect(find.textContaining('signed in through Remote Desktop'), findsOneWidget);
      expect(find.textContaining('works as usual'), findsNothing);
      expect(dialog, findsNothing);

      await tester.tap(learnMore);
      await tester.pumpAndSettle();
      expect(dialog, findsOneWidget);
      expect(find.textContaining('serves whoever is signed in at the computer'), findsOneWidget);
      expect(find.textContaining('works as usual'), findsOneWidget);

      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(learnMore, findsOneWidget);
    });

    testWidgets('while the service starts: one quiet line with a spinner', (tester) async {
      await pumpWith(tester, HostServiceConnection.starting);
      expect(find.text('Connecting to the background service…'), findsOneWidget);
      expect(find.text('Not registered'), findsNothing);
      expect(find.text('Hosted by the background service'), findsNothing);
    });

    testWidgets('the card follows the service: back to normal when it serves this login', (
      tester,
    ) async {
      final client = await pumpWith(tester, HostServiceConnection.otherSession);
      expect(find.text('Hosted by the background service'), findsOneWidget);

      client.setHostServiceConnection(HostServiceConnection.attached);
      await _next(tester);
      expect(find.text('Hosted by the background service'), findsNothing);
      expect(find.text('Server connected'), findsOneWidget);
      expect(find.text('YOUR ID'), findsOneWidget);
      expect(find.text('ONE-TIME PASSWORD'), findsOneWidget);

      client.setHostServiceConnection(HostServiceConnection.otherSession);
      await _next(tester);
      expect(find.text('Hosted by the background service'), findsOneWidget);
      expect(find.text('YOUR ID'), findsNothing);

      client.setHostServiceConnection(HostServiceConnection.notRunning);
      await _next(tester);
      expect(find.text('YOUR ID'), findsOneWidget);
    });

    testWidgets('connecting to other devices still works', (tester) async {
      final env = await createEnv(tester);
      env.client.setHostServiceConnection(HostServiceConnection.otherSession);
      await pumpApp(tester, const HomePage(), size: const Size(1100, 900));
      await tester.pump();
      await tester.pump();
      expect(find.text('Hosted by the background service'), findsOneWidget);

      await typeId(tester, 'demo');
      await submitField(tester);
      await settle(tester);
      expect(env.client.requests.map((r) => r.peerId), ['demo']);
    });

    testWidgets('reads in Chinese and dark', (tester) async {
      final env = await createEnv(tester);
      await setLanguage(tester, env, LanguageSetting.zh);
      await setDark(tester, env);
      env.client.setHostServiceConnection(HostServiceConnection.otherSession);
      await _pump(tester, size: const Size(380, 1100));
      expect(find.text('由后台服务托管'), findsOneWidget);
      expect(find.textContaining('远程桌面'), findsOneWidget);
      expect(find.text('了解更多'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
