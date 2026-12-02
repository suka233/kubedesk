import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

void main() {
  test('Windows host publishes a request and returns to portable mode', () async {
    final client = MockKubeDeskClient(
      options: const MockOptions.test(
        platform: DevicePlatform.windows,
        windowsPortableElevation: true,
        elevationOutcome: MockElevationOutcome.granted,
      ),
    );
    addTearDown(client.dispose);
    final events = client.hostElevationChanges.take(4).map((state) => state.phase).toList();
    final request = client.simulateElevationRequest(peerId: 'device-one');
    expect(client.hostElevationState.request?.peerId, 'device-one');
    await expectLater(client.answerElevation('expired-id', allow: true), throwsA(isA<KdError>()));
    await client.answerElevation(request.id, allow: true);
    expect(client.hostElevationState.administrator, isTrue);
    await client.endElevation();
    expect(await events, [
      ElevationPhase.waitingApproval,
      ElevationPhase.elevating,
      ElevationPhase.administrator,
      ElevationPhase.available,
    ]);

    final declined = client.simulateElevationRequest();
    await client.answerElevation(declined.id, allow: false);
    expect(client.hostElevationState.phase, ElevationPhase.available);
  });

  for (final entry in {
    MockElevationOutcome.granted: ElevationPhase.administrator,
    MockElevationOutcome.rejected: ElevationPhase.rejected,
    MockElevationOutcome.uacCancelled: ElevationPhase.failed,
    MockElevationOutcome.uacTimeout: ElevationPhase.failed,
  }.entries) {
    test('controller reports ${entry.key.name} without replacing the session', () async {
      final session = MockRemoteSession(
        options: MockOptions.test(elevationOutcome: entry.key),
        sessionId: 'session-one',
        peerId: 'device-one',
        peerName: 'Example',
        peerPlatform: DevicePlatform.windows,
      );
      addTearDown(session.close);
      expect(session.canRequestElevation, isTrue);
      final first = session.elevationChanges.first;
      await session.requestElevation();
      expect((await first).phase, ElevationPhase.waitingApproval);
      expect(session.elevationState.phase, entry.value);
      expect(session.elevationState.reason, switch (entry.key) {
        MockElevationOutcome.uacCancelled => 'uac_cancelled',
        MockElevationOutcome.uacTimeout => 'uac_timeout',
        _ => null,
      });
      expect(session.sessionId, 'session-one');
      expect(session.currentState.kind, SessionStateKind.connected);
    });
  }

  test('non-Windows host does not advertise elevation', () async {
    final session = MockRemoteSession(
      options: const MockOptions.test(elevationOutcome: MockElevationOutcome.granted),
      sessionId: 'session-one',
      peerId: 'device-one',
      peerName: 'Example',
    );
    addTearDown(session.close);
    expect(session.elevationState.phase, ElevationPhase.unavailable);
    expect(session.canRequestElevation, isFalse);
  });
}
