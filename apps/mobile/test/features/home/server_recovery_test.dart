import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/home/home_page.dart';
import 'package:kubedesk_mobile/features/session/session_page.dart';
import 'package:kubedesk_mobile/features/settings/settings_page.dart';
import 'package:kubedesk_mobile/shell/routes.dart';

import '../../support/harness.dart';
import '../account/_account_harness.dart';
import '../connect/settle.dart';

const _retryNow = ValueKey('server-retry-now');
const _retry = ValueKey('server-retry');
const _settingsButton = ValueKey('server-settings');
const _spinner = ValueKey('server-reconnecting-spinner');

Future<AccountSpyClient> _pumpHome(
  WidgetTester tester, {
  String? account = MockAccounts.plain,
  Size size = kPhone,
  double textScale = 1,
  LanguageSetting language = LanguageSetting.en,
  ThemeSetting theme = ThemeSetting.light,
  void Function(AccountSpyClient client)? setup,
}) => pumpAccount(
  tester,
  const HomePage(),
  account: account,
  size: size,
  textScale: textScale,
  language: language,
  theme: theme,
  setup: setup,
);

/// The scroll view of the home page, which a pull-to-refresh acts on.
Finder get _homeScroll => find.descendant(
  of: find.byKey(const ValueKey('home-refresh')),
  matching: find.byType(SingleChildScrollView),
);

