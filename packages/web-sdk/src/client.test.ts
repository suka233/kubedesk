// @vitest-environment jsdom
import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { KubeDeskWeb } from "./client";
import { equalBytes } from "./storage";
import type { CoreEvent, KeyStorage } from "./types";

const bus = vi.hoisted(() => ({
  cores: [] as { approved: boolean; events: CoreEvent[]; failFeed?: boolean }[],
  ports: [] as { deliver(): void }[],
  autoReady: true,
}));

vi.mock("../wasm/kd_web.js", () => ({
  default: async () => ({}),
  key_usage: () => 0,
  BrowserCore: class {
    approved = false;
    events: CoreEvent[] = [];
    failFeed = false;
    constructor() {
      bus.cores.push(this);
    }
    socket_open() {
      this.events.push({ type: "registered", id: "viewer-one" });
    }
    tick() {}
    take_output() {
      return undefined;
    }
    next_event() {
      const event = this.events.shift();
      return event
        ? { metadata: () => JSON.stringify(event), data: () => new Uint8Array(), free() {} }
        : undefined;
    }
    connect() {
      this.events.push({
        type: "peer",
        peerId: "device-one",
        name: "Device",
        sas: "123456",
        fingerprint: "example fingerprint",
        key: Array(32).fill(2),
      });
    }
    approve_peer() {
      this.approved = true;
      if (bus.autoReady) this.events.push({ type: "ready", permissions: [1, 2], codec: 2 });
    }
    feed() {
      if (this.failFeed) throw new Error("authentication failed");
    }
    command() {}
    input() {}
    close() {
      this.events.push({ type: "closed", reason: "Normal", authenticated: true });
    }
    reset_peer() {}
    free() {}
  },
}));

vi.mock("./socket", () => ({
  asError: (error: unknown) => (error instanceof Error ? error : new Error(String(error))),
  SocketPort: class {
    constructor(
      _url: string,
      open: () => void,
      receive: (bytes: Uint8Array) => void,
      failure: (error: Error) => void,
    ) {
      bus.ports.push({
        deliver: () => {
          try {
            receive(new Uint8Array());
          } catch (error) {
            failure(error as Error);
          }
        },
      });
      queueMicrotask(open);
    }
    pump() {}
    close() {}
  },
}));
vi.mock("./discovery", () => ({
  serverOrigin: () => "https://example.com",
  websocketUrl: (url: string) => url,
  discover: async () => ({ ws: "wss://example.com/kd/ws", key: new Uint8Array(32).fill(1) }),
}));
vi.mock("./video", async (original) => ({
  ...(await original<typeof import("./video")>()),
  supportedCodecs: async () => new Uint32Array([2]),
}));

class Memory implements KeyStorage {
  readonly keys = new Map<string, Uint8Array>();
  async get(key: string) {
    return this.keys.get(key);
  }
  async compareAndSet(key: string, expected: Uint8Array | undefined, value: Uint8Array) {
    if (!equalBytes(this.keys.get(key), expected)) return false;
    this.keys.set(key, new Uint8Array(value));
    return true;
  }
}
const peerKey = "peer:https://example.com:device-one";
const clients: KubeDeskWeb[] = [];
beforeEach(() => {
  bus.cores.length = 0;
  bus.ports.length = 0;
  bus.autoReady = true;
  vi.spyOn(HTMLCanvasElement.prototype, "getContext").mockReturnValue({
    clearRect() {},
  } as unknown as CanvasRenderingContext2D);
});
afterEach(async () => {
  for (const client of clients.splice(0)) await client.close();
  vi.restoreAllMocks();
});
async function client(storage: KeyStorage) {
  const created = await KubeDeskWeb.create({ server: "https://example.com", storage });
  clients.push(created);
  return created;
}

