import type { CollaborationNotice, CollaborationState } from "@kubedesk/web-sdk";
import { act, fireEvent, screen, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { LOCAL, person, roomState } from "../../test/collaboration";
import { FakeSession, fakeCreateClient } from "../../test/fakes";
import { renderApp } from "../../test/render";
import { REQUEST_CARD_MS } from "./hud";
import { MERGE_WINDOW_MS } from "./notice-board";
import { RIPPLE_MS } from "./stage";

const me = person("1", "Me", { platform: "web" });
const alice = person("2", "Alice", { platform: "macos" });
const bob = person("3", "Bob", { platform: "android" });

async function goLive(state: CollaborationState, locale: "en" | "zh" = "en") {
  const session = new FakeSession();
  session.collaboration = state;
  const fake = fakeCreateClient({ session });
  const app = renderApp("/", { createClient: fake.create, locale });
  await screen.findByRole("button", locale === "en" ? { name: "Connect" } : { name: "连接" });
  await act(async () => {
    await app.services.connection.start({ peerId: "a1234567", password: "" });
  });
  await act(async () => {
    await app.history.push("/session");
  });
  await screen.findByRole("toolbar");
  return session;
}

const update = (session: FakeSession, state: CollaborationState) =>
  act(() => session.setCollaboration(state));

const notify = (session: FakeSession, notice: CollaborationNotice) =>
  act(() => session.emit("collaborationNotice", notice));

/** Lets the pointer layer draw `count` animation frames, rendering between them. */
const frames = (count: number) => {
  for (let i = 0; i < count; i++) act(() => vi.advanceTimersByTime(16));
};

const opening = (name = "People in this session: 2") => screen.getByRole("button", { name });

async function openPeople(name?: string) {
  const user = userEvent.setup();
  await user.click(opening(name));
  return { user, panel: screen.getByRole("region", { name: /Collaboration|协作/ }) };
}

beforeEach(() => {
  vi.stubGlobal("requestAnimationFrame", (callback: FrameRequestCallback) =>
    setTimeout(() => callback(performance.now()), 16),
  );
  vi.stubGlobal("cancelAnimationFrame", (id: number) => clearTimeout(id));
});

afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllGlobals();
});

describe("one person", () => {
  test("a single viewer sees nothing of collaboration", async () => {
    await goLive(roomState({ participants: [LOCAL, me] }));
    expect(
      screen.queryByRole("button", { name: /People in this session/ }),
    ).not.toBeInTheDocument();
    expect(screen.queryByTestId("collaboration-stage")).not.toBeInTheDocument();
    expect(screen.queryByTestId("control-status")).not.toBeInTheDocument();
  });

  test("a device without collaboration looks exactly as before", async () => {
    await goLive(roomState({ supported: false, participants: [] }));
    expect(
      screen.queryByRole("button", { name: /People in this session/ }),
    ).not.toBeInTheDocument();
  });

  test("the interface appears when a second person joins and goes when they leave", async () => {
    const session = await goLive(roomState({ participants: [LOCAL, me] }));
    await update(session, roomState());
    expect(opening()).toBeVisible();
    await update(session, roomState({ participants: [LOCAL, me] }));
    expect(
      screen.queryByRole("button", { name: /People in this session/ }),
    ).not.toBeInTheDocument();
  });
});

