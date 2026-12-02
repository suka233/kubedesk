import type {
  AnnotationStroke,
  AnnotationStyle,
  CollaborationParticipant,
  CollaborationState,
  GroupChatMessage,
  GroupChatState,
} from "@kubedesk/web-sdk";

/** A participant with sensible defaults; the colour follows the ID. */
export function person(
  id: string,
  displayName: string,
  patch: Partial<CollaborationParticipant> = {},
): CollaborationParticipant {
  return {
    id,
    displayName,
    platform: "windows",
    colorIndex: Number(id) % 8,
    kind: "remote",
    canInput: true,
    speaking: false,
    ...patch,
  };
}

export const LOCAL = person("0", "Local", { kind: "local", colorIndex: 0 });

export function roomState(patch: Partial<CollaborationState> = {}): CollaborationState {
  return {
    supported: true,
    participants: [LOCAL, person("1", "Me"), person("2", "Alice")],
    selfId: "1",
    mode: "idle",
    holderId: null,
    holderDisplayId: null,
    sinceMs: null,
    requestingIds: [],
    ...patch,
  };
}

/** A pen in `rgba` (0xRRGGBBAA) that never fades, unless told otherwise. */
export function inkStyle(patch: Partial<AnnotationStyle> = {}): AnnotationStyle {
  return { tool: "pen", rgba: 0x2563ebff, widthPx: 4, fadeAfterMs: 0, ...patch };
}

/** A finished stroke on the first display through the given points (fractions of the display). */
export function stroke(
  strokeId: string,
  participantId: string,
  points: ReadonlyArray<readonly [number, number]>,
  patch: Partial<AnnotationStroke> = {},
): AnnotationStroke {
  return {
    strokeId,
    participantId,
    displayId: "1",
    style: inkStyle(),
    points: points.map(([x, y]) => ({ x, y })),
    endedAtMs: Date.now(),
    ...patch,
  };
}

/** Group chat that this viewer ("1") has joined. */
export function chatState(patch: Partial<GroupChatState> = {}): GroupChatState {
  return {
    supported: true,
    joined: { selfId: "1", generation: 1, afterSequence: 0, atMs: 1_700_000_000_000 },
    ...patch,
  };
}

/** The time the first test message was sent; later ones are a few seconds apart. */
export const CHAT_START_MS = 1_700_000_100_000;

export function chatMessage(
  sequence: number,
  sender: CollaborationParticipant,
  text: string,
  sentAtMs = CHAT_START_MS + sequence * 5000,
): GroupChatMessage {
  return { sequence, sender, sentAtMs, text };
}
