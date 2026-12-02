import 'client.dart';
import 'collaboration.dart';
import 'session.dart';

/// The host's boundary for private, live-only delivery.
class GroupChatJoin {
  const GroupChatJoin({
    required this.selfId,
    required this.afterSequence,
    required this.at,
    required this.generation,
  });

  final int selfId;
  final int afterSequence;
  final DateTime at;
  final int generation;
}

/// Negotiation and the current grant to join the group.
class GroupChatState {
  const GroupChatState({this.supported = false, this.joined});

  final bool supported;
  final GroupChatJoin? joined;
}

/// Chat attributed and timestamped by the controlled device.
class GroupChatMessage {
  const GroupChatMessage({
    required this.sequence,
    required this.sender,
    required this.at,
    required this.text,
  });

  final int sequence;
  final CollaborationParticipant sender;
  final DateTime at;
  final String text;
}

abstract interface class GroupChatAccess {
  /// Recent messages this app received while connected to the group.
  List<GroupChatMessage> get messages;
  Stream<GroupChatMessage> get incoming;

  /// Resolves when accepted by the host. The group also delivers your message to you.
  Future<void> send(String text);
}

abstract interface class SessionGroupChatAccess implements GroupChatAccess {
  GroupChatState get state;
  Stream<GroupChatState> get changes;
}

abstract interface class SessionGroupChatProvider {
  SessionGroupChatAccess get sessionGroupChatAccess;
}

abstract interface class HostGroupChatProvider {
  GroupChatAccess get hostGroupChatAccess;
}

extension RemoteSessionGroupChat on RemoteSession {
  SessionGroupChatAccess? get groupChat {
    final value = this;
    return value is SessionGroupChatProvider
        ? (value as SessionGroupChatProvider).sessionGroupChatAccess
        : null;
  }
}

extension KubeDeskClientGroupChat on KubeDeskClient {
  /// One group for the locally hosted desktop. Each message has its own author.
  GroupChatAccess? get hostGroupChat {
    final value = this;
    return value is HostGroupChatProvider
        ? (value as HostGroupChatProvider).hostGroupChatAccess
        : null;
  }
}