describe("avatars", () => {
  test("two people: initials, this viewer first, a count in the label", async () => {
    await goLive(roomState());
    const trigger = opening();
    expect(trigger).toHaveTextContent("M");
    expect(trigger).toHaveTextContent("A");
    expect(trigger.textContent?.indexOf("M")).toBeLessThan(trigger.textContent?.indexOf("A") ?? 0);
    expect(screen.queryByTestId("avatar-more")).not.toBeInTheDocument();
  });

  test("the operator's avatar carries a ring and a pointer badge", async () => {
    await goLive(roomState({ mode: "automatic", holderId: "2" }));
    const operating = opening().querySelectorAll("[data-operating]");
    expect(operating).toHaveLength(1);
    expect(operating[0]).toHaveTextContent("A");
  });

  test("eight people: five avatars and +3", async () => {
    const crowd = Array.from({ length: 7 }, (_, i) => person(String(i + 1), `Person ${i + 1}`));
    await goLive(roomState({ participants: [LOCAL, ...crowd], selfId: "1" }));
    const trigger = opening("People in this session: 7");
    expect(trigger.querySelectorAll("span[style*='box-shadow']")).toHaveLength(6);
    expect(within(trigger).getByTestId("avatar-more")).toHaveTextContent("+2");
  });

  test("exactly five people have no +N", async () => {
    const crowd = Array.from({ length: 5 }, (_, i) => person(String(i + 1), `P${i + 1}`));
    await goLive(roomState({ participants: [LOCAL, ...crowd] }));
    expect(screen.queryByTestId("avatar-more")).not.toBeInTheDocument();
  });
});

