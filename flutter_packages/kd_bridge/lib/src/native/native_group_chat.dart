import '../api/group_chat.dart';
import 'native_collaboration.dart';

DateTime _time(Object? value) => DateTime.fromMillisecondsSinceEpoch(value as int, isUtc: true);

GroupChatState nativeGroupChatState(Map<String, dynamic>? value) {
  if (value == null) return const GroupChatState();
  final joined = value['joined'] as Map<String, dynamic>?;
  return GroupChatState(
    supported: true,
    joined: joined == null
        ? null
        : GroupChatJoin(
            selfId: joined['self_id'] as int,
            afterSequence: joined['after_sequence'] as int,
            at: _time(joined['at_ms']),
            generation: joined['generation'] as int,
          ),
  );
}

GroupChatMessage nativeGroupChatMessage(Map<String, dynamic> value) => GroupChatMessage(
  sequence: value['sequence'] as int,
  sender: nativeCollaborationParticipant(value['sender'] as Map<String, dynamic>),
  at: _time(value['sent_at_ms']),
  text: value['text'] as String,
);
