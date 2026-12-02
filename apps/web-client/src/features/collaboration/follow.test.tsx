import type { CollaborationPoint, CollaborationState } from "@kubedesk/web-sdk";
import { act, fireEvent, screen, waitFor, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { LOCAL, person, roomState } from "../../test/collaboration";
import { FakeSession } from "../../test/fakes";
import { goLive as connect } from "../../test/live";
import { CROSSFADE_MS, FOLLOW_STABLE_MS } from "./follow";

const me = person("1", "Me", { platform: "web" });
const alice = person("2", "Alice", { platform: "macos" });
const bob = person("3", "Bob", { platform: "android" });

const at = (displayId: string, x = 0.5, y = 0.5): CollaborationPoint => ({ displayId, x, y });

/** Alice operates on display `displayId`; Bob and the person at the computer are around. */
function operated(
  displayId: string | null,
  patch: Partial<CollaborationState> = {},
): CollaborationState {
  return roomState({
    participants: [LOCAL, me, alice, bob],
    mode: "automatic",
    holderId: "2",
    holderDisplayId: displayId,
    ...patch,
  });
}

async function goLive(state: CollaborationState, locale: "en" | "zh" = "en") {
  const session = new FakeSession();
  session.collaboration = state;
  await connect(session, locale);
  return session;
}

/** Like `goLive`, then takes over the clock: the app has to come up on the real one. */
async function goLiveFake(state: CollaborationState, locale: "en" | "zh" = "en") {
  const session = await goLive(state, locale);
  vi.useFakeTimers({
    toFake: ["setTimeout", "clearTimeout", "setInterval", "clearInterval", "Date", "performance"],
  });
  return session;
}

const update = (session: FakeSession, state: CollaborationState) =>
  act(() => session.setCollaboration(state));

/** The operator's cursor moves; the roster does not change with it. */
const sample = (session: FakeSession, point: CollaborationPoint | null) =>
  act(() => session.setHolderPosition(point));

const opening = (name: string | RegExp = /People in this session|本次会话中的人数/) =>
  screen.getByRole("button", { name });

/** The people list, opened. */
function openPeople(name?: string | RegExp) {
  fireEvent.click(opening(name));
  return screen.getByRole("region", { name: /Collaboration|协作/ });
}

const followSwitch = (panel: HTMLElement, name = "Follow the operator") =>
  within(panel).getByRole("switch", { name });

/** Picks a display from the toolbar the way a person would. */
function chooseDisplay(label: RegExp) {
  // The list stays open after a choice, so a second choice finds it open already.
  if (!screen.queryByRole("listbox")) {
    fireEvent.click(screen.getByRole("button", { name: /^(Display|显示器)$/ }));
  }
  fireEvent.click(screen.getByRole("option", { name: label }));
}

const advance = (ms: number) => act(() => vi.advanceTimersByTime(ms));

/** The capsule fades for a moment before it leaves the page. */
const capsuleGone = () => {
  advance(200);
  expect(screen.queryByTestId("follow-paused")).toBeNull();
};

beforeEach(() => {
  vi.stubGlobal("requestAnimationFrame", (callback: FrameRequestCallback) =>
    setTimeout(() => callback(performance.now()), 16),
  );
  vi.stubGlobal("cancelAnimationFrame", (id: number) => clearTimeout(id));
});

afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllGlobals();
  vi.restoreAllMocks();
});

/** Makes the page ask for less motion, the way the system setting does. */
function reduceMotion() {
  vi.stubGlobal("matchMedia", (query: string) => ({
    matches: query.includes("prefers-reduced-motion"),
    media: query,
    addEventListener: () => {},
    removeEventListener: () => {},
  }));
}