test("a first peer requires SAS handling and an unapproved changed key never starts authentication", async () => {
  const storage = new Memory();
  await expect((await client(storage)).connect({ peerId: "device-one" })).rejects.toThrow("onSas");
  expect(await storage.get(peerKey)).toBeUndefined();
  storage.keys.set(peerKey, new Uint8Array(32).fill(3));
  await expect(
    (await client(storage)).connect({ peerId: "device-one", onSas: () => true }),
  ).rejects.toThrow("not explicitly approved");
  expect(bus.cores.every((core) => !core.approved)).toBe(true);
  expect(await storage.get(peerKey)).toEqual(new Uint8Array(32).fill(3));
});

test("peer identity is committed only after successful authentication", async () => {
  bus.autoReady = false;
  const storage = new Memory(),
    created = await client(storage);
  const connecting = created.connect({
    peerId: "device-one",
    password: "wrong",
    onSas: () => true,
  });
  const rejected = expect(connecting).rejects.toThrow("authentication failed");
  await vi.waitFor(() => expect(bus.cores[0]?.approved).toBe(true));
  expect(await storage.get(peerKey)).toBeUndefined();
  const core = bus.cores[0];
  if (!core) throw new Error("Missing test core");
  core.failFeed = true;
  bus.ports[0]?.deliver();
  await rejected;
  expect(await storage.get(peerKey)).toBeUndefined();
});

test("explicit key replacement and authenticated close update storage and clean up", async () => {
  const storage = new Memory();
  storage.keys.set(peerKey, new Uint8Array(32).fill(3));
  const changed = vi.fn(() => true);
  const session = await (await client(storage)).connect({
    peerId: "device-one",
    onSas: () => true,
    onPeerKeyChanged: changed,
  });
  expect(changed).toHaveBeenCalledOnce();
  expect(await storage.get(peerKey)).toEqual(new Uint8Array(32).fill(2));
  const closed = vi.fn();
  session.on("closed", closed);
  expect(await session.close()).toEqual({ reason: "Normal", authenticated: true });
  expect(closed).toHaveBeenCalledOnce();
});

test("a concurrent peer-key change cannot be overwritten during authentication", async () => {
  const storage = new Memory();
  const created = await client(storage);
  await expect(
    created.connect({
      peerId: "device-one",
      onSas: () => {
        storage.keys.set(peerKey, new Uint8Array(32).fill(4));
        return true;
      },
    }),
  ).rejects.toThrow("another tab");
  expect(await storage.get(peerKey)).toEqual(new Uint8Array(32).fill(4));
});

test("closed listeners can reconnect without an old close timer ending the new session", async () => {
  vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
  const storage = new Memory();
  const created = await client(storage);
  try {
    const first = await created.connect({ peerId: "device-one", onSas: () => true });
    let next: ReturnType<KubeDeskWeb["connect"]> | undefined;
    first.on("closed", () => {
      next = created.connect({ peerId: "device-one" });
    });
    await first.close();
    expect(next).toBeDefined();
    const second = await next;
    expect(second?.state).toBe("ready");
    await vi.advanceTimersByTimeAsync(3000);
    expect(second?.state).toBe("ready");
  } finally {
    await created.close();
    vi.useRealTimers();
  }
});

test("closing clears the attached display and removes its keyboard surface", async () => {
  const canvas = document.createElement("canvas");
  document.body.append(canvas);
  const visible = { clearRect: vi.fn(), drawImage: vi.fn() };
  const retained = { clearRect: vi.fn(), drawImage: vi.fn() };
  vi.mocked(HTMLCanvasElement.prototype.getContext).mockImplementation(function (
    this: HTMLCanvasElement,
  ) {
    return (this === canvas ? visible : retained) as unknown as CanvasRenderingContext2D;
  });
  const session = await (await client(new Memory())).connect({
    peerId: "device-one",
    onSas: () => true,
  });
  session.attach(canvas);
  expect(document.querySelector("textarea")).not.toBeNull();
  await session.close();
  expect(visible.clearRect).toHaveBeenCalledWith(0, 0, canvas.width, canvas.height);
  expect(document.querySelector("textarea")).toBeNull();
  canvas.remove();
});

