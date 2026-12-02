import type {
  AnnotationStroke,
  AnnotationUpdate,
  CollaborationPoint,
  CollaborationState,
  Display,
  GroupChatMessage,
  GroupChatState,
  Statistics,
} from "@kubedesk/web-sdk";
import type { ClientApi, CreateClient, SessionApi } from "../app/connection";

type Listener = (value: never) => void;

const ZERO_STATS: Statistics = {
  receivedFrames: 0,
  decodedFrames: 0,
  droppedFrames: 0,
  decodeFps: 0,
  bitrateBps: 0,
  meanDecodeMs: 0,
  rttMs: 0,
};

export const NO_COLLABORATION: CollaborationState = {
  supported: false,
  participants: [],
  selfId: null,
  mode: "idle",
  holderId: null,
  holderDisplayId: null,
  sinceMs: null,
  requestingIds: [],
};

export const NO_CHAT: GroupChatState = { supported: false, joined: null };

export const DISPLAYS: Display[] = [
  { id: "1", name: "Display 1", width: 1920, height: 1080, scale: 1, x: 0, y: 0, primary: true },
  { id: "2", name: "Display 2", width: 1280, height: 720, scale: 1, x: 1920, y: 0, primary: false },
];

/** A stand-in for the SDK session that records what the interface asks of it. */
export class FakeSession {
  state: SessionApi["state"] = "ready";
  permissions: number[] = [1, 2];
  displays: Display[] = DISPLAYS;
  stats: Statistics = { ...ZERO_STATS };
  attached: HTMLCanvasElement | null = null;
  /**
   * Like the real SDK, park an invisible text field directly under the page's body and send its
   * key presses to the remote too. Off by default: most tests have no use for it.
   */
  parksEditor = false;
  /** The parked text field, while attached. */
  editor: HTMLTextAreaElement | null = null;
  selected: string[] = [];
  quality: unknown[] = [];
  closeCalls = 0;
  keys: Array<{ code: string; down: boolean }> = [];
  wheels: Array<{ dx: number; dy: number }> = [];
  /** Where the operator's real cursor is; it has a stream of its own, apart from the roster. */
  holderPosition: CollaborationPoint | null = null;
  /** Every collaboration call, in order, written like `answer:2:true`. */
  collaborationCalls: string[] = [];
  pointersSent: CollaborationPoint[] = [];
  signalsSent: CollaborationPoint[] = [];
  /** Makes the next collaboration request fail, as a device that refuses would. */
  failNextCollaborationCall = false;
  /** Whether this viewer follows the operator; the SDK keeps this preference per session. */
  followOperator = true;
  /** The shared ink the device has now, as the SDK's board would report it. */
  annotationSnapshot: AnnotationStroke[] = [];
  groupChat: GroupChatState = NO_CHAT;
  /** Every message the interface sent to the group chat, in order. */
  chatSent: string[] = [];
  /** Makes the next chat send fail with this error, as the device does when it refuses. */
  failNextChat: Error | undefined;
  private room: CollaborationState = NO_COLLABORATION;
  private readonly listeners = new Map<string, Set<Listener>>();
  private closedInfo: { reason: string; authenticated: boolean } | undefined;

  /** The roster and control state, with this viewer's follow preference in it as the SDK has it. */
  get collaboration(): CollaborationState {
    return { ...this.room, followOperator: this.followOperator };
  }

  set collaboration(state: CollaborationState) {
    this.room = state;
  }

  on(name: string, listener: Listener): () => void {
    const set = this.listeners.get(name) ?? new Set();
    this.listeners.set(name, set);
    set.add(listener);
    const initial: Record<string, unknown> = {
      stats: this.stats,
      displays: this.displays,
      state: this.state,
      closed: this.closedInfo,
      collaborationState: this.collaboration,
      collaborationHolderPosition: this.holderPosition,
      annotationUpdate: { kind: "snapshot", strokes: this.annotationSnapshot },
      groupChatState: this.groupChat,
    };
    if (initial[name] !== undefined) (listener as (value: unknown) => void)(initial[name]);
    return () => set.delete(listener);
  }

  emit(name: string, value: unknown): void {
    for (const listener of this.listeners.get(name) ?? []) {
      (listener as (value: unknown) => void)(value);
    }
  }

  attach(canvas: HTMLCanvasElement): void {
    this.attached = canvas;
    canvas.tabIndex = 0;
    const keyTargets: HTMLElement[] = [canvas];
    if (this.parksEditor) {
      const editor = document.createElement("textarea");
      editor.tabIndex = -1;
      document.body.append(editor);
      this.editor = editor;
      keyTargets.push(editor);
    }
    for (const target of keyTargets) {
      target.addEventListener("keydown", (event) =>
        this.keys.push({ code: event.code, down: true }),
      );
      target.addEventListener("keyup", (event) =>
        this.keys.push({ code: event.code, down: false }),
      );
    }
    canvas.addEventListener("wheel", (event) =>
      this.wheels.push({ dx: event.deltaX, dy: event.deltaY }),
    );
  }