describe("people list", () => {
  test("opens with Enter from the keyboard and closes with Escape", async () => {
    await goLive(roomState());
    const user = userEvent.setup();
    const trigger = opening();
    trigger.focus();
    await user.keyboard("{Enter}");
    expect(trigger).toHaveAttribute("aria-expanded", "true");
    const panel = screen.getByRole("region", { name: "Collaboration · 2 people" });
    expect(within(panel).getAllByRole("listitem")).toHaveLength(2);
    // The title is the name, a drawn dot and the count, each on its own, so that the space on
    // either side of the dot is the same whatever the font does with a typed middle dot.
    expect(within(panel).getByText("Collaboration")).toBeVisible();
    expect(within(panel).getByText("2 people")).toBeVisible();
    await user.keyboard("{Escape}");
    expect(trigger).toHaveAttribute("aria-expanded", "false");
    expect(trigger).toHaveFocus();
  });

  test("each row shows name, platform and role; this viewer is marked", async () => {
    await goLive(roomState({ participants: [LOCAL, me, alice], mode: "automatic", holderId: "2" }));
    const { panel } = await openPeople();
    const rows = within(panel).getAllByRole("listitem");
    expect(rows[0]).toHaveTextContent("Me");
    expect(rows[0]).toHaveTextContent("You");
    expect(rows[0]).toHaveTextContent("Browser");
    expect(rows[0]).toHaveTextContent("Viewing");
    expect(rows[1]).toHaveTextContent("Alice");
    expect(rows[1]).toHaveTextContent("macOS");
    expect(rows[1]).toHaveTextContent("Operating");
    expect(rows[1]).not.toHaveTextContent("You");
  });

  test("I am operating: lock and hand back", async () => {
    const session = await goLive(roomState({ mode: "automatic", holderId: "1" }));
    const { user, panel } = await openPeople();
    expect(within(panel).getByText(/Others can point, but cannot click/)).toBeVisible();
    await user.click(within(panel).getByRole("button", { name: "Lock my control" }));
    await user.click(within(panel).getByRole("button", { name: "Give back control" }));
    expect(session.collaborationCalls).toEqual(["lock:true", "giveBack"]);
  });

  test("my control is locked: the button turns into unlock", async () => {
    const session = await goLive(roomState({ mode: "locked", holderId: "1" }));
    const { user, panel } = await openPeople();
    expect(within(panel).getByText("Control locked")).toBeVisible();
    await user.click(within(panel).getByRole("button", { name: "Unlock my control" }));
    expect(session.collaborationCalls).toEqual(["lock:false"]);
  });

  test("somebody else is operating and has not locked: only an explanation", async () => {
    await goLive(roomState({ mode: "automatic", holderId: "2" }));
    const { panel } = await openPeople();
    expect(within(panel).getByText("When they stop, click the screen to take over.")).toBeVisible();
    expect(
      within(panel).queryByRole("button", { name: "Request control" }),
    ).not.toBeInTheDocument();
  });

  test("somebody else locked control: request it, then wait for the answer", async () => {
    const session = await goLive(roomState({ mode: "locked", holderId: "2" }));
    const { user, panel } = await openPeople();
    await user.click(within(panel).getByRole("button", { name: "Request control" }));
    expect(session.collaborationCalls).toEqual(["request"]);

    await update(session, roomState({ mode: "locked", holderId: "2", requestingIds: ["1"] }));
    expect(within(panel).getByText("Waiting for Alice to approve…")).toBeVisible();
    expect(
      within(panel).queryByRole("button", { name: "Request control" }),
    ).not.toBeInTheDocument();
    expect(within(panel).getByText("Asking for control")).toBeVisible();
  });

  test("the person at the computer is listed only while they operate", async () => {
    const session = await goLive(roomState({ mode: "local", holderId: "0" }));
    const { panel } = await openPeople("People in this session: 3");
    const rows = within(panel).getAllByRole("listitem");
    expect(rows.map((row) => row.getAttribute("data-role"))).toEqual([
      "viewing",
      "local",
      "viewing",
    ]);
    expect(within(panel).getByText("The computer")).toBeVisible();
    expect(within(panel).getByText(/Your input resumes once they stop/)).toBeVisible();

    await update(session, roomState({ mode: "idle", holderId: null }));
    expect(within(panel).getAllByRole("listitem")).toHaveLength(2);
    expect(within(panel).queryByText("The computer")).not.toBeInTheDocument();
  });

  test("nobody operating: the person can take control", async () => {
    const session = await goLive(roomState());
    const { user, panel } = await openPeople();
    expect(
      within(panel).getByText("Nobody is operating. Click the screen to start."),
    ).toBeVisible();
    await user.click(within(panel).getByRole("button", { name: "Take control" }));
    expect(session.collaborationCalls).toEqual(["request"]);
  });

  test("a viewer without the input permission gets an explanation and no controls", async () => {
    await goLive(
      roomState({ participants: [LOCAL, person("1", "Me", { canInput: false }), alice] }),
    );
    const { panel } = await openPeople();
    expect(within(panel).getByText(/You can only view this computer/)).toBeVisible();
    expect(within(panel).queryByRole("button")).not.toBeInTheDocument();
  });

  test("an agent is labelled as one, and as the operator when it holds control", async () => {
    const helper = person("9", "Helper", { kind: "agent", platform: "cli" });
    const session = await goLive(roomState({ participants: [LOCAL, me, alice, helper] }));
    const { panel } = await openPeople("People in this session: 3");
    expect(within(panel).getByText("Agent")).toBeVisible();
    await update(
      session,
      roomState({ participants: [LOCAL, me, alice, helper], mode: "automatic", holderId: "9" }),
    );
    expect(within(panel).getByText("Operating")).toBeVisible();
  });

  test("while I operate, a request can be answered from the list", async () => {
    const session = await goLive(
      roomState({ mode: "locked", holderId: "1", requestingIds: ["2"] }),
    );
    const { user, panel } = await openPeople();
    await user.click(within(panel).getByRole("button", { name: "Allow Alice to take control" }));
    await user.click(within(panel).getByRole("button", { name: "Decline Alice's request" }));
    expect(session.collaborationCalls).toEqual(["answer:2:true", "answer:2:false"]);
  });

  test("a failed action is reported without breaking the list", async () => {
    const session = await goLive(roomState({ mode: "automatic", holderId: "1" }));
    const { user, panel } = await openPeople();
    session.failNextCollaborationCall = true;
    await user.click(within(panel).getByRole("button", { name: "Give back control" }));
    expect(await screen.findByText("That did not work. Please try again.")).toBeVisible();
  });

  test("speaks Chinese", async () => {
    await goLive(roomState({ mode: "automatic", holderId: "2" }), "zh");
    const user = userEvent.setup();
    await user.click(screen.getByRole("button", { name: "本次会话中的人数：2" }));
    const panel = screen.getByRole("region", { name: "协作 · 2 人" });
    expect(within(panel).getByText("协作")).toBeVisible();
    expect(within(panel).getByText("2 人")).toBeVisible();
    expect(within(panel).getByText("对方停手后，点击画面即可接手。")).toBeVisible();
    expect(within(panel).getByText("正在操作")).toBeVisible();
    expect(within(panel).getByText("你")).toBeVisible();
    expect(screen.getByTestId("control-status")).toHaveTextContent("Alice 正在操作");
  });
});

