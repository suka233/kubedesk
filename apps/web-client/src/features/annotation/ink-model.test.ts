import { describe, expect, test } from "vitest";
import { inkStyle, stroke } from "../../test/collaboration";
import { FADE_MS, type InkContext, InkModel, TAG_HOLD_MS } from "./ink-model";

const context = (patch: Partial<InkContext> = {}): InkContext => ({
  now: 1000,
  selfId: "1",
  displayId: "1",
  reduced: false,
  ...patch,
});

const start = (id: string, who: string, x = 0.1, y = 0.1, patch = {}) => ({
  kind: "start" as const,
  strokeId: id,
  participantId: who,
  displayId: "1",
  style: inkStyle(),
  point: { x, y },
  ...patch,
});

describe("drawing", () => {
  test("a stroke grows with its points and a tag follows its tip", () => {
    const model = new InkModel();
    model.apply(start("s1", "2"), context());
    model.apply(
      {
        kind: "points",
        strokeId: "s1",
        participantId: "2",
        points: [
          { x: 0.2, y: 0.2 },
          { x: 0.3, y: 0.4 },
        ],
      },
      context(),
    );
    const { strokes, tags } = model.frame(1000, false);
    expect(strokes).toHaveLength(1);
    expect(strokes[0]?.stroke.points).toHaveLength(3);
    expect(tags).toEqual([
      { participantId: "2", displayId: "1", point: { x: 0.3, y: 0.4 }, opacity: 1 },
    ]);
  });

  test("an arrow or rectangle keeps only where it began and where it is now", () => {
    const model = new InkModel();
    model.apply(start("s1", "2", 0.1, 0.1, { style: inkStyle({ tool: "arrow" }) }), context());
    for (const x of [0.2, 0.3, 0.4]) {
      model.apply(
        { kind: "points", strokeId: "s1", participantId: "2", points: [{ x, y: 0.5 }] },
        context(),
      );
    }
    expect(model.frame(1000, false).strokes[0]?.stroke.points).toEqual([
      { x: 0.1, y: 0.1 },
      { x: 0.4, y: 0.5 },
    ]);
  });

  test("an eraser leaves no stroke and no tag", () => {
    const model = new InkModel();
    model.apply(start("e1", "2", 0.1, 0.1, { style: inkStyle({ tool: "eraser" }) }), context());
    expect(model.frame(1000, false)).toMatchObject({ strokes: [], tags: [] });
  });

  test("points for a stroke that is not there are ignored", () => {
    const model = new InkModel();
    model.apply(
      { kind: "points", strokeId: "nope", participantId: "2", points: [{ x: 0, y: 0 }] },
      context(),
    );
    expect(model.frame(1000, false)).toMatchObject({ strokes: [], tags: [] });
  });

  test("a stroke never has more than 4096 points and the board never more than 512 strokes", () => {
    const model = new InkModel();
    model.apply(start("long", "2"), context());
    const chunk = Array.from({ length: 3000 }, (_, i) => ({ x: i / 3000, y: 0.5 }));
    model.apply({ kind: "points", strokeId: "long", participantId: "2", points: chunk }, context());
    model.apply({ kind: "points", strokeId: "long", participantId: "2", points: chunk }, context());
    expect(model.frame(1000, false).strokes[0]?.stroke.points).toHaveLength(4096);

    const crowded = new InkModel();
    for (let i = 0; i < 520; i++) crowded.apply(start(`s${i}`, "2"), context());
    const ids = crowded.frame(1000, false).strokes.map(({ stroke }) => stroke.id);
    expect(ids).toHaveLength(512);
    expect(ids[0]).toBe("s8");
  });
});

