import { expect, test, vi } from "vitest";
import { Events } from "./events";

test("dispatch preserves order and unsubscribe does not alter an in-flight event", () => {
  const events = new Events<{ state: string }>();
  const received: string[] = [];
  const unsubscribe = events.on("state", (state) => received.push(`first:${state}`));
  events.on("state", (state) => {
    unsubscribe();
    received.push(`second:${state}`);
  });
  events.emit("state", "ready");
  events.emit("state", "closed");
  expect(received).toEqual(["first:ready", "second:ready", "second:closed"]);
  events.clear();
  events.emit("state", "ignored");
  expect(received).toHaveLength(3);
});

test("a listener exception does not disconnect the protocol dispatcher", () => {
  const report = vi.fn();
  vi.stubGlobal("reportError", report);
  try {
    const events = new Events<{ stats: number }>();
    const received = vi.fn();
    events.on("stats", () => {
      throw new Error("consumer failure");
    });
    events.on("stats", received);
    events.emit("stats", 42);
    expect(received).toHaveBeenCalledWith(42);
    expect(report).toHaveBeenCalledOnce();
  } finally {
    vi.unstubAllGlobals();
  }
});
