import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../collaboration/participant_style.dart';

/// One message as the chat panel shows it.
@immutable
class ChatEntry {
  const ChatEntry({
    required this.id,
    required this.text,
    required this.at,
    required this.mine,
    this.sender,
  });

  /// A message of the group, as the computer being controlled attributes it.
  /// [mine] says whether it is the viewer's own.
  factory ChatEntry.group(GroupChatMessage message, {required bool mine}) => ChatEntry(
    id: 'g${message.sequence}',
    text: message.text,
    at: message.at.toLocal(),
    mine: mine,
    sender: message.sender,
  );

  /// A message of the chat between two sides, which has no sender to name.
  factory ChatEntry.pair(ChatMessage message) =>
      ChatEntry(id: message.id, text: message.text, at: message.at, mine: message.fromMe);

  final String id;
  final String text;
  final DateTime at;
  final bool mine;

  /// Who wrote it; null in a chat between two sides.
  final CollaborationParticipant? sender;
}

/// What the chat panel reads: the messages, whether several people are talking,
/// and where a message goes.
abstract interface class ChatSource implements Listenable {
  /// Oldest first.
  List<ChatEntry> get entries;

  /// Several people are in the chat, so each message says who wrote it.
  bool get grouped;

  /// The people in the group, the viewer first; only meaningful while [grouped].
  List<CollaborationParticipant> get members;

  Future<void> send(String text);
}

/// A chat between two sides, which is how a chat with one controller has always
/// looked.
class PairChatSource extends ChangeNotifier implements ChatSource {
  PairChatSource(this.chat) {
    _sub = chat.changes.listen((_) {
      _entries = _read();
      notifyListeners();
    });
  }

  final Chat chat;
  late final StreamSubscription<List<ChatMessage>> _sub;
  late List<ChatEntry> _entries = _read();

  List<ChatEntry> _read() => [for (final m in chat.messages) ChatEntry.pair(m)];

  @override
  List<ChatEntry> get entries => _entries;

  @override
  bool get grouped => false;

  @override
  List<CollaborationParticipant> get members => const [];

  @override
  Future<void> send(String text) => chat.send(text);

  @override
  void dispose() {
    unawaited(_sub.cancel());
    super.dispose();
  }
}

/// The messages of a chat together with how many of them were not looked at, so
/// that a button can show a count and a message be shown over the picture while
/// the chat is closed.
abstract class ChatFeed extends ChangeNotifier implements ChatSource {
  List<ChatEntry> _entries = const [];
  int _unread = 0;
  ChatEntry? _latest;
  int _arrivals = 0;
  bool _visible = false;

  @override
  List<ChatEntry> get entries => _entries;

  /// Messages from others that came while the chat was not on screen.
  int get unread => _unread;

  /// The newest of them.
  ChatEntry? get latest => _latest;

  /// How many times a new message came in while the chat was closed: a preview
  /// is shown once for each.
  int get arrivals => _arrivals;

  /// Says that the chat is on screen: what is unread is read, and what comes now
  /// is read at once. Showing it changes the counts, so it must not be called
  /// while the widget tree is being built; hiding it changes nothing that is on
  /// screen and tells nobody.
  void setVisible(bool visible) {
    if (_visible == visible) return;
    _visible = visible;
    if (visible && _unread > 0) {
      _unread = 0;
      _latest = null;
      notifyListeners();
    }
  }

  /// Replaces what the chat shows.
  @protected
  void replaceEntries(List<ChatEntry> value) => _entries = value;

  /// Counts [entry], from somebody else, unless the chat is on screen.
  @protected
  void arrive(ChatEntry entry) {
    if (_visible) return;
    _unread++;
    _latest = entry;
    _arrivals++;
  }
}

/// The chat of one session as the controller sees it: the group of everybody
/// connected to the computer where the computer takes part in it, and the chat
/// between the two sides where it does not.
///
/// It belongs to the session, not to the page that shows it, so that the count
/// goes on while the panel is closed and while the tab is in another window.
/// Messages that were there when it was made count as read.
class SessionChatFeed extends ChatFeed {
  SessionChatFeed._(this.session)
    : _pair = session.chat,
      _group = session.groupChat,
      _people = session.collaboration {
    _pairKnown = _pair.messages.length;
    _subs = [
      _pair.changes.listen(_onPair),
      if (_group case final group?) ...[
        group.incoming.listen(_onGroup),
        group.changes.listen((_) => _refresh()),
      ],
      if (_people case final people?) people.changes.listen((_) => notifyListeners()),
      session.state.listen(_onSession),
    ];
    _entries = _read();
  }

  static final Expando<SessionChatFeed> _all = Expando('SessionChatFeed');

  /// The chat of [session], made on first use.
  static SessionChatFeed of(RemoteSession session) => _all[session] ??= SessionChatFeed._(session);

  final RemoteSession session;
  final Chat _pair;
  final SessionGroupChatAccess? _group;
  final SessionCollaborationAccess? _people;
  late final List<StreamSubscription<Object?>> _subs;
  int _pairKnown = 0;
  bool _ended = false;

  /// The computer takes part in the group chat with this viewer: that is where
  /// what is written goes.
  bool get usesGroup {
    final group = _group;
    return group != null && group.state.supported && group.state.joined != null;
  }

  /// This viewer's number among the people of the chat.
  int? get selfId => _group?.state.joined?.selfId;

  @override
  bool get grouped => usesGroup && (_people?.state.multi ?? false);

  @override
  List<CollaborationParticipant> get members => _people?.state.orderedConnected ?? const [];

  List<ChatEntry> _read() {
    if (!usesGroup) return [for (final m in _pair.messages) ChatEntry.pair(m)];
    final self = selfId;
    return [for (final m in _group!.messages) ChatEntry.group(m, mine: m.sender.id == self)];
  }

  void _refresh() {
    if (_ended) return;
    _pairKnown = _pair.messages.length;
    _entries = _read();
    notifyListeners();
  }

  void _onPair(List<ChatMessage> list) {
    if (_ended) return;
    final added = list.length - _pairKnown;
    _pairKnown = list.length;
    // Where the group carries the chat, the same words come through it.
    if (usesGroup) return;
    if (added > 0) {
      for (final m in list.skip(list.length - added)) {
        if (!m.fromMe) arrive(ChatEntry.pair(m));
      }
    }
    _entries = _read();
    notifyListeners();
  }

  void _onGroup(GroupChatMessage message) {
    if (_ended) return;
    if (message.sender.id != selfId) {
      arrive(ChatEntry.group(message, mine: false));
    }
    _entries = _read();
    notifyListeners();
  }

  void _onSession(SessionState state) {
    if (state.kind != SessionStateKind.closed || _ended) return;
    _ended = true;
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
  }

  @override
  Future<void> send(String text) => usesGroup ? _group!.send(text) : _pair.send(text);
}

/// Whether [error] is the computer saying that this viewer wrote too fast.
bool isChatRateLimited(Object error) => error is KdError && error.code == 'rate_limited';