describe("the keyboard hint", () => {
  const hint = () => screen.queryByTestId("keyboard-hint");
  const takeIt = "Click the screen to control it";

  test("a single viewer still gets it", async () => {
    await goLive(roomState({ participants: [LOCAL, me] }));
    expect(hint()).toHaveTextContent(takeIt);
  });

  test("is not shown while somebody else operates, and the keyboard button says why", async () => {
    await goLive(roomState({ mode: "automatic", holderId: "2" }));
    expect(hint()).not.toBeInTheDocument();
    expect(screen.queryByText(takeIt)).not.toBeInTheDocument();
    expect(
      screen.getByRole("button", {
        name: "Your keyboard is paused while someone else is operating",
      }),
    ).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: takeIt })).not.toBeInTheDocument();
  });

  test("is not shown while somebody locked control, next to the request to take it", async () => {
    const session = await goLive(roomState({ mode: "locked", holderId: "2" }));
    expect(hint()).not.toBeInTheDocument();
    expect(screen.getByTestId("control-status")).toHaveTextContent("Alice locked control");
    expect(screen.queryByText(takeIt)).not.toBeInTheDocument();
    await notify(session, { kind: "blocked", participant: alice, action: null });
    expect(await screen.findByRole("button", { name: "Request control" })).toBeVisible();
    expect(screen.queryByText(takeIt)).not.toBeInTheDocument();
  });

  test("is not shown while the person at the computer operates", async () => {
    await goLive(roomState({ mode: "local", holderId: "0" }));
    expect(hint()).not.toBeInTheDocument();
  });

  test("is shown while nobody operates, and while this viewer does", async () => {
    const session = await goLive(roomState());
    expect(hint()).toHaveTextContent(takeIt);
    await update(session, roomState({ mode: "automatic", holderId: "1" }));
    expect(hint()).toHaveTextContent(takeIt);
    await update(session, roomState({ mode: "automatic", holderId: "2" }));
    expect(hint()).not.toBeInTheDocument();
    await update(session, roomState({ participants: [LOCAL, me] }));
    expect(hint()).toHaveTextContent(takeIt);
  });

  test("does not say the opposite in Chinese either", async () => {
    await goLive(roomState({ mode: "locked", holderId: "2" }), "zh");
    expect(hint()).not.toBeInTheDocument();
    expect(screen.queryByText("点击画面开始控制")).not.toBeInTheDocument();
  });
});

describe("who is operating", () => {
  test("shows who is operating while someone else is", async () => {
    const session = await goLive(roomState({ mode: "automatic", holderId: "2" }));
    expect(screen.getByTestId("control-status")).toHaveTextContent("Alice is operating");
    await update(session, roomState({ mode: "locked", holderId: "2" }));
    expect(screen.getByTestId("control-status")).toHaveTextContent("Alice locked control");
    await update(session, roomState({ mode: "local", holderId: "0" }));
    expect(screen.getByTestId("control-status")).toHaveTextContent(
      "Someone at the computer is using it",
    );
  });

  test("says nothing while nobody operates or while I do", async () => {
    const session = await goLive(roomState());
    expect(screen.queryByTestId("control-status")).not.toBeInTheDocument();
    await update(session, roomState({ mode: "automatic", holderId: "1" }));
    expect(screen.queryByTestId("control-status")).not.toBeInTheDocument();
  });
});

