import { AnnotationBoard } from "./annotation";
import { Events } from "./events";
import { CanvasInput } from "./input";
import { asError } from "./socket";
import type {
  AnnotationState,
  AnnotationStroke,
  ClosedInfo,
  CollaborationPoint,
  CollaborationPointer,
  CollaborationState,
  CoreEvent,
  Display,
  GroupChatState,
  InputAction,
  QualityOptions,
  SessionEvents,
  SessionState,
  Statistics,
  VideoPacket,
} from "./types";
import { VideoPipeline } from "./video";

/** @internal The client owns protocol state and transport lifetime. */
export interface SessionTransport {
  input(action: InputAction): void;
  command(action: object): void;
  close(): void;
  usage(code: string): number;
  failure(error: Error): void;
}

interface CursorShape {
  width: number;
  height: number;
  hotspotX: number;
  hotspotY: number;
  data: Uint8Array;
}

const emptyCollaboration: CollaborationState = {
  supported: false,
  participants: [],
  selfId: null,
  mode: "idle",
  holderId: null,
  holderDisplayId: null,
  sinceMs: null,
  requestingIds: [],
};
const emptyChat: GroupChatState = { supported: false, joined: null };
const emptyAnnotation: AnnotationState = { supported: false, inkInVideo: false };

const presenceAction = {
  request: 1,
  giveBack: 2,
  lock: 3,
  unlock: 4,
  accept: 5,
  reject: 6,
  movePointer: 7,
  hidePointer: 8,
  signal: 9,
  cancelRequest: 10,
} as const;

/** An authenticated browser viewer session, independent of any UI framework. */
export class WebSession {
  private readonly events = new Events<SessionEvents>();
  private readonly back = document.createElement("canvas");
  private readonly video: VideoPipeline;
  private canvas: HTMLCanvasElement | undefined;
  private input: CanvasInput | undefined;
  private cursorStyle = "";
  private stateValue: SessionState = "connecting";
  private displayList: Display[] = [];
  private selected: string | undefined;
  private grants: number[] = [];
  private collaborationValue = emptyCollaboration;
  private holderPositionValue: CollaborationPoint | null = null;
  private followOperatorValue = true;
  private nextCollaborationRequest = 0;
  private readonly collaborationReplies = new Map<number, (error: string | null) => void>();
  private readonly chatReplies = new Map<number, (error: string | null) => void>();
  private chatValue = emptyChat;
  private annotationValue = emptyAnnotation;
  private readonly board = new AnnotationBoard();
  private ready = false;
  private closedValue: ClosedInfo | undefined;
  private closeRequested = false;
  private readonly closedPromise: Promise<ClosedInfo>;
  private resolveClosed!: (closed: ClosedInfo) => void;
  private cursor: CursorShape | undefined;
  private position: { displayId: string; x: number; y: number } | undefined;
  private cursorVisible = false;
  private readonly statistics: Statistics = {
    receivedFrames: 0,
    decodedFrames: 0,
    droppedFrames: 0,
    decodeFps: 0,
    bitrateBps: 0,
    meanDecodeMs: 0,
    rttMs: 0,
  };
  private sampled = performance.now();
  private sampleFrames = 0;
  private sampleDropped = 0;
  private sampleBytes = 0;
  private sampleDecodeMs = 0;

  /** @internal Created by KubeDeskWeb.connect. */
  constructor(private readonly transport: SessionTransport) {
    this.closedPromise = new Promise((resolve) => {
      this.resolveClosed = resolve;
    });
    this.video = new VideoPipeline(
      (frame, packet, decodeMs) => this.decoded(frame, packet, decodeMs),
      (count) => {
        this.statistics.droppedFrames += count;
      },
      () => this.requestKeyframe(),
      (error) => transport.failure(error),
    );
  }

  get state(): SessionState {
    return this.stateValue;
  }
  get displays(): readonly Display[] {
    return this.displayList.map((display) => ({ ...display }));
  }
  get stats(): Readonly<Statistics> {
    return { ...this.statistics };
  }
  get permissions(): readonly number[] {
    return [...this.grants];
  }

  /** Latest roster and control state, independent of pointer traffic. */
  get collaboration(): CollaborationState {
    return {
      ...this.collaborationValue,
      participants: this.collaborationValue.participants.map((participant) => ({ ...participant })),
      requestingIds: [...this.collaborationValue.requestingIds],
      followOperator: this.followOperatorValue,
    };
  }

