import type { CollaborationNotice } from "@kubedesk/web-sdk";
import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { LOCAL, person, roomState } from "../../test/collaboration";
import { MERGE_WINDOW_MS, NoticeBoard } from "./notice-board";

const alice = person("2", "Alice");
const bob = person("3", "Bob");
const carol = person("4", "Carol");
const dave = person("5", "Dave");
const state = roomState({ participants: [LOCAL, person("1", "Me"), alice, bob, carol, dave] });

const notice = (
  kind: CollaborationNotice["kind"],
  participant = alice,
  action: CollaborationNotice["action"] = null,
): CollaborationNotice => ({ kind, participant, action });

beforeEach(() => vi.useFakeTimers());
afterEach(() => vi.useRealTimers());

describe("NoticeBoard", () => {
  test("announces a join once the merge window has passed, and removes it after three seconds", () => {
    const board = new NoticeBoard();
    board.push(notice("joined"), state);
    expect(board.getSnapshot()).toEqual([]);
    vi.advanceTimersByTime(MERGE_WINDOW_MS);
    expect(board.getSnapshot().map((t) => [t.kind, t.names])).toEqual([["joined", ["Alice"]]]);
    vi.advanceTimersByTime(3000);
    expect(board.getSnapshot()).toEqual([]);
  });

  test("people who join together share one toast", () => {
    const board = new NoticeBoard();
    board.push(notice("joined", alice), state);
    vi.advanceTimersByTime(200);
    board.push(notice("joined", bob), state);
    board.push(notice("joined", carol), state);
    board.push(notice("joined", bob), state);
    vi.advanceTimersByTime(MERGE_WINDOW_MS);
    const toasts = board.getSnapshot();
    expect(toasts).toHaveLength(1);
    expect(toasts[0]?.names).toEqual(["Alice", "Bob", "Carol"]);
  });

  test("joins and leaves are kept apart", () => {
    const board = new NoticeBoard();
    board.push(notice("joined", alice), state);
    board.push(notice("left", bob), state);
    vi.advanceTimersByTime(MERGE_WINDOW_MS);
    expect(board.getSnapshot().map((t) => [t.kind, t.names])).toEqual([
      ["joined", ["Alice"]],
      ["left", ["Bob"]],
    ]);
  });

  test("never announces this viewer or the person at the computer", () => {
    const board = new NoticeBoard();
    board.push(notice("joined", person("1", "Me")), state);
    board.push(notice("left", LOCAL), state);
    vi.advanceTimersByTime(MERGE_WINDOW_MS * 2);
    expect(board.getSnapshot()).toEqual([]);
  });

  test("a blocked input is mentioned once per few seconds however often it happens", () => {
    const board = new NoticeBoard();
    for (let i = 0; i < 5; i++) board.push(notice("blocked"), state);
    expect(board.getSnapshot()).toHaveLength(1);
    vi.advanceTimersByTime(3000);
    board.push(notice("blocked"), state);
    expect(board.getSnapshot()).toHaveLength(1);
    vi.advanceTimersByTime(1500);
    expect(board.getSnapshot()).toEqual([]);
    board.push(notice("blocked"), state);
    expect(board.getSnapshot()).toHaveLength(1);
  });

  test("a blocked input says whether control is locked or the computer is in local use", () => {
    const board = new NoticeBoard();
    board.push(notice("blocked"), { ...state, mode: "locked", holderId: "2" });
    expect(board.getSnapshot()[0]).toMatchObject({ kind: "blocked", locked: true, local: false });
    vi.advanceTimersByTime(7000);
    board.push(notice("blocked", LOCAL), { ...state, mode: "local", holderId: "0" });
    expect(board.getSnapshot()[0]).toMatchObject({ kind: "blocked", locked: false, local: true });
  });

  test("a notice with a button stays longer than a plain one", () => {
    const board = new NoticeBoard();
    board.push(notice("blocked"), { ...state, mode: "locked", holderId: "2" });
    vi.advanceTimersByTime(5000);
    expect(board.getSnapshot()).toHaveLength(1);
    vi.advanceTimersByTime(1000);
    expect(board.getSnapshot()).toEqual([]);
  });

  test("a refusal and another person's shared action each get a toast; one's own does not", () => {
    const board = new NoticeBoard();
    board.push(notice("requestRejected"), state);
    board.push(notice("sharedAction", bob, "restart"), state);
    board.push(notice("sharedAction", person("1", "Me"), "restart"), state);
    expect(board.getSnapshot().map((t) => [t.kind, t.names, t.action])).toEqual([
      ["rejected", ["Alice"], null],
      ["shared", ["Bob"], "restart"],
    ]);
  });

  test("requests for control are left to the roster", () => {
    const board = new NoticeBoard();
    board.push(notice("controlRequested"), state);
    expect(board.getSnapshot()).toEqual([]);
  });

  test("at most three toasts are shown, newest last", () => {
    const board = new NoticeBoard();
    board.push(notice("sharedAction", alice, "lockScreen"), state);
    board.push(notice("sharedAction", bob, "logout"), state);
    board.push(notice("sharedAction", carol, "restart"), state);
    board.push(notice("sharedAction", dave, "restart"), state);
    expect(board.getSnapshot().map((t) => t.names[0])).toEqual(["Bob", "Carol", "Dave"]);
  });

  test("dispose cancels everything that was pending", () => {
    const board = new NoticeBoard();
    board.push(notice("joined"), state);
    board.dispose();
    vi.advanceTimersByTime(5000);
    expect(board.getSnapshot()).toEqual([]);
  });
});
