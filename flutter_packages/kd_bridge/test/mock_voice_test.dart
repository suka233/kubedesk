import 'package:flutter_test/flutter_test.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_bridge/mock.dart';

void main() {
  test('disposing a mock client with hosted group voice closes its voice session', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    final host = client.simulateHostSession(permissions: {Permission.view, Permission.voice});
    final desktop = client.hostCollaboration!.desktops.single;
    final participant = desktop.sessions.entries
        .singleWhere((entry) => entry.value == host.sessionId)
        .key;
    client.mockHostCollaboration.room.simulateVoiceJoin(participant);
    final voice = client.sessionVoice(host.sessionId, hosted: true);
    final id = client.simulateIncomingVoiceCall(host.sessionId, hosted: true);
    await voice.answer(id);
    expect(client.mockHostCollaboration.room.state.participants.first.inVoice, isTrue);
    await client.dispose();
    expect(voice.state!.phase, VoicePhase.idle);
  });

  test('incoming voice rings, must be answered, and peer hangup ends only the call', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    addTearDown(client.dispose);
    final host = client.simulateHostSession(permissions: {Permission.view, Permission.voice});
    final voice = client.voice!.sessionVoice(host.sessionId, hosted: true);

    final incoming = client.voice!.incomingVoiceCalls.first;
    final id = client.simulateIncomingVoiceCall(host.sessionId, hosted: true);
    final event = await incoming;
    expect(event.sessionId, host.sessionId);
    expect(event.hosted, isTrue);
    expect(event.callId, id);
    expect(voice.state!.phase, VoicePhase.incoming);
    await expectLater(voice.answer(id + 1), throwsA(isA<KdError>()));
    await voice.answer(id);
    await voice.setMuted(id, true);
    expect(voice.state!.phase, VoicePhase.active);
    expect(voice.state!.localMuted, isTrue);
    client.simulateVoicePeerHangUp(host.sessionId, hosted: true);
    expect(voice.state!.phase, VoicePhase.idle);
    expect(voice.state!.endReason, VoiceEndReason.peerHungUp);
    expect(client.currentHostSessions.single.sessionId, host.sessionId);
  });

  test('microphone permission, reject, outgoing answer, and live revocation', () async {
    final client = MockKubeDeskClient(options: const MockOptions.test());
    addTearDown(client.dispose);
    final host = client.simulateHostSession(permissions: {Permission.view, Permission.voice});
    final voice = client.sessionVoice(host.sessionId, hosted: true);
    final id = client.simulateIncomingVoiceCall(host.sessionId, hosted: true);
    client.simulateMicrophonePermission(MicrophonePermission.denied);
    expect(await voice.microphonePermission(), MicrophonePermission.denied);
    await expectLater(
      voice.answer(id),
      throwsA(
        isA<KdError>().having((error) => error.code, 'code', 'microphone_permission_denied'),
      ),
    );
    expect(voice.state!.endReason, VoiceEndReason.microphonePermissionDenied);

    client.simulateMicrophonePermission(MicrophonePermission.granted);
    final next = client.simulateIncomingVoiceCall(host.sessionId, hosted: true);
    await voice.reject(next);
    expect(voice.state!.endReason, VoiceEndReason.rejected);
    final outgoing = await voice.call();
    expect(voice.state!.phase, VoicePhase.outgoing);
    client.simulateVoicePeerAnswer(host.sessionId, hosted: true);
    expect(voice.state!.id, outgoing);
    expect(voice.state!.phase, VoicePhase.active);
    await client.setHostPermissions(host.sessionId, {SessionPermission.view});
    expect(voice.state!.endReason, VoiceEndReason.revoked);
    await expectLater(voice.call(), throwsA(isA<KdError>()));
  });
}
