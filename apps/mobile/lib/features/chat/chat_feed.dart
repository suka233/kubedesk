import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

/// One message of a chat, whichever channel brought it.
@immutable
class ChatEntry {
  const ChatEntry({
    required this.id,
    required this.text,
    required this.at,
    required this.fromMe,
    this.sender,
  });

  final String id;
  final String text;
  final DateTime at;
  final bool fromMe;

  /// Who wrote it. Null in the chat of one session, where there are only the two sides.
  final CollaborationParticipant? sender;
}

/// What the chat of a session shows and sends through.
///
/// A computer that offers the group chat has one conversation for everybody connected to it,
/// and that is where messages are read and written once this phone has joined it. A computer
/// that does not has one chat per session, as ever. [group] says whether the people in it
/// are enough for the group look: more than this phone and the computer.
class ChatFeed extends ChangeNotifier {
  /// The chat of one session only.
  ChatFeed.legacy(Chat chat) : this._(chat, null, null);

  /// The group chat of the computer of [session] when it has joined it, else its own chat.
  ChatFeed.session(RemoteSession session)
    : this._(session.chat, session.groupChat, session.collaboration);

  ChatFeed._(this._chat, this._group, this._roster) {
    _legacySeen = _chat.messages.length;
    _subs.add(_chat.changes.listen(_onLegacy));
    final group = _group;
    if (group != null) {
      _subs
        ..add(group.incoming.listen(_onGroup))
        ..add(group.changes.listen((_) => _onSource()));
    }
    final roster = _roster;
    if (roster != null) _subs.add(roster.changes.listen((_) => _changed()));
    _entries = _read();
  }

  final Chat _chat;
  final SessionGroupChatAccess? _group;
  final SessionCollaborationAccess? _roster;
  final List<StreamSubscription<Object?>> _subs = [];
  final StreamController<ChatEntry> _arrivals = StreamController<ChatEntry>.broadcast(sync: true);
  late List<ChatEntry> _entries;
  int _legacySeen = 0;
  bool _disposed = false;

  /// Everything to show, oldest first.
  List<ChatEntry> get entries => _entries;

  /// Each message as it comes in, mine too. What was there before is not announced.
  Stream<ChatEntry> get arrivals => _arrivals.stream;

  /// Messages go through the group of the computer.
  bool get viaGroup => _group != null && _group.state.supported && _group.state.joined != null;

  /// Everybody on the computer: this phone first, then the others (the person at the
  /// computer is not one of them).
  List<CollaborationParticipant> get members {
    final state = _roster?.state;
    if (state == null || !state.supported || state.selfId == null) return const [];
    final people = [
      for (final p in state.participants)
        if (p.kind != CollaborationParticipantKind.local) p,
    ];
    final selfIndex = people.indexWhere((p) => p.id == state.selfId);
    if (selfIndex > 0) people.insert(0, people.removeAt(selfIndex));
    return people;
  }

  /// Whether the conversation looks like a group: it is one, and more than two are in it.
  bool get group => viaGroup && members.length >= 2;

  List<ChatEntry> _read() {
    final joined = _group?.state.joined;
    if (viaGroup && joined != null) {
      return List.unmodifiable([
        for (final m in _group!.messages)
          ChatEntry(
            id: 'g${m.sequence}',
            text: m.text,
            at: m.at,
            fromMe: m.sender.id == joined.selfId,
            sender: m.sender,
          ),
      ]);
    }
    return List.unmodifiable([
      for (final m in _chat.messages) ChatEntry(id: m.id, text: m.text, at: m.at, fromMe: m.fromMe),
    ]);
  }

  void _onLegacy(List<ChatMessage> list) {
    final fresh = list.length > _legacySeen ? list.skip(_legacySeen).toList() : <ChatMessage>[];
    _legacySeen = list.length;
    // Once the group carries the chat, the session's own channel only repeats it.
    if (viaGroup || _disposed) return;
    _entries = _read();
    for (final m in fresh) {
      _arrivals.add(ChatEntry(id: m.id, text: m.text, at: m.at, fromMe: m.fromMe));
    }
    _changed();
  }

  void _onGroup(GroupChatMessage m) {
    if (!viaGroup || _disposed) return;
    _entries = _read();
    final joined = _group!.state.joined!;
    _arrivals.add(
      ChatEntry(
        id: 'g${m.sequence}',
        text: m.text,
        at: m.at,
        fromMe: m.sender.id == joined.selfId,
        sender: m.sender,
      ),
    );
    _changed();
  }

  /// The group was joined, left or started over: the conversation shown is the other one, or
  /// begins again.
  void _onSource() {
    _legacySeen = _chat.messages.length;
    _entries = _read();
    _changed();
  }

  Future<void> send(String text) => viaGroup ? _group!.send(text) : _chat.send(text);

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    unawaited(_arrivals.close());
    super.dispose();
  }
}
