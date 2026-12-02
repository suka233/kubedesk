import 'dart:async';

import '../api/errors.dart';
import '../api/voice.dart';
import 'mock_collaboration.dart';

class MockVoice implements VoiceClient {
  MockVoice(this._allows, {this.roomFor});
  final bool Function(String id, bool hosted) _allows;
  final MockSessionCollaboration? Function(String id, bool hosted)? roomFor;
  final _sessions = <(bool, String), MockVoiceSession>{};
  final _incoming = StreamController<IncomingVoiceCall>.broadcast();
  MicrophonePermission permission = MicrophonePermission.granted;

  @override
  Stream<IncomingVoiceCall> get incomingVoiceCalls => _incoming.stream;

  @override
  MockVoiceSession sessionVoice(String sessionId, {bool hosted = false}) => _sessions.putIfAbsent(
    (hosted, sessionId),
    () => MockVoiceSession(
      () => _allows(sessionId, hosted),
      () => permission,
      (id) => _incoming.add(IncomingVoiceCall(sessionId: sessionId, hosted: hosted, callId: id)),
      roomFor?.call(sessionId, hosted),
      hosted: hosted,
    ),
  );

  @override
  Future<MicrophonePermission> microphonePermission() async => permission;
  @override
  Future<MicrophonePermission> requestMicrophonePermission() => microphonePermission();

  void grantsChanged(String id, {required bool hosted}) {
    if (!_allows(id, hosted)) _sessions[(hosted, id)]?.finish(VoiceEndReason.revoked);
  }

  void ended(String id, {required bool hosted}) {
    final session = _sessions.remove((hosted, id));
    if (session == null) return;
    session.finish(VoiceEndReason.disconnected);
    unawaited(session.close());
  }

  Future<void> dispose() async {
    for (final (hosted, id) in _sessions.keys.toList()) {
      ended(id, hosted: hosted);
    }
    await _incoming.close();
  }
}

class MockVoiceSession implements VoiceSession {
  MockVoiceSession(
    this._allowed,
    this._permission,
    this._incoming,
    this._room, {
    required this._hosted,
  }) {
    final room = _room;
    if (room != null) {
      _roster = room.changes.listen((_) {
        if (_hosted &&
            _state.phase == VoicePhase.incoming &&
            room.state.participants.any((person) => person.id == 0 && person.inVoice)) {
          finish(VoiceEndReason.hungUp);
          return;
        }
        if (_groupMember == null || _state.phase != VoicePhase.active) return;
        final own = room.state.participants
            .where((person) => person.id == _groupMember)
            .firstOrNull;
        if (own == null || !own.inVoice) {
          finish(VoiceEndReason.hungUp);
        } else if (own.voiceMuted != _state.localMuted) {
          _publishMute(own.voiceMuted);
        }
      });
    }
  }
  final bool Function() _allowed;
  final MicrophonePermission Function() _permission;
  final void Function(int id) _incoming;
  final MockSessionCollaboration? _room;
  final bool _hosted;
  StreamSubscription<Object?>? _roster;
  int? _groupMember;
  final _changes = StreamController<VoiceCallState?>.broadcast();
  VoiceCallState _state = const VoiceCallState();

  @override
  VoiceCallState get state => _state;
  @override
  Stream<VoiceCallState?> get changes => _changes.stream;
  @override
  Future<VoiceCallState?> refresh() async => _state;
  @override
  Future<MicrophonePermission> microphonePermission() async => _permission();
  @override
  Future<MicrophonePermission> requestMicrophonePermission() => microphonePermission();

  void _requireGrant() {
    if (_changes.isClosed) throw const KdError('closed', 'Session ended');
    if (!_allowed()) throw const KdError('permission_denied', 'Voice is not allowed');
  }

  void _checkMicrophone() {
    if (_permission() case MicrophonePermission.denied || MicrophonePermission.notDetermined) {
      finish(VoiceEndReason.microphonePermissionDenied);
      throw const KdError('microphone_permission_denied', 'Microphone access is required');
    }
  }

  void _require(int id, VoicePhase phase) {
    if (_changes.isClosed || id != _state.id || phase != _state.phase || phase == VoicePhase.idle) {
      throw const KdError('closed', 'Voice call ended');
    }
  }

  void _publish(VoiceCallState state) {
    _state = state;
    _changes.add(state);
  }

  void _activate(int id) {
    final room = _room;
    if (room != null && room.state.voiceActive) {
      final participant = _hosted ? 0 : room.state.selfId;
      if (participant != null) {
        _groupMember = participant;
        room.simulateVoiceJoin(participant);
      }
    }
    _publish(VoiceCallState(id: id, phase: VoicePhase.active));
  }

  int _invite(VoicePhase phase) {
    _requireGrant();
    if (_state.phase != VoicePhase.idle) throw const KdError('voice_busy', 'A call is in progress');
    final id = _state.id + 1;
    _publish(VoiceCallState(id: id, phase: phase));
    return id;
  }

  int simulateIncoming() {
    final id = _invite(VoicePhase.incoming);
    _incoming(id);
    return id;
  }

  void simulatePeerAnswer() {
    _require(_state.id, VoicePhase.outgoing);
    _activate(_state.id);
  }

  void simulatePeerHangUp() => finish(VoiceEndReason.peerHungUp);

  @override
  Future<int> call() async {
    _requireGrant();
    if (_state.phase != VoicePhase.idle) throw const KdError('voice_busy', 'A call is in progress');
    _checkMicrophone();
    final id = _invite(VoicePhase.outgoing);
    if (_room?.state.voiceActive == true) _activate(id);
    return id;
  }

  @override
  Future<void> answer(int callId) async {
    _requireGrant();
    _require(callId, VoicePhase.incoming);
    _checkMicrophone();
    _activate(callId);
  }

  @override
  Future<void> reject(int callId) async {
    _require(callId, VoicePhase.incoming);
    finish(VoiceEndReason.rejected);
  }

  @override
  Future<void> hangUp(int callId) async {
    _require(callId, _state.phase);
    finish(VoiceEndReason.hungUp);
  }

  @override
  Future<void> setMuted(int callId, bool muted) async {
    _requireGrant();
    _require(callId, VoicePhase.active);
    if (_groupMember case final member?) _room?.simulateVoiceMute(member, muted);
    _publishMute(muted);
  }

  void _publishMute(bool muted) {
    _publish(
      VoiceCallState(
        id: _state.id,
        phase: VoicePhase.active,
        localMuted: muted,
        peerMuted: _state.peerMuted,
      ),
    );
  }

  void finish(VoiceEndReason reason) {
    if (!_changes.isClosed && _state.phase != VoicePhase.idle) {
      if (_groupMember case final member?) {
        _groupMember = null;
        _room?.simulateVoiceLeave(member);
      }
      _publish(VoiceCallState(id: _state.id, endReason: reason));
    }
  }

  Future<void> close() async {
    await _roster?.cancel();
    await _changes.close();
  }
}