test("collaboration routes roster, motion, notices and command replies independently", async () => {
  const session = await (await client(new Memory())).connect({
    peerId: "device-one",
    onSas: () => true,
  });
  const states = vi.fn();
  const holderPositions = vi.fn();
  const pointers = vi.fn();
  const signals = vi.fn();
  const notices = vi.fn();
  session.on("collaborationState", states);
  session.on("collaborationHolderPosition", holderPositions);
  session.on("collaborationPointer", pointers);
  session.on("collaborationSignal", signals);
  session.on("collaborationNotice", notices);
  const participant = {
    id: "2",
    displayName: "Viewer",
    platform: "web",
    colorIndex: 1,
    kind: "remote",
    canInput: true,
    speaking: false,
  } as const;
  const state = {
    supported: true,
    participants: [participant],
    selfId: "1",
    holderId: "2",
    holderDisplayId: "2",
    mode: "locked",
    sinceMs: 1,
    requestingIds: [],
  } as const;
  const pointer = { participantId: "2", point: { displayId: "1", x: 0.3, y: 0.5 } };
  const holder = { participantId: "2", point: { displayId: "2", x: 0.4, y: 0.6 } };
  const core = bus.cores[0];
  core?.events.push(
    { type: "collaborationState", state },
    { type: "collaborationHolderPosition", position: holder },
    { type: "collaborationPointer", pointer },
    { type: "collaborationSignal", pointer },
    { type: "collaborationNotice", notice: { kind: "blocked", participant, action: null } },
  );
  bus.ports[0]?.deliver();
  expect(session.collaboration).toEqual({ ...state, followOperator: true });
  expect(states).toHaveBeenCalledTimes(2);
  expect(session.followTargetDisplayId).toBe("2");
  expect(session.followTarget).toEqual(holder.point);
  const moved = { ...holder, point: { ...holder.point, x: 0.7 } };
  core?.events.push({ type: "collaborationHolderPosition", position: moved });
  bus.ports[0]?.deliver();
  expect(states).toHaveBeenCalledTimes(2);
  expect(holderPositions.mock.calls.map(([value]) => value)).toEqual([
    null,
    holder.point,
    moved.point,
  ]);
  session.setFollowOperator(false);
  expect(states).toHaveBeenLastCalledWith({ ...state, followOperator: false });
  expect(session.followTargetDisplayId).toBeNull();
  expect(session.followTarget).toBeNull();
  session.setFollowOperator(true);
  expect(states).toHaveBeenLastCalledWith({ ...state, followOperator: true });
  expect(session.followTarget).toEqual(moved.point);
  expect(pointers).toHaveBeenCalledWith(pointer);
  expect(signals).toHaveBeenCalledWith(pointer);
  expect(notices.mock.calls[0]?.[0]).toMatchObject({ kind: "blocked", participant });
  const refused = expect(session.requestControl()).rejects.toThrow("permission_denied");
  core?.events.push({ type: "collaborationResult", requestId: 1, error: "permission_denied" });
  bus.ports[0]?.deliver();
  await refused;
  const accepted = expect(session.setControlLocked(true)).resolves.toBeUndefined();
  core?.events.push({ type: "collaborationResult", requestId: 2, error: null });
  bus.ports[0]?.deliver();
  await accepted;
  const withdrawn = expect(session.cancelRequest()).resolves.toBeUndefined();
  core?.events.push(
    {
      type: "collaborationState",
      state: { ...state, holderId: state.selfId },
    },
    { type: "collaborationHolderPosition", position: holder },
    { type: "collaborationResult", requestId: 3, error: null },
  );
  bus.ports[0]?.deliver();
  expect(session.followTarget).toBeNull();
  expect(holderPositions).toHaveBeenLastCalledWith(null);
  await withdrawn;
});

