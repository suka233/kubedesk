import type {
  AnnotationStroke,
  AnnotationUpdate,
  CollaborationState,
  Display,
} from "@kubedesk/web-sdk";
import { act, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { renderToString } from "react-dom/server";
import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import type { SessionApi } from "../../app/connection";
import { I18nProvider } from "../../i18n";
import { inkStyle, LOCAL, person, roomState, stroke } from "../../test/collaboration";
import { DISPLAYS, FakeSession } from "../../test/fakes";
import { goLive } from "../../test/live";
import { InkLayer } from "./ink-layer";
import { FADE_MS, TAG_HOLD_MS } from "./ink-model";

const me = person("1", "Me", { platform: "web" });
const alice = person("2", "Alice", { platform: "macos" });
const bob = person("3", "Bob", { platform: "android" });

const room = (patch: Partial<CollaborationState> = {}) =>
  roomState({ participants: [LOCAL, me, alice, bob], ...patch });

async function live(
  options: { ink?: AnnotationStroke[]; state?: CollaborationState; locale?: "en" | "zh" } = {},
) {
  const session = new FakeSession();
  session.collaboration = options.state ?? room();
  session.annotationSnapshot = options.ink ?? [];
  await goLive(session, options.locale);
  // Whatever the layer scheduled while the screen came up runs on the real clock; let it finish
  // before a test takes over the clock.
  await act(() => new Promise((done) => setTimeout(done, 40)));
  return session;
}

const draw = (session: FakeSession, update: AnnotationUpdate) => act(() => session.ink(update));

/** Lets the layer draw whatever is waiting, as its next animation frame would. */
const frames = (count = 2) => {
  for (let i = 0; i < count; i++) act(() => vi.advanceTimersByTime(16));
};

const begin = (id: string, who: string, x: number, y: number, patch = {}): AnnotationUpdate => ({
  kind: "start",
  strokeId: id,
  participantId: who,
  displayId: "1",
  style: inkStyle(),
  point: { x, y },
  ...patch,
});

/** The person has asked the system for less motion. */
function stubReducedMotion() {
  vi.stubGlobal("matchMedia", (query: string) => ({
    matches: query.includes("reduce"),
    addEventListener: () => {},
    removeEventListener: () => {},
  }));
}

/** The drawing's own SVG, not the icons around it. */
const inkSvg = () => document.querySelector("[data-testid='ink-layer'] svg");
const paths = () => Array.from(document.querySelectorAll<SVGPathElement>("path[data-stroke]"));
const pathOf = (id: string) => document.querySelector<SVGPathElement>(`path[data-stroke="${id}"]`);
const tags = () => screen.queryAllByTestId("ink-tag");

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

describe("ink on the picture", () => {
  test("nothing is drawn, and nothing is in the page, while there is no ink", async () => {
    await live();
    expect(screen.queryByTestId("ink-layer")).not.toBeInTheDocument();
  });

  test("each person's ink is drawn in the colour it carries", async () => {
    await live({
      ink: [
        stroke(
          "a",
          "2",
          [
            [0.1, 0.1],
            [0.4, 0.4],
          ],
          { style: inkStyle({ rgba: 0x16803cff }) },
        ),
        stroke(
          "b",
          "3",
          [
            [0.5, 0.2],
            [0.8, 0.3],
          ],
          { style: inkStyle({ rgba: 0x7c3aedff }) },
        ),
      ],
    });
    expect(pathOf("a")).toHaveAttribute("stroke", "rgb(22, 128, 60)");
    expect(pathOf("b")).toHaveAttribute("stroke", "rgb(124, 58, 237)");
    expect(pathOf("a")).toHaveAttribute("data-author", "2");
    expect(pathOf("b")).toHaveAttribute("data-author", "3");
  });

  test("a person who picked another colour draws in it, and their tag keeps their own", async () => {
    const session = await live();
    vi.useFakeTimers();
    draw(session, begin("a", "2", 0.3, 0.3, { style: inkStyle({ rgba: 0xe5484dff }) }));
    frames();
    expect(pathOf("a")).toHaveAttribute("stroke", "rgb(229, 72, 77)");
    // Alice is the third colour in the palette, whatever she is drawing with.
    expect(tags()[0]?.style.getPropertyValue("--p")).toBe("var(--c-p2)");
  });

  test("a highlighter is translucent and its width is the host's pixels", async () => {
    await live({
      ink: [
        stroke(
          "h",
          "2",
          [
            [0.1, 0.5],
            [0.6, 0.5],
          ],
          {
            style: inkStyle({ tool: "highlighter", rgba: 0xffd60aff, widthPx: 28 }),
          },
        ),
      ],
    });
    expect(Number(pathOf("h")?.getAttribute("stroke-opacity"))).toBeCloseTo(96 / 255, 5);
    expect(pathOf("h")).toHaveAttribute("stroke-width", "28");
    expect(pathOf("h")).toHaveAttribute("stroke-linecap", "round");
    expect(pathOf("h")).toHaveAttribute("fill", "none");
  });

  test("the drawing is in the controlled display's own pixels, so it follows the picture's size", async () => {
    await live({
      ink: [
        stroke("a", "2", [
          [0.1, 0.1],
          [0.4, 0.4],
        ]),
      ],
    });
    const svg = inkSvg();
    expect(svg).toHaveAttribute("viewBox", "0 0 1920 1080");
    // The same box as the pointers: as large as fits, at the display's own shape.
    const box = screen.getByTestId("ink-layer").firstElementChild as HTMLElement;
    expect(Number.parseFloat(box.style.aspectRatio)).toBeCloseTo(1920 / 1080, 3);
  });

  test("only the display in view has its ink on screen; changing display changes the ink", async () => {
    const session = await live({
      ink: [
        stroke("one", "2", [
          [0.1, 0.1],
          [0.4, 0.4],
        ]),
        stroke(
          "two",
          "3",
          [
            [0.2, 0.2],
            [0.5, 0.5],
          ],
          { displayId: "2" },
        ),
      ],
    });
    expect(paths().map((path) => path.dataset.stroke)).toEqual(["one"]);
    const user = userEvent.setup();
    await user.click(screen.getByRole("button", { name: "Display" }));
    await user.click(screen.getByRole("option", { name: /Display 2/ }));
    expect(session.selected).toEqual(["2"]);
    expect(paths().map((path) => path.dataset.stroke)).toEqual(["two"]);
    expect(inkSvg()).toHaveAttribute("viewBox", "0 0 1280 720");
  });

  test("the layer is invisible to the reader and to the pointer", async () => {
    await live({
      ink: [
        stroke("a", "2", [
          [0.1, 0.1],
          [0.4, 0.4],
        ]),
      ],
    });
    const layer = screen.getByTestId("ink-layer");
    expect(layer).toHaveAttribute("aria-hidden", "true");
    expect(layer.className).toContain("pointer-events-none");
  });

  test("strokes arrive, grow and end live; erased ones go", async () => {
    const session = await live();
    vi.useFakeTimers();
    draw(session, begin("a", "2", 0.2, 0.2));
    frames();
    const first = pathOf("a")?.getAttribute("d");
    draw(session, {
      kind: "points",
      strokeId: "a",
      participantId: "2",
      points: [
        { x: 0.3, y: 0.3 },
        { x: 0.4, y: 0.5 },
      ],
    });
    frames();
    expect(pathOf("a")?.getAttribute("d")).not.toBe(first);
    draw(session, { kind: "end", strokeId: "a", participantId: "2" });
    draw(session, { kind: "removed", participantId: "3", strokeIds: ["a"] });
    frames();
    expect(pathOf("a")).toBeNull();
  });

  test("ink that is set to fade stays, fades and goes", async () => {
    const session = await live();
    vi.useFakeTimers();
    act(() =>
      session.setInk([
        stroke(
          "f",
          "2",
          [
            [0.1, 0.1],
            [0.4, 0.4],
          ],
          {
            style: inkStyle({ fadeAfterMs: 1000 }),
            endedAtMs: Date.now(),
          },
        ),
      ]),
    );
    frames();
    const opacity = () => Number(pathOf("f")?.getAttribute("stroke-opacity"));
    act(() => vi.advanceTimersByTime(950));
    expect(opacity()).toBe(1);
    act(() => vi.advanceTimersByTime(50 + FADE_MS / 2));
    expect(opacity()).toBeGreaterThan(0);
    expect(opacity()).toBeLessThan(1);
    act(() => vi.advanceTimersByTime(FADE_MS));
    expect(pathOf("f")).toBeNull();
    expect(screen.queryByTestId("ink-layer")).not.toBeInTheDocument();
  });

  test("with less motion faded ink is simply gone when its time is up", async () => {
    stubReducedMotion();
    const session = await live();
    vi.useFakeTimers();
    act(() =>
      session.setInk([
        stroke(
          "f",
          "2",
          [
            [0.1, 0.1],
            [0.4, 0.4],
          ],
          {
            style: inkStyle({ fadeAfterMs: 1000 }),
            endedAtMs: Date.now(),
          },
        ),
      ]),
    );
    frames();
    act(() => vi.advanceTimersByTime(950));
    expect(pathOf("f")?.getAttribute("stroke-opacity")).toBe("1");
    act(() => vi.advanceTimersByTime(100));
    expect(pathOf("f")).toBeNull();
  });
});

describe("the first render", () => {
  const html = (ink: AnnotationStroke[], display: Display | null = DISPLAYS[0] ?? null) => {
    const session = new FakeSession();
    session.annotationSnapshot = ink;
    return renderToString(
      <I18nProvider initial="en">
        <InkLayer
          session={session as unknown as Pick<SessionApi, "on" | "annotationSnapshot">}
          participants={[LOCAL, me, alice]}
          selfId="1"
          display={display ?? undefined}
          onClearedAll={() => {}}
        />
      </I18nProvider>,
    );
  };

  test("a viewer who joins late has the ink in the very first render, with no tags", () => {
    // Rendering to a string runs no effects and no timers: this is what the first paint holds.
    const first = html([
      stroke("a", "2", [
        [0.1, 0.1],
        [0.4, 0.4],
      ]),
      stroke("b", "3", [[0.5, 0.5]]),
    ]);
    expect(first).toContain('data-stroke="a"');
    expect(first).toContain('data-stroke="b"');
    expect(first).not.toContain("ink-tag");
  });

  test("with no ink, or no display to put it on yet, nothing at all is rendered", () => {
    expect(html([])).toBe("");
    expect(html([stroke("a", "2", [[0.1, 0.1]])], null)).toBe("");
  });
});

describe("author tags", () => {
  test("a tag with the author's name follows the pen, stays a moment after, then goes", async () => {
    const session = await live();
    vi.useFakeTimers();
    draw(session, begin("a", "2", 0.3, 0.3));
    frames();
    expect(tags()).toHaveLength(1);
    expect(tags()[0]).toHaveTextContent("Alice");
    const left = (element: HTMLElement | undefined) =>
      Number.parseFloat(element?.style.left ?? "0");
    const before = left(tags()[0]);
    draw(session, {
      kind: "points",
      strokeId: "a",
      participantId: "2",
      points: [{ x: 0.6, y: 0.5 }],
    });
    frames();
    expect(left(tags()[0])).toBeGreaterThan(before + 20);

    draw(session, { kind: "end", strokeId: "a", participantId: "2" });
    frames();
    act(() => vi.advanceTimersByTime(TAG_HOLD_MS - 50));
    expect(tags()).toHaveLength(1);
    expect(Number(tags()[0]?.style.opacity)).toBe(1);
    act(() => vi.advanceTimersByTime(50 + FADE_MS / 2));
    expect(Number(tags()[0]?.style.opacity)).toBeLessThan(1);
    expect(Number(tags()[0]?.style.opacity)).toBeGreaterThan(0);
    act(() => vi.advanceTimersByTime(FADE_MS));
    expect(tags()).toHaveLength(0);
    // The ink itself stays.
    expect(pathOf("a")).not.toBeNull();
  });

  test("with less motion the tag goes after the same moment, without fading", async () => {
    stubReducedMotion();
    const session = await live();
    vi.useFakeTimers();
    draw(session, begin("a", "2", 0.3, 0.3));
    frames();
    draw(session, { kind: "end", strokeId: "a", participantId: "2" });
    frames();
    act(() => vi.advanceTimersByTime(TAG_HOLD_MS - 50));
    expect(tags()).toHaveLength(1);
    expect(Number(tags()[0]?.style.opacity)).toBe(1);
    act(() => vi.advanceTimersByTime(100));
    expect(tags()).toHaveLength(0);
  });

  test("several people drawing at once each have a tag; one person only ever has one", async () => {
    const session = await live();
    vi.useFakeTimers();
    draw(session, begin("a", "2", 0.3, 0.3));
    draw(session, begin("b", "3", 0.7, 0.6));
    draw(session, begin("a2", "2", 0.4, 0.4));
    frames();
    expect(
      tags()
        .map((tag) => tag.textContent)
        .sort(),
    ).toEqual(["Alice", "Bob"]);
  });

  test("a tag is in its author's colour, not the colour of the ink", async () => {
    const session = await live();
    vi.useFakeTimers();
    draw(session, begin("b", "3", 0.7, 0.6, { style: inkStyle({ rgba: 0x000000ff }) }));
    frames();
    expect(tags()[0]?.style.getPropertyValue("--p")).toBe("var(--c-p3)");
    expect(tags()[0]?.style.getPropertyValue("--p-fg")).toBe("var(--c-p3-fg)");
  });

  test("the tag is not read out: it sits in the part of the page that is hidden from readers", async () => {
    const session = await live();
    vi.useFakeTimers();
    draw(session, begin("a", "2", 0.3, 0.3));
    frames();
    expect(tags()[0]?.closest("[aria-hidden='true']")).not.toBeNull();
    expect(screen.queryByRole("status", { name: /Alice/ })).not.toBeInTheDocument();
  });

  test("this viewer's own ink has no tag", async () => {
    const session = await live();
    vi.useFakeTimers();
    draw(session, begin("mine", "1", 0.3, 0.3));
    draw(session, {
      kind: "points",
      strokeId: "mine",
      participantId: "1",
      points: [{ x: 0.4, y: 0.4 }],
    });
    frames();
    expect(pathOf("mine")).not.toBeNull();
    expect(tags()).toHaveLength(0);
  });

  test("ink that came in a snapshot has no tag", async () => {
    const session = await live();
    vi.useFakeTimers();
    act(() =>
      session.setInk([
        stroke(
          "old",
          "2",
          [
            [0.2, 0.2],
            [0.5, 0.5],
          ],
          { endedAtMs: Date.now() },
        ),
      ]),
    );
    frames();
    expect(pathOf("old")).not.toBeNull();
    expect(tags()).toHaveLength(0);
    draw(session, { kind: "end", strokeId: "old", participantId: "2" });
    frames();
    expect(tags()).toHaveLength(0);
  });

  test("near the edge the tag goes to the other side of the pen", async () => {
    const session = await live();
    vi.useFakeTimers();
    draw(session, begin("a", "2", 0.5, 0.4));
    frames();
    expect(tags()[0]).not.toHaveAttribute("data-flip");
    draw(session, {
      kind: "points",
      strokeId: "a",
      participantId: "2",
      points: [{ x: 0.99, y: 0.99 }],
    });
    frames();
    expect(tags()[0]).toHaveAttribute("data-flip", "xy");
  });

  test("a tag for somebody who is not in the roster is not drawn", async () => {
    const session = await live();
    vi.useFakeTimers();
    draw(session, begin("ghost", "42", 0.3, 0.3));
    frames();
    expect(pathOf("ghost")).not.toBeNull();
    expect(tags()).toHaveLength(0);
  });
});

describe("somebody clears the screen", () => {
  const cleared = (who: string, all = true): AnnotationUpdate => ({
    kind: "clear",
    participantId: who,
    all,
  });

  test("clearing everything says so, for three seconds, in the language of the viewer", async () => {
    const session = await live({
      ink: [
        stroke("a", "3", [
          [0.1, 0.1],
          [0.4, 0.4],
        ]),
      ],
    });
    vi.useFakeTimers();
    draw(session, cleared("2"));
    frames();
    expect(screen.getByText("Alice cleared all ink")).toBeVisible();
    expect(pathOf("a")).toBeNull();
    act(() => vi.advanceTimersByTime(3100));
    expect(screen.queryByText("Alice cleared all ink")).not.toBeInTheDocument();
  });

  test("in Chinese", async () => {
    const session = await live({
      ink: [
        stroke("a", "3", [
          [0.1, 0.1],
          [0.4, 0.4],
        ]),
      ],
      locale: "zh",
    });
    vi.useFakeTimers();
    draw(session, cleared("2"));
    frames();
    expect(screen.getByText("Alice 清空了全部笔迹")).toBeVisible();
  });

  test("somebody clearing only their own ink is not announced", async () => {
    const session = await live({
      ink: [
        stroke("a", "2", [
          [0.1, 0.1],
          [0.4, 0.4],
        ]),
      ],
    });
    vi.useFakeTimers();
    draw(session, cleared("2", false));
    frames();
    expect(screen.queryByText(/cleared all ink/)).not.toBeInTheDocument();
    expect(pathOf("a")).toBeNull();
  });

  test("clearing a screen with no ink on it is not announced", async () => {
    const session = await live();
    vi.useFakeTimers();
    draw(session, cleared("2"));
    frames();
    expect(screen.queryByText(/cleared all ink/)).not.toBeInTheDocument();
  });

  test("ink on another display, or ink that has already faded, does not count as ink on the screen", async () => {
    const session = await live({
      ink: [
        stroke("elsewhere", "3", [[0.1, 0.1]], { displayId: "2" }),
        stroke("gone", "3", [[0.1, 0.1]], {
          style: inkStyle({ fadeAfterMs: 1 }),
          endedAtMs: Date.now() - 60_000,
        }),
      ],
    });
    vi.useFakeTimers();
    draw(session, cleared("2"));
    frames();
    expect(screen.queryByText(/cleared all ink/)).not.toBeInTheDocument();
  });

  test("somebody who is not in the roster is not named", async () => {
    const session = await live({
      ink: [
        stroke("a", "3", [
          [0.1, 0.1],
          [0.4, 0.4],
        ]),
      ],
    });
    vi.useFakeTimers();
    draw(session, cleared("77"));
    frames();
    expect(screen.queryByText(/cleared all ink/)).not.toBeInTheDocument();
    expect(pathOf("a")).toBeNull();
  });

  test("a viewer on their own with the person at the computer hears about it too", async () => {
    const session = await live({
      state: roomState({ participants: [LOCAL, me] }),
      ink: [
        stroke("a", "0", [
          [0.1, 0.1],
          [0.4, 0.4],
        ]),
      ],
    });
    vi.useFakeTimers();
    draw(session, cleared("0"));
    frames();
    expect(screen.getByText("The computer cleared all ink")).toBeVisible();
  });
});
