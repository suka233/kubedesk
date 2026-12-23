import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';
import 'package:kubedesk_mobile/features/host/host_end_watcher.dart';

import '../../support/harness.dart';

const _banner = ValueKey('host-end-banner');

/// A client without the host panel capability.
class _NoPanelClient implements KubeDeskClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<MockKubeDeskClient> _pump(
  WidgetTester tester, {
  Size size = kPhone,
  AppSettings settings = const AppSettings(serverAddress: kTestServer),
}) => pumpMobileApp(
  tester,
  const HostEndWatcher(
    child: Scaffold(body: Center(child: Text('home'))),
  ),
  size: size,
  settings: settings,
);

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

const _rejectionBanner = ValueKey('host-rejection-banner');
const _address = '203.0.113.5';

void main() {
  group('why an incoming session ended', () {
    testWidgets(
      'an idle ending stays as a banner naming the controller, and says it was automatic',
      (
        tester,
      ) async {
        final client = await _pump(tester);
        final info = client.simulateHostSession(controllerName: 'Alice Chen');
        await _flush(tester);
        expect(find.byKey(_banner), findsNothing);
        client.simulateHostSessionEnd(info.sessionId, HostSessionEndReason.idleTimeout);
        await _flush(tester);
        expect(find.byKey(_banner), findsOneWidget);
        expect(
          find.text(
            'Alice Chen had no activity for a long time and was disconnected automatically.',
          ),
          findsOneWidget,
        );
        await tester.pump(const Duration(minutes: 5));
        expect(find.byKey(_banner), findsOneWidget);
      },
    );

    testWidgets('with an idle limit the sentence says how long, the stricter limit wins', (
      tester,
    ) async {
      final client = await _pump(tester);
      client.simulateHostSecurity(
        const HostSecuritySettings(idleDisconnectMinutes: 30, serverIdleDisconnectMinutes: 10),
      );
      final info = client.simulateHostSession(controllerName: 'Alice Chen');
      await _flush(tester);
      client.simulateHostSessionEnd(info.sessionId, HostSessionEndReason.idleTimeout);
      await _flush(tester);
      expect(
        find.text('Alice Chen had no activity for 10 minutes and was disconnected automatically.'),
        findsOneWidget,
      );
    });

    testWidgets('a policy ending is not mixed up with the idle one', (tester) async {
      final client = await _pump(tester);
      client.simulateHostSecurity(const HostSecuritySettings(idleDisconnectMinutes: 30));
      final info = client.simulateHostSession(controllerName: 'Alice Chen');
      await _flush(tester);
      client.simulateHostSessionEnd(info.sessionId, HostSessionEndReason.endedByPolicy);
      await _flush(tester);
      expect(find.text('Alice Chen was disconnected by an administrator policy.'), findsOneWidget);
      expect(find.textContaining('no activity'), findsNothing);
    });

    testWidgets('dismissing removes the banner, a newer ending replaces an older one', (
      tester,
    ) async {
      final client = await _pump(tester);
      final first = client.simulateHostSession(controllerName: 'Alice Chen');
      final second = client.simulateHostSession(controllerName: 'Bob Li');
      await _flush(tester);
      client.simulateHostSessionEnd(first.sessionId, HostSessionEndReason.endedByPolicy);
      await _flush(tester);
      client.simulateHostSessionEnd(second.sessionId, HostSessionEndReason.hostShutdown);
      await _flush(tester);
      expect(find.textContaining('Alice Chen'), findsNothing);
      expect(find.text('Bob Li was disconnected because KubeDesk closed.'), findsOneWidget);
      await tester.tap(find.text('Dismiss'));
      await _flush(tester);
      expect(find.byKey(_banner), findsNothing);
    });

    testWidgets('every code has its own sentence, an unknown one a general one', (tester) async {
      final client = await _pump(tester);
      for (final (reason, text) in [
        (
          HostSessionEndReason.protocolError,
          'The connection with Alice Chen ended because of a protocol error.',
        ),
        (
          HostSessionEndReason.authFailed,
          'The connection with Alice Chen ended because authentication failed.',
        ),
        (
          HostSessionEndReason.permissionDenied,
          'The connection with Alice Chen ended because a permission was denied.',
        ),
        (
          HostSessionEndReason.idleTimeout,
          'Alice Chen had no activity for a long time and was disconnected automatically.',
        ),
        (
          HostSessionEndReason.internalError,
          'The connection with Alice Chen ended because of an internal error.',
        ),
        (HostSessionEndReason.hostShutdown, 'Alice Chen was disconnected because KubeDesk closed.'),
        (
          HostSessionEndReason.endedByPolicy,
          'Alice Chen was disconnected by an administrator policy.',
        ),
        (HostSessionEndReason.network, 'The connection to Alice Chen dropped (network problem).'),
        (HostSessionEndReason.unknown, 'The connection with Alice Chen has ended.'),
        // A code a newer core might send, and the diagnostic text older cores sent.
        ('something_new', 'The connection with Alice Chen has ended.'),
        ('Disconnected(timed out)', 'The connection with Alice Chen has ended.'),
      ]) {
        final info = client.simulateHostSession(controllerName: 'Alice Chen');
        await _flush(tester);
        client.simulateHostSessionEnd(info.sessionId, reason);
        await _flush(tester);
        expect(find.text(text), findsOneWidget, reason: reason);
        expect(find.byKey(_banner), findsOneWidget, reason: reason);
      }
    });

    testWidgets('a routine ending (you disconnected, the controller left) is a toast', (
      tester,
    ) async {
      final client = await _pump(tester);
      final info = client.simulateHostSession(controllerName: 'Alice Chen');
      await _flush(tester);
      await client.disconnectHostSession(info.sessionId);
      await _flush(tester);
      expect(find.text('You disconnected Alice Chen.'), findsOneWidget);
      expect(find.byKey(_banner), findsNothing);
      final other = client.simulateHostSession(controllerName: 'Bob Li');
      await _flush(tester);
      client.simulateHostSessionEnd(other.sessionId, HostSessionEndReason.normal);
      // The first toast leaves before the second one comes in.
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Bob Li ended the connection.'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('one controller disconnecting another is told with both names', (tester) async {
      final client = await _pump(tester);
      final info = client.simulateHostSession(controllerName: 'Alice Chen');
      await _flush(tester);
      client.simulateHostSessionEnd(
        info.sessionId,
        HostSessionEndReason.disconnectedByParticipant,
        'Bob Li',
      );
      await _flush(tester);
      expect(find.text('Bob Li disconnected Alice Chen.'), findsOneWidget);
    });

    testWidgets('speaks Chinese and fits a small phone in dark mode', (tester) async {
      final client = await _pump(
        tester,
        size: kSmallPhone,
        settings: const AppSettings(
          serverAddress: kTestServer,
          language: LanguageSetting.zh,
          theme: ThemeSetting.dark,
        ),
      );
      client.simulateHostSecurity(const HostSecuritySettings(idleDisconnectMinutes: 30));
      final info = client.simulateHostSession(
        controllerName: 'A very long controller name that keeps going and going',
      );
      await _flush(tester);
      client.simulateHostSessionEnd(info.sessionId, HostSessionEndReason.idleTimeout);
      await _flush(tester);
      expect(find.textContaining('超过 30 分钟没有操作，已自动断开'), findsOneWidget);
      expect(find.text('关闭提示'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('the mapping of reasons', () {
      expect(hostEndCauseOf(HostSessionEndReason.normal), HostEndCause.controllerLeft);
      expect(hostEndCauseOf(HostSessionEndReason.protocolError), HostEndCause.protocolError);
      expect(hostEndCauseOf(HostSessionEndReason.authFailed), HostEndCause.authFailed);
      expect(hostEndCauseOf(HostSessionEndReason.permissionDenied), HostEndCause.permissionDenied);
      expect(hostEndCauseOf(HostSessionEndReason.idleTimeout), HostEndCause.idle);
      expect(hostEndCauseOf(HostSessionEndReason.internalError), HostEndCause.internalError);
      expect(hostEndCauseOf(HostSessionEndReason.disconnectedByHost), HostEndCause.endedHere);
      expect(
        hostEndCauseOf(HostSessionEndReason.disconnectedByParticipant),
        HostEndCause.participant,
      );
      expect(hostEndCauseOf(HostSessionEndReason.hostShutdown), HostEndCause.hostShutdown);
      expect(hostEndCauseOf(HostSessionEndReason.endedByPolicy), HostEndCause.policy);
      expect(hostEndCauseOf(HostSessionEndReason.network), HostEndCause.network);
      expect(hostEndCauseOf(HostSessionEndReason.unknown), HostEndCause.other);
      expect(hostEndCauseOf('something_new'), HostEndCause.other);
      expect(hostEndCauseOf('Closed(Normal)'), HostEndCause.other);
      expect(hostEndCauseOf(''), HostEndCause.other);
    });
  });

  group('a refused connection is shown to the person holding the phone', () {
    testWidgets('each code has its own sentence, with the address when it is known', (
      tester,
    ) async {
      final client = await _pump(tester);
      expect(find.byKey(_rejectionBanner), findsNothing);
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
        client.simulateHostRejection(code, sourceAddress: _address);
        await _flush(tester);
        expect(find.text(text), findsOneWidget, reason: code);
        // Each one replaces the one before: never more than one banner.
        expect(find.byKey(_rejectionBanner), findsOneWidget, reason: code);
      }
    });

    testWidgets('the address is left out when the host could not tell it', (tester) async {
      final client = await _pump(tester);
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
        client.simulateHostRejection(code);
        await _flush(tester);
        expect(find.text(text), findsOneWidget, reason: code);
      }
    });

    testWidgets('Chinese reads like the example of the allowlist refusal', (tester) async {
      final client = await _pump(
        tester,
        settings: const AppSettings(serverAddress: kTestServer, language: LanguageSetting.zh),
      );
      client.simulateHostRejection(HostRejectionCode.ipNotAllowed, sourceAddress: _address);
      await _flush(tester);
      expect(find.text('来自 $_address 的连接不在 IP 白名单里，已拒绝。'), findsOneWidget);
    });

    testWidgets('it stays until dismissed, and a refusal after dismissing starts a new banner', (
      tester,
    ) async {
      final client = await _pump(tester);
      client.simulateHostRejection(HostRejectionCode.ipNotAllowed, sourceAddress: _address);
      await _flush(tester);
      await tester.pump(const Duration(minutes: 5));
      expect(find.byKey(_rejectionBanner), findsOneWidget);
      await tester.tap(find.text('Dismiss'));
      await _flush(tester);
      expect(find.byKey(_rejectionBanner), findsNothing);

      client.simulateHostRejection(HostRejectionCode.approvalTimeout, sourceAddress: _address);
      await _flush(tester);
      expect(find.textContaining('nobody confirmed it in time'), findsOneWidget);
    });

    testWidgets('an ending takes the banner from a refusal, and a refusal from an ending', (
      tester,
    ) async {
      final client = await _pump(tester);
      final info = client.simulateHostSession(controllerName: 'Alice Chen');
      await _flush(tester);
      client.simulateHostRejection(HostRejectionCode.ipNotAllowed, sourceAddress: _address);
      await _flush(tester);
      expect(find.byKey(_rejectionBanner), findsOneWidget);
      client.simulateHostSessionEnd(info.sessionId, HostSessionEndReason.idleTimeout);
      await _flush(tester);
      expect(find.byKey(_rejectionBanner), findsNothing);
      expect(find.byKey(_banner), findsOneWidget);

      client.simulateHostRejection(HostRejectionCode.authenticationFailed, sourceAddress: _address);
      await _flush(tester);
      expect(find.byKey(_banner), findsNothing);
      expect(find.byKey(_rejectionBanner), findsOneWidget);
      // The next failure starts a count again, not a merge into the banner that left.
      client.simulateHostRejection(HostRejectionCode.authenticationFailed, sourceAddress: _address);
      await _flush(tester);
      expect(find.textContaining('2 connections in a row'), findsOneWidget);
    });

    testWidgets('failed authentications that follow each other count up in one banner', (
      tester,
    ) async {
      final client = await _pump(tester);
      client.simulateHostRejection(
        HostRejectionCode.authenticationFailed,
        sourceAddress: _address,
      );
      await _flush(tester);
      for (var i = 0; i < 4; i++) {
        client.simulateHostRejection(
          HostRejectionCode.authenticationFailed,
          sourceAddress: _address,
        );
        await _flush(tester);
      }
      expect(find.byKey(_rejectionBanner), findsOneWidget);
      expect(
        find.text('5 connections in a row from $_address failed to authenticate and were refused.'),
        findsOneWidget,
      );
      // Different or unknown sources merge without naming one.
      client.simulateHostRejection(
        HostRejectionCode.authenticationFailed,
        sourceAddress: '198.51.100.7',
      );
      await _flush(tester);
      expect(
        find.text('6 connections in a row failed to authenticate and were refused.'),
        findsOneWidget,
      );
    });

    testWidgets('another kind of refusal in between starts over, as does a long pause', (
      tester,
    ) async {
      final client = await _pump(tester);
      final start = DateTime(2026, 11, 18, 9);
      for (final (code, at) in [
        (HostRejectionCode.authenticationFailed, start),
        (HostRejectionCode.authenticationFailed, start.add(const Duration(minutes: 1))),
      ]) {
        client.simulateHostRejection(code, sourceAddress: _address, at: at);
        await _flush(tester);
      }
      expect(find.textContaining('2 connections in a row'), findsOneWidget);

      client.simulateHostRejection(HostRejectionCode.ipNotAllowed, sourceAddress: _address);
      client.simulateHostRejection(
        HostRejectionCode.authenticationFailed,
        sourceAddress: _address,
        at: start.add(const Duration(hours: 1)),
      );
      await _flush(tester);
      expect(find.textContaining('in a row'), findsNothing);
      expect(
        find.text('A connection from $_address was refused: authentication failed.'),
        findsOneWidget,
      );

      client.simulateHostRejection(
        HostRejectionCode.authenticationFailed,
        sourceAddress: _address,
        at: start.add(const Duration(hours: 3)),
      );
      await _flush(tester);
      expect(find.textContaining('in a row'), findsNothing);
    });

    testWidgets('Chinese, dark and a small phone: a long run and a long address do not overflow', (
      tester,
    ) async {
      final client = await _pump(
        tester,
        size: kSmallPhone,
        settings: const AppSettings(
          serverAddress: kTestServer,
          language: LanguageSetting.zh,
          theme: ThemeSetting.dark,
        ),
      );
      for (var i = 0; i < 121; i++) {
        client.simulateHostRejection(
          HostRejectionCode.authenticationFailed,
          sourceAddress: '2001:db8:85a3:8d3:1319:8a2e:370:7348',
        );
      }
      await _flush(tester);
      expect(find.textContaining('已连续 121 次认证失败'), findsOneWidget);
      expect(find.text('关闭提示'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('a client without the host panel is left alone', (tester) async {
    KubeDeskClient.instance = _NoPanelClient();
    await tester.pumpWidget(
      const MaterialApp(
        home: HostEndWatcher(child: Scaffold(body: Text('home'))),
      ),
    );
    expect(find.text('home'), findsOneWidget);
    expect(find.byKey(_banner), findsNothing);
    expect(find.byKey(_rejectionBanner), findsNothing);
  });
}