  detach(): void {
    this.attached = null;
    this.editor?.remove();
    this.editor = null;
  }

  selectDisplay(id: string): void {
    this.selected.push(id);
  }

  setQuality(options: unknown): void {
    this.quality.push(options);
  }

  /** Replaces all shared ink, as the SDK does after a reconnect or when ink is switched off. */
  setInk(strokes: AnnotationStroke[]): void {
    this.annotationSnapshot = strokes;
    this.emit("annotationUpdate", { kind: "snapshot", strokes } satisfies AnnotationUpdate);
  }

  /** Reports one change to the shared ink; the interface keeps its own picture from these. */
  ink(update: AnnotationUpdate): void {
    this.emit("annotationUpdate", update);
  }

  /** Replaces the group chat's support and this viewer's place in it. */
  setGroupChat(state: GroupChatState): void {
    this.groupChat = state;
    this.emit("groupChatState", state);
  }

  /** A message arrives from the group, this viewer's own included. */
  say(message: GroupChatMessage): void {
    this.emit("groupChatMessage", message);
  }

  sendGroupChat(text: string): Promise<void> {
    this.chatSent.push(text);
    const failure = this.failNextChat;
    this.failNextChat = undefined;
    return failure ? Promise.reject(failure) : Promise.resolve();
  }

  setFollowOperator(enabled: boolean): void {
    if (enabled === this.followOperator) return;
    this.followOperator = enabled;
    this.collaborationCalls.push(`follow:${enabled}`);
    this.emit("collaborationState", this.collaboration);
  }

  /** Replaces the roster and control state, as the device does whenever it changes. */
  setCollaboration(state: CollaborationState): void {
    this.collaboration = state;
    this.emit("collaborationState", this.collaboration);
  }

  /** The operator's cursor moves; `null` clears it, as when the operator or their display changes. */
  setHolderPosition(point: CollaborationPoint | null): void {
    this.holderPosition = point;
    this.emit("collaborationHolderPosition", point);
  }

  private collaborationCall(call: string): Promise<void> {
    this.collaborationCalls.push(call);
    if (!this.failNextCollaborationCall) return Promise.resolve();
    this.failNextCollaborationCall = false;
    return Promise.reject(new Error("refused"));
  }

  requestControl() {
    return this.collaborationCall("request");
  }

  giveBackControl() {
    return this.collaborationCall("giveBack");
  }

  cancelRequest() {
    return this.collaborationCall("cancel");
  }

  setControlLocked(locked: boolean) {
    return this.collaborationCall(`lock:${locked}`);
  }

  answerControlRequest(participantId: string, accept: boolean) {
    return this.collaborationCall(`answer:${participantId}:${accept}`);
  }

  movePointer(point: CollaborationPoint): void {
    this.pointersSent.push(point);
  }

  hidePointer() {
    return this.collaborationCall("hide");
  }

  signal(point: CollaborationPoint) {
    this.signalsSent.push(point);
    return Promise.resolve();
  }

  setStats(patch: Partial<Statistics>): void {
    this.stats = { ...this.stats, ...patch };
    this.emit("stats", this.stats);
  }

  /** Simulates the connection ending; `close()` from the interface does the same. */
  end(info: { reason: string; authenticated: boolean }): void {
    this.closedInfo = info;
    this.state = "closed";
    this.emit("closed", info);
  }

  close() {
    this.closeCalls++;
    this.end({ reason: "Normal", authenticated: true });
    return Promise.resolve({ reason: "Normal", authenticated: true });
  }
}

export interface FakeClientOptions {
  session?: FakeSession;
  /** Called inside `connect`, with the callbacks the interface supplied. */
  script?: (options: Parameters<ClientApi["connect"]>[0], session: FakeSession) => Promise<void>;
  failWith?: Error;
}

/** Builds a `createClient` whose single client connects according to `options`. */
export function fakeCreateClient(options: FakeClientOptions = {}) {
  const session = options.session ?? new FakeSession();
  const connects: Array<Parameters<ClientApi["connect"]>[0]> = [];
  let closed = 0;
  const create: CreateClient = async () => ({
    async connect(connectOptions) {
      connects.push(connectOptions);
      if (options.failWith) throw options.failWith;
      await options.script?.(connectOptions, session);
      return session as unknown as SessionApi;
    },
    async close() {
      closed++;
    },
  });
  return { create, session, connects, closedCount: () => closed };
}