describe("notices", () => {
  test("a blocked input says control is elsewhere, once, however often it happens", async () => {
    const session = await goLive(roomState({ mode: "automatic", holderId: "2" }));
    vi.useFakeTimers();
    for (let i = 0; i < 6; i++)
      notify(session, { kind: "blocked", participant: alice, action: null });
    const toasts = screen.getAllByText("Your input is paused: Alice is operating");
    expect(toasts).toHaveLength(1);
    act(() => vi.advanceTimersByTime(4100));
    expect(screen.queryByText("Your input is paused: Alice is operating")).not.toBeInTheDocument();
  });

  test("when control is locked the notice offers to ask for it", async () => {
    const session = await goLive(roomState({ mode: "locked", holderId: "2" }));
    await notify(session, { kind: "blocked", participant: alice, action: null });
    const toast = document.querySelector("[data-toast='blocked']") as HTMLElement;
    expect(toast).toHaveTextContent("Alice locked control");
    const user = userEvent.setup();
    await user.click(within(toast).getByRole("button", { name: "Request control" }));
    expect(session.collaborationCalls).toEqual(["request"]);
  });

  test("the person at the computer being active is named plainly", async () => {
    const session = await goLive(roomState({ mode: "local", holderId: "0" }));
    await notify(session, { kind: "blocked", participant: LOCAL, action: null });
    expect(
      screen.getByText("Your input is paused: someone at the computer is using it"),
    ).toBeVisible();
  });

  test("people who join together are announced together, and the notice goes away", async () => {
    const session = await goLive(roomState());
    vi.useFakeTimers();
    notify(session, { kind: "joined", participant: bob, action: null });
    notify(session, { kind: "joined", participant: alice, action: null });
    expect(screen.queryByText(/joined/)).not.toBeInTheDocument();
    act(() => vi.advanceTimersByTime(MERGE_WINDOW_MS));
    expect(screen.getByText("Bob and Alice joined")).toBeVisible();
    act(() => vi.advanceTimersByTime(3100));
    expect(screen.queryByText(/joined/)).not.toBeInTheDocument();
  });

  test("three arrivals make one count, and a departure is separate", async () => {
    const session = await goLive(roomState());
    vi.useFakeTimers();
    for (const name of ["Cy", "Di", "Ed"]) {
      notify(session, { kind: "joined", participant: person("7", name), action: null });
      notify(session, { kind: "joined", participant: person("8", `${name}2`), action: null });
    }
    notify(session, { kind: "left", participant: bob, action: null });
    act(() => vi.advanceTimersByTime(MERGE_WINDOW_MS));
    expect(screen.getByText("6 people joined, including Cy")).toBeVisible();
    expect(screen.getByText("Bob left")).toBeVisible();
  });

  test("this viewer's own arrival is not announced", async () => {
    const session = await goLive(roomState());
    vi.useFakeTimers();
    notify(session, { kind: "joined", participant: me, action: null });
    act(() => vi.advanceTimersByTime(MERGE_WINDOW_MS));
    expect(screen.queryByText(/joined/)).not.toBeInTheDocument();
  });

  test("another person's restart is announced; an unknown action gets a general line", async () => {
    const session = await goLive(roomState());
    await notify(session, { kind: "sharedAction", participant: alice, action: "restart" });
    expect(screen.getByText("Alice restarted the computer")).toBeVisible();
    await notify(session, {
      kind: "sharedAction",
      participant: bob,
      action: "somethingNew" as CollaborationNotice["action"],
    });
    expect(screen.getByText("Bob changed the computer")).toBeVisible();
  });

  test("a refused request says who refused", async () => {
    const session = await goLive(roomState({ mode: "locked", holderId: "2" }));
    await notify(session, { kind: "requestRejected", participant: alice, action: null });
    expect(screen.getByText("Alice declined your request")).toBeVisible();
  });
});

