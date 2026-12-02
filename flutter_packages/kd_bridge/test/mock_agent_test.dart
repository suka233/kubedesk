import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

void main() {
  late MockKubeDeskClient client;

  setUp(() async {
    client = MockKubeDeskClient(options: const MockOptions.test());
    await client.start(dataDir: 'test-data');
  });
  tearDown(() => client.dispose());

  test('agent access is off by default and simulated calls need it on', () async {
    final agent = client.agentAccess;
    expect(agent.agentEnabled, isFalse);
    expect(client.simulateAgentConfirmation(), isNull);
    client.simulateAgentPaused(true);
    expect(agent.agentPaused, isFalse);

    final changes = <bool>[];
    final sub = agent.agentEnabledChanges.listen(changes.add);
    await agent.setAgentEnabled(true);
    await agent.setAgentEnabled(true);
    expect(agent.agentEnabled, isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(changes, [true]);
    await sub.cancel();
  });

  test('every confirmation is answered once and shows up in the activity list', () async {
    final agent = client.agentAccess;
    await agent.setAgentEnabled(true);
    final raised = <AgentConfirmation>[];
    final sub = agent.agentConfirmations.listen(raised.add);

    final first = client.simulateAgentConfirmation(method: 'files.upload', summary: '/tmp/a.txt')!;
    final second = client.simulateAgentConfirmation()!;
    await Future<void>.delayed(Duration.zero);
    expect(raised.map((c) => c.id), [first.id, second.id]);
    expect(client.mockPendingConfirmations, hasLength(2));

    await agent.answerAgentConfirmation(first.id, allow: true);
    await agent.answerAgentConfirmation(second.id, allow: false);
    expect(client.mockAgentAnswers, [(first.id, true), (second.id, false)]);
    expect(
      () => agent.answerAgentConfirmation(first.id, allow: true),
      throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.notFound)),
    );

    final activity = agent.currentAgentActivity;
    expect(activity.map((a) => (a.method, a.allowed)), [('exec', false), ('files.upload', true)]);
    await sub.cancel();
  });

  test('activity keeps the newest fifty and turning access off clears what waits', () async {
    final agent = client.agentAccess;
    await agent.setAgentEnabled(true);
    for (var i = 0; i < 60; i++) {
      client.simulateAgentActivity(method: 'call-$i');
    }
    expect(agent.currentAgentActivity, hasLength(50));
    expect(agent.currentAgentActivity.first.method, 'call-59');

    final pending = client.simulateAgentConfirmation()!;
    client.simulateAgentPaused(true);
    expect(agent.agentPaused, isTrue);
    await agent.setAgentEnabled(false);
    expect(agent.agentPaused, isFalse);
    expect(client.mockPendingConfirmations, isEmpty);
    expect(
      () => agent.answerAgentConfirmation(pending.id, allow: true),
      throwsA(isA<KdError>()),
    );
  });

  test('a host session can be simulated and removed like a real one', () async {
    final seen = <int>[];
    final sub = client.hostSessions.listen((s) => seen.add(s.length));
    final info = client.simulateHostSession(controllerName: 'Admin console');
    await client.disconnectHostSession(info.sessionId);
    await Future<void>.delayed(Duration.zero);
    expect(seen, [1, 0]);
    await sub.cancel();
  });

  test('a confirmation carries its deadline and an expired one is announced as closed', () async {
    final agent = client.agentAccess;
    await agent.setAgentEnabled(true);
    final closed = <String>[];
    final sub = agent.agentConfirmationsClosed.listen(closed.add);

    final before = DateTime.now();
    final shortLived = client.simulateAgentConfirmation(timeout: const Duration(seconds: 10))!;
    final standard = client.simulateAgentConfirmation()!;
    expect(
      shortLived.expiresAt!.difference(before).inSeconds,
      inInclusiveRange(9, 11),
    );
    expect(
      standard.expiresAt!.difference(before),
      greaterThanOrEqualTo(const Duration(seconds: 59)),
    );

    client.expireAgentConfirmation(shortLived.id);
    client.expireAgentConfirmation(shortLived.id);
    await Future<void>.delayed(Duration.zero);
    expect(closed, [shortLived.id]);
    expect(
      () => agent.answerAgentConfirmation(shortLived.id, allow: true),
      throwsA(isA<KdError>().having((e) => e.code, 'code', KdErrorCode.timeout)),
    );
    expect(agent.currentAgentActivity.first.allowed, isFalse);

    // Turning access off closes what is still waiting.
    await agent.setAgentEnabled(false);
    await Future<void>.delayed(Duration.zero);
    expect(closed, [shortLived.id, standard.id]);
    await sub.cancel();
  });
}
