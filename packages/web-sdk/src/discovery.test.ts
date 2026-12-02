import { afterEach, expect, test, vi } from "vitest";
import { discover, serverOrigin, websocketUrl } from "./discovery";
import { equalBytes } from "./storage";
import type { KeyStorage } from "./types";

class Memory implements KeyStorage {
  readonly values = new Map<string, Uint8Array>();
  async get(key: string) {
    return this.values.get(key);
  }
  async compareAndSet(key: string, expected: Uint8Array | undefined, value: Uint8Array) {
    if (!equalBytes(this.values.get(key), expected)) return false;
    this.values.set(key, new Uint8Array(value));
    return true;
  }
}
afterEach(() => vi.unstubAllGlobals());

test("HTTPS pages cannot discover insecure servers or open insecure relay sockets", () => {
  expect(serverOrigin("example.com", "https:")).toBe("https://example.com");
  expect(() => serverOrigin("http://example.com", "https:")).toThrow("HTTPS");
  expect(() => websocketUrl("ws://example.com/kd/ws", true)).toThrow("WSS");
  expect(() => serverOrigin("https://user@example.com", "http:")).toThrow();
  expect(() => serverOrigin("https://example.com/path", "http:")).toThrow();
});

test("discovery pins the server and rejects a later key substitution", async () => {
  const memory = new Memory();
  let key = new Uint8Array(32).fill(1);
  vi.stubGlobal(
    "fetch",
    vi.fn(async () =>
      Response.json({
        version: 1,
        server_key: btoa(String.fromCharCode(...key)),
        ws: "wss://example.com/kd/ws",
      }),
    ),
  );
  expect(
    (await discover("https://example.com", memory, { server: "https://example.com" })).key,
  ).toEqual(key);
  key = new Uint8Array(32).fill(2);
  await expect(
    discover("https://example.com", memory, { server: "https://example.com" }),
  ).rejects.toThrow("key changed");
  expect(await memory.get("server:https://example.com")).toEqual(new Uint8Array(32).fill(1));
});

test("HTTP first use needs explicit verification outside loopback", async () => {
  const memory = new Memory();
  vi.stubGlobal(
    "fetch",
    vi.fn(async () =>
      Response.json({ version: 1, server_key: btoa("a".repeat(32)), ws: "ws://example.com/kd/ws" }),
    ),
  );
  await expect(
    discover("http://example.com", memory, { server: "http://example.com" }),
  ).rejects.toThrow("verification");
  expect(await memory.get("server:http://example.com")).toBeUndefined();
  await discover("http://example.com", memory, {
    server: "http://example.com",
    onServerTrust: () => true,
  });
});

test("oversized discovery is rejected before parsing or pinning", async () => {
  vi.stubGlobal(
    "fetch",
    vi.fn(async () => new Response(" ".repeat(65_537))),
  );
  await expect(
    discover("https://example.com", new Memory(), { server: "https://example.com" }),
  ).rejects.toThrow("too large");
});
