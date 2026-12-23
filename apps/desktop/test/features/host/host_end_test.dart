import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kubedesk_desktop/features/host/host_banner.dart';
import 'package:kubedesk_desktop/features/host/host_coordinator.dart';
import 'package:kubedesk_desktop/features/host/host_end_bar.dart';
import 'package:kubedesk_desktop/features/host/host_end_notices.dart';

import '../home/_harness.dart' show TestEnv, createEnv, pumpApp, setDark, setLanguage;
import '_host_harness.dart' show ManualClock;

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

const _bar = ValueKey('host-end-bar');

/// A client without the host panel capability.
class _NoPanelClient implements KubeDeskClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<TestEnv> _pump(WidgetTester tester, {Size size = const Size(900, 200)}) async {
  final env = await createEnv(tester);
  // The coordinator creates the notice tracker before any session starts.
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
  group('why an incoming session ended', () {
    testWidgets('an idle ending names the controller and says it was automatic', (tester) async {
      final env = await _pump(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alice Chen');
      await _flush(tester);
      expect(find.byKey(_bar), findsNothing);

      env.client.simulateHostSessionEnd(info.sessionId, HostSessionEndReason.idleTimeout);
      await _flush(tester);
      expect(find.byKey(_bar), findsOneWidget);
      expect(
        find.text('Alice Chen had no activity for a long time and was disconnected automatically.'),
        findsOneWidget,
      );
    });

    testWidgets('with an idle limit the sentence says how long, the stricter limit wins', (
      tester,
    ) async {
      final env = await _pump(tester);
      env.client.simulateHostSecurity(
        const HostSecuritySettings(idleDisconnectMinutes: 30, serverIdleDisconnectMinutes: 10),
      );
      final info = env.client.simulateHostSession(controllerName: 'Alice Chen');
      await _flush(tester);
      env.client.simulateHostSessionEnd(info.sessionId, HostSessionEndReason.idleTimeout);
      await _flush(tester);
      expect(
        find.text(
          'Alice Chen had no activity for 10 minutes and was disconnected automatically.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('a policy ending is not mixed up with the idle one, whatever the idle limit', (
      tester,
    ) async {
      final env = await _pump(tester);
      env.client.simulateHostSecurity(const HostSecuritySettings(idleDisconnectMinutes: 30));
      final info = env.client.simulateHostSession(controllerName: 'Alice Chen');
      await _flush(tester);
      env.client.simulateHostSessionEnd(info.sessionId, HostSessionEndReason.endedByPolicy);
      await _flush(tester);
      expect(
        find.text('Alice Chen was disconnected by an administrator policy.'),
        findsOneWidget,
      );
      expect(find.textContaining('no activity'), findsNothing);
    });

    testWidgets('one controller disconnecting another is told with both names, and stays', (
      tester,
    ) async {
      final env = await _pump(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alice Chen');
      await _flush(tester);
      env.client.simulateHostSessionEnd(
        info.sessionId,
        HostSessionEndReason.disconnectedByParticipant,
        'Bob Li',
      );
      await _flush(tester);
      expect(find.text('Bob Li disconnected Alice Chen.'), findsOneWidget);
      expect(HostEndNotices.of(env.client).current!.routine, isFalse);
    });

    testWidgets('disconnecting somebody yourself says so and clears by itself', (tester) async {
      final clock = ManualClock.install();
      final env = await _pump(tester);
      final info = env.client.simulateHostSession(controllerName: 'Alice Chen');
      await _flush(tester);
      await env.client.disconnectHostSession(info.sessionId);
      await _flush(tester);
      expect(find.text('You disconnected Alice Chen.'), findsOneWidget);
      await clock.advance(tester, HostEndNotices.routineLifetime + const Duration(seconds: 1));
      expect(find.byKey(_bar), findsNothing);
    });

    testWidgets('every code has its own sentence, an unknown one a general one', (tester) async {
      final env = await _pump(tester);
      for (final (reason, text) in [
        (HostSessionEndReason.normal, 'Alice Chen ended the connection.'),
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
        (HostSessionEndReason.disconnectedByHost, 'You disconnected Alice Chen.'),
        (HostSessionEndReason.hostShutdown, 'Alice Chen was disconnected because KubeDesk quit.'),
        (
          HostSessionEndReason.endedByPolicy,
          'Alice Chen was disconnected by an administrator policy.',
        ),
        (HostSessionEndReason.network, 'The connection to Alice Chen dropped (network problem).'),
        (HostSessionEndReason.unknown, 'The connection with Alice Chen has ended.'),
        // A code a newer core might send, and the diagnostic text older cores sent.
        ('something_new', 'The connection with Alice Chen has ended.'),
        ('Closed(Normal)', 'The connection with Alice Chen has ended.'),
      ]) {
        final info = env.client.simulateHostSession(controllerName: 'Alice Chen');
        await _flush(tester);
        env.client.simulateHostSessionEnd(info.sessionId, reason);
        await _flush(tester);
        expect(find.text(text), findsOneWidget, reason: reason);
      }
    });

    testWidgets('only the person leaving or disconnecting is routine; the rest stays', (
      tester,
    ) async {
      final clock = ManualClock.install();
      final env = await _pump(tester);
      for (final (reason, stays) in [
        (HostSessionEndReason.normal, false),
        (HostSessionEndReason.disconnectedByHost, false),
        (HostSessionEndReason.idleTimeout, true),
        (HostSessionEndReason.endedByPolicy, true),
        (HostSessionEndReason.authFailed, true),
        ('something_new', true),
      ]) {
        final info = env.client.simulateHostSession(controllerName: 'Alice Chen');
        await _flush(tester);
        env.client.simulateHostSessionEnd(info.sessionId, reason);
        await _flush(tester);
        await clock.advance(tester, HostEndNotices.routineLifetime + const Duration(seconds: 1));
        expect(find.byKey(_bar), stays ? findsOneWidget : findsNothing, reason: reason);
      }
    });

    testWidgets('a notice stays until dismissed, and a newer one replaces it', (tester) async {
      final env = await _pump(tester);
      final first = env.client.simulateHostSession(controllerName: 'Alice Chen');
      final second = env.client.simulateHostSession(controllerName: 'Bob Li');
      await _flush(tester);
      env.client.simulateHostSessionEnd(first.sessionId, HostSessionEndReason.endedByPolicy);
      await _flush(tester);
      await tester.pump(const Duration(minutes: 5));
      expect(find.textContaining('Alice Chen was disconnected'), findsOneWidget);

      env.client.simulateHostSessionEnd(second.sessionId, HostSessionEndReason.endedByPolicy);
      await _flush(tester);
      expect(find.textContaining('Alice Chen'), findsNothing);
      expect(find.textContaining('Bob Li was disconnected'), findsOneWidget);

      await tester.tap(find.byTooltip('Dismiss'));
      await _flush(tester);
      expect(find.byKey(_bar), findsNothing);
    });

    testWidgets('speaks Chinese and fits a narrow dark window', (tester) async {
      final env = await _pump(tester, size: const Size(420, 200));
      await setLanguage(tester, env, LanguageSetting.zh);
      await setDark(tester, env);
      env.client.simulateHostSecurity(const HostSecuritySettings(idleDisconnectMinutes: 30));
      final info = env.client.simulateHostSession(
        controllerName: 'A very long controller name that keeps going and going',
      );
      await _flush(tester);
      env.client.simulateHostSessionEnd(info.sessionId, HostSessionEndReason.idleTimeout);
      await _flush(tester);
      expect(find.textContaining('超过 30 分钟没有操作，已自动断开'), findsOneWidget);
      expect(find.byTooltip('关闭提示'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a client without the host panel shows nothing', (tester) async {
      KubeDeskClient.instance = _NoPanelClient();
      await pumpApp(tester, const HostEndBar(), size: const Size(600, 100));
      expect(find.byKey(_bar), findsNothing);
      expect(tester.getSize(find.byType(HostEndBar)).height, 0);
    });
  });

  group('the mapping of reasons', () {
    test('every stable code maps to its own cause', () {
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
    });

    test('anything else, including old diagnostic text, is general', () {
      expect(hostEndCauseOf('something_new'), HostEndCause.other);
      expect(hostEndCauseOf('Closed(Normal)'), HostEndCause.other);
      expect(hostEndCauseOf('Disconnected(reset)'), HostEndCause.other);
      expect(hostEndCauseOf(''), HostEndCause.other);
    });
  });
}
