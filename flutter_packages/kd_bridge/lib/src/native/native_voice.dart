import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:kd_texture/kd_texture.dart';

import '../api/errors.dart';
import '../api/voice.dart';

class NativeVoice implements VoiceClient {
  NativeVoice(this.call);

  final Future<String> Function(String) call;
  final _sessions = <(bool, String), _NativeVoiceSession>{};
  final _incoming = StreamController<IncomingVoiceCall>.broadcast();

  @override
  Stream<IncomingVoiceCall> get incomingVoiceCalls => _incoming.stream;

  @override
  VoiceSession sessionVoice(String sessionId, {bool hosted = false}) => _session(sessionId, hosted);

  _NativeVoiceSession _session(String id, bool hosted) =>
      _sessions.putIfAbsent((hosted, id), () => _NativeVoiceSession(this, id, hosted));

  Future<Object?> _request(
    String action, {
    String session = '',
    bool hosted = false,
    int? id,
    bool? muted,
  }) async => jsonDecode(
    await call(
      jsonEncode({
        'kind': 'voice',
        'session_id': session,
        'hosted': hosted,
        'voice': {
          'action': action,
          'id': ?id,
          'muted': ?muted,
        },
      }),
    ),
  );

  @override
  Future<MicrophonePermission> microphonePermission() async =>
      _permission(await _request('microphone_permission'));

  @override
  Future<MicrophonePermission> requestMicrophonePermission() async =>
      Platform.isAndroid ? _requestAndroid() : _permission(await _request('request_microphone'));

  void receive(String id, {required bool hosted, required String json}) {
    final session = _session(id, hosted);
    final previous = session.state;
    final state = _state(jsonDecode(json));
    session.update(state);
    if (state?.phase == VoicePhase.incoming &&
        (state!.id != previous?.id || previous?.phase != VoicePhase.incoming)) {
      _incoming.add(IncomingVoiceCall(sessionId: id, hosted: hosted, callId: state.id));
    }
  }

  void ended(String id, {required bool hosted}) {
    final session = _sessions.remove((hosted, id));
    if (session == null) return;
    final current = session.state;
    if (current != null && current.phase != VoicePhase.idle) {
      session.update(VoiceCallState(id: current.id, endReason: VoiceEndReason.disconnected));
    }
    unawaited(session.close());
  }

  void resetHosted() {
    for (final (hosted, id) in _sessions.keys.toList()) {
      if (hosted) ended(id, hosted: true);
    }
  }

  Future<void> dispose() async {
    for (final (hosted, id) in _sessions.keys.toList()) {
      ended(id, hosted: hosted);
    }
    await _incoming.close();
  }
}

class _NativeVoiceSession implements VoiceSession {
  _NativeVoiceSession(this._owner, this._id, this._hosted);
  final NativeVoice _owner;
  final String _id;
  final bool _hosted;
  final _changes = StreamController<VoiceCallState?>.broadcast();
  VoiceCallState? _current;
  int _revision = 0;

  @override
  VoiceCallState? get state => _current;
  @override
  Stream<VoiceCallState?> get changes => _changes.stream;

  void update(VoiceCallState? state) {
    if (_changes.isClosed) return;
    _revision++;
    final previous = _current;
    if (previous?.id == state?.id &&
        previous?.phase == state?.phase &&
        previous?.localMuted == state?.localMuted &&
        previous?.peerMuted == state?.peerMuted &&
        previous?.endReason == state?.endReason) {
      return;
    }
    _current = state;
    _changes.add(state);
  }

  Future<void> close() => _changes.close();

  Future<Object?> _request(String action, {int? id, bool? muted}) {
    if (_changes.isClosed) throw const KdError('closed', 'Session ended');
    return _owner._request(action, session: _id, hosted: _hosted, id: id, muted: muted);
  }

  @override
  Future<VoiceCallState?> refresh() async {
    final revision = _revision;
    final latest = _state(await _request('state'));
    if (revision == _revision) update(latest);
    return state;
  }

  @override
  Future<MicrophonePermission> microphonePermission() async =>
      _permission(await _request('microphone_permission'));

  @override
  Future<MicrophonePermission> requestMicrophonePermission() async =>
      Platform.isAndroid ? _requestAndroid() : _permission(await _request('request_microphone'));

  @override
  Future<int> call() async => await _request('call') as int;
  @override
  Future<void> answer(int callId) async {
    await _request('answer', id: callId);
  }

  @override
  Future<void> reject(int callId) async {
    await _request('reject', id: callId);
  }

  @override
  Future<void> hangUp(int callId) async {
    await _request('hang_up', id: callId);
  }

  @override
  Future<void> setMuted(int callId, bool muted) async {
    await _request('mute', id: callId, muted: muted);
  }
}

VoiceCallState? _state(Object? value) {
  if (value is! Map<String, dynamic>) return null;
  return VoiceCallState(
    id: value['id'] as int,
    phase: VoicePhase.values.byName(value['phase'] as String),
    localMuted: value['local_muted'] as bool,
    peerMuted: value['peer_muted'] as bool,
    endReason: VoiceEndReason.values
        .where((reason) => reason.code == value['end_reason'])
        .firstOrNull,
  );
}

MicrophonePermission _permission(Object? value) => value == 'not_determined'
    ? MicrophonePermission.notDetermined
    : MicrophonePermission.values.byName(value as String);

Future<MicrophonePermission> _requestAndroid() async {
  try {
    return await KdTexture.requestMicrophone()
        ? MicrophonePermission.granted
        : MicrophonePermission.denied;
  } on PlatformException catch (error) {
    throw KdError(error.code, error.message ?? '');
  }
}
