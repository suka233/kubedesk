import { indexedDB } from "fake-indexeddb";
import { afterEach, expect, test, vi } from "vitest";
import { equalBytes, IndexedDbKeyStorage, identitySeed } from "./storage";

afterEach(() => vi.unstubAllGlobals());

test("concurrent tabs create one identity and cannot overwrite a different peer key", async () => {
  vi.stubGlobal("indexedDB", indexedDB);
  const name = `keys-${crypto.randomUUID()}`;
  const first = new IndexedDbKeyStorage(name),
    second = new IndexedDbKeyStorage(name);
  try {
    const seeds = await Promise.all([identitySeed(first), identitySeed(second)]);
    expect(equalBytes(seeds[0], seeds[1])).toBe(true);
    const original = new Uint8Array(32).fill(1),
      replacement = new Uint8Array(32).fill(2);
    expect(await first.compareAndSet("peer", undefined, original)).toBe(true);
    expect(await second.compareAndSet("peer", undefined, replacement)).toBe(false);
    const outcomes = await Promise.all([
      first.compareAndSet("peer", original, replacement),
      second.compareAndSet("peer", original, new Uint8Array(32).fill(3)),
    ]);
    expect(outcomes.filter(Boolean)).toHaveLength(1);
    expect(await second.get("peer")).not.toEqual(original);
  } finally {
    await Promise.all([first.close(), second.close()]);
  }
});
