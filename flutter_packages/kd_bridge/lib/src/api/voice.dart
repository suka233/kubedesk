import 'client.dart';

/// Authorization reported by the process that will open the microphone.
enum MicrophonePermission { granted, notDetermined, denied, unknown, unsupported }

enum VoicePhase { idle, outgoing, incoming, connecting, active }

enum VoiceEndReason {
  rejected('rejected'),
  peerRejected('peer_rejected'),
  hungUp('hung_up'),
  peerHungUp('peer_hung_up'),
  revoked('revoked'),
  disconnected('disconnected'),
  timeout('timeout'),
  busy('busy'),
  microphonePermissionDenied('microphone_permission_denied'),
  peerMicrophonePermissionDenied('peer_microphone_permission_denied'),
  unavailable('unavailable'),
  mediaError('media_error');

  const VoiceEndReason(this.code);
  final String code;
}

/// The call ID is scoped to one side of a session and changes on every offer.
class VoiceCallState {
  const VoiceCallState({
    this.id = 0,
    this.phase = VoicePhase.idle,
    this.localMuted = false,
    this.peerMuted = false,
    this.endReason,
  });

  final int id;
  final VoicePhase phase;
  final bool localMuted;
  final bool peerMuted;
  final VoiceEndReason? endReason;
}

class IncomingVoiceCall {
  const IncomingVoiceCall({
    required this.sessionId,
    required this.hosted,
    required this.callId,
  });
  final String sessionId;
  final bool hosted;
  final int callId;
}

/// Voice call controls for one authenticated remote desktop session.
abstract interface class VoiceSession {
  /// Null while capability is unknown or unavailable. Use [refresh] to query it.
  VoiceCallState? get state;
  Stream<VoiceCallState?> get changes;
  Future<VoiceCallState?> refresh();
  Future<MicrophonePermission> microphonePermission();

  /// Invoke only in response to a local user action.
  Future<MicrophonePermission> requestMicrophonePermission();
  Future<int> call();
  Future<void> answer(int callId);
  Future<void> reject(int callId);
  Future<void> hangUp(int callId);
  Future<void> setMuted(int callId, bool muted);
}

/// The app's controller sessions and its locally hosted sessions.
abstract interface class VoiceClient {
  VoiceSession sessionVoice(String sessionId, {bool hosted = false});
  Stream<IncomingVoiceCall> get incomingVoiceCalls;
  Future<MicrophonePermission> microphonePermission();

  /// Invoke only in response to a local user action.
  Future<MicrophonePermission> requestMicrophonePermission();
}

extension KubeDeskClientVoice on KubeDeskClient {
  VoiceClient? get voice {
    final value = this;
    return value is VoiceClient ? value as VoiceClient : null;
  }
}
