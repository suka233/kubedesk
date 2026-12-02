import { describe, expect, test, vi } from "vitest";
import { ConnectionManager, type ConnectionState } from "../app/connection";
import { readRecent } from "../lib/recent";
import { type FakeSession, fakeCreateClient } from "../test/fakes";

function memoryStorage(): Storage {
  const data = new Map<string, string>();
  return {
    get length() {
      return data.size;
    },
    clear: () => data.clear(),
    getItem: (key) => data.get(key) ?? null,
    key: (index) => [...data.keys()][index] ?? null,
    removeItem: (key) => void data.delete(key),
    setItem: (key, value) => void data.set(key, value),
  };
}

function dump(storage: Storage): string {
  const out: Record<string, string | null> = {};
  for (let i = 0; i < storage.length; i++) {
    const key = storage.key(i);
    if (key) out[key] = storage.getItem(key);
  }
  return JSON.stringify(out);
}

function setup(options: Parameters<typeof fakeCreateClient>[0] = {}) {
  const fake = fakeCreateClient(options);
  const storage = memoryStorage();
  const manager = new ConnectionManager({
    server: "http://localhost:3000",
    createClient: fake.create,
    storage,
  });
  const phases: ConnectionState["phase"][] = [];
  manager.subscribe(() => phases.push(manager.getSnapshot().phase));
  return { ...fake, manager, storage, phases };
}

const sasInfo = (firstUse: boolean) => ({
  peerId: "device-web",
  name: "Office PC",
  fingerprint: "ABCD-2345",
  sas: "123456",
  firstUse,
});

describe("connection manager", () => {
  test("connects and remembers the device, but not the password", async () => {
    const { manager, connects, storage } = setup({
      script: async (options) => {
        await options.onSas?.(sasInfo(false));
      },
    });
    await manager.start({ peerId: "device-web", password: "secret" });

    const state = manager.getSnapshot();
    expect(state.phase).toBe("live");
    expect(connects[0]).toMatchObject({ peerId: "device-web", password: "secret" });
    expect(readRecent(storage)).toEqual([{ id: "device-web", name: "Office PC" }]);
    expect(dump(storage)).not.toContain("secret");
  });

  test("asks the person to compare the code on first use", async () => {
    let answer: boolean | undefined;
    const { manager } = setup({
      script: async (options) => {
        answer = (await options.onSas?.(sasInfo(true))) !== false;
      },
    });
    const started = manager.start({ peerId: "device-web", password: "" });
    await vi.waitFor(() => expect(manager.getSnapshot().phase).toBe("connecting"));
    const connecting = manager.getSnapshot();
    if (connecting.phase !== "connecting") throw new Error("unreachable");
    expect(connecting.step).toBe("verify");
    expect(connecting.verify).toMatchObject({ kind: "newDevice", sas: "123456" });

    connecting.verify?.respond(true);
    await started;
    expect(answer).toBe(true);
    expect(manager.getSnapshot().phase).toBe("live");
  });

  test("does not ask again for a device this browser already trusts", async () => {
    let answer: boolean | undefined;
    const { manager } = setup({
      script: async (options) => {
        answer = (await options.onSas?.(sasInfo(false))) !== false;
      },
    });
    await manager.start({ peerId: "device-web", password: "" });
    expect(answer).toBe(true);
    expect(manager.getSnapshot().phase).toBe("live");
  });

  test("backing out of a new device returns to the start without an error", async () => {
    const { manager } = setup({
      script: async (options) => {
        if ((await options.onSas?.(sasInfo(true))) === false) {
          throw new Error("Peer verification was cancelled");
        }
      },
    });
    const started = manager.start({ peerId: "device-web", password: "" });
    await vi.waitFor(() => expect(manager.getSnapshot().phase).toBe("connecting"));
    const state = manager.getSnapshot();
    if (state.phase === "connecting") state.verify?.respond(false);
    await started;
    expect(manager.getSnapshot()).toEqual({ phase: "idle" });
  });

  test("declining a changed key is reported as a blocked connection", async () => {
    const { manager } = setup({
      script: async (options) => {
        await options.onSas?.(sasInfo(false));
        const approved = await options.onPeerKeyChanged?.({
          peerId: "device-web",
          cached: new Uint8Array(32),
          presented: new Uint8Array(32).fill(1),
          fingerprint: "NEW1-2345",
        });
        if (!approved) throw new Error("Peer key changed and was not explicitly approved");
      },
    });
    const started = manager.start({ peerId: "device-web", password: "" });
    await vi.waitFor(() => {
      const state = manager.getSnapshot();
      expect(state.phase === "connecting" && state.verify?.kind).toBe("keyChanged");
    });
    const state = manager.getSnapshot();
    if (state.phase === "connecting") {
      expect(state.verify).toMatchObject({ fingerprint: "NEW1-2345", name: "Office PC" });
      state.verify?.respond(false);
    }
    await started;
    const failed = manager.getSnapshot();
    expect(failed.phase).toBe("failed");
    if (failed.phase === "failed") expect(failed.failure.kind).toBe("keyChangeRejected");
  });

  test("a rejected connection becomes a failure with the SDK's own wording", async () => {
    const { manager, closedCount } = setup({ failWith: new Error("authentication failed") });
    await manager.start({ peerId: "device-web", password: "nope" });
    const state = manager.getSnapshot();
    expect(state).toMatchObject({
      phase: "failed",
      peerId: "device-web",
      failure: { kind: "wrongPassword", detail: "authentication failed" },
    });
    expect(closedCount()).toBe(1);

    manager.dismiss();
    expect(manager.getSnapshot()).toEqual({ phase: "idle" });
  });

  test("the device ending the session shows as ended; the person disconnecting returns to the start", async () => {
    const remote = setup();
    await remote.manager.start({ peerId: "device-web", password: "" });
    (remote.session as FakeSession).end({ reason: "Normal", authenticated: true });
    expect(remote.manager.getSnapshot()).toMatchObject({
      phase: "failed",
      failure: { kind: "ended" },
    });

    const local = setup();
    await local.manager.start({ peerId: "device-web", password: "" });
    await local.manager.disconnect();
    expect(local.manager.getSnapshot()).toEqual({ phase: "idle" });
    expect(local.session.closeCalls).toBe(1);
  });

  test("a dropped connection is explained", async () => {
    const { manager, session } = setup();
    await manager.start({ peerId: "device-web", password: "" });
    session.end({ reason: "WebSocket ended without authenticated Close", authenticated: false });
    const state = manager.getSnapshot();
    expect(state.phase === "failed" && state.failure.kind).toBe("connectionLost");
  });

  test("cancelling while connecting closes the client and goes back", async () => {
    let release: () => void = () => {};
    const { manager, closedCount } = setup({
      script: () => new Promise<void>((resolve) => (release = resolve)),
    });
    const started = manager.start({ peerId: "device-web", password: "" });
    await vi.waitFor(() => expect(manager.getSnapshot()).toMatchObject({ step: "device" }));
    await manager.cancel();
    release();
    await started;
    expect(manager.getSnapshot()).toEqual({ phase: "idle" });
    expect(closedCount()).toBeGreaterThanOrEqual(1);
  });

  test("a second start is ignored while a connection is active", async () => {
    const { manager, connects } = setup();
    await manager.start({ peerId: "device-web", password: "" });
    await manager.start({ peerId: "another", password: "" });
    expect(connects).toHaveLength(1);
  });
});