describe("name tags", () => {
  test("a tag stays 1.2 seconds after the pen is lifted, then fades over 0.4", () => {
    const model = new InkModel();
    model.apply(start("s1", "2"), context({ now: 1000 }));
    model.apply({ kind: "end", strokeId: "s1", participantId: "2" }, context({ now: 5000 }));
    const at = (ms: number) => model.frame(5000 + ms, false).tags[0]?.opacity;
    expect(at(TAG_HOLD_MS - 1)).toBe(1);
    expect(at(TAG_HOLD_MS)).toBe(1);
    expect(at(TAG_HOLD_MS + FADE_MS / 2)).toBeCloseTo(0.5, 5);
    expect(at(TAG_HOLD_MS + FADE_MS)).toBeUndefined();
  });

  test("with less motion the tag goes at 1.2 seconds without fading", () => {
    const model = new InkModel();
    model.apply(start("s1", "2"), context({ now: 1000, reduced: true }));
    model.apply({ kind: "end", strokeId: "s1", participantId: "2" }, context({ now: 5000 }));
    expect(model.frame(5000 + TAG_HOLD_MS - 1, true).tags[0]?.opacity).toBe(1);
    expect(model.frame(5000 + TAG_HOLD_MS, true).tags).toEqual([]);
  });

  test("one tag per person, moved to the newest stroke; several people each have one", () => {
    const model = new InkModel();
    model.apply(start("a1", "2", 0.1, 0.1), context());
    model.apply(start("b1", "3", 0.8, 0.8), context());
    model.apply(start("a2", "2", 0.5, 0.5), context());
    const tags = model.frame(1000, false).tags;
    expect(tags.map((tag) => tag.participantId).sort()).toEqual(["2", "3"]);
    expect(tags.find((tag) => tag.participantId === "2")?.point).toEqual({ x: 0.5, y: 0.5 });
  });

  test("the end of an older stroke does not start the clock on a newer one", () => {
    const model = new InkModel();
    model.apply(start("a1", "2"), context());
    model.apply(start("a2", "2"), context());
    model.apply({ kind: "end", strokeId: "a1", participantId: "2" }, context({ now: 2000 }));
    expect(model.frame(2000 + TAG_HOLD_MS + FADE_MS + 100, false).tags).toHaveLength(1);
  });

  test("this viewer's own strokes have no tag, and nor do strokes that came as a snapshot", () => {
    const model = new InkModel([stroke("old", "2", [[0.1, 0.1]])]);
    model.apply(start("mine", "1"), context());
    expect(model.frame(1000, false).tags).toEqual([]);
    expect(model.frame(1000, false).strokes).toHaveLength(2);
    model.apply({ kind: "end", strokeId: "old", participantId: "2" }, context());
    expect(model.frame(1000, false).tags).toEqual([]);
  });

  test("a snapshot takes tags away; clearing and erasing take the owner's tag with the strokes", () => {
    const model = new InkModel();
    model.apply(start("a1", "2"), context());
    model.apply({ kind: "snapshot", strokes: [] }, context());
    expect(model.frame(1000, false).tags).toEqual([]);

    model.apply(start("a1", "2"), context());
    model.apply(start("b1", "3"), context());
    model.apply({ kind: "clear", participantId: "2", all: false }, context());
    expect(model.frame(1000, false).tags.map((tag) => tag.participantId)).toEqual(["3"]);
    model.apply({ kind: "removed", participantId: "9", strokeIds: ["b1"] }, context());
    expect(model.frame(1000, false)).toMatchObject({ strokes: [], tags: [] });
  });
});