describe("the follow switch", () => {
  test("is on by default and says whom it follows", async () => {
    await goLive(operated("1"));
    const panel = openPeople();
    const toggle = followSwitch(panel);
    expect(toggle).toBeChecked();
    expect(toggle).toHaveAccessibleDescription("Following Alice");
    expect(within(panel).getByText("Following Alice")).toBeVisible();
    expect(within(panel).queryByRole("button", { name: "Resume following" })).toBeNull();
  });

  test("turning it off tells the session, explains itself and stops the picture from moving", async () => {
    const session = await goLiveFake(operated("1"));
    const panel = openPeople();
    fireEvent.click(followSwitch(panel));
    expect(session.collaborationCalls).toEqual(["follow:false"]);
    expect(followSwitch(panel)).not.toBeChecked();
    expect(
      within(panel).getByText("With this off, the view never switches by itself"),
    ).toBeVisible();

    await update(session, operated("2"));
    advance(FOLLOW_STABLE_MS * 3);
    expect(session.selected).toEqual([]);

    fireEvent.click(followSwitch(panel));
    expect(session.collaborationCalls).toEqual(["follow:false", "follow:true"]);
    expect(followSwitch(panel)).toBeChecked();
  });

  test("starts from the preference the session already has", async () => {
    const session = new FakeSession();
    session.followOperator = false;
    session.collaboration = operated("1");
    await connect(session);
    const panel = openPeople();
    expect(followSwitch(panel)).not.toBeChecked();
    expect(
      within(panel).getByText("With this off, the view never switches by itself"),
    ).toBeVisible();
  });

  test("takes the preference from the state event, which carries it", async () => {
    const session = await goLive(operated("1"));
    const panel = openPeople();
    expect(followSwitch(panel)).toBeChecked();

    act(() => session.emit("collaborationState", { ...operated("1"), followOperator: false }));
    expect(followSwitch(panel)).not.toBeChecked();
    expect(session.collaborationCalls).toEqual([]);

    act(() => session.emit("collaborationState", { ...operated("1"), followOperator: true }));
    expect(followSwitch(panel)).toBeChecked();
  });

  test("a switch made here comes back through the state event and is what the switch shows", async () => {
    const session = await goLive(operated("1"));
    const panel = openPeople();
    const listener = vi.fn();
    session.on("collaborationState", listener);
    fireEvent.click(followSwitch(panel));
    fireEvent.click(followSwitch(panel));
    // The first call is the replay on subscribing.
    expect(listener.mock.calls.map(([state]) => state.followOperator)).toEqual([true, false, true]);
    expect(followSwitch(panel)).toBeChecked();
  });

  test.each([
    [
      "nobody is operating",
      { mode: "idle", holderId: null },
      "The view stays put while no one is operating",
    ],
    [
      "I am operating",
      { mode: "automatic", holderId: "1" },
      "You are operating, so you are not following anyone",
    ],
    [
      "the person at the computer operates",
      { mode: "local", holderId: "0" },
      "Following this computer",
    ],
    ["the operator's display is not known yet", { holderDisplayId: null }, "Following Alice"],
  ] as const)("while %s, the line says so", async (_name, patch, line) => {
    await goLive(operated("1", patch));
    const panel = openPeople();
    expect(within(panel).getByText(line)).toBeVisible();
    expect(followSwitch(panel)).toBeChecked();
  });

  test("one person alone has no switch and the picture never moves by itself", async () => {
    const session = await goLiveFake(
      roomState({
        participants: [LOCAL, me],
        mode: "local",
        holderId: "0",
        holderDisplayId: "2",
      }),
    );
    advance(FOLLOW_STABLE_MS * 3);
    expect(session.selected).toEqual([]);
    expect(screen.queryByRole("switch")).toBeNull();
    expect(screen.queryByTestId("follow-row")).toBeNull();
    expect(screen.queryByText(/Following/)).toBeNull();
  });

  test("the words are in Chinese too", async () => {
    await goLive(operated("1"), "zh");
    const panel = openPeople("本次会话中的人数：3");
    expect(followSwitch(panel, "跟随操作者")).toBeChecked();
    expect(within(panel).getByText("正在跟随 Alice")).toBeVisible();
    fireEvent.click(followSwitch(panel, "跟随操作者"));
    expect(within(panel).getByText("关闭后，画面不会自动切换")).toBeVisible();
  });
});