test("legacy collaboration snapshots feed their coordinates to the motion event", async () => {
  const session = await (await client(new Memory())).connect({
    peerId: "device-one",
    onSas: () => true,
  });
  const states = vi.fn();
  const motion = vi.fn();
  session.on("collaborationState", states);
  session.on("collaborationHolderPosition", motion);
  const state = {
    supported: true,
    participants: [],
    selfId: "1",
    holderId: "2",
    mode: "automatic",
    sinceMs: 1,
    requestingIds: [],
  } as const;
  const core = bus.cores[0];
  for (const x of [0.3, 0.4]) {
    core?.events.push({
      type: "collaborationState",
      state: { ...state, holderPosition: { displayId: "1", x, y: 0.5 } },
    });
  }
  bus.ports[0]?.deliver();
  expect(states).toHaveBeenCalledTimes(2);
  expect(session.collaboration.holderPosition).toBeUndefined();
  expect(session.followTargetDisplayId).toBe("1");
  expect(motion).toHaveBeenLastCalledWith({ displayId: "1", x: 0.4, y: 0.5 });
});

test("the web viewer reconstructs an ink snapshot and receives authored deltas", async () => {
  const session = await (await client(new Memory())).connect({
    peerId: "device-one",
    onSas: () => true,
  });
  const updates = vi.fn();
  session.on("annotationUpdate", updates);
  const style = { tool: "pen", rgba: 0x2468aaff, widthPx: 4, fadeAfterMs: 0 } as const;
  const stroke = {
    strokeId: "15",
    participantId: "8",
    displayId: "1",
    style,
    points: [{ x: 0.1, y: 0.2 }],
    endedAgoMs: null,
  };
  const core = bus.cores[0];
  core?.events.push(
    { type: "annotationState", state: { supported: true, inkInVideo: true } },
    { type: "annotationUpdate", update: { kind: "snapshotBegin" } },
    { type: "annotationUpdate", update: { kind: "snapshotStroke", stroke } },
  );
  bus.ports[0]?.deliver();
  expect(session.annotationSnapshot).toEqual([]);
  core?.events.push(
    { type: "annotationUpdate", update: { kind: "snapshotEnd" } },
    {
      type: "annotationUpdate",
      update: { kind: "points", participantId: "8", strokeId: "15", points: [{ x: 0.7, y: 0.5 }] },
    },
  );
  bus.ports[0]?.deliver();
  expect(session.annotationState.inkInVideo).toBe(true);
  expect(updates).toHaveBeenCalledWith(expect.objectContaining({ kind: "snapshot" }));
  expect(session.annotationSnapshot[0]).toMatchObject({
    participantId: "8",
    points: [
      { x: 0.1, y: 0.2 },
      { x: 0.7, y: 0.5 },
    ],
  });
  core?.events.push({
    type: "annotationUpdate",
    update: { kind: "clear", all: false, participantId: "8" },
  });
  bus.ports[0]?.deliver();
  expect(session.annotationSnapshot).toEqual([]);
});

test("web group chat ignores pre-join messages and surfaces rate-limit replies", async () => {
  const session = await (await client(new Memory())).connect({
    peerId: "device-one",
    onSas: () => true,
  });
  const received = vi.fn();
  session.on("groupChatMessage", received);
  const sender = {
    id: "0",
    displayName: "Local",
    platform: "macos",
    colorIndex: 0,
    kind: "local",
    canInput: true,
    speaking: false,
  } as const;
  const core = bus.cores[0];
  const state = {
    supported: true,
    joined: { selfId: "5", afterSequence: 6, atMs: 15, generation: 1 },
  };
  core?.events.push(
    { type: "groupChatState", state },
    { type: "groupChatMessage", message: { sequence: 6, sender, sentAtMs: 14, text: "before" } },
    { type: "groupChatMessage", message: { sequence: 7, sender, sentAtMs: 20, text: "live" } },
  );
  bus.ports[0]?.deliver();
  expect(session.groupChat).toEqual(state);
  expect(received).toHaveBeenCalledTimes(1);
  expect(received).toHaveBeenCalledWith({ sequence: 7, sender, sentAtMs: 20, text: "live" });
  const accepted = expect(session.sendGroupChat("reply")).resolves.toBeUndefined();
  const limited = expect(session.sendGroupChat("too many")).rejects.toThrow("rate_limited");
  core?.events.push(
    { type: "groupChatResult", requestId: 1, error: null },
    { type: "groupChatResult", requestId: 2, error: "rate_limited" },
  );
  bus.ports[0]?.deliver();
  await Promise.all([accepted, limited]);
});