/// Pulls the home page down far enough to refresh and lets the refresh run.
Future<void> _pullDown(WidgetTester tester, {double distance = 320}) async {
  await tester.fling(_homeScroll, Offset(0, distance), 1000);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

Finder get _refreshSpinner => find.byType(RefreshProgressIndicator);

double _lineHeight(WidgetTester tester) =>
    tester.getSize(find.byKey(const ValueKey('server-status-line'))).height;

void main() {
  group('server status line', () {
    testWidgets('online: just the pill, nothing to press', (tester) async {
      await _pumpHome(tester);
      expect(find.text('Server connected'), findsOneWidget);
      expect(find.byKey(_spinner), findsNothing);
      expect(find.byKey(_retryNow), findsNothing);
      expect(find.byKey(_retry), findsNothing);
      expect(find.byKey(_settingsButton), findsNothing);
    });

    testWidgets('reconnecting: words and a small spinner, no countdown', (tester) async {
      final client = await _pumpHome(tester);
      client.setServerStatus(const ServerStatus.connecting());
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Reconnecting…'), findsOneWidget);
      expect(find.byKey(_spinner), findsOneWidget);
      // An attempt is running right now: nothing to hurry.
      expect(find.byKey(_retryNow), findsNothing);
      expect(find.byKey(_retry), findsNothing);
      // No digits anywhere on the line.
      final line = tester.widget<Text>(find.text('Reconnecting…'));
      expect(line.data, isNot(matches(RegExp(r'\d'))));
      client.simulateServerOffline();
      await tester.pump();
    });

    testWidgets('reconnecting between attempts offers "Retry now", which retries at once', (
      tester,
    ) async {
      final client = await _pumpHome(tester);
      client.simulateServerDisconnect(retryDelay: const Duration(seconds: 30));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Reconnecting…'), findsOneWidget);
      expect(find.byKey(_retryNow), findsOneWidget);
      expect(find.text('Retry now'), findsOneWidget);
      // The countdown is not shown.
      expect(find.textContaining(RegExp(r'\d+\s*s\b')), findsNothing);

      await tester.tap(find.byKey(_retryNow));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(client.reconnectCalls, 1);
      expect(find.text('Server connected'), findsOneWidget);
      expect(find.byKey(_retryNow), findsNothing);
    });

    testWidgets('gave up: says so, with Retry and Server settings, and keeps the reason', (
      tester,
    ) async {
      final client = await _pumpHome(tester);
      client.setServerStatus(
        const ServerStatus.error(KdErrorCode.serverKeyMismatch, 'The key of the server changed'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Can\'t reach the server'), findsOneWidget);
      expect(find.byKey(_retry), findsOneWidget);
      expect(find.byKey(_settingsButton), findsOneWidget);
      // The core's own message stays behind "Show details"; the main text is the explanation.
      expect(find.text('The key of the server changed'), findsNothing);
      expect(find.byKey(const ValueKey('server-error-toggle')), findsOneWidget);
      expect(find.byKey(_retryNow), findsNothing);

      await tester.tap(find.byKey(_retry));
      await tester.pumpAndSettle();
      expect(client.reconnectCalls, 1);
      // The mock goes online again; the line is back to the plain pill.
      expect(find.text('Server connected'), findsOneWidget);
      expect(find.byKey(_retry), findsNothing);
      expect(find.byKey(const ValueKey('server-error-detail')), findsNothing);
    });

    testWidgets('Server settings stays beside Retry and opens the settings', (tester) async {
      final client = await _pumpHome(tester);
      client.setServerStatus(const ServerStatus.error(KdErrorCode.network, 'down'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_settingsButton));
      await settle(tester);
      expect(find.byType(SettingsPage), findsOneWidget);
    });

    testWidgets('not connected and no server: only Server settings, no Retry', (tester) async {
      final client = await _pumpHome(tester);
      client.simulateServerOffline();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('Not connected'), findsOneWidget);
      expect(find.byKey(_settingsButton), findsOneWidget);
      expect(find.byKey(_retry), findsNothing);
      expect(find.byKey(_retryNow), findsNothing);
    });

    testWidgets('the line keeps its height in all three states (Chinese)', (tester) async {
      final client = await _pumpHome(tester, language: LanguageSetting.zh);
      final online = _lineHeight(tester);
      client.simulateServerDisconnect(retryDelay: const Duration(seconds: 30));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('正在重新连接…'), findsOneWidget);
      expect(find.text('立即重试'), findsOneWidget);
      final reconnecting = _lineHeight(tester);
      client.setServerStatus(const ServerStatus.error(KdErrorCode.network, ''));
      await tester.pumpAndSettle();
      expect(find.text('连不上服务器'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.text('服务器设置'), findsOneWidget);
      final failed = _lineHeight(tester);
      expect(reconnecting, failed);
      expect(failed, online);
    });

    for (final (name, language, theme, size, scale) in [
      (
        'English, light, 320 wide, large text',
        LanguageSetting.en,
        ThemeSetting.light,
        kSmallPhone,
        1.3,
      ),
      ('Chinese, dark, landscape', LanguageSetting.zh, ThemeSetting.dark, kPhoneLandscape, 1.0),
    ]) {
      testWidgets('$name: no overflow in any state', (tester) async {
        final client = await _pumpHome(
          tester,
          language: language,
          theme: theme,
          size: size,
          textScale: scale,
        );
        client.simulateServerDisconnect(retryDelay: const Duration(seconds: 30));
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);
        client.setServerStatus(const ServerStatus.error(KdErrorCode.network, 'down'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        client.setServerStatus(const ServerStatus.online('desk-1'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('pull to refresh on the home page', () {
    testWidgets('reconnects the server, then reads My devices again, then lets go', (tester) async {
      final client = await _pumpHome(tester);
      final before = client.deviceRequests;
      client.mockAccountDevices = [
        ...client.mockAccountDevices,
        const AccountDevice(id: 'new-pc', name: 'New PC', platform: 'windows', online: true),
      ];
      await _pullDown(tester);
      await tester.pumpAndSettle();
      expect(client.reconnectCalls, 1);
      expect(client.deviceRequests, before + 1);
      expect(find.byKey(const ValueKey('device-new-pc')), findsOneWidget);
      expect(_refreshSpinner, findsNothing);
    });

    testWidgets('a page that fits on the screen can be pulled down too', (tester) async {
      final client = await _pumpHome(tester, size: const Size(390, 3000));
      // Everything is on the screen: there is nothing to scroll to.
      final position = tester
          .state<ScrollableState>(
            find.descendant(of: _homeScroll, matching: find.byType(Scrollable)).first,
          )
          .position;
      expect(position.maxScrollExtent, 0);
      // A quarter of the screen's height is what it takes.
      await _pullDown(tester, distance: 1000);
      await tester.pumpAndSettle();
      expect(client.reconnectCalls, 1);
    });

    testWidgets('the spinner goes when the lists fail to load, and the old list stays', (
      tester,
    ) async {
      final client = await _pumpHome(tester);
      client.failNext('devices', const KdError(KdErrorCode.network));
      await _pullDown(tester);
      await tester.pumpAndSettle();
      expect(_refreshSpinner, findsNothing);
      expect(find.byKey(const ValueKey('device-office-pc')), findsOneWidget);
      expect(find.text('Can\'t reach the server. Showing the last list.'), findsOneWidget);
    });

    testWidgets('the spinner never turns for ever when a list does not answer', (tester) async {
      final client = await _pumpHome(tester);
      client.deviceGate = Completer<void>();
      await _pullDown(tester);
      expect(_refreshSpinner, findsOneWidget);
      await tester.pump(const Duration(seconds: 13));
      await tester.pump(const Duration(seconds: 1));
      expect(_refreshSpinner, findsNothing);
      client.deviceGate!.complete();
      await tester.pumpAndSettle();
    });

    testWidgets('My devices shows no progress of its own while the pull runs', (tester) async {
      final client = await _pumpHome(tester);
      client.deviceGate = Completer<void>();
      await _pullDown(tester);
      expect(find.byKey(const ValueKey('my-devices-refresh')), findsOneWidget);
      client.deviceGate!.complete();
      await tester.pumpAndSettle();
    });
  });

  group('refreshing by itself', () {
    testWidgets('the server coming back reads My devices again without a word', (tester) async {
      final client = await _pumpHome(tester);
      final before = client.deviceRequests;
      client.simulateServerDisconnect(retryDelay: const Duration(seconds: 2));
      await tester.pump(const Duration(milliseconds: 100));
      expect(client.deviceRequests, before);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.text('Server connected'), findsOneWidget);
      expect(client.deviceRequests, before + 1);
      // The recovery is not announced: the pill is all there is.
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('a server that stays down reads nothing', (tester) async {
      final client = await _pumpHome(tester);
      final before = client.deviceRequests;
      client.setServerStatus(const ServerStatus.error(KdErrorCode.network, 'down'));
      await tester.pumpAndSettle();
      client.setServerStatus(const ServerStatus.connecting());
      await tester.pump(const Duration(milliseconds: 100));
      expect(client.deviceRequests, before);
      client.simulateServerOffline();
      await tester.pump();
    });

    testWidgets('coming back to the foreground reconnects once and reads My devices again', (
      tester,
    ) async {
      final client = await _pumpHome(tester);
      final before = client.deviceRequests;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      // Going away does nothing.
      expect(client.reconnectCalls, 0);
      expect(client.deviceRequests, before);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(client.reconnectCalls, 1);
      expect(client.deviceRequests, before + 1);
      // Quiet: no progress in the header and no message.
      expect(find.byKey(const ValueKey('my-devices-refresh')), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('coming back to a session has its connections checked as well', (tester) async {
      final client = await _pumpHome(tester);
      final session = MockRemoteSession(
        options: const MockOptions.test(platform: DevicePlatform.android),
        sessionId: 's1',
        peerId: 'office-pc',
        peerName: 'Office PC',
      );
      unawaited(AppRoutes.openSession(tester.element(find.byType(HomePage)), session));
      await settle(tester);
      expect(find.byType(SessionPage), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
      expect(client.reconnectCalls, 1);
    });

    testWidgets('signed out, coming back still reconnects and asks for no list', (tester) async {
      final client = await _pumpHome(tester, account: null);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(client.reconnectCalls, 1);
      expect(client.deviceRequests, 0);
    });
  });

  group('settings', () {
    Future<AccountSpyClient> pumpSettings(WidgetTester tester) => pumpAccount(
      tester,
      const SettingsPage(),
      account: MockAccounts.plain,
    );

    testWidgets('a server that cannot be reached offers "Reconnect"', (tester) async {
      final client = await pumpSettings(tester);
      expect(find.byKey(const ValueKey('settings-server-reconnect')), findsNothing);
      client.setServerStatus(const ServerStatus.error(KdErrorCode.network, 'down'));
      await tester.pumpAndSettle();
      expect(find.text('Reconnect'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('settings-server-reconnect')));
      await tester.pumpAndSettle();
      expect(client.reconnectCalls, 1);
      expect(find.byKey(const ValueKey('settings-server-reconnect')), findsNothing);
    });

    testWidgets('while waiting between attempts it is offered; during an attempt it is not', (
      tester,
    ) async {
      final client = await pumpSettings(tester);
      client.setServerStatus(const ServerStatus.connecting());
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(const ValueKey('settings-server-reconnect')), findsNothing);
      client.simulateServerDisconnect(retryDelay: const Duration(seconds: 30));
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(const ValueKey('settings-server-reconnect')), findsOneWidget);
      client.simulateServerOffline();
      await tester.pump();
      expect(find.byKey(const ValueKey('settings-server-reconnect')), findsOneWidget);
    });
  });
}
