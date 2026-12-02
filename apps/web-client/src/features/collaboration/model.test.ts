import { describe, expect, test } from "vitest";
import { LOCAL, person, roomState } from "../../test/collaboration";
import { deriveView, initialOf } from "./model";

describe("deriveView", () => {
  test("a lone viewer is not a group, even with the person at the computer in the roster", () => {
    const view = deriveView(roomState({ participants: [LOCAL, person("1", "Me")] }));
    expect(view.multi).toBe(false);
  });

  test("two remote people are a group; the local user does not count", () => {
    expect(deriveView(roomState()).multi).toBe(true);
    expect(deriveView(roomState({ participants: [LOCAL, person("1", "Me")] })).multi).toBe(false);
  });

  test("an agent counts as another participant", () => {
    const view = deriveView(
      roomState({
        participants: [LOCAL, person("1", "Me"), person("9", "Helper", { kind: "agent" })],
      }),
    );
    expect(view.multi).toBe(true);
  });

  test("a peer that did not negotiate collaboration is never a group", () => {
    expect(deriveView(roomState({ supported: false })).multi).toBe(false);
  });

  test("tells whose turn it is", () => {
    expect(deriveView(roomState()).control).toEqual({ kind: "idle" });
    expect(deriveView(roomState({ mode: "automatic", holderId: "1" })).control).toEqual({
      kind: "self",
      locked: false,
    });
    expect(deriveView(roomState({ mode: "locked", holderId: "1" })).control).toEqual({
      kind: "self",
      locked: true,
    });
    const other = deriveView(roomState({ mode: "locked", holderId: "2" })).control;
    expect(other).toMatchObject({ kind: "other", locked: true });
    expect(deriveView(roomState({ mode: "local", holderId: "0" })).control).toEqual({
      kind: "local",
    });
    expect(deriveView(roomState({ mode: "automatic", holderId: "0" })).control).toEqual({
      kind: "local",
    });
  });

  test("a holder who is not in the roster any more counts as nobody", () => {
    expect(deriveView(roomState({ mode: "automatic", holderId: "7" })).control).toEqual({
      kind: "idle",
    });
  });

  test("lists this viewer first, then the operator, then the others; the local user only when active", () => {
    const state = roomState({
      participants: [LOCAL, person("2", "Alice"), person("1", "Me"), person("3", "Bob")],
      mode: "automatic",
      holderId: "3",
    });
    expect(deriveView(state).people.map((p) => p.displayName)).toEqual(["Me", "Bob", "Alice"]);
    const local = deriveView({ ...state, mode: "local", holderId: "0" });
    expect(local.people.map((p) => p.displayName)).toEqual(["Me", "Local", "Alice", "Bob"]);
  });

  test("resolves pending requests to people and spots this viewer's own", () => {
    const view = deriveView(
      roomState({ mode: "locked", holderId: "2", requestingIds: ["1", "5"] }),
    );
    expect(view.requesting.map((p) => p.displayName)).toEqual(["Me"]);
    expect(view.selfRequested).toBe(true);
  });
});

describe("initialOf", () => {
  test("takes the first letter, in upper case, also for CJK and emoji", () => {
    expect(initialOf("  alice")).toBe("A");
    expect(initialOf("小明")).toBe("小");
    expect(initialOf("😀 party")).toBe("😀");
    expect(initialOf("")).toBe("?");
  });
});
