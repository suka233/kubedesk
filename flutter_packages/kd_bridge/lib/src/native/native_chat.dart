import 'dart:async';

import '../../kd_bridge.dart';

/// Shared native chat lifecycle for controller and host sessions.
class NativeChat implements Chat {
  NativeChat(this._send);
  final Future<void> Function(String) _send;
  bool _closed = false;
  final _messages = <ChatMessage>[];
  final _changes = StreamController<List<ChatMessage>>.broadcast();
  @override
  List<ChatMessage> get messages => List.unmodifiable(_messages);
  @override
  Stream<List<ChatMessage>> get changes => _changes.stream;
  void _add(String text, bool fromMe) {
    if (_closed) return;
    _messages.add(
      ChatMessage(
        id: 'message-${_messages.length}',
        text: text,
        fromMe: fromMe,
        at: DateTime.now(),
      ),
    );
    _changes.add(messages);
  }

  void receive(String text) => _add(text, false);
  @override
  Future<void> send(String text) async {
    if (_closed) throw const KdError('closed', 'The session has ended');
    await _send(text);
    _add(text, true);
  }

  Future<void> dispose() async {
    if (_closed) return;
    _closed = true;
    await _changes.close();
  }
}
