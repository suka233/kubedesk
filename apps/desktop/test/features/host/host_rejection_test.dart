import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/host/host_banner.dart';
import 'package:kubedesk_desktop/features/host/host_coordinator.dart';
import 'package:kubedesk_desktop/features/host/host_rejection_bar.dart';
import 'package:kubedesk_desktop/features/host/host_rejection_notices.dart';

import '../home/_harness.dart' show TestEnv, createEnv, pumpApp, setDark, setLanguage;

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

const _bar = ValueKey('host-rejection-bar');
const _address = '203.0.113.5';

/// A client without the host panel capability.
class _NoPanelClient implements KubeDeskClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<TestEnv> _pump(WidgetTester tester, {Size size = const Size(900, 200)}) async {
  final env = await createEnv(tester);
  final coordinator = HostCoordinator(
    client: env.client,
    workspace: env.workspace,
    sessionPanel: false,
  )..start();
  addTearDown(coordinator.dispose);
  await pumpApp(tester, const HostBanner(), size: size);
  return env;
}

void main() {
  group('a refused connection is shown to the person at this computer', () {
    testWidgets('each code has its own sentence, with the address when it is known', (
      tester,
    ) async {
      final env = await _pump(tester);
      expect(find.byKey(_bar), findsNothing);
      for (final (code, text) in [
        (
          HostRejectionCode.ipNotAllowed,
          'A connection from $_address was refused: it is not on the IP allowlist.',
        ),
        (
          HostRejectionCode.connectionLimit,
          'A connection from $_address was refused: too many connections are already open.',
        ),
        (
          HostRejectionCode.permissionDenied,
          'A connection request from $_address was refused: it was declined or does not fit the policy of this device.',
        ),
        (
          HostRejectionCode.approvalTimeout,
          'A connection request from $_address was refused: nobody confirmed it in time.',
        ),
        (
          HostRejectionCode.authenticationFailed,
          'A connection from $_address was refused: authentication failed.',
        ),
        ('something_new', 'A connection from $_address was refused.'),
      ]) {
        env.client.simulateHostRejection(code, sourceAddress: _address);
        await _flush(tester);
        expect(find.text(text), findsOneWidget, reason: code);
        expect(find.byKey(_bar), findsOneWidget);
      }
    });

    testWidgets('the address is left out when the host could not tell it', (tester) async {
      final env = await _pump(tester);
      for (final (code, text) in [
        (
          HostRejectionCode.ipNotAllowed,
          'A connection was refused: it is not on the IP allowlist.',
        ),
        (
          HostRejectionCode.connectionLimit,
          'A connection was refused: too many connections are already open.',
        ),
        (
          HostRejectionCode.permissionDenied,
          'A connection request was refused: it was declined or does not fit the policy of this device.',
        ),
        (
          HostRejectionCode.approvalTimeout,
          'A connection request was refused: nobody confirmed it in time.',
        ),
        (
          HostRejectionCode.authenticationFailed,
          'A connection was refused: authentication failed.',
        ),
        ('something_new', 'A connection was refused.'),
      ]) {
        env.client.simulateHostRejection(code);
        await _flush(tester);
        expect(find.text(text), findsOneWidget, reason: code);
      }
      // A blank address counts as none.
      env.client.simulateHostRejection(HostRejectionCode.ipNotAllowed, sourceAddress: '  ');
      await _flush(tester);
      expect(find.text('A connection was refused: it is not on the IP allowlist.'), findsOneWidget);
    });

    testWidgets('Chinese reads like the example of the allowlist refusal', (tester) async {
      final env = await _pump(tester);
      await setLanguage(tester, env, LanguageSetting.zh);
      env.client.simulateHostRejection(HostRejectionCode.ipNotAllowed, sourceAddress: _address);
      await _flush(tester);
      expect(find.text('来自 $_address 的连接不在 IP 白名单里，已拒绝。'), findsOneWidget);
      env.client.simulateHostRejection(HostRejectionCode.ipNotAllowed);
      await _flush(tester);
      expect(find.text('有连接不在 IP 白名单里，已拒绝。'), findsOneWidget);
    });

    testWidgets('a notice stays until dismissed, and another refusal replaces it', (tester) async {
      final env = await _pump(tester);
      env.client.simulateHostRejection(HostRejectionCode.ipNotAllowed, sourceAddress: _address);
      await _flush(tester);
      await tester.pump(const Duration(minutes: 5));
      expect(find.textContaining('not on the IP allowlist'), findsOneWidget);

      env.client.simulateHostRejection(HostRejectionCode.approvalTimeout, sourceAddress: _address);
      await _flush(tester);
      expect(find.textContaining('not on the IP allowlist'), findsNothing);
      expect(find.textContaining('nobody confirmed it in time'), findsOneWidget);

      await tester.tap(find.byTooltip('Dismiss'));
      await _flush(tester);
      expect(find.byKey(_bar), findsNothing);
    });
  });

  group('failed authentications that follow each other are one notice', () {
    testWidgets('a run from one address counts up in place', (tester) async {
      final env = await _pump(tester);
      env.client.simulateHostRejection(
        HostRejectionCode.authenticationFailed,
        sourceAddress: _address,
      );
      await _flush(tester);
      expect(
        find.text('A connection from $_address was refused: authentication failed.'),
        findsOneWidget,
      );

      for (var i = 0; i < 4; i++) {
        env.client.simulateHostRejection(
          HostRejectionCode.authenticationFailed,
          sourceAddress: _address,
        );
        await _flush(tester);
      }
      expect(find.byKey(_bar), findsOneWidget);
      expect(
        find.text(
          '5 connections in a row from $_address failed to authenticate and were refused.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('different or unknown sources merge without naming one', (tester) async {
      final env = await _pump(tester);
      env.client.simulateHostRejection(
        HostRejectionCode.authenticationFailed,
        sourceAddress: _address,
      );
      env.client.simulateHostRejection(
        HostRejectionCode.authenticationFailed,
        sourceAddress: '198.51.100.7',
      );
      env.client.simulateHostRejection(HostRejectionCode.authenticationFailed);
      await _flush(tester);
      expect(find.byKey(_bar), findsOneWidget);
      expect(
        find.text('3 connections in a row failed to authenticate and were refused.'),
        findsOneWidget,
      );
    });

    testWidgets('Chinese says how many times', (tester) async {
      final env = await _pump(tester);
      await setLanguage(tester, env, LanguageSetting.zh);
      for (var i = 0; i < 3; i++) {
        env.client.simulateHostRejection(
          HostRejectionCode.authenticationFailed,
          sourceAddress: _address,
        );
      }
      await _flush(tester);
      expect(find.text('来自 $_address 的连接已连续 3 次认证失败，均已拒绝。'), findsOneWidget);
    });

    testWidgets('another kind of refusal in between starts over', (tester) async {
      final env = await _pump(tester);
      for (final code in [
        HostRejectionCode.authenticationFailed,
        HostRejectionCode.authenticationFailed,
        HostRejectionCode.ipNotAllowed,
        HostRejectionCode.authenticationFailed,
      ]) {
        env.client.simulateHostRejection(code, sourceAddress: _address);
        await _flush(tester);
      }
      expect(
        find.text('A connection from $_address was refused: authentication failed.'),
        findsOneWidget,
      );
      expect(find.textContaining('in a row'), findsNothing);
    });

    testWidgets('a long pause starts a new count, and a dismissed notice starts over', (
      tester,
    ) async {
      final env = await _pump(tester);
      final start = DateTime(2026, 11, 18, 9);
      env.client.simulateHostRejection(
        HostRejectionCode.authenticationFailed,
        sourceAddress: _address,
        at: start,
      );
      env.client.simulateHostRejection(
        HostRejectionCode.authenticationFailed,
        sourceAddress: _address,
        at: start.add(const Duration(minutes: 2)),
      );
      await _flush(tester);
      expect(find.textContaining('2 connections in a row'), findsOneWidget);

      env.client.simulateHostRejection(
        HostRejectionCode.authenticationFailed,
        sourceAddress: _address,
        at: start.add(const Duration(minutes: 2) + HostRejectionNotices.mergeWindow * 2),
      );
      await _flush(tester);
      expect(find.textContaining('in a row'), findsNothing);
      expect(find.textContaining('authentication failed'), findsOneWidget);

      env.client.simulateHostRejection(
        HostRejectionCode.authenticationFailed,
        sourceAddress: _address,
        at: start.add(const Duration(minutes: 3) + HostRejectionNotices.mergeWindow * 2),
      );
      await _flush(tester);
      expect(find.textContaining('2 connections in a row'), findsOneWidget);
      await tester.tap(find.byTooltip('Dismiss'));
      await _flush(tester);
      env.client.simulateHostRejection(
        HostRejectionCode.authenticationFailed,
        sourceAddress: _address,
        at: start.add(const Duration(minutes: 4) + HostRejectionNotices.mergeWindow * 2),
      );
      await _flush(tester);
      expect(find.textContaining('in a row'), findsNothing);
    });
  });

  group('looks', () {
    testWidgets('Chinese and dark in a narrow window with a long run does not overflow', (
      tester,
    ) async {
      final env = await _pump(tester, size: const Size(420, 200));
      await setLanguage(tester, env, LanguageSetting.zh);
      await setDark(tester, env);
      env.client.simulateHostRejection(
        HostRejectionCode.authenticationFailed,
        sourceAddress: '2001:db8:85a3:8d3:1319:8a2e:370:7348',
      );
      for (var i = 0; i < 120; i++) {
        env.client.simulateHostRejection(
          HostRejectionCode.authenticationFailed,
          sourceAddress: '2001:db8:85a3:8d3:1319:8a2e:370:7348',
        );
      }
      await _flush(tester);
      expect(find.textContaining('已连续 121 次认证失败'), findsOneWidget);
      expect(find.byTooltip('关闭提示'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a client without the host panel shows nothing', (tester) async {
      KubeDeskClient.instance = _NoPanelClient();
      await pumpApp(tester, const HostRejectionBar(), size: const Size(600, 100));
      expect(find.byKey(_bar), findsNothing);
      expect(tester.getSize(find.byType(HostRejectionBar)).height, 0);
    });
  });
}
