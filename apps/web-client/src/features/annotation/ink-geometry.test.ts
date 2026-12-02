import { describe, expect, test } from "vitest";
import { estimateTagSize, inkColor, pictureFraction, strokePath, tagFlip } from "./ink-geometry";

/** A display whose last pixel is at 100, so that fractions turn into round numbers. */
const SQUARE = { width: 101, height: 101 };

const numbers = (path: string) => (path.match(/-?\d+(\.\d+)?/g) ?? []).map(Number);

describe("ink colour", () => {
  test("unpacks 0xRRGGBBAA, including colours whose red is above 0x7f", () => {
    expect(inkColor({ tool: "pen", rgba: 0x16803cff })).toEqual({
      rgb: "rgb(22, 128, 60)",
      alpha: 1,
    });
    expect(inkColor({ tool: "pen", rgba: 0xff000080 })).toEqual({
      rgb: "rgb(255, 0, 0)",
      alpha: 128 / 255,
    });
  });

  test("a highlighter's own alpha is scaled by 96 over 255", () => {
    const { alpha } = inkColor({ tool: "highlighter", rgba: 0xffd60aff });
    expect(alpha).toBeCloseTo(96 / 255, 10);
    expect(inkColor({ tool: "highlighter", rgba: 0xffd60a80 }).alpha).toBeCloseTo(
      (128 / 255) * (96 / 255),
      10,
    );
  });
});

describe("stroke paths", () => {
  const pen = { tool: "pen", widthPx: 4 } as const;

  test("points are placed by fraction of the display minus one pixel", () => {
    expect(strokePath(pen, [{ x: 1, y: 1 }], { width: 1920, height: 1080 })).toBe(
      "M1919 1079L1919 1079",
    );
  });

  test("a pen goes through the points with curves that end on the midpoints", () => {
    const points = [
      { x: 0, y: 0 },
      { x: 0.5, y: 0.5 },
      { x: 1, y: 1 },
    ];
    expect(strokePath(pen, points, SQUARE)).toBe("M0 0Q50 50 75 75L100 100");
    expect(strokePath(pen, points.slice(0, 2), SQUARE)).toBe("M0 0L50 50");
  });

  test("a single point is a dot", () => {
    expect(strokePath(pen, [{ x: 0.5, y: 0.5 }], SQUARE)).toBe("M50 50L50 50");
  });

  test("a highlighter is drawn like a pen", () => {
    const points = [
      { x: 0, y: 0 },
      { x: 1, y: 1 },
    ];
    expect(strokePath({ tool: "highlighter", widthPx: 20 }, points, SQUARE)).toBe(
      strokePath(pen, points, SQUARE),
    );
  });

  test("a rectangle is four sides between its two corners", () => {
    const points = [
      { x: 0.1, y: 0.2 },
      { x: 0.6, y: 0.7 },
    ];
    expect(strokePath({ tool: "rectangle", widthPx: 4 }, points, SQUARE)).toBe(
      "M10 20L60 20L60 70L10 70Z",
    );
  });

  test("an arrow is a shaft and two wings at 30 degrees, longer for thicker ink", () => {
    const points = [
      { x: 0, y: 0 },
      { x: 1, y: 0 },
    ];
    // Four widths long is 16, which is more than the minimum of 12 and less than 55% of the shaft.
    expect(strokePath({ tool: "arrow", widthPx: 4 }, points, SQUARE)).toBe(
      "M0 0L100 0M86.14 -8L100 0L86.14 8",
    );
    const [, , , , wingX, wingY] = numbers(
      strokePath({ tool: "arrow", widthPx: 1 }, points, SQUARE),
    );
    // Thin ink still gets a wing of at least 12.
    expect(Math.hypot(100 - (wingX ?? 0), wingY ?? 0)).toBeCloseTo(12, 1);
  });

  test("an arrow's wing is never longer than 55% of the shaft", () => {
    const points = [
      { x: 0, y: 0 },
      { x: 0.1, y: 0 },
    ];
    const [, , tipX, , wingX, wingY] = numbers(
      strokePath({ tool: "arrow", widthPx: 8 }, points, SQUARE),
    );
    expect(Math.hypot((tipX ?? 0) - (wingX ?? 0), wingY ?? 0)).toBeCloseTo(5.5, 1);
  });

  test("shapes with one point and arrows of no length are dots, and no points draw nothing", () => {
    expect(strokePath({ tool: "arrow", widthPx: 4 }, [{ x: 0.2, y: 0.2 }], SQUARE)).toBe(
      "M20 20L20 20",
    );
    expect(
      strokePath(
        { tool: "arrow", widthPx: 4 },
        [
          { x: 0.2, y: 0.2 },
          { x: 0.2, y: 0.2 },
        ],
        SQUARE,
      ),
    ).toBe("M20 20L20 20");
    expect(strokePath(pen, [], SQUARE)).toBe("");
  });
});

describe("where things are on the picture", () => {
  test("a point's fraction of the picture counts pixels, not the gaps between them", () => {
    const { x, y } = pictureFraction({ x: 1, y: 1 }, { width: 1920, height: 1080 });
    expect(x).toBeCloseTo(1919 / 1920, 10);
    expect(y).toBeCloseTo(1079 / 1080, 10);
    expect(pictureFraction({ x: 0, y: 0 }, SQUARE)).toEqual({ x: 0, y: 0 });
  });

  test("a name tag goes to the other side of the tip near the right and bottom edges", () => {
    const picture = { width: 1000, height: 600 };
    const tag = { width: 80, height: 20 };
    expect(tagFlip({ x: 0.5, y: 0.5 }, picture, tag)).toEqual({ flipX: false, flipY: false });
    expect(tagFlip({ x: 0.95, y: 0.5 }, picture, tag)).toEqual({ flipX: true, flipY: false });
    expect(tagFlip({ x: 0.5, y: 0.97 }, picture, tag)).toEqual({ flipX: false, flipY: true });
    expect(tagFlip({ x: 0.02, y: 0.02 }, picture, tag)).toEqual({ flipX: false, flipY: false });
  });

  test("when neither side has room the tag stays where it is", () => {
    expect(
      tagFlip({ x: 0.3, y: 0.5 }, { width: 100, height: 600 }, { width: 144, height: 20 }).flipX,
    ).toBe(false);
  });

  test("a tag's size is guessed from its letters, wider for Chinese, never beyond its limit", () => {
    expect(estimateTagSize("Alice").width).toBe(47);
    expect(estimateTagSize("张三").width).toBe(36);
    expect(estimateTagSize("x".repeat(60)).width).toBe(144);
  });
});