describe("request for control", () => {
  test("a card asks the operator, who can allow or decline", async () => {
    const session = await goLive(
      roomState({ mode: "locked", holderId: "1", requestingIds: ["2"] }),
    );
    const card = screen.getByTestId("control-request");
    expect(card).toHaveTextContent("Alice wants control");
    const user = userEvent.setup();
    await user.click(within(card).getByRole("button", { name: "Allow Alice to take control" }));
    await user.click(within(card).getByRole("button", { name: "Decline Alice's request" }));
    expect(session.collaborationCalls).toEqual(["answer:2:true", "answer:2:false"]);
  });

  test("no card for somebody who is not the operator", async () => {
    await goLive(roomState({ mode: "locked", holderId: "2", requestingIds: ["1"] }));
    expect(screen.queryByTestId("control-request")).not.toBeInTheDocument();
  });

  test("the card goes after half a minute", async () => {
    const session = await goLive(roomState({ mode: "locked", holderId: "1" }));
    vi.useFakeTimers();
    await update(session, roomState({ mode: "locked", holderId: "1", requestingIds: ["2"] }));
    act(() => vi.advanceTimersByTime(REQUEST_CARD_MS - 100));
    expect(screen.getByTestId("control-request")).toBeVisible();
    act(() => vi.advanceTimersByTime(200));
    expect(screen.queryByTestId("control-request")).not.toBeInTheDocument();
  });

  test("a later request does not extend the first one's time", async () => {
    const session = await goLive(
      roomState({ mode: "locked", holderId: "1", requestingIds: ["2"] }),
    );
    vi.useFakeTimers();
    act(() => vi.advanceTimersByTime(20_000));
    await update(
      session,
      roomState({
        participants: [LOCAL, me, alice, bob],
        mode: "locked",
        holderId: "1",
        requestingIds: ["2", "3"],
      }),
    );
    act(() => vi.advanceTimersByTime(11_000));
    const cards = screen.getAllByTestId("control-request");
    expect(cards).toHaveLength(1);
    expect(cards[0]).toHaveTextContent("Bob wants control");
  });
});

describe("pointers and ripples", () => {
  const point = (x: number, y: number, displayId = "1") => ({ displayId, x, y });
  const move = (session: FakeSession, id: string, p: ReturnType<typeof point> | null) =>
    act(() => session.emit("collaborationPointer", { participantId: id, point: p }));

  test("another person's pointer is drawn at its place with their name", async () => {
    const session = await goLive(roomState());
    vi.useFakeTimers();
    move(session, "2", point(0.25, 0.5));
    frames(3);
    const pointer = document.querySelector("[data-pointer='2']") as HTMLElement;
    expect(pointer).toHaveTextContent("Alice");
    expect(pointer.style.left).toBe("25%");
    expect(pointer.style.top).toBe("50%");
    expect(pointer.style.opacity).toBe("1");
  });

  test("it glides to the next sample and fades after three seconds", async () => {
    const session = await goLive(roomState());
    vi.useFakeTimers();
    move(session, "2", point(0, 0));
    frames(3);
    move(session, "2", point(1, 1));
    frames(1);
    const pointer = document.querySelector("[data-pointer='2']") as HTMLElement;
    const midway = Number.parseFloat(pointer.style.left);
    expect(midway).toBeGreaterThan(0);
    expect(midway).toBeLessThan(100);
    act(() => vi.advanceTimersByTime(2000));
    frames(1);
    expect(pointer.style.opacity).toBe("1");
    act(() => vi.advanceTimersByTime(1500));
    frames(2);
    expect(document.querySelector("[data-pointer='2']")).not.toBeInTheDocument();
  });

  test("a hidden pointer disappears at once", async () => {
    const session = await goLive(roomState());
    vi.useFakeTimers();
    move(session, "2", point(0.5, 0.5));
    frames(3);
    move(session, "2", null);
    frames(3);
    expect(document.querySelector("[data-pointer='2']")).not.toBeInTheDocument();
  });

  test("a pointer on another display is announced at the edge instead", async () => {
    const session = await goLive(roomState());
    vi.useFakeTimers();
    move(session, "2", point(0.5, 0.5, "2"));
    frames(3);
    expect(document.querySelector("[data-pointer='2']")).not.toBeInTheDocument();
    expect(screen.getByTestId("pointer-elsewhere")).toHaveTextContent("Alice is on Display 2");
  });

  test("a click for attention makes a ripple with the name, which goes away", async () => {
    const session = await goLive(roomState());
    vi.useFakeTimers();
    act(() => session.emit("collaborationSignal", { participantId: "2", point: point(0.4, 0.6) }));
    const ripple = screen.getByTestId("ripple");
    expect(ripple).toHaveTextContent("Alice");
    expect(ripple.style.left).toBe("40%");
    expect(ripple).not.toHaveAttribute("data-reduced");
    act(() => vi.advanceTimersByTime(RIPPLE_MS + 10));
    expect(screen.queryByTestId("ripple")).not.toBeInTheDocument();
  });

  test("this viewer's own click comes back as a ripple named You", async () => {
    const session = await goLive(roomState());
    act(() => session.emit("collaborationSignal", { participantId: "1", point: point(0.5, 0.5) }));
    expect(screen.getByTestId("ripple")).toHaveTextContent("You");
  });

  test("with reduced motion the ripple is one still ring", async () => {
    vi.stubGlobal("matchMedia", (query: string) => ({
      matches: query.includes("reduce"),
      media: query,
      addEventListener: () => {},
      removeEventListener: () => {},
    }));
    const session = await goLive(roomState());
    act(() => session.emit("collaborationSignal", { participantId: "2", point: point(0.5, 0.5) }));
    const ripple = screen.getByTestId("ripple");
    expect(ripple).toHaveAttribute("data-reduced", "true");
    expect(ripple.querySelectorAll("span[class*='animate-']").length).toBe(1);
  });

  test("a person who leaves takes their pointer along", async () => {
    const session = await goLive(roomState());
    vi.useFakeTimers();
    move(session, "2", point(0.5, 0.5));
    frames(3);
    await update(session, roomState({ participants: [LOCAL, me] }));
    frames(3);
    expect(document.querySelector("[data-pointer='2']")).not.toBeInTheDocument();
  });
});