  /** Whether this viewer has enabled following the operator. */
  get followOperator(): boolean {
    return this.followOperatorValue;
  }

  setFollowOperator(enabled: boolean): void {
    if (enabled === this.followOperatorValue) return;
    this.followOperatorValue = enabled;
    this.events.emit("collaborationState", this.collaboration);
  }

  /** Latest real cursor in the session's display inventory. */
  get holderPosition(): CollaborationPoint | null {
    return this.holderPositionValue && { ...this.holderPositionValue };
  }

  /** Display to follow while another participant operates. */
  get followTargetDisplayId(): string | null {
    const { selfId, holderId, holderDisplayId } = this.collaborationValue;
    return this.followOperator && selfId !== null && holderId !== null && holderId !== selfId
      ? (holderDisplayId ?? null)
      : null;
  }

  /** Current cursor target when following another operator. */
  get followTarget(): CollaborationPoint | null {
    return this.followTargetDisplayId === null ? null : this.holderPosition;
  }

  /** The current user's palette index for collaboration tools. */
  get myCollaborationColorIndex(): number | null {
    return (
      this.collaborationValue.participants.find(({ id }) => id === this.collaborationValue.selfId)
        ?.colorIndex ?? null
    );
  }

  get annotationState(): AnnotationState {
    return { ...this.annotationValue };
  }

  /** The current shared ink, including any ongoing strokes. */
  get annotationSnapshot(): readonly AnnotationStroke[] {
    return this.board.snapshot();
  }

  get groupChat(): GroupChatState {
    return { ...this.chatValue, joined: this.chatValue.joined && { ...this.chatValue.joined } };
  }

  /** Resolves when the host accepts the message. Excess sends reject with rate_limited. */
  sendGroupChat(text: string): Promise<void> {
    return this.requestWithReply(this.chatReplies, (requestId) => {
      this.ensureReady();
      if (!this.chatValue.supported) throw new Error("group_chat_unavailable");
      const joined = this.chatValue.joined;
      if (!joined) throw new Error("permission_denied");
      if (new TextEncoder().encode(text).length > 64 * 1024) throw new Error("invalid_argument");
      this.transport.command({ type: "groupChat", requestId, generation: joined.generation, text });
    });
  }

  requestControl(): Promise<void> {
    return this.presenceRequest(presenceAction.request);
  }

  cancelRequest(): Promise<void> {
    return this.presenceRequest(presenceAction.cancelRequest);
  }

  giveBackControl(): Promise<void> {
    return this.presenceRequest(presenceAction.giveBack);
  }

  setControlLocked(locked: boolean): Promise<void> {
    return this.presenceRequest(locked ? presenceAction.lock : presenceAction.unlock);
  }

  answerControlRequest(participantId: string, accept: boolean): Promise<void> {
    return this.presenceRequest(accept ? presenceAction.accept : presenceAction.reject, {
      participantId,
    });
  }

  /** Sends a spectator pointer sample using display-relative fractions. */
  movePointer(point: CollaborationPoint): void {
    this.sendPresence(0, presenceAction.movePointer, { point });
  }

  hidePointer(): Promise<void> {
    return this.presenceRequest(presenceAction.hidePointer);
  }

  signal(point: CollaborationPoint): Promise<void> {
    return this.presenceRequest(presenceAction.signal, { point });
  }

  private sendPresence(requestId: number, action: number, fields: object): void {
    this.ensureReady();
    if (!this.collaborationValue.supported) throw new Error("collaboration_unavailable");
    this.transport.command({ type: "collaboration", requestId, action, ...fields });
  }

  private presenceRequest(action: number, fields: object = {}): Promise<void> {
    return this.requestWithReply(this.collaborationReplies, (requestId) =>
      this.sendPresence(requestId, action, fields),
    );
  }

