/** Persistent keys scoped by server origin. Writes must compare atomically. */
export interface KeyStorage {
  get(key: string): Promise<Uint8Array | undefined>;
  compareAndSet(key: string, expected: Uint8Array | undefined, value: Uint8Array): Promise<boolean>;
}

export interface CreateOptions {
  server: string;
  storage?: KeyStorage;
  /** Optional out-of-band Ed25519 pin. */
  serverKey?: Uint8Array;
  /** Required for first use over non-loopback HTTP. */
  onServerTrust?: (info: { server: string; key: Uint8Array }) => boolean | Promise<boolean>;
}

export interface SasInfo {
  peerId: string;
  name: string;
  fingerprint: string;
  sas: string;
  firstUse: boolean;
}

export interface ConnectOptions {
  peerId: string;
  password?: string;
  /** Display label for the signed-in account. The browser device label is the default. */
  accountDisplayName?: string;
  /** One-use server authorization. The device still authenticates the session. */
  connectCode?: string;
  /** Defaults to fixed when both kinds are offered. */
  passwordKind?: "fixed" | "oneTime";
  /** Must explicitly return true to replace a previously authenticated key. */
  onPeerKeyChanged?: (info: {
    peerId: string;
    cached: Uint8Array;
    presented: Uint8Array;
    fingerprint: string;
  }) => boolean | Promise<boolean>;
  /** Required on first use; returning false cancels the connection. */
  onSas?: (info: SasInfo) => void | boolean | Promise<void> | Promise<boolean>;
}

export interface Display {
  id: string;
  name: string;
  width: number;
  height: number;
  scale: number;
  x: number;
  y: number;
  primary: boolean;
}

export interface Statistics {
  receivedFrames: number;
  decodedFrames: number;
  droppedFrames: number;
  /** Successfully decoded frames per second during the preceding sample. */
  decodeFps: number;
  bitrateBps: number;
  meanDecodeMs: number;
  rttMs: number;
}

export interface ClosedInfo {
  reason: string;
  authenticated: boolean;
}

export type SessionState =
  | "connecting"
  | "authenticating"
  | "awaitingApproval"
  | "ready"
  | "closed";

export interface CollaborationParticipant {
  /** Opaque ID. "0" is the controlled desktop's local user. */
  id: string;
  displayName: string;
  platform: "unknown" | "windows" | "macos" | "linux" | "android" | "ios" | "web" | "cli";
  /** Index in the eight-color palette, from 0 through 7. */
  colorIndex: number;
  kind: "remote" | "local" | "agent";
  /** Whether the host granted keyboard and pointer input. */
  canInput: boolean;
  speaking: boolean;
  inVoice?: boolean;
  voiceMuted?: boolean;
  /** True while the host's mute is still in effect. */
  voiceMutedByHost?: boolean;
}

export interface CollaborationState {
  supported: boolean;
  participants: readonly CollaborationParticipant[];
  selfId: string | null;
  mode: "idle" | "automatic" | "locked" | "local";
  holderId: string | null;
  /** Display containing the operator's cursor, in this viewer's display inventory. */
  holderDisplayId?: string | null;
  /** @deprecated Read WebSession.holderPosition or listen for collaborationHolderPosition. */
  holderPosition?: CollaborationPoint | null;
  /** Current follow preference, included in every SDK state event. */
  followOperator?: boolean;
  voiceActive?: boolean;
  /** UTC Unix milliseconds on the host; null before attaching to a desktop. */
  sinceMs: number | null;
  requestingIds: readonly string[];
}

export interface CollaborationPoint {
  /** ID from this session's display inventory. */
  displayId: string;
  /** Fractions in [0, 1] from the top-left of the display. */
  x: number;
  y: number;
}

export interface CollaborationPointer {
  participantId: string;
  /** Null hides a viewer's pointer. Signals always include a point. */
  point: CollaborationPoint | null;
}

export interface CollaborationNotice {
  kind: "joined" | "left" | "blocked" | "controlRequested" | "requestRejected" | "sharedAction";
  /** Relevant participant, including the operator for a blocked notice. */
  participant: CollaborationParticipant;
  action:
    | "matchWindow"
    | "virtualDisplay"
    | "switchDirection"
    | "lockScreen"
    | "logout"
    | "restart"
    | null;
}

export interface AnnotationState {
  supported: boolean;
  inkInVideo: boolean;
}

export interface AnnotationStyle {
  tool: "pen" | "highlighter" | "arrow" | "rectangle" | "eraser";
  /** Straight-alpha sRGB, packed as 0xRRGGBBAA. */
  rgba: number;
  widthPx: number;
  fadeAfterMs: number;
}

