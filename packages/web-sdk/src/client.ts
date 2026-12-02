import init, { BrowserCore, key_usage } from "../wasm/kd_web.js";
import { discover, serverOrigin, websocketUrl } from "./discovery";
import { WebSession } from "./session";
import { asError, SocketPort } from "./socket";
import { equalBytes, IndexedDbKeyStorage, identitySeed } from "./storage";
import type { ConnectOptions, CoreEvent, CreateOptions, KeyStorage } from "./types";
import { supportedCodecs } from "./video";

let wasmReady: Promise<unknown> | undefined;

/** Loads the bundled WASM asset. Normal applications call create instead. */
export async function initializeWasm(): Promise<void> {
  wasmReady ??= init();
  await wasmReady;
}

interface Deferred<T> {
  promise: Promise<T>;
  resolve(value: T): void;
  reject(error: Error): void;
}
function deferred<T>(): Deferred<T> {
  let resolve!: (value: T) => void;
  let reject!: (error: Error) => void;
  const promise = new Promise<T>((yes, no) => {
    resolve = yes;
    reject = no;
  });
  // A synchronous setup failure can reject before its caller reaches await.
  void promise.catch(() => {});
  return { promise, resolve, reject };
}

/** Browser controller using WebSocket, the shared Rust session core and WebCodecs. */
export class KubeDeskWeb {
  private readonly ports = new Map<number, SocketPort>();
  private readonly registered = deferred<void>();
  private readonly timer: ReturnType<typeof setInterval>;
  private readonly createTimeout: ReturnType<typeof setTimeout>;
  private connectTimeout: ReturnType<typeof setTimeout> | undefined;
  private closeTimeout: ReturnType<typeof setTimeout> | undefined;
  private sampled = 0;
  private pumping = false;
  private disposed = false;
  private connecting = false;
  private session: WebSession | undefined;
  private pending: Deferred<WebSession> | undefined;
  private connectOptions: ConnectOptions | undefined;
  private peerStorageKey = "";
  private cachedPeer: Uint8Array | undefined;
  private presentedPeer: Uint8Array | undefined;

  private constructor(
    private readonly core: BrowserCore,
    private readonly origin: string,
    private readonly storage: KeyStorage,
    private readonly codecs: Uint32Array,
    private readonly ownedStorage: IndexedDbKeyStorage | undefined,
  ) {
    this.timer = setInterval(() => this.guard(() => this.pump(true)), 20);
    this.createTimeout = setTimeout(
      () => this.fail(new Error("Server registration timed out")),
      15_000,
    );
  }

  static async create(options: CreateOptions): Promise<KubeDeskWeb> {
    const origin = serverOrigin(options.server);
    const owned = options.storage ? undefined : new IndexedDbKeyStorage();
    const storage = options.storage ?? (owned as IndexedDbKeyStorage);
    let client: KubeDeskWeb | undefined;
    let seed: Uint8Array | undefined;
    try {
      const [info, codecs] = await Promise.all([
        discover(origin, storage, options),
        supportedCodecs(),
        initializeWasm(),
      ]);
      seed = await identitySeed(storage);
      client = new KubeDeskWeb(new BrowserCore(seed, info.key), origin, storage, codecs, owned);
      seed.fill(0);
      client.open(0, info.ws);
      await client.registered.promise;
      return client;
    } catch (error) {
      seed?.fill(0);
      if (client) client.fail(asError(error));
      else if (owned) await owned.close().catch(() => {});
      throw asError(error);
    }
  }

  async connect(options: ConnectOptions): Promise<WebSession> {
    if (this.disposed) throw new Error("Client is closed");
    if (this.connecting || this.session)
      throw new Error("This client already has an active session");
    this.connecting = true;
    try {
      const { password: secret, connectCode, accountDisplayName, ...callbacks } = options;
      const peerId = options.peerId.toLowerCase();
      this.peerStorageKey = `peer:${this.origin}:${peerId}`;
      this.cachedPeer = await this.storage.get(this.peerStorageKey);
      if (this.disposed) throw new Error("Client is closed");
      this.connectOptions = callbacks;
      this.presentedPeer = undefined;
      const pending = deferred<WebSession>();
      this.pending = pending;
      this.session = new WebSession({
        input: (action) => {
          try {
            this.core.input(JSON.stringify(action));
            this.pump();
          } catch (error) {
            this.fail(asError(error));
            throw asError(error);
          }
        },
        command: (action) => {
          this.core.command(JSON.stringify(action));
          this.pump();
        },
        close: () => {
          this.closeTimeout = setTimeout(
            () => this.finish({ reason: "Close acknowledgement timed out", authenticated: false }),
            2500,
          );
          this.guard(() => {
            this.core.close();
            this.pump();
          });
        },
        usage: key_usage,
        failure: (error) => this.fail(error),
      });
      this.connectTimeout = setTimeout(
        () => this.fail(new Error("Connection or peer approval timed out")),
        60_000,
      );
      const password = new TextEncoder().encode(secret ?? "");
      try {
        this.core.connect(
          peerId,
          password,
          this.codecs,
          options.passwordKind === "oneTime" ? 1 : options.passwordKind === "fixed" ? 2 : 0,
          connectCode,
          accountDisplayName,
        );
      } finally {
        password.fill(0);
      }
      this.pump();
      return await pending.promise;
    } catch (error) {
      this.fail(asError(error));
      throw asError(error);
    } finally {
      this.connecting = false;
    }
  }