describe("following to another display", () => {
  test("a viewer who arrives while the operator is elsewhere is taken there, with a note", async () => {
    const session = await goLive(operated("2"));
    expect(await screen.findByText("Following Alice to display 2")).toBeVisible();
    expect(session.selected).toEqual(["2"]);
    expect(screen.getByRole("button", { name: "Display" })).toHaveTextContent("2/2");
  });

  test("the operator has to stay for 400 ms, then the picture moves", async () => {
    const session = await goLiveFake(operated("1"));
    await update(session, operated("2"));
    sample(session, at("2", 0.3, 0.3));
    advance(FOLLOW_STABLE_MS - 1);
    expect(session.selected).toEqual([]);
    // Moving about on the display they are on does not restart the wait.
    sample(session, at("2", 0.6, 0.4));
    advance(1);
    expect(session.selected).toEqual(["2"]);
    expect(screen.getByText("Following Alice to display 2")).toBeVisible();
  });

  test("a cursor that only sweeps across another display does not take the picture along", async () => {
    const session = await goLiveFake(operated("1"));
    await update(session, operated("2"));
    advance(FOLLOW_STABLE_MS - 100);
    await update(session, operated("1"));
    advance(FOLLOW_STABLE_MS * 3);
    expect(session.selected).toEqual([]);
    expect(screen.queryByText(/to display/)).toBeNull();
  });

  test("the picture goes where the roster says the operator is, not where cursor samples are", async () => {
    const session = await goLiveFake(operated("1"));
    // Samples that name another display do not move the picture while the roster has not changed.
    sample(session, at("2"));
    sample(session, at("2", 0.8, 0.8));
    advance(FOLLOW_STABLE_MS * 3);
    expect(session.selected).toEqual([]);

    await update(session, operated("2"));
    advance(FOLLOW_STABLE_MS);
    expect(session.selected).toEqual(["2"]);

    // Nor does a sample on the other display bring it back.
    sample(session, at("1"));
    advance(FOLLOW_STABLE_MS * 3);
    expect(session.selected).toEqual(["2"]);
  });

  test("the cursor being cleared, as it is with every change of display, does not disturb the wait", async () => {
    const session = await goLiveFake(operated("1"));
    await update(session, operated("2"));
    sample(session, null);
    advance(FOLLOW_STABLE_MS - 1);
    sample(session, null);
    expect(session.selected).toEqual([]);
    advance(1);
    expect(session.selected).toEqual(["2"]);
  });

  test("the picture moves once, however many positions arrive afterwards", async () => {
    const session = await goLiveFake(operated("1"));
    await update(session, operated("2"));
    advance(FOLLOW_STABLE_MS);
    for (const x of [0.2, 0.4, 0.6]) {
      sample(session, at("2", x, 0.5));
      advance(100);
    }
    expect(session.selected).toEqual(["2"]);
  });

  test("a new operator on another display brings the picture there under their name", async () => {
    const session = await goLiveFake(operated("1"));
    await update(session, operated("2"));
    advance(FOLLOW_STABLE_MS);
    expect(screen.getByText("Following Alice to display 2")).toBeVisible();
    await update(session, operated("1", { holderId: "3" }));
    advance(FOLLOW_STABLE_MS);
    expect(session.selected).toEqual(["2", "1"]);
    expect(screen.getByText("Following Bob to display 1")).toBeVisible();
    // The newer note takes the place of the older one.
    expect(screen.queryByText("Following Alice to display 2")).toBeNull();
  });

  test("the note goes away by itself after three seconds", async () => {
    const session = await goLiveFake(operated("1"));
    await update(session, operated("2"));
    advance(FOLLOW_STABLE_MS);
    expect(screen.getByText("Following Alice to display 2")).toBeVisible();
    advance(2900);
    expect(screen.getByText("Following Alice to display 2")).toBeVisible();
    advance(200);
    expect(screen.queryByText("Following Alice to display 2")).toBeNull();
  });

  test("the person at the computer is followed by the name 'this computer'", async () => {
    const session = await goLiveFake(operated("1", { mode: "local", holderId: "0" }));
    await update(session, operated("2", { mode: "local", holderId: "0" }));
    advance(FOLLOW_STABLE_MS);
    expect(screen.getByText("Following this computer to display 2")).toBeVisible();
  });

  test("nothing moves while I operate or while nobody does", async () => {
    const session = await goLiveFake(operated("1"));
    await update(session, operated("2", { holderId: "1" }));
    advance(FOLLOW_STABLE_MS * 2);
    await update(session, operated("2", { mode: "idle", holderId: null }));
    advance(FOLLOW_STABLE_MS * 2);
    expect(session.selected).toEqual([]);
  });

  test("the note is in Chinese too", async () => {
    const session = await goLive(operated("2"), "zh");
    expect(await screen.findByText("跟随 Alice 到显示器 2")).toBeVisible();
    expect(session.selected).toEqual(["2"]);
  });

  test("the old picture is laid over the new display and fades out once that is drawn", async () => {
    vi.spyOn(HTMLCanvasElement.prototype, "getContext").mockReturnValue({
      drawImage: vi.fn(),
    } as unknown as CanvasRenderingContext2D);
    const session = await goLiveFake(operated("1"));
    act(() => session.setStats({ decodedFrames: 10 }));
    await update(session, operated("2"));
    advance(FOLLOW_STABLE_MS);
    const overlay = screen.getByTestId("display-crossfade");
    expect(overlay.querySelector("canvas")).not.toBeNull();
    expect(overlay).not.toHaveAttribute("data-fading");

    // Until the new display has a frame the old picture stays put.
    advance(500);
    expect(overlay).not.toHaveAttribute("data-fading");

    act(() => session.setStats({ decodedFrames: 11 }));
    advance(50);
    expect(overlay).toHaveAttribute("data-fading");
    advance(CROSSFADE_MS + 10);
    expect(screen.queryByTestId("display-crossfade")).toBeNull();
  });

  test("with reduced motion the picture simply switches", async () => {
    reduceMotion();
    vi.spyOn(HTMLCanvasElement.prototype, "getContext").mockReturnValue({
      drawImage: vi.fn(),
    } as unknown as CanvasRenderingContext2D);
    const session = await goLiveFake(operated("1"));
    act(() => session.setStats({ decodedFrames: 10 }));
    await update(session, operated("2"));
    advance(FOLLOW_STABLE_MS);
    expect(session.selected).toEqual(["2"]);
    expect(screen.getByText("Following Alice to display 2")).toBeVisible();
    expect(screen.queryByTestId("display-crossfade")).toBeNull();
  });
});

