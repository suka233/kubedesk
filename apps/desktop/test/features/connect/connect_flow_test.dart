import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/connect/connect_cards.dart';
import 'package:kubedesk_desktop/features/connect/connect_dialogs.dart';
import 'package:kubedesk_desktop/features/connect/connect_errors.dart';
import 'package:kubedesk_desktop/features/connect/connect_flow.dart';
import 'package:kubedesk_desktop/features/connect/connection_tab.dart';
import 'package:kubedesk_desktop/features/home/home_navigation.dart';
import 'package:kubedesk_desktop/features/home/home_page.dart';
import 'package:kubedesk_desktop/features/settings/settings_page.dart';
import 'package:kubedesk_desktop/l10n/l10n.dart';

import '../home/_harness.dart';

/// Expected texts per error code, in English and Chinese.
class _Case {
  const _Case(this.code, this.enTitle, this.zhTitle, {this.retry = true});

  final String code;
  final String enTitle;
  final String zhTitle;
  final bool retry;
}

const _cases = [
  _Case(KdErrorCode.offline, 'Device is offline', '对方设备不在线'),
  _Case(KdErrorCode.notFound, 'Device not found', '找不到该设备', retry: false),
  _Case(KdErrorCode.rejected, 'Connection declined', '对方拒绝了连接'),
  _Case(KdErrorCode.pendingApproval, 'This device is not approved yet', '这台设备还没被管理员批准'),
  _Case(KdErrorCode.timeout, 'No answer', '对方没有响应'),
  _Case(
    KdErrorCode.serverKeyMismatch,
    'Server identity does not match',
    '服务器身份与已信任的不一致',
    retry: false,
  ),
  _Case(KdErrorCode.rateLimited, 'Too many attempts', '尝试次数过多'),
  _Case(KdErrorCode.blocked, 'Disabled by the server', '已被服务器停用', retry: false),
  _Case(KdErrorCode.network, 'Network problem', '网络出现问题'),
  _Case(KdErrorCode.serverUnavailable, "Can't reach the server", '连不上服务器'),
  _Case(KdErrorCode.linuxWaylandSignIn, 'The sign-in screen can’t be controlled', '无法远控对方的登录界面'),
  _Case(KdErrorCode.linuxTextConsole, 'The computer is at a text console', '对方停在文本控制台'),
  _Case(KdErrorCode.linuxNoGraphicalSession, 'There is no desktop to control', '对方没有可用的桌面'),
  _Case(KdErrorCode.linuxDesktopHelperPending, 'The desktop is getting ready', '对方桌面正在准备'),
  _Case(
    KdErrorCode.linuxDesktopConfirmationUnavailable,
    'No one can confirm this connection',
    '没有人能确认这次连接',
  ),
  _Case('weird_code', 'Could not connect', '无法连接'),
];

Future<void> _startFlow(WidgetTester tester, String peer, {ConnectRequest? request}) async {
  final ctx = tester.element(find.byType(HomePage));
  unawaited(ConnectFlow.run(ctx, request ?? ConnectRequest(peerId: peer)));
  await settle(tester);
}