  private open(id: number, url: string): void {
    const secure = this.origin.startsWith("https:") || globalThis.location?.protocol === "https:";
    const port = new SocketPort(
      websocketUrl(url, secure),
      () => {
        this.core.tick(Math.floor(performance.now() * 1000));
        this.core.socket_open(id);
        this.pump();
      },
      (bytes) => {
        if (this.disposed) return;
        this.core.tick(Math.floor(performance.now() * 1000));
        this.core.feed(id, bytes);
        this.pump();
      },
      (error) => this.fail(error),
    );
    this.ports.set(id, port);
  }

  private pump(tick = false): void {
    if (this.disposed || this.pumping) return;
    this.pumping = true;
    try {
      const now = performance.now();
      if (tick && now - this.sampled >= 250) {
        this.sampled = now;
        this.core.tick(Math.floor(now * 1000));
        this.session?._sample(now);
      }
      for (const [id, port] of this.ports) port.pump(() => this.core.take_output(id), now);
      for (let event = this.core.next_event(); event; event = this.core.next_event()) {
        let metadata: CoreEvent;
        let data: Uint8Array;
        try {
          metadata = JSON.parse(event.metadata()) as CoreEvent;
          data = event.data();
        } finally {
          event.free();
        }
        void this.handle(metadata, data).catch((error: unknown) => this.fail(asError(error)));
        if (this.disposed) break;
      }
    } finally {
      this.pumping = false;
    }
  }

  private async handle(event: CoreEvent, data: Uint8Array): Promise<void> {
    if (this.disposed) return;
    switch (event.type) {
      case "registered":
        clearTimeout(this.createTimeout);
        this.registered.resolve();
        break;
      case "relay":
        this.open(1, event.url);
        break;
      case "peer": {
        const session = this.session;
        const options = this.connectOptions;
        if (!session || !options) throw new Error("Unexpected authenticated peer");
        session._state("authenticating");
        const presented = new Uint8Array(event.key);
        const changed = this.cachedPeer !== undefined && !equalBytes(this.cachedPeer, presented);
        const firstUse = this.cachedPeer === undefined;
        if (firstUse && !options.onSas)
          throw new Error("First connection requires an onSas callback");
        if (
          (await options.onSas?.({
            peerId: event.peerId,
            name: event.name,
            fingerprint: event.fingerprint,
            sas: event.sas,
            firstUse,
          })) === false
        ) {
          throw new Error("Peer verification was cancelled");
        }
        if (
          changed &&
          !(await options.onPeerKeyChanged?.({
            peerId: event.peerId,
            cached: new Uint8Array(this.cachedPeer as Uint8Array),
            presented: new Uint8Array(presented),
            fingerprint: event.fingerprint,
          }))
        ) {
          throw new Error("Peer key changed and was not explicitly approved");
        }
        if (this.disposed || this.session !== session) return;
        this.presentedPeer = presented;
        this.core.approve_peer(true);
        this.pump();
        break;
      }
      case "ready": {
        const session = this.session;
        const key = this.presentedPeer;
        if (!key || !session) throw new Error("Missing authenticated peer identity");
        session._event({ type: "permissions", permissions: event.permissions }, new Uint8Array());
        if (
          !(await this.storage.compareAndSet(this.peerStorageKey, this.cachedPeer, key)) &&
          !equalBytes(await this.storage.get(this.peerStorageKey), key)
        ) {
          throw new Error("Peer key changed in another tab during authentication");
        }
        if (this.disposed || this.session !== session) return;
        session._ready();
        clearTimeout(this.connectTimeout);
        this.pending?.resolve(session);
        this.pending = undefined;
        this.connectOptions = undefined;
        break;
      }
      case "closed":
        this.finish({ reason: event.reason, authenticated: event.authenticated });
        break;
      default:
        this.session?._event(event, data);
    }
  }

  private guard(action: () => void): void {
    try {
      action();
    } catch (error) {
      this.fail(asError(error));
    }
  }

  private finish(info: { reason: string; authenticated: boolean }): void {
    clearTimeout(this.connectTimeout);
    clearTimeout(this.closeTimeout);
    this.pending?.reject(new Error(info.reason));
    this.pending = undefined;
    const session = this.session;
    this.session = undefined;
    this.ports.get(1)?.close();
    this.ports.delete(1);
    this.connectOptions = undefined;
    this.presentedPeer = undefined;
    if (!this.disposed) this.core.reset_peer();
    session?._closed(info);
  }

  private fail(error: Error): void {
    if (this.disposed) return;
    this.registered.reject(error);
    this.finish({ reason: error.message, authenticated: false });
    this.dispose();
  }

  private dispose(): void {
    if (this.disposed) return;
    this.disposed = true;
    clearInterval(this.timer);
    clearTimeout(this.createTimeout);
    clearTimeout(this.connectTimeout);
    clearTimeout(this.closeTimeout);
    for (const port of this.ports.values()) port.close();
    this.ports.clear();
    this.core.free();
    void this.ownedStorage?.close().catch(() => {});
  }

  /** Closes the active session and releases sockets, timers, WASM and owned storage. */
  async close(): Promise<void> {
    if (this.disposed) return;
    if (this.session) await this.session.close();
    this.dispose();
  }
}
