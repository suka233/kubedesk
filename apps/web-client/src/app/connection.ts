import type { ConnectOptions, CreateOptions, WebSession } from "@kubedesk/web-sdk";
import { classifyClosed, classifyError, type Failure } from "../lib/failures";
import { rememberDevice } from "../lib/recent";

/** The part of `WebSession` this application uses; tests substitute a fake. */
export type SessionApi = Pick<
  WebSession,
  | "on"
  | "attach"
  | "detach"
  | "selectDisplay"
  | "setQuality"
  | "close"
  | "displays"
  | "permissions"
  | "stats"
  | "state"
  | "collaboration"
  | "annotationSnapshot"
  | "groupChat"
  | "sendGroupChat"
  | "requestControl"
  | "giveBackControl"
  | "cancelRequest"
  | "setFollowOperator"
  | "setControlLocked"
  | "answerControlRequest"
  | "movePointer"
  | "hidePointer"
  | "signal"
>;

/** The part of `KubeDeskWeb` this application uses. */
export interface ClientApi {
  connect(options: ConnectOptions): Promise<SessionApi>;
  close(): Promise<void>;
}

export type CreateClient = (options: CreateOptions) => Promise<ClientApi>;

export type ConnectStep = "server" | "device" | "verify" | "auth";

/** A question the person must answer before the connection may continue. */
export interface VerifyRequest {
  /** `newDevice`: compare the code on first use. `keyChanged`: the stored key no longer matches. */
  kind: "newDevice" | "keyChanged";
  peerId: string;
  name: string;
  sas: string;
  fingerprint: string;
  respond(approved: boolean): void;
}

export type ConnectionState =
  | { phase: "idle" }
  | {
      phase: "connecting";
      peerId: string;
      step: ConnectStep;
      verify: VerifyRequest | null;
      /** `Date.now()` when the SDK gives up on the attempt. */
      deadline: number;
    }
  | {
      phase: "live";
      peerId: string;
      deviceName: string;
      session: SessionApi;
      sas: string;
      fingerprint: string;
      firstUse: boolean;
    }
  | { phase: "failed"; peerId: string; failure: Failure; guest?: boolean };

/** How long the SDK waits for a connection (including the person's answers) before failing. */
export const CONNECT_DEADLINE_MS = 60_000;

export interface ManagerOptions {
  server: string;
  createClient: CreateClient;
  storage?: Storage | null;
  now?: () => number;
}

/**
 * Owns the single client and session this page can have. It is a plain object so that the router
 * guard and React can both read it; React subscribes through `useSyncExternalStore`.
 */
export class ConnectionManager {
  private snapshot: ConnectionState = { phase: "idle" };
  private readonly listeners = new Set<() => void>();
  private client: ClientApi | undefined;
  private attempt = 0;
  private cancelled = false;
  private userClosing = false;
  private pendingVerify: VerifyRequest | null = null;

  constructor(private readonly options: ManagerOptions) {}

  subscribe = (listener: () => void) => {
    this.listeners.add(listener);
    return () => {
      this.listeners.delete(listener);
    };
  };

  getSnapshot = (): ConnectionState => this.snapshot;

  private set(next: ConnectionState): void {
    this.snapshot = next;
    for (const listener of this.listeners) listener();
  }

  private patchConnecting(patch: Partial<Extract<ConnectionState, { phase: "connecting" }>>): void {
    if (this.snapshot.phase === "connecting") this.set({ ...this.snapshot, ...patch });
  }