export interface AnnotationPoint {
  x: number;
  y: number;
}

export interface AnnotationStroke {
  strokeId: string;
  participantId: string;
  displayId: string;
  style: AnnotationStyle;
  points: readonly AnnotationPoint[];
  /** Local time of completion, for rendering the fade. */
  endedAtMs: number | null;
}

export type AnnotationDelta =
  | {
      kind: "start";
      strokeId: string;
      participantId: string;
      displayId: string;
      style: AnnotationStyle;
      point: AnnotationPoint;
    }
  | { kind: "points"; strokeId: string; participantId: string; points: readonly AnnotationPoint[] }
  | { kind: "end"; strokeId: string; participantId: string }
  | { kind: "clear"; participantId: string; all: boolean }
  | { kind: "removed"; participantId: string; strokeIds: readonly string[] };

export type AnnotationUpdate =
  | AnnotationDelta
  | { kind: "snapshot"; strokes: readonly AnnotationStroke[] };

/** @internal Parts of a snapshot arrive in order on the annotation stream. */
export type CoreAnnotationUpdate =
  | AnnotationDelta
  | { kind: "snapshotBegin" }
  | {
      kind: "snapshotStroke";
      stroke: Omit<AnnotationStroke, "endedAtMs"> & { endedAgoMs: number | null };
    }
  | { kind: "snapshotEnd" };

export interface GroupChatState {
  supported: boolean;
  joined: GroupChatJoin | null;
}

export interface GroupChatJoin {
  selfId: string;
  /** Identifies this grant and desktop for sends. */
  generation: number;
  /** The last sequence before chat access began. */
  afterSequence: number;
  /** Join time on the host in UTC Unix milliseconds. */
  atMs: number;
}

export interface GroupChatMessage {
  sequence: number;
  sender: CollaborationParticipant;
  sentAtMs: number;
  text: string;
}

export interface SessionEvents {
  state: SessionState;
  stats: Readonly<Statistics>;
  displays: readonly Display[];
  collaborationState: CollaborationState;
  /** Current operator cursor, or null when there is no mapped cursor. */
  collaborationHolderPosition: CollaborationPoint | null;
  collaborationPointer: CollaborationPointer;
  collaborationSignal: CollaborationPointer;
  collaborationNotice: CollaborationNotice;
  annotationState: AnnotationState;
  annotationUpdate: AnnotationUpdate;
  groupChatState: GroupChatState;
  groupChatMessage: GroupChatMessage;
  closed: ClosedInfo;
}

export interface QualityOptions {
  preset?: "low" | "balanced" | "high";
  targetFps?: number;
  maxBitrateBps?: number;
  automatic?: boolean;
}

export type InputAction =
  | { type: "move"; displayId: string; x: number; y: number }
  | { type: "button"; button: number; down: boolean }
  | { type: "wheel"; dx: number; dy: number; pixels: boolean }
  | { type: "key"; code: string; down: boolean; modifiers: number }
  | { type: "text"; text: string };

export interface VideoPacket {
  displayId: string;
  codec: number;
  keyframe: boolean;
  ptsUs: number;
  width: number;
  height: number;
}

export type CoreEvent =
  | { type: "registered"; id: string }
  | { type: "relay"; url: string }
  | ({ type: "peer"; key: number[] } & Omit<SasInfo, "firstUse">)
  | { type: "ready"; permissions: number[]; codec: number }
  | { type: "permissions"; permissions: number[] }
  | { type: "collaborationState"; state: CollaborationState }
  | { type: "collaborationHolderPosition"; position: CollaborationPointer }
  | { type: "collaborationPointer"; pointer: CollaborationPointer }
  | { type: "collaborationSignal"; pointer: CollaborationPointer }
  | { type: "collaborationNotice"; notice: CollaborationNotice }
  | { type: "collaborationResult"; requestId: number; error: string | null }
  | { type: "collaborationUnavailable" }
  | { type: "annotationState"; state: AnnotationState }
  | { type: "annotationUpdate"; update: CoreAnnotationUpdate }
  | { type: "groupChatState"; state: GroupChatState }
  | { type: "groupChatMessage"; message: GroupChatMessage }
  | { type: "groupChatResult"; requestId: number; error: string | null }
  | { type: "state"; state: SessionState }
  | { type: "displays"; displays: Display[] }
  | ({ type: "video" } & VideoPacket)
  | {
      type: "cursorShape";
      id: string;
      width: number;
      height: number;
      hotspotX: number;
      hotspotY: number;
    }
  | { type: "cursorPosition"; displayId: string; x: number; y: number }
  | { type: "cursorHidden" }
  | { type: "rtt"; rttMs: number }
  | ({ type: "closed" } & ClosedInfo);
