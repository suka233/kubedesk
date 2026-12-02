import 'dart:convert';

import '../api/collaboration.dart';
import '../api/errors.dart';
import '../api/group_chat.dart';
import '../group_chat_store.dart';

/// Scriptable room with sender metadata, live join boundaries and legacy delivery.
class MockGroupChat implements SessionGroupChatAccess {
  MockGroupChat(
    this._roster, {
    bool host = false,
    bool granted = true,
    this._canSend,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now,
       _host = host {
    _store = GroupChatStore(_send, host: host);
    simulatePermission(granted);
  }

  final CollaborationState Function() _roster;
  final DateTime Function() _now;
  final bool _host;
  final bool Function()? _canSend;
  late final GroupChatStore _store;
  final _recent = <int, List<DateTime>>{};
  final _legacy = <int, List<String>>{};
  int _sequence = 0;
  int _generation = 0;
  bool _supported = true;

  @override
  GroupChatState get state => _store.state;
  @override
  Stream<GroupChatState> get changes => _store.changes;
  @override
  List<GroupChatMessage> get messages => _store.messages;
  @override
  Stream<GroupChatMessage> get incoming => _store.incoming;
  @override
  Future<void> send(String text) => _store.send(text);

  /// Starts a fresh live subscription after the current sequence.
  void simulateJoin({int? afterSequence, DateTime? at}) {
    final selfId = _roster().selfId;
    if (!_supported || selfId == null) return;
    if (afterSequence != null && afterSequence > _sequence) _sequence = afterSequence;
    _store.update(
      GroupChatState(
        supported: true,
        joined: GroupChatJoin(
          selfId: selfId,
          afterSequence: _sequence,
          at: (at ?? _now()).toUtc(),
          generation: ++_generation,
        ),
      ),
    );
  }

  void simulateSupport(bool supported) {
    _supported = supported;
    if (supported) {
      simulateJoin();
    } else {
      _store.update(const GroupChatState());
    }
  }

  void simulatePermission(bool granted) {
    if (granted && state.joined == null && !_host) {
      simulateJoin();
    } else if (!granted) {
      _store.update(GroupChatState(supported: _supported));
    }
  }

  /// Enables plain-text delivery for a legacy participant already in the roster.
  void simulateLegacyController(int participantId) {
    _legacy.putIfAbsent(participantId, () => []);
  }

  List<String> legacyReceived(int participantId) => List.unmodifiable(_legacy[participantId] ?? []);

  /// Injects a message from any roster participant. Use zero for the host.
  void simulateMessage(int participantId, String text) => _post(participantId, text);

  Future<void> _send(String text) async {
    if (_canSend?.call() == false || (!_host && state.joined == null)) {
      throw const KdError('permission_denied', 'Chat is unavailable');
    }
    _post(_host ? 0 : state.joined!.selfId, text);
  }

  void _post(int participantId, String text) {
    final bytes = utf8.encode(text);
    if (bytes.length > 65536) {
      throw const KdError('invalid_argument', 'Chat message exceeds the limit');
    }
    final sender = _roster().participants.where((person) => person.id == participantId).firstOrNull;
    if (sender == null) throw const KdError('unavailable', 'Unknown chat participant');
    final now = _now().toUtc();
    final recent = _recent.putIfAbsent(participantId, () => []);
    recent.removeWhere((at) => now.difference(at) >= const Duration(seconds: 1));
    if (recent.length >= 5) {
      if (_legacy[participantId] case final replies?) replies.add('chat rate limit exceeded');
      throw const KdError('rate_limited', 'Chat rate limit exceeded');
    }
    recent.add(now);
    _store.receive(GroupChatMessage(sequence: ++_sequence, sender: sender, at: now, text: text));
    for (final entry in _legacy.entries) {
      if (participantId == entry.key) continue;
      final prefix = '${sender.displayName}：';
      var end = 65536 - utf8.encode(prefix).length;
      if (end < bytes.length) {
        while ((bytes[end] & 0xc0) == 0x80) {
          end--;
        }
      }
      entry.value.add(prefix + utf8.decode(bytes.take(end).toList()));
    }
  }

  Future<void> dispose() => _store.dispose();
}