  /** Starts a connection. Ignored while another attempt or session is active. */
  async start(request: { peerId: string; password: string; connectCode?: string }): Promise<void> {
    if (this.snapshot.phase === "connecting" || this.snapshot.phase === "live") return;
    const { peerId, password, connectCode } = request;
    const guest = connectCode !== undefined;
    const attempt = ++this.attempt;
    this.cancelled = false;
    this.userClosing = false;
    const now = this.options.now ?? Date.now;
    this.set({
      phase: "connecting",
      peerId,
      step: "server",
      verify: null,
      deadline: now() + CONNECT_DEADLINE_MS,
    });
    let client: ClientApi | undefined;
    try {
      client = await this.options.createClient({ server: this.options.server });
      this.client = client;
      if (this.cancelled || attempt !== this.attempt) {
        await client.close();
        return;
      }
      this.patchConnecting({ step: "device" });
      let known: { name: string; sas: string; fingerprint: string; firstUse: boolean } | undefined;
      const session = await client.connect({
        peerId,
        password,
        ...(guest ? { connectCode } : {}),
        onSas: (info) => {
          known = {
            name: info.name,
            sas: info.sas,
            fingerprint: info.fingerprint,
            firstUse: info.firstUse,
          };
          // A device this browser already trusts has nothing new to compare.
          if (!info.firstUse) {
            this.patchConnecting({ step: "auth" });
            return true;
          }
          return this.ask({
            kind: "newDevice",
            peerId: info.peerId,
            name: info.name,
            sas: info.sas,
            fingerprint: info.fingerprint,
          });
        },
        onPeerKeyChanged: (info) =>
          this.ask({
            kind: "keyChanged",
            peerId: info.peerId,
            name: known?.name ?? info.peerId,
            sas: known?.sas ?? "",
            fingerprint: info.fingerprint,
          }),
      });
      if (this.cancelled || attempt !== this.attempt) {
        await client.close();
        return;
      }
      const details = known ?? { name: peerId, sas: "", fingerprint: "", firstUse: false };
      const deviceName = details.name || peerId;
      if (!guest) rememberDevice({ id: peerId, name: deviceName }, this.options.storage);
      this.set({
        phase: "live",
        peerId,
        deviceName,
        session,
        sas: details.sas,
        fingerprint: details.fingerprint,
        firstUse: details.firstUse,
      });
      session.on("closed", (info) => this.sessionClosed(attempt, peerId, info));
    } catch (error) {
      if (attempt !== this.attempt) return;
      void client?.close().catch(() => {});
      this.client = undefined;
      if (this.cancelled) this.set({ phase: "idle" });
      else {
        const errorInfo = classifyError(error);
        const failure: Failure =
          guest && errorInfo.detail.endsWith("connection was rejected")
            ? { kind: "guestInvalid", detail: "" }
            : errorInfo;
        this.set({ phase: "failed", peerId, ...(guest ? { guest } : {}), failure });
      }
    }
  }

  private ask(request: Omit<VerifyRequest, "respond">): Promise<boolean> {
    return new Promise<boolean>((resolve) => {
      const verify: VerifyRequest = {
        ...request,
        respond: (approved) => {
          if (this.pendingVerify !== verify) return;
          this.pendingVerify = null;
          // Declining a new device is simply backing out; declining a changed key is a finding.
          if (!approved && request.kind === "newDevice") this.cancelled = true;
          this.patchConnecting({ step: "auth", verify: null });
          resolve(approved);
        },
      };
      this.pendingVerify = verify;
      this.patchConnecting({ step: "verify", verify });
    });
  }

  private sessionClosed(
    attempt: number,
    peerId: string,
    info: { reason: string; authenticated: boolean },
  ): void {
    if (attempt !== this.attempt) return;
    const client = this.client;
    this.client = undefined;
    void client?.close().catch(() => {});
    if (this.userClosing) this.set({ phase: "idle" });
    else this.set({ phase: "failed", peerId, failure: classifyClosed(info) });
  }

  /** Abandons an attempt that is still connecting. */
  async cancel(): Promise<void> {
    if (this.snapshot.phase !== "connecting") return;
    this.cancelled = true;
    this.pendingVerify?.respond(false);
    this.set({ phase: "idle" });
    const client = this.client;
    this.client = undefined;
    await client?.close().catch(() => {});
  }

  /** Ends a live session at the person's request. */
  async disconnect(): Promise<void> {
    const state = this.snapshot;
    if (state.phase !== "live") return;
    this.userClosing = true;
    try {
      await state.session.close();
    } finally {
      const client = this.client;
      this.client = undefined;
      await client?.close().catch(() => {});
      this.set({ phase: "idle" });
    }
  }

  /** Leaves the failure screen. */
  dismiss(): void {
    if (this.snapshot.phase === "failed") this.set({ phase: "idle" });
  }
}