describe("moving the view by hand", () => {
  test("choosing another display pauses following and offers to resume it", async () => {
    const session = await goLiveFake(operated("1"));
    chooseDisplay(/Display 2/);
    expect(session.selected).toEqual(["2"]);

    const capsule = screen.getByTestId("follow-paused");
    expect(capsule).toHaveTextContent("Paused following Alice");
    expect(within(capsule).getByRole("button", { name: "Resume following" })).toBeVisible();

    const panel = openPeople();
    expect(within(panel).getByText("Paused because you moved the view yourself")).toBeVisible();
    expect(followSwitch(panel)).toBeChecked();
    expect(within(panel).getByRole("button", { name: "Resume following" })).toHaveTextContent(
      "Resume",
    );
  });

  test("while paused, the operator can wander and the picture stays", async () => {
    const session = await goLiveFake(operated("1"));
    chooseDisplay(/Display 2/);
    sample(session, at("1", 0.2, 0.2));
    await update(session, operated("2"));
    await update(session, operated("1"));
    advance(FOLLOW_STABLE_MS * 3);
    expect(session.selected).toEqual(["2"]);
  });

  test("the capsule resumes at once, without the 400 ms wait, and fades away", async () => {
    const session = await goLiveFake(operated("1"));
    chooseDisplay(/Display 2/);
    fireEvent.click(within(screen.getByTestId("follow-paused")).getByRole("button"));
    expect(session.selected).toEqual(["2", "1"]);
    expect(screen.getByText("Following Alice to display 1")).toBeVisible();
    expect(screen.getByTestId("follow-paused")).toHaveAttribute("data-leaving");
    advance(200);
    expect(screen.queryByTestId("follow-paused")).toBeNull();
    // Following works again as before.
    await update(session, operated("2"));
    advance(FOLLOW_STABLE_MS);
    expect(session.selected).toEqual(["2", "1", "2"]);
  });

  test("the list's small button resumes too", async () => {
    const session = await goLiveFake(operated("1"));
    chooseDisplay(/Display 2/);
    fireEvent.pointerDown(document.body);
    const panel = openPeople();
    fireEvent.click(within(panel).getByRole("button", { name: "Resume following" }));
    expect(session.selected).toEqual(["2", "1"]);
    expect(within(panel).getByText("Following Alice")).toBeVisible();
    expect(within(panel).queryByRole("button", { name: "Resume following" })).toBeNull();
  });

  test("turning the switch off and on again resumes at once", async () => {
    const session = await goLiveFake(operated("1"));
    chooseDisplay(/Display 2/);
    fireEvent.pointerDown(document.body);
    const panel = openPeople();
    fireEvent.click(followSwitch(panel));
    capsuleGone();
    fireEvent.click(followSwitch(panel));
    expect(session.selected).toEqual(["2", "1"]);
    expect(within(panel).getByText("Following Alice")).toBeVisible();
  });

  test("with the switch off, choosing a display pauses nothing and there is nothing to resume", async () => {
    const session = await goLiveFake(operated("1"));
    const panel = openPeople();
    fireEvent.click(followSwitch(panel));
    chooseDisplay(/Display 2/);
    expect(screen.queryByTestId("follow-paused")).toBeNull();
    fireEvent.pointerDown(document.body);
    const again = openPeople();
    expect(within(again).queryByRole("button", { name: "Resume following" })).toBeNull();
    expect(session.selected).toEqual(["2"]);
  });

  test("choosing a display while there is nobody to follow leaves no pause behind", async () => {
    const session = await goLiveFake(operated("1", { mode: "idle", holderId: null }));
    chooseDisplay(/Display 2/);
    expect(session.selected).toEqual(["2"]);
    await update(session, operated("1"));
    expect(screen.queryByTestId("follow-paused")).toBeNull();
    advance(FOLLOW_STABLE_MS);
    // The operator is followed from the start.
    expect(session.selected).toEqual(["2", "1"]);
    expect(screen.getByText("Following Alice to display 1")).toBeVisible();
  });

  test("the same goes for a choice made while the switch was off", async () => {
    const session = await goLiveFake(operated("1"));
    const panel = openPeople();
    fireEvent.click(followSwitch(panel));
    chooseDisplay(/Display 2/);
    fireEvent.pointerDown(document.body);
    fireEvent.click(followSwitch(openPeople()));
    // Turning it on moves the picture at once, and nothing is paused.
    expect(session.selected).toEqual(["2", "1"]);
    expect(screen.queryByTestId("follow-paused")).toBeNull();
  });

  test("the pause ends when nobody is operating any more, and when I take over", async () => {
    const session = await goLiveFake(operated("1"));
    chooseDisplay(/Display 2/);
    expect(screen.getByTestId("follow-paused")).toBeVisible();

    await update(session, operated("1", { mode: "idle", holderId: null }));
    capsuleGone();
    await update(session, operated("1"));
    // A fresh start: the operator is followed again.
    advance(FOLLOW_STABLE_MS);
    expect(session.selected).toEqual(["2", "1"]);

    chooseDisplay(/Display 2/);
    expect(screen.getByTestId("follow-paused")).toBeVisible();
    await update(session, operated("1", { holderId: "1" }));
    capsuleGone();
    await update(session, operated("1"));
    advance(FOLLOW_STABLE_MS);
    expect(session.selected).toEqual(["2", "1", "2", "1"]);
  });

  test("no capsule when resuming would change nothing", async () => {
    const session = await goLiveFake(operated("1"));
    await update(session, operated("2"));
    advance(FOLLOW_STABLE_MS);
    chooseDisplay(/Display 1/);
    expect(screen.getByTestId("follow-paused")).toBeVisible();
    // The operator comes to the display being looked at: nothing left to bring back.
    await update(session, operated("1"));
    capsuleGone();
    const panel = openPeople();
    expect(within(panel).getByText("Paused because you moved the view yourself")).toBeVisible();
  });

  test("the capsule sits above the notice about blocked input", async () => {
    const session = await goLiveFake(operated("1"));
    chooseDisplay(/Display 2/);
    act(() =>
      session.emit("collaborationNotice", { kind: "blocked", participant: alice, action: null }),
    );
    const capsule = screen.getByTestId("follow-paused");
    const blocked = document.querySelector("[data-toast='blocked']");
    expect(blocked).not.toBeNull();
    expect(capsule.parentElement).toBe(blocked?.parentElement);
    expect(
      capsule.compareDocumentPosition(blocked as Element) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
  });

  test("the words are in Chinese too", async () => {
    await goLiveFake(operated("1"), "zh");
    chooseDisplay(/显示器 2|Display 2/);
    expect(screen.getByTestId("follow-paused")).toHaveTextContent("已暂停跟随 Alice");
    expect(
      within(screen.getByTestId("follow-paused")).getByRole("button", { name: "恢复跟随" }),
    ).toBeVisible();
    const panel = openPeople("本次会话中的人数：3");
    expect(within(panel).getByText("已暂停，你手动调整了画面")).toBeVisible();
    expect(within(panel).getByRole("button", { name: "恢复跟随" })).toHaveTextContent("恢复");
  });
});

describe("withdrawing a request for control", () => {
  const waiting = () => roomState({ mode: "locked", holderId: "2", requestingIds: ["1"] });

  test("the button asks the session to withdraw, and waiting ends when the host says so", async () => {
    const session = await goLive(waiting());
    const panel = openPeople("People in this session: 2");
    expect(within(panel).getByText("Waiting for Alice to approve…")).toBeVisible();
    const user = userEvent.setup();
    await user.click(within(panel).getByRole("button", { name: "Cancel request" }));
    expect(session.collaborationCalls).toEqual(["cancel"]);

    // Nothing is hidden locally: the host's list decides.
    expect(within(panel).getByText("Waiting for Alice to approve…")).toBeVisible();

    await update(session, roomState({ mode: "locked", holderId: "2", requestingIds: [] }));
    expect(within(panel).queryByText("Waiting for Alice to approve…")).toBeNull();
    expect(within(panel).queryByRole("button", { name: "Cancel request" })).toBeNull();
    expect(within(panel).getByRole("button", { name: "Request control" })).toBeVisible();
  });

  test("a refusal shows the usual notice and waiting goes on", async () => {
    const session = await goLive(waiting());
    const panel = openPeople("People in this session: 2");
    session.failNextCollaborationCall = true;
    const user = userEvent.setup();
    await user.click(within(panel).getByRole("button", { name: "Cancel request" }));
    expect(await screen.findByText("That did not work. Please try again.")).toBeVisible();
    expect(within(panel).getByText("Waiting for Alice to approve…")).toBeVisible();
  });

  test("there is no button when no request is pending", async () => {
    await goLive(roomState({ mode: "locked", holderId: "2" }));
    const panel = openPeople("People in this session: 2");
    expect(within(panel).queryByRole("button", { name: "Cancel request" })).toBeNull();
    expect(within(panel).getByRole("button", { name: "Request control" })).toBeVisible();
  });

  test("the button is in Chinese too", async () => {
    const session = await goLive(waiting(), "zh");
    const panel = openPeople("本次会话中的人数：2");
    fireEvent.click(within(panel).getByRole("button", { name: "取消请求" }));
    await waitFor(() => expect(session.collaborationCalls).toEqual(["cancel"]));
  });
});
