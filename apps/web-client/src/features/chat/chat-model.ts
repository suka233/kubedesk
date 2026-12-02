import type { CollaborationParticipant, GroupChatMessage } from "@kubedesk/web-sdk";

/** Messages from one person that follow each other closely are shown as one group. */
export const GROUP_GAP_MS = 3 * 60_000;

export interface MessageGroup {
  /** Sequence of the first message: stable while the group grows. */
  key: number;
  sender: CollaborationParticipant;
  messages: GroupChatMessage[];
  /** When the last message was sent: shown under the group. */
  sentAtMs: number;
}

function sameDay(a: number, b: number): boolean {
  const first = new Date(a);
  const second = new Date(b);
  return (
    first.getFullYear() === second.getFullYear() &&
    first.getMonth() === second.getMonth() &&
    first.getDate() === second.getDate()
  );
}

/** One person's run of messages: same sender, same day, each less than three minutes after the last. */
export function groupMessages(messages: readonly GroupChatMessage[]): MessageGroup[] {
  const groups: MessageGroup[] = [];
  for (const message of messages) {
    const group = groups[groups.length - 1];
    const fits =
      group !== undefined &&
      group.sender.id === message.sender.id &&
      message.sentAtMs - group.sentAtMs < GROUP_GAP_MS &&
      sameDay(group.sentAtMs, message.sentAtMs);
    if (fits) {
      group.messages.push(message);
      group.sentAtMs = message.sentAtMs;
    } else {
      groups.push({
        key: message.sequence,
        sender: message.sender,
        messages: [message],
        sentAtMs: message.sentAtMs,
      });
    }
  }
  return groups;
}
