import 'dart:async';
import 'dart:ui' as ui;

import 'package:kd_bridge/kd_bridge.dart';

/// Minimal [RemoteSession] for window and tab tests. Everything but identity
/// and state is unsupported.
class TestSession implements RemoteSession {
  TestSession(
    this.sessionId, {
    this.peerName = 'Peer',
    SessionState? state,
    this._peerId,
  }) : _state = state ?? const SessionState(SessionStateKind.connected);

  @override
  final String sessionId;
  @override
  final String peerName;
  SessionState _state;
  bool closed = false;
  final _stateController = StreamController<SessionState>.broadcast();

  final String? _peerId;

  @override
  String get peerId => _peerId ?? 'peer-$sessionId';
  @override
  String get sas => 'ABC-123';
  @override
  Stream<SessionState> get state => _stateController.stream;
  @override
  SessionState get currentState => _state;

  void setState(SessionState s) {
    _state = s;
    _stateController.add(s);
  }

  @override
  Future<void> close() async {
    closed = true;
    setState(const SessionState(SessionStateKind.closed, closeReason: 'local'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');

  @override
  ui.Image? get latestFrame => null;

  /// Nobody writes in it; a tab asks for it to show unread messages.
  @override
  final Chat chat = _SilentChat();
}

class _SilentChat implements Chat {
  @override
  List<ChatMessage> get messages => const [];
  @override
  Stream<List<ChatMessage>> get changes => const Stream.empty();
  @override
  Future<void> send(String text) async {}
}