  private requestWithReply(
    replies: Map<number, (error: string | null) => void>,
    send: (requestId: number) => void,
  ): Promise<void> {
    if (replies.size >= 32) return Promise.reject(new Error("rate_limited"));
    const requestId = ++this.nextCollaborationRequest;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => complete("timeout"), 10_000);
      const complete = (error: string | null) => {
        clearTimeout(timer);
        replies.delete(requestId);
        if (error) reject(new Error(error));
        else resolve();
      };
      replies.set(requestId, complete);
      try {
        send(requestId);
      } catch (error) {
        complete(asError(error).message);
      }
    });
  }

  private updateChat(state: GroupChatState, error = "group_chat_unavailable"): void {
    this.chatValue = state;
    if (!state.joined) {
      for (const complete of this.chatReplies.values()) complete(error);
    }
    this.events.emit("groupChatState", this.groupChat);
  }

  private updateAnnotation(state: AnnotationState): void {
    this.annotationValue = state;
    if (!state.supported) this.events.emit("annotationUpdate", this.board.clear());
    this.events.emit("annotationState", this.annotationState);
  }

  private clearCollaboration(error: string): void {
    for (const complete of this.collaborationReplies.values()) complete(error);
    this.updateCollaboration(emptyCollaboration);
  }

  private updateCollaboration({ holderPosition: legacy, ...state }: CollaborationState): void {
    state.holderDisplayId ??= legacy?.displayId ?? null;
    const previous = this.collaborationValue;
    const moved =
      previous.selfId !== state.selfId ||
      previous.holderId !== state.holderId ||
      previous.holderDisplayId !== state.holderDisplayId;
    const clear = moved && this.holderPositionValue !== null;
    if (clear) this.holderPositionValue = null;
    this.collaborationValue = state;
    // Older hosts may send an otherwise identical snapshot with each sample.
    if (!legacy || JSON.stringify(previous) !== JSON.stringify(state))
      this.events.emit("collaborationState", this.collaboration);
    if (clear) this.events.emit("collaborationHolderPosition", null);
    if (legacy && state.holderId !== null)
      this.updateHolderPosition({ participantId: state.holderId, point: legacy });
  }

  private updateHolderPosition({ participantId, point }: CollaborationPointer): void {
    const { selfId, holderId, holderDisplayId } = this.collaborationValue;
    if (selfId === null || holderId !== participantId || point?.displayId !== holderDisplayId)
      return;
    const previous = this.holderPositionValue;
    if (
      previous?.displayId === point?.displayId &&
      previous?.x === point?.x &&
      previous?.y === point?.y
    )
      return;
    this.holderPositionValue = point;
    this.events.emit("collaborationHolderPosition", this.holderPosition);
  }

  on<K extends keyof SessionEvents>(
    name: K,
    listener: (value: SessionEvents[K]) => void,
  ): () => void {
    const unsubscribe = this.events.on(name, listener);
    try {
      if (name === "state") listener(this.stateValue as SessionEvents[K]);
      if (name === "stats") listener(this.stats as SessionEvents[K]);
      if (name === "displays") listener(this.displays as SessionEvents[K]);
      if (name === "collaborationState") listener(this.collaboration as SessionEvents[K]);
      if (name === "collaborationHolderPosition") listener(this.holderPosition as SessionEvents[K]);
      if (name === "annotationState") listener(this.annotationState as SessionEvents[K]);
      if (name === "annotationUpdate")
        listener({ kind: "snapshot", strokes: this.annotationSnapshot } as SessionEvents[K]);
      if (name === "groupChatState") listener(this.groupChat as SessionEvents[K]);
      if (name === "closed" && this.closedValue) listener(this.closedValue as SessionEvents[K]);
    } catch (error) {
      globalThis.reportError?.(error);
    }
    return unsubscribe;
  }

  /** Displays the video and captures keyboard, pointer, wheel and committed IME text. */
  attach(canvas: HTMLCanvasElement): void {
    this.ensureReady();
    this.detach();
    this.canvas = canvas;
    this.cursorStyle = canvas.style.cursor;
    this.input = new CanvasInput(
      canvas,
      () => this.currentDisplay(),
      this.transport.usage,
      (action) => {
        try {
          this.transport.input(action);
        } catch (error) {
          this.transport.failure(asError(error));
        }
      },
    );
    this.input.setEnabled(this.grants.includes(2));
    this.paint();
  }

  /** Releases held inputs and removes listeners while retaining the connection. */
  detach(): void {
    this.input?.detach(!this.closedValue);
    this.input = undefined;
    if (this.canvas) this.canvas.style.cursor = this.cursorStyle;
    this.canvas = undefined;
  }

  selectDisplay(id: string): void {
    this.ensureReady();
    if (!this.displayList.some((display) => display.id === id)) throw new Error("Unknown display");
    this.input?.release();
    this.selected = id;
    this.video.reset();
    this.cursorVisible = false;
    this.clearPicture();
    this.transport.command({ type: "select", displayId: id });
  }

  setQuality(options: QualityOptions): void {
    this.ensureReady();
    const preset = { low: 1, balanced: 2, high: 3 }[options.preset ?? "balanced"];
    this.transport.command({
      type: "quality",
      preset,
      fps: options.targetFps ?? 0,
      bitrate: options.maxBitrateBps ?? 0,
      automatic: options.automatic ?? true,
    });
  }

  sendText(text: string): void {
    this.ensureReady();
    this.transport.input({ type: "text", text });
  }

  /** Resolves after authenticated Close/echo, or reports an abnormal timeout/disconnect. */
  close(): Promise<ClosedInfo> {
    if (!this.closeRequested && !this.closedValue) {
      this.closeRequested = true;
      this.input?.release();
      if (!this.closedValue) this.transport.close();
    }
    return this.closedPromise;
  }

  private ensureReady(): void {
    if (!this.ready || this.closedValue || this.closeRequested)
      throw new Error("Session is not ready");
  }

  private currentDisplay(): Display | undefined {
    return this.displayList.find((display) => display.id === this.selected);
  }

  private requestKeyframe(): void {
    if (this.ready && this.selected && this.grants.includes(1) && !this.closeRequested) {
      this.transport.command({ type: "keyframe", displayId: this.selected });
    }
  }

  private decoded(frame: VideoFrame, packet: VideoPacket, decodeMs: number): void {
    try {
      if (this.closedValue || !this.grants.includes(1) || packet.displayId !== this.selected)
        return;
      this.statistics.decodedFrames++;
      this.sampleDecodeMs += decodeMs;
      if (this.back.width !== frame.displayWidth || this.back.height !== frame.displayHeight) {
        this.back.width = frame.displayWidth;
        this.back.height = frame.displayHeight;
      }
      this.back.getContext("2d")?.drawImage(frame, 0, 0);
      this.paint();
    } finally {
      frame.close();
    }
  }

  private clearPicture(): void {
    this.back.getContext("2d")?.clearRect(0, 0, this.back.width, this.back.height);
    this.canvas?.getContext("2d")?.clearRect(0, 0, this.canvas.width, this.canvas.height);
  }

  private paint(): void {
    const canvas = this.canvas;
    if (!canvas || !this.grants.includes(1)) return;
    if (canvas.width !== this.back.width || canvas.height !== this.back.height) {
      canvas.width = this.back.width;
      canvas.height = this.back.height;
    }
    const context = canvas.getContext("2d");
    if (!context) throw new Error("Cannot create a canvas rendering context");
    context.drawImage(this.back, 0, 0);
    const shape = this.cursor;
    const position = this.position;
    const visible = shape && position && this.cursorVisible && position.displayId === this.selected;
    canvas.style.cursor = visible ? "none" : this.cursorStyle;
    if (!visible) return;
    const left = position.x - shape.hotspotX;
    const top = position.y - shape.hotspotY;
    const x0 = Math.max(0, left),
      y0 = Math.max(0, top);
    const width = Math.min(canvas.width, left + shape.width) - x0;
    const height = Math.min(canvas.height, top + shape.height) - y0;
    if (width <= 0 || height <= 0) return;
    const pixels = context.getImageData(x0, y0, width, height);
    const maskStart = shape.width * shape.height * 4;
    for (let y = 0; y < height; y++)
      for (let x = 0; x < width; x++) {
        const source = (y + y0 - top) * shape.width + x + x0 - left;
        const target = (y * width + x) * 4;
        const alpha = (shape.data[source * 4 + 3] ?? 0) / 255;
        for (let channel = 0; channel < 3; channel++) {
          const color = shape.data[source * 4 + channel] ?? 0;
          const background = pixels.data[target + channel] ?? 0;
          pixels.data[target + channel] = shape.data[maskStart + source]
            ? background ^ color
            : Math.round(color * alpha + background * (1 - alpha));
        }
      }
    context.putImageData(pixels, x0, y0);
  }

  /** @internal */
  _state(state: SessionState): void {
    if (this.closedValue) return;
    this.stateValue = state;
    this.events.emit("state", state);
  }

  /** @internal Called only after authentication and atomic key persistence. */
  _ready(): void {
    this.ready = true;
    this._state("ready");
    this.requestKeyframe();
  }

  /** @internal */
  _event(event: CoreEvent, data: Uint8Array): void {
    if (this.closedValue) return;
    switch (event.type) {
      case "state":
        this._state(event.state);
        break;
      case "displays": {
        this.displayList = event.displays;
        if (!this.currentDisplay()) {
          this.input?.release();
          this.selected = (
            this.displayList.find((display) => display.primary) ?? this.displayList[0]
          )?.id;
          this.video.reset();
          this.clearPicture();
          this.requestKeyframe();
        }
        this.events.emit("displays", this.displays);
        break;
      }
      case "permissions":
        this.grants = event.permissions;
        this.input?.setEnabled(this.grants.includes(2));
        if (!this.grants.includes(1)) {
          this.video.reset();
          this.clearPicture();
        }
        break;
      case "collaborationState":
        this.updateCollaboration(event.state);
        break;
      case "collaborationHolderPosition":
        this.updateHolderPosition(event.position);
        break;
      case "collaborationPointer":
        this.events.emit("collaborationPointer", event.pointer);
        break;
      case "collaborationSignal":
        this.events.emit("collaborationSignal", event.pointer);
        break;
      case "collaborationNotice":
        this.events.emit("collaborationNotice", event.notice);
        break;
      case "collaborationResult":
        this.collaborationReplies.get(event.requestId)?.(event.error);
        break;
      case "collaborationUnavailable":
        this.clearCollaboration("collaboration_unavailable");
        break;
      case "annotationState":
        this.updateAnnotation(event.state);
        break;
      case "annotationUpdate": {
        const update = this.board.apply(event.update);
        if (update) this.events.emit("annotationUpdate", update);
        break;
      }
      case "groupChatState":
        this.updateChat(
          event.state,
          event.state.supported ? "permission_denied" : "group_chat_unavailable",
        );
        break;
      case "groupChatMessage":
        if (this.chatValue.joined && event.message.sequence > this.chatValue.joined.afterSequence)
          this.events.emit("groupChatMessage", event.message);
        break;
      case "groupChatResult":
        this.chatReplies.get(event.requestId)?.(event.error);
        break;
      case "video":
        this.statistics.receivedFrames++;
        this.sampleBytes += data.length;
        if (this.ready && this.grants.includes(1) && event.displayId === this.selected)
          this.video.push(event, data);
        else this.statistics.droppedFrames++;
        break;
      case "cursorShape":
        this.cursor = { ...event, data };
        this.paint();
        break;
      case "cursorPosition":
        this.position = event;
        this.cursorVisible = true;
        this.paint();
        break;
      case "cursorHidden":
        this.cursorVisible = false;
        this.paint();
        break;
      case "rtt":
        this.statistics.rttMs = event.rttMs;
        break;
    }
  }

  /** @internal */
  _sample(now: number): void {
    if (!this.ready || this.closedValue || now - this.sampled < 500) return;
    const seconds = (now - this.sampled) / 1000;
    const frames = this.statistics.decodedFrames - this.sampleFrames;
    const dropped = this.statistics.droppedFrames - this.sampleDropped;
    this.statistics.decodeFps = frames / seconds;
    this.statistics.bitrateBps = (this.sampleBytes * 8) / seconds;
    this.statistics.meanDecodeMs = frames ? this.sampleDecodeMs / frames : 0;
    this.sampleFrames = this.statistics.decodedFrames;
    this.sampleDropped = this.statistics.droppedFrames;
    this.sampleBytes = 0;
    this.sampleDecodeMs = 0;
    this.sampled = now;
    this.events.emit("stats", this.stats);
    if (this.selected && this.grants.includes(1) && !this.closeRequested) {
      this.transport.command({
        type: "feedback",
        displayId: this.selected,
        decodeDelayUs: Math.round(this.statistics.meanDecodeMs * 1000),
        droppedFrames: dropped,
      });
    }
  }

  /** @internal */
  _closed(info: ClosedInfo): void {
    if (this.closedValue) return;
    this.closedValue = info;
    this.ready = false;
    this.video.close();
    this.clearPicture();
    this.detach();
    this.stateValue = "closed";
    this.clearCollaboration("closed");
    this.updateChat(emptyChat, "closed");
    this.updateAnnotation(emptyAnnotation);
    this.events.emit("stats", this.stats);
    this.events.emit("state", "closed");
    this.events.emit("closed", info);
    this.resolveClosed(info);
    this.events.clear();
  }
}