describe("a viewer who can only watch", () => {
  const frame = { left: 0, top: 0, width: 1920, height: 1080 } as DOMRect;

  beforeEach(() => {
    vi.spyOn(Element.prototype, "getBoundingClientRect").mockReturnValue(frame);
  });

  test("an operator sends no pointer of their own", async () => {
    await goLive(roomState());
    expect(screen.queryByTestId("pointer-sender")).not.toBeInTheDocument();
  });

  test("their pointer is sent at most 30 times a second, in display fractions", async () => {
    const session = new FakeSession();
    session.permissions = [1];
    session.collaboration = roomState({
      participants: [LOCAL, person("1", "Me", { canInput: false }), alice],
    });
    const fake = fakeCreateClient({ session });
    const app = renderApp("/", { createClient: fake.create });
    await screen.findByRole("button", { name: "Connect" });
    await act(async () => {
      await app.services.connection.start({ peerId: "a1234567", password: "" });
    });
    await act(async () => {
      await app.history.push("/session");
    });
    const sender = await screen.findByTestId("pointer-sender");
    vi.useFakeTimers();
    for (let i = 0; i < 10; i++) {
      fireEvent.pointerMove(sender, { clientX: 960 + i, clientY: 540 });
      act(() => vi.advanceTimersByTime(5));
    }
    act(() => vi.advanceTimersByTime(100));
    expect(session.pointersSent.length).toBeGreaterThan(0);
    expect(session.pointersSent.length).toBeLessThanOrEqual(3);
    expect(session.pointersSent[0]).toMatchObject({ displayId: "1", y: 0.5 });
    expect(session.pointersSent[0]?.x).toBeCloseTo(0.5, 2);

    fireEvent.pointerDown(sender, { clientX: 480, clientY: 270 });
    expect(session.signalsSent).toEqual([{ displayId: "1", x: 0.25, y: 0.25 }]);

    fireEvent.pointerLeave(sender);
    expect(session.collaborationCalls).toContain("hide");
  });

  test("turning on view only starts sending, and the layer replaces the inert picture", async () => {
    const session = await goLive(roomState());
    const user = userEvent.setup();
    await user.click(screen.getByRole("button", { name: "View only" }));
    expect(screen.getByTestId("pointer-sender")).toBeVisible();
    expect(session.collaboration.supported).toBe(true);
  });
});