void main() {
  group('describeConnectError', () {
    for (final locale in const ['en', 'zh']) {
      test('every error code has a title, an explanation and a next step ($locale)', () {
        final l = lookupAppLocalizations(Locale(locale));
        final titles = <String>{};
        // The server being unreachable has its own text, though the shared list of codes
        // with dedicated texts does not name it.
        final codes = [
          ...KdErrorCode.all,
          KdErrorCode.pendingApproval,
          KdErrorCode.serverUnavailable,
          KdErrorCode.blocked,
          KdErrorCode.linuxWaylandSignIn,
          KdErrorCode.linuxTextConsole,
          KdErrorCode.linuxNoGraphicalSession,
          KdErrorCode.linuxDesktopHelperPending,
          KdErrorCode.linuxDesktopConfirmationUnavailable,
          'something_else',
        ];
        for (final code in codes) {
          final info = describeConnectError(l, KdError(code), peerId: 'office-pc');
          expect(info.title, isNotEmpty, reason: code);
          expect(info.body, isNotEmpty, reason: code);
          expect(info.hint, isNotEmpty, reason: code);
          expect(info.code, code);
          titles.add(info.title);
        }
        // wrong_password and its retry title are the only shared description.
        expect(titles.length, codes.length);
      });
    }

    test('a device waiting for approval is not shown as a declined request', () {
      final en = lookupAppLocalizations(const Locale('en'));
      final zh = lookupAppLocalizations(const Locale('zh'));
      const error = KdError(KdErrorCode.pendingApproval);
      final declined = describeConnectError(en, const KdError(KdErrorCode.rejected), peerId: 'x');

      final info = describeConnectError(en, error, peerId: 'office-pc');
      expect(info.title, 'This device is not approved yet');
      expect(info.title, isNot(declined.title));
      expect(info.body, contains('approval'));
      expect(info.hint, contains('approve it in the admin console'));
      expect(info.retryable, isTrue);
      expect(info.tone.name, 'warning');

      final cn = describeConnectError(zh, error, peerId: 'office-pc');
      expect(cn.title, '这台设备还没被管理员批准');
      expect(cn.body, '服务器开启了设备审批，这台设备批准前不能被连接。');
      expect(cn.hint, '请管理员在管理端批准它，或把设备注册方式改为开放。');
      expect(cn.title, isNot(contains('拒绝')));
      expect(cn.body, isNot(contains('拒绝')));
    });

    test('the identity warnings are danger, the peer ID is part of the explanation', () {
      final l = lookupAppLocalizations(const Locale('en'));
      final key = describeConnectError(
        l,
        const KdError(KdErrorCode.peerKeyChanged),
        peerId: 'office-pc',
      );
      expect(key.tone.name, 'danger');
      expect(key.body, contains('office-pc'));
      expect(key.retryable, isFalse);
      final server = describeConnectError(
        l,
        const KdError(KdErrorCode.serverKeyMismatch),
        peerId: 'x',
      );
      expect(server.tone.name, 'danger');
    });

    test('a first password prompt differs from a wrong password', () {
      final l = lookupAppLocalizations(const Locale('en'));
      const e = KdError(KdErrorCode.wrongPassword);
      expect(describeConnectError(l, e, peerId: 'a').title, 'Password required');
      expect(
        describeConnectError(l, e, peerId: 'a', passwordSupplied: true).title,
        'Wrong password',
      );
    });
  });

  group('connection failure cards', () {
    for (final c in _cases) {
      for (final zh in [false, true]) {
        testWidgets('${c.code} in ${zh ? 'Chinese' : 'English'}', (tester) async {
          final env = await createEnv(tester);
          if (zh) await setLanguage(tester, env, LanguageSetting.zh);
          await pumpApp(tester, const HomePage());
          env.client.failNextConnect(KdError(c.code, 'test'));
          await _startFlow(tester, 'office-pc');

          expect(find.text(zh ? c.zhTitle : c.enTitle), findsOneWidget);
          final l = lookupAppLocalizations(Locale(zh ? 'zh' : 'en'));
          final info = describeConnectError(l, KdError(c.code), peerId: 'office-pc');
          expect(find.text(info.body), findsOneWidget);
          expect(find.text(info.hint), findsOneWidget);
          expect(find.text(l.connectTabCloseTab), findsOneWidget);
          expect(find.text(l.actionRetry), c.retry ? findsOneWidget : findsNothing);
          expect(
            find.text(l.connectOpenServerSettings),
            c.code == KdErrorCode.serverKeyMismatch ? findsOneWidget : findsNothing,
          );
          expect(env.workspace.mainWindow.tabs, hasLength(2));
          expect(env.workspace.mainWindow.activeTab!.connection, isNotNull);

          await tester.tap(find.text(l.connectTabCloseTab));
          await settle(tester);
          expect(find.byType(ConnectErrorCard), findsNothing);
          expect(env.workspace.mainWindow.tabs, hasLength(1));
          expect(ConnectFlow.running.value, isFalse);
        });
      }
    }

    testWidgets('Retry runs the same request again and connects', (tester) async {
      final env = await createEnv(tester);
      await pumpApp(tester, const HomePage());
      env.client.failNextConnect(const KdError(KdErrorCode.network));
      await _startFlow(tester, 'demo');
      expect(find.text('Network problem'), findsOneWidget);
      final tab = env.workspace.mainWindow.activeTab;

      await tester.tap(find.text('Retry'));
      await settle(tester);
      expect(env.client.requests, hasLength(2));
      expect(env.client.requests.last.peerId, 'demo');
      expect(env.workspace.mainWindow.tabs, hasLength(2));
      expect(env.workspace.mainWindow.activeTab, same(tab));
    });

    testWidgets('an unreachable server is not blamed on the other device', (tester) async {
      await createEnv(tester);
      await pumpApp(tester, const HomePage());
      await _startFlow(tester, 'server-unavailable');
      // The sentence of the loading screen is still folding away.
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text("Can't reach the server"), findsOneWidget);
      expect(find.text('Device is offline'), findsNothing);
      expect(find.textContaining('server-unavailable'), findsOneWidget);
      // Retry, the server settings and Close are offered.
      expect(find.widgetWithText(FilledButton, 'Retry'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Server settings'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'Close tab'), findsOneWidget);
    });

    testWidgets('Server settings opens the settings and ends the attempt', (tester) async {
      final env = await createEnv(tester);
      await pumpApp(tester, const HomePage());
      await _startFlow(tester, 'server-unavailable');

      await tester.tap(find.widgetWithText(TextButton, 'Server settings'));
      await tester.pumpAndSettle();
      expect(HomeNavigation.route.value, HomeRoute.settings);
      expect(env.client.requests, hasLength(1));
      expect(ConnectFlow.running.value, isFalse);
    });

    testWidgets('Retry asks the app to reconnect first and then tries again', (tester) async {
      final env = await createEnv(tester);
      final client = env.client;
      await pumpApp(tester, const HomePage());
      client.simulateServerOffline();
      client.failNextConnect(const KdError(KdErrorCode.serverUnavailable));
      await _startFlow(tester, 'demo');
      expect(client.reconnects, 0);

      await tester.tap(find.widgetWithText(FilledButton, 'Retry'));
      await settle(tester);
      expect(client.reconnects, 1);
      expect(client.requests, hasLength(2));
      expect(client.requests.last.peerId, 'demo');
    });

    testWidgets('a server key mismatch leads to the server settings', (tester) async {
      await createEnv(tester);
      await pumpApp(tester, const HomePage());
      await _startFlow(tester, 'srvkey');
      expect(find.text('Server identity does not match'), findsOneWidget);

      await tester.tap(find.text('Open server settings'));
      await tester.pumpAndSettle();
      expect(HomeNavigation.route.value, HomeRoute.settings);
      expect(find.byType(SettingsPage), findsOneWidget);
    });

    testWidgets('the mock scripts map to the right dialogs', (tester) async {
      final env = await createEnv(tester);
      await pumpApp(tester, const HomePage());
      for (final (peer, title) in const [
        ('offline', 'Device is offline'),
        ('notfound', 'Device not found'),
        ('reject', 'Connection declined'),
        ('timeout', 'No answer'),
        ('ratelimit', 'Too many attempts'),
        ('network', 'Network problem'),
      ]) {
        await _startFlow(tester, peer);
        expect(find.text(title), findsOneWidget, reason: peer);
        await tester.tap(find.text('Close tab'));
        await settle(tester);
      }
      expect(env.workspace.mainWindow.tabs, hasLength(1));
    });
  });

  group('password', () {
    testWidgets('asks first, then reports a wrong password, then connects', (tester) async {
      final env = await createEnv(tester);
      await pumpApp(tester, const HomePage());
      await _startFlow(tester, 'pw-office');

      expect(find.text('Password required'), findsOneWidget);
      expect(find.text('That password was not accepted. Check it and try again.'), findsNothing);
      // Connect stays disabled until something is typed.
      expect(
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Connect').last).onPressed,
        isNull,
      );

      await tester.enterText(find.byType(TextField).last, 'nope');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Connect').last);
      await settle(tester);

      expect(env.client.requests.last.password, 'nope');
      expect(find.text('Wrong password'), findsOneWidget);
      expect(
        find.text('That password was not accepted. Check it and try again.'),
        findsOneWidget,
      );

      await tester.enterText(find.byType(TextField).last, 'demo123');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);

      expect(env.client.requests.last.password, 'demo123');
      expect(env.workspace.mainWindow.tabs, hasLength(2));
      expect(env.workspace.mainWindow.activeTab!.session!.peerId, 'pw-office');
    });

    testWidgets('the password can be shown and the dialog cancelled', (tester) async {
      final env = await createEnv(tester);
      await pumpApp(tester, const HomePage());
      await _startFlow(tester, 'pw-office');

      expect(tester.widget<TextField>(find.byType(TextField).last).obscureText, isTrue);
      await tester.tap(find.byTooltip('Show password').last);
      await tester.pump();
      expect(tester.widget<TextField>(find.byType(TextField).last).obscureText, isFalse);

      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(env.workspace.mainWindow.tabs, hasLength(1));
      expect(ConnectFlow.running.value, isFalse);
    });
  });

  group('changed device identity', () {
    testWidgets('needs a second confirmation, then retries accepting the new key', (
      tester,
    ) async {
      final env = await createEnv(tester);
      await pumpApp(tester, const HomePage());
      await _startFlow(tester, 'keychanged');

      expect(find.text('Device identity changed'), findsOneWidget);
      // The risky way on is the quiet button, and it waits for the tick.
      final anyway = find.widgetWithText(OutlinedButton, 'Connect anyway');
      expect(tester.widget<OutlinedButton>(anyway).onPressed, isNull);
      // Cancel is the default action.
      expect(
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Cancel')).autofocus,
        isTrue,
      );

      await tester.tap(find.text('I verified the new identity through a trusted channel'));
      await tester.pump();
      expect(tester.widget<OutlinedButton>(anyway).onPressed, isNotNull);

      await tester.tap(anyway);
      await settle(tester);
      expect(env.client.requests.first.acceptNewPeerKey, isFalse);
      expect(env.client.requests.last.acceptNewPeerKey, isTrue);
      expect(env.workspace.mainWindow.tabs, hasLength(2));
    });

    testWidgets('cancelling connects nothing', (tester) async {
      final env = await createEnv(tester);
      await pumpApp(tester, const HomePage());
      await _startFlow(tester, 'keychanged');
      await tester.tap(find.widgetWithText(FilledButton, 'Cancel'));
      await settle(tester);
      expect(env.client.requests, hasLength(1));
      expect(env.workspace.mainWindow.tabs, hasLength(1));
      expect(ConnectFlow.running.value, isFalse);
    });

    testWidgets('the warning reads in Chinese too', (tester) async {
      final env = await createEnv(tester);
      await setLanguage(tester, env, LanguageSetting.zh);
      await pumpApp(tester, const HomePage());
      await _startFlow(tester, 'keychanged');
      expect(find.text('设备身份发生了变化'), findsOneWidget);
      expect(find.text('我已通过可信渠道核实了新的设备身份'), findsOneWidget);
      expect(find.text('仍然连接'), findsOneWidget);
    });
  });

  group('connection tab', () {
    testWidgets('shows the handshake stage and the hint while waiting', (tester) async {
      final env = await createEnv(tester);
      env.client.gate = Completer<void>();
      await pumpApp(tester, const HomePage());
      await _startFlow(tester, 'demo');

      expect(find.text('Connecting to demo'), findsOneWidget);
      expect(find.text('Waiting for demo to accept. Ask them to click Allow.'), findsOneWidget);
      expect(find.byType(ConnectingDialog), findsNothing);
      env.client.gate!.complete();
      await settle(tester);
      expect(find.byType(ConnectionTabPage), findsNothing);
    });

    test('stage texts and step indexes', () {
      final l = lookupAppLocalizations(const Locale('en'));
      expect(ConnectingDialog.stageText(l, SessionStateKind.connecting), contains('Contacting'));
      expect(ConnectingDialog.stageText(l, SessionStateKind.authenticating), 'Verifying identity…');
      expect(ConnectingDialog.stageIndex(SessionStateKind.connecting), 0);
      expect(ConnectingDialog.stageIndex(SessionStateKind.authenticating), 1);
      expect(ConnectingDialog.stageIndex(SessionStateKind.waitingApproval), 2);
    });

    testWidgets('Cancel detaches and closes a session that arrives late', (tester) async {
      final env = await createEnv(tester);
      env.client.gate = Completer<void>();
      await pumpApp(tester, const HomePage());
      await _startFlow(tester, 'demo');
      expect(find.byType(ConnectionTabPage), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await settle(tester);
      expect(find.byType(ConnectionTabPage), findsNothing);
      expect(ConnectFlow.running.value, isFalse);
      expect(env.workspace.mainWindow.tabs, hasLength(1));

      // The core finishes after all: nobody wants that session.
      env.client.gate!.complete();
      await settle(tester);
      expect(env.workspace.mainWindow.tabs, hasLength(1));
      expect(env.client.mockSessions, isEmpty);
    });

    testWidgets('Escape cancels as well', (tester) async {
      final env = await createEnv(tester);
      env.client.gate = Completer<void>();
      await pumpApp(tester, const HomePage());
      await _startFlow(tester, 'demo');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(find.byType(ConnectionTabPage), findsNothing);
      env.client.gate!.complete();
      await settle(tester);
      expect(env.client.mockSessions, isEmpty);
    });
  });
}
