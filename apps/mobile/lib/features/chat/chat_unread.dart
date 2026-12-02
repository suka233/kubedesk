import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import 'chat_feed.dart';

/// Number of chat messages from the other side that were not seen yet, and the latest of them
/// for a moment; drives the badge on the toolbar button and the note on top of the picture.
///
/// Messages that exist when the object is created count as seen. While the chat is on screen
/// ([opened] to [closed]) what arrives counts as read.
class ChatUnread extends ChangeNotifier {
  /// Counts the messages of one session's own chat.
  ChatUnread(Chat chat) : this._(ChatFeed.legacy(chat));

  /// Counts what comes to this phone in the chat of [session]: the group of the computer, once
  /// this phone is in it, otherwise the session's own chat.
  ChatUnread.session(RemoteSession session) : this._(ChatFeed.session(session));

  ChatUnread._(this.feed) {
    _sub = feed.arrivals.listen(_onArrival);
  }

  final ChatFeed feed;
  late final StreamSubscription<ChatEntry> _sub;
  Timer? _previewTimer;
  int _unread = 0;
  int _open = 0;
  ChatEntry? _preview;

  /// How long the note about the latest message stays.
  static const Duration previewLife = Duration(milliseconds: 6500);

  /// Incoming messages since the last [markRead].
  int get unread => _unread;

  /// The latest incoming message while it is news; null once it was seen or has stayed long
  /// enough.
  ChatEntry? get preview => _preview;

  void _onArrival(ChatEntry entry) {
    if (entry.fromMe || _open > 0) return;
    _unread++;
    _preview = entry;
    _previewTimer?.cancel();
    _previewTimer = Timer(previewLife, dismissPreview);
    notifyListeners();
  }

  /// The chat is on screen: nothing that comes in counts until [closed].
  void opened() => _open++;

  void closed() => _open = _open > 0 ? _open - 1 : 0;

  void markRead() {
    if (_unread == 0 && _preview == null) return;
    _unread = 0;
    _preview = null;
    _previewTimer?.cancel();
    notifyListeners();
  }

  /// Takes the note away; the count stays.
  void dismissPreview() {
    if (_preview == null) return;
    _preview = null;
    _previewTimer?.cancel();
    notifyListeners();
  }

  @override
  void dispose() {
    unawaited(_sub.cancel());
    _previewTimer?.cancel();
    feed.dispose();
    super.dispose();
  }
}
