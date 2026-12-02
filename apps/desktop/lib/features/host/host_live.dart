import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../util/second_clock.dart';
import '../chat/chat_feed.dart';
import '../collaboration/participant_style.dart';
import 'host_collaboration.dart';

/// A chat message from a controller that has not been seen yet, for a short
/// preview where the user will notice it.
@immutable
class HostChatPreview {
  const HostChatPreview({required this.sender, required this.text, required this.receivedAt});

  /// Who wrote it, when the computer says.
  final CollaborationParticipant? sender;
  final String text;
  final DateTime receivedAt;
}

/// What the host side shows beyond the list of sessions: what each controller
/// is doing right now, and the one chat of everybody who controls this computer
/// with its unread count. One per client, shared by the home page card, the
/// banner and the control window so they never disagree.
///
/// Everything here depends on the optional [HostPanel] of the client; without
/// it nothing is tracked and the interface hides the related parts.
class HostLive extends ChangeNotifier {
  HostLive._(this.client) {
    if (client.hostPanel == null) return;
    // Both streams end with the client; nothing else has to cancel them.
    client.hostPanel!.hostActivity.listen(_onActivity);
    client.hostSessions.listen(_onSessions);
    _onSessions(client.currentHostSessions);
    if (client.hostGroupChat != null) {
      final feed = chat = HostChatFeed(client);
      feed.addListener(_onChat);
      _seenArrivals = feed.arrivals;
    }
  }

  static final Expando<HostLive> _all = Expando('HostLive');

  /// The shared instance of [client], created on first use.
  static HostLive of(KubeDeskClient client) => _all[client] ??= HostLive._(client);

  /// How long an activity keeps the indicator lit.
  static const Duration activityWindow = Duration(seconds: 3);

  /// How long a new chat message is shown as a preview.
  static const Duration previewWindow = Duration(seconds: 8);

  final KubeDeskClient client;
  final Map<String, HostActivity> _activity = {};
  HostChatPreview? _preview;
  int _seenArrivals = 0;

  /// The chat of everybody who controls this computer; null where the client
  /// has none.
  HostChatFeed? chat;

  /// Whether this client can chat with controllers and report their activity.
  bool get supported => client.hostPanel != null;

  /// Whether there is a chat to show.
  bool get chatSupported => supported && chat != null;

  /// The latest thing [sessionId]'s controller did, or null. Whether it is
  /// recent enough to show is [isLit]'s call.
  HostActivity? activityOf(String sessionId) => _activity[sessionId];

  /// Whether [activity] is recent enough at [now] to keep the indicator lit.
  static bool isLit(HostActivity activity, DateTime now) {
    final age = now.difference(activity.at);
    return age < activityWindow;
  }

  /// Messages that were not looked at.
  int get unread => chat?.unread ?? 0;

  /// The newest unseen message and when it came, or null. The interface shows
  /// it for [previewWindow].
  HostChatPreview? get preview => _preview;

  void _onActivity(HostActivity activity) {
    _activity[activity.sessionId] = activity;
    notifyListeners();
  }

  void _onSessions(List<HostSessionInfo> sessions) {
    final live = {for (final s in sessions) s.sessionId};
    _activity.removeWhere((id, _) => !live.contains(id));
    chat?.sessionsChanged(sessions.length);
    notifyListeners();
  }

  void _onChat() {
    final feed = chat!;
    if (feed.unread == 0) {
      _preview = null;
    } else if (feed.arrivals != _seenArrivals) {
      final latest = feed.latest;
      if (latest != null) {
        _preview = HostChatPreview(
          sender: latest.sender,
          text: latest.text,
          receivedAt: SecondClock.currentTime(),
        );
      }
    }
    _seenArrivals = feed.arrivals;
    notifyListeners();
  }
}

/// The chat of the people who control this computer, with the person at it:
/// one group, whichever session a message came through.
class HostChatFeed extends ChatFeed {
  HostChatFeed(this.client)
    : _group = client.hostGroupChat!,
      _people = HostCollaboration.of(client) {
    replaceEntries(_read());
    _subs = [
      _group.incoming.listen(_onIncoming),
      if (_people case final people?) people.access.changes.listen((_) => notifyListeners()),
    ];
    _sessions = client.currentHostSessions.length;
  }

  final KubeDeskClient client;
  final GroupChatAccess _group;
  final HostCollaboration? _people;
  late final List<StreamSubscription<Object?>> _subs;
  int _sessions = 0;

  /// The controllers on every desktop of this computer, in the order reported.
  @override
  List<CollaborationParticipant> get members => [
    for (final desktop in _people?.access.desktops ?? const <HostCollaborationDesktop>[])
      ...desktop.state.connected,
  ];

  /// Several people are in the chat: each message says who wrote it.
  @override
  bool get grouped => members.length >= 2 || _sessions >= 2;

  /// Called when sessions come or go, so a second controller is noticed even
  /// where the computer does not describe the group.
  void sessionsChanged(int count) {
    if (count == _sessions) return;
    _sessions = count;
    notifyListeners();
  }

  List<ChatEntry> _read() => [
    for (final m in _group.messages)
      ChatEntry.group(m, mine: m.sender.kind == CollaborationParticipantKind.local),
  ];

  void _onIncoming(GroupChatMessage message) {
    final mine = message.sender.kind == CollaborationParticipantKind.local;
    if (!mine) arrive(ChatEntry.group(message, mine: false));
    replaceEntries(_read());
    notifyListeners();
  }

  @override
  Future<void> send(String text) => _group.send(text);

  @override
  void dispose() {
    for (final sub in _subs) {
      unawaited(sub.cancel());
    }
    super.dispose();
  }
}
