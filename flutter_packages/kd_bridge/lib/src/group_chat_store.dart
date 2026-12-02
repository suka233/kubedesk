import 'dart:async';

import 'api/errors.dart';
import 'api/group_chat.dart';

class GroupChatStore implements SessionGroupChatAccess {
  GroupChatStore(this._send, {this.host = false});

  final Future<void> Function(String) _send;
  final bool host;
  final _messages = <GroupChatMessage>[];
  final _incoming = StreamController<GroupChatMessage>.broadcast();
  final _changes = StreamController<GroupChatState>.broadcast();
  GroupChatState _state = const GroupChatState();

  @override
  GroupChatState get state => _state;
  @override
  List<GroupChatMessage> get messages => List.unmodifiable(_messages);
  @override
  Stream<GroupChatMessage> get incoming => _incoming.stream;
  @override
  Stream<GroupChatState> get changes => _changes.stream;

  void update(GroupChatState state) {
    _state = state;
    _messages.clear();
    if (!_changes.isClosed) _changes.add(state);
  }

  void receive(GroupChatMessage message) {
    if (_incoming.isClosed) return;
    if (!host && (state.joined == null || message.sequence <= state.joined!.afterSequence)) {
      return;
    }
    if (_messages.length == 128) _messages.removeAt(0);
    _messages.add(message);
    _incoming.add(message);
  }

  @override
  Future<void> send(String text) async {
    if (_incoming.isClosed) throw const KdError('closed', 'The chat has closed');
    if (!host && !state.supported) throw const KdError('unsupported', 'Group chat is unavailable');
    await _send(text);
  }

  Future<void> dispose() async {
    await Future.wait([_incoming.close(), _changes.close()]);
  }
}
