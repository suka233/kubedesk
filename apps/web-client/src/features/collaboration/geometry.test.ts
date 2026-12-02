import { describe, expect, test } from "vitest";
import { clampFraction, containedBox, toDisplayFraction } from "./geometry";

const box = { left: 10, top: 20, width: 1000, height: 500 };

describe("containedBox", () => {
  test("a wide display fills the width of a wide box and is centred vertically", () => {
    expect(
      containedBox({ left: 0, top: 0, width: 800, height: 800 }, { width: 1920, height: 1080 }),
    ).toEqual({ left: 0, top: 800 / 2 - 450 / 2, width: 800, height: 450 });
  });

  test("a display that is relatively taller leaves bars at the sides", () => {
    const picture = containedBox(box, { width: 1000, height: 1000 });
    expect(picture).toEqual({ left: 260, top: 20, width: 500, height: 500 });
  });

  test("an empty content size yields an empty box", () => {
    expect(containedBox(box, { width: 0, height: 0 }).width).toBe(0);
  });
});

describe("toDisplayFraction", () => {
  const content = { width: 1000, height: 1000 };

  test("maps the corners and the middle of the picture", () => {
    expect(toDisplayFraction(box, content, 260, 20)).toEqual({ x: 0, y: 0 });
    expect(toDisplayFraction(box, content, 760, 520)).toEqual({ x: 1, y: 1 });
    expect(toDisplayFraction(box, content, 510, 270)).toEqual({ x: 0.5, y: 0.5 });
  });

  test("returns null on the bars beside the picture", () => {
    expect(toDisplayFraction(box, content, 100, 270)).toBeNull();
    expect(toDisplayFraction(box, content, 900, 270)).toBeNull();
  });
});

test("clampFraction keeps values within 0 and 1", () => {
  expect(clampFraction(-0.2)).toBe(0);
  expect(clampFraction(1.4)).toBe(1);
  expect(clampFraction(0.3)).toBe(0.3);
});