describe("clearing", () => {
  const three = () =>
    new InkModel([
      stroke("a", "2", [[0.1, 0.1]]),
      stroke("b", "3", [[0.2, 0.2]]),
      stroke("c", "2", [[0.3, 0.3]]),
    ]);

  test("clearing your own takes only your strokes and says nothing about it", () => {
    const model = three();
    expect(model.apply({ kind: "clear", participantId: "2", all: false }, context())).toBeNull();
    expect(model.frame(1000, false).strokes.map(({ stroke: s }) => s.id)).toEqual(["b"]);
  });

  test("clearing all takes everything and reports who did it and that there was ink", () => {
    const model = three();
    expect(model.apply({ kind: "clear", participantId: "3", all: true }, context())).toEqual({
      by: "3",
      hadInk: true,
    });
    expect(model.frame(1000, false).strokes).toEqual([]);
  });

  test("ink on another display, or already gone, is not ink on the screen", () => {
    const elsewhere = new InkModel([stroke("a", "2", [[0.1, 0.1]], { displayId: "2" })]);
    expect(elsewhere.apply({ kind: "clear", participantId: "3", all: true }, context())).toEqual({
      by: "3",
      hadInk: false,
    });

    const faded = new InkModel([
      stroke("a", "2", [[0.1, 0.1]], { style: inkStyle({ fadeAfterMs: 500 }), endedAtMs: 0 }),
    ]);
    expect(
      faded.apply({ kind: "clear", participantId: "3", all: true }, context({ now: 5000 })),
    ).toEqual({ by: "3", hadInk: false });
    expect(
      new InkModel().apply({ kind: "clear", participantId: "3", all: true }, context()),
    ).toEqual({
      by: "3",
      hadInk: false,
    });
  });
});

describe("fading", () => {
  const ended = (fadeAfterMs: number) =>
    new InkModel([
      stroke("s", "2", [[0.1, 0.1]], { style: inkStyle({ fadeAfterMs }), endedAtMs: 1000 }),
    ]);

  test("ink with a fade waits that long, then goes over 0.4 seconds", () => {
    const model = ended(1000);
    const opacity = (now: number) => model.frame(now, false).strokes[0]?.opacity;
    expect(opacity(1999)).toBe(1);
    expect(opacity(2000)).toBe(1);
    expect(opacity(2000 + FADE_MS / 2)).toBeCloseTo(0.5, 5);
    expect(opacity(2000 + FADE_MS)).toBeUndefined();
  });

  test("ink without a fade stays until it is cleared, and a stroke being drawn does not fade", () => {
    expect(ended(0).frame(10_000_000, false).strokes).toHaveLength(1);
    const model = new InkModel([
      stroke("s", "2", [[0.1, 0.1]], { style: inkStyle({ fadeAfterMs: 1000 }), endedAtMs: null }),
    ]);
    expect(model.frame(10_000_000, false).strokes).toHaveLength(1);
  });

  test("with less motion faded ink goes when its time comes", () => {
    const model = ended(1000);
    expect(model.frame(1999, true).strokes).toHaveLength(1);
    expect(model.frame(2000, true).strokes).toEqual([]);
  });

  test("the frame says when to look again, and whether to keep drawing meanwhile", () => {
    const model = ended(1000);
    expect(model.frame(1500, false)).toMatchObject({ animating: false, wakeAt: 2000 });
    expect(model.frame(2100, false)).toMatchObject({ animating: true });
    // With less motion there is nothing to animate, only a moment to wake up at.
    expect(model.frame(1500, true)).toMatchObject({ animating: false, wakeAt: 2000 });
    const idle = new InkModel([stroke("s", "2", [[0.1, 0.1]])]);
    expect(idle.frame(1500, false)).toMatchObject({ animating: false, wakeAt: null });
  });
});

describe("snapshots", () => {
  test("replace everything and leave out erasers", () => {
    const model = new InkModel([stroke("a", "2", [[0.1, 0.1]])]);
    model.apply(
      {
        kind: "snapshot",
        strokes: [
          stroke("b", "3", [[0.2, 0.2]]),
          stroke("e", "3", [[0.2, 0.2]], { style: inkStyle({ tool: "eraser" }) }),
        ],
      },
      context(),
    );
    expect(model.frame(1000, false).strokes.map(({ stroke: s }) => s.id)).toEqual(["b"]);
  });

  test("a stroke still being drawn gets a tag when its next points arrive", () => {
    const model = new InkModel([stroke("a", "2", [[0.1, 0.1]], { endedAtMs: null })]);
    expect(model.frame(1000, false).tags).toEqual([]);
    model.apply(
      { kind: "points", strokeId: "a", participantId: "2", points: [{ x: 0.2, y: 0.2 }] },
      context(),
    );
    expect(model.frame(1000, false).tags).toHaveLength(1);
  });
});
