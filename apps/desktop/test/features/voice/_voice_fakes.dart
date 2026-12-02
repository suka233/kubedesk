import 'dart:async';

import 'package:kd_bridge/kd_bridge.dart';

/// A voice call whose states the test gives by hand, and that records what the
/// interface asks of it.
class FakeVoiceSession implements VoiceSession {
  FakeVoiceSession([this._state = const VoiceCallState()]);

  VoiceCallState? _state;
  final _changes = StreamController<VoiceCallState?>.broadcast();

  /// What was asked, in order: `call`, `answer 3`, `reject 3`, `hangUp 3`,
  /// `mute 3 true`, `request microphone`.
  final List<String> log = [];

  MicrophonePermission permission = MicrophonePermission.granted;

  /// What the system answers once it was asked.
  MicrophonePermission afterRequest = MicrophonePermission.granted;

  /// When set, the next call or answer fails with it.
  Object? callError;
  Object? answerError;

  @override
  VoiceCallState? get state => _state;

  @override
  Stream<VoiceCallState?> get changes => _changes.stream;

  void emit(VoiceCallState? state) {
    _state = state;
    _changes.add(state);
  }

  /// The other side is calling.
  void ring([int id = 1]) => emit(VoiceCallState(id: id, phase: VoicePhase.incoming));

  void active({bool localMuted = false, bool peerMuted = false, int id = 1}) => emit(
    VoiceCallState(
      id: id,
      phase: VoicePhase.active,
      localMuted: localMuted,
      peerMuted: peerMuted,
    ),
  );

  void ended(VoiceEndReason reason, {int id = 1}) =>
      emit(VoiceCallState(id: id, endReason: reason));

  @override
  Future<VoiceCallState?> refresh() async => _state;

  @override
  Future<MicrophonePermission> microphonePermission() async => permission;

  @override
  Future<MicrophonePermission> requestMicrophonePermission() async {
    log.add('request microphone');
    permission = afterRequest;
    return permission;
  }

  @override
  Future<int> call() async {
    log.add('call');
    final error = callError;
    if (error != null) {
      callError = null;
      throw error;
    }
    final id = (_state?.id ?? 0) + 1;
    emit(VoiceCallState(id: id, phase: VoicePhase.outgoing));
    return id;
  }

  @override
  Future<void> answer(int callId) async {
    log.add('answer $callId');
    final error = answerError;
    if (error != null) {
      answerError = null;
      throw error;
    }
    active(id: callId);
  }

  @override
  Future<void> reject(int callId) async {
    log.add('reject $callId');
    ended(VoiceEndReason.rejected, id: callId);
  }

  @override
  Future<void> hangUp(int callId) async {
    log.add('hangUp $callId');
    ended(VoiceEndReason.hungUp, id: callId);
  }

  @override
  Future<void> setMuted(int callId, bool muted) async {
    log.add('mute $callId $muted');
    active(localMuted: muted, peerMuted: _state?.peerMuted ?? false, id: callId);
  }
}

/// The voice interface of a client: one [FakeVoiceSession] per session.
class FakeVoiceClient implements VoiceClient {
  final Map<(bool, String), FakeVoiceSession> sessions = {};
  final incoming = StreamController<IncomingVoiceCall>.broadcast();

  /// The call of a session as the test arranges it.
  FakeVoiceSession of(String sessionId, {bool hosted = false}) =>
      sessions.putIfAbsent((hosted, sessionId), FakeVoiceSession.new);

  @override
  VoiceSession sessionVoice(String sessionId, {bool hosted = false}) =>
      of(sessionId, hosted: hosted);

  @override
  Stream<IncomingVoiceCall> get incomingVoiceCalls => incoming.stream;

  @override
  Future<MicrophonePermission> microphonePermission() async => MicrophonePermission.granted;

  @override
  Future<MicrophonePermission> requestMicrophonePermission() async => MicrophonePermission.granted;
}

/// The role-swap interface, answered by hand.
class FakeControlSwitch implements ControlSwitchAccess {
  final events = StreamController<ControlSwitchEvent>.broadcast();

  ControlSwitchAvailability availability = const ControlSwitchAvailability();
  Object? requestError;

  /// Session ids a request was made for, and `(session, request, allow)` of the
  /// answers.
  final List<String> requests = [];
  final List<(String, int, bool)> answers = [];
  Object? answerError;
  int availabilityChecks = 0;

  @override
  Stream<ControlSwitchEvent> get controlSwitchEvents => events.stream;

  @override
  Future<ControlSwitchAvailability> controlSwitchAvailability(String sessionId) async {
    availabilityChecks++;
    return availability;
  }

  @override
  Future<void> requestControlSwitch(String sessionId) async {
    requests.add(sessionId);
    final error = requestError;
    if (error != null) throw error;
  }

  @override
  Future<void> answerControlSwitch(String sessionId, int requestId, {required bool allow}) async {
    answers.add((sessionId, requestId, allow));
    final error = answerError;
    if (error != null) throw error;
  }

  void emit(
    String sessionId,
    ControlSwitchPhase phase, {
    int requestId = 1,
    ControlSwitchReason? reason,
    String? peerName,
    String? peerId,
    DateTime? expiresAt,
    RemoteSession? newSession,
  }) => events.add(
    ControlSwitchEvent(
      sessionId: sessionId,
      requestId: requestId,
      phase: phase,
      reason: reason,
      peerName: peerName,
      peerId: peerId,
      expiresAt: expiresAt,
      newSession: newSession,
      newSessionId: newSession?.sessionId,
    ),
  );
}
