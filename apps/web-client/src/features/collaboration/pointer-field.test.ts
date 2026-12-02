import { describe, expect, test } from "vitest";
import { POINTER_FADE_MS, POINTER_IDLE_MS, PointerField } from "./pointer-field";

const at = (x: number, y: number, displayId = "1") => ({ displayId, x, y });

describe("PointerField", () => {
  test("a first sample is drawn exactly where it was sent", () => {
    const field = new PointerField();
    field.update("2", at(0.4, 0.6), 0);
    expect(field.frame(0, false)).toEqual([
      { id: "2", displayId: "1", x: 0.4, y: 0.6, opacity: 1 },
    ]);
  });

  test("moves toward a new sample step by step instead of jumping", () => {
    const field = new PointerField();
    field.update("2", at(0, 0), 0);
    field.frame(0, false);
    field.update("2", at(1, 1), 10);
    const [first] = field.frame(16, false);
    const [second] = field.frame(33, false);
    let last = second;
    for (let time = 50; time <= 400; time += 16) last = field.frame(time, false)[0];
    expect(first?.x).toBeGreaterThan(0);
    expect(first?.x).toBeLessThan(1);
    expect(second?.x).toBeGreaterThan(first?.x ?? 1);
    expect(last?.x).toBeGreaterThan(0.95);
  });

  test("with reduced motion it lands on the sample at once", () => {
    const field = new PointerField();
    field.update("2", at(0, 0), 0);
    field.frame(0, true);
    field.update("2", at(1, 1), 10);
    expect(field.frame(16, true)[0]).toMatchObject({ x: 1, y: 1 });
  });

  test("stays solid for three seconds, then fades and is forgotten", () => {
    const field = new PointerField();
    field.update("2", at(0.5, 0.5), 0);
    expect(field.frame(POINTER_IDLE_MS - 1, false)[0]?.opacity).toBe(1);
    const half = field.frame(POINTER_IDLE_MS + POINTER_FADE_MS / 2, false)[0];
    expect(half?.opacity).toBeCloseTo(0.5, 2);
    expect(field.frame(POINTER_IDLE_MS + POINTER_FADE_MS, false)).toEqual([]);
    expect(field.size).toBe(0);
  });

  test("with reduced motion the fade is a plain disappearance", () => {
    const field = new PointerField();
    field.update("2", at(0.5, 0.5), 0);
    expect(field.frame(POINTER_IDLE_MS + 100, true)[0]?.opacity).toBe(0);
  });

  test("a new sample restarts the idle time", () => {
    const field = new PointerField();
    field.update("2", at(0.1, 0.1), 0);
    field.update("2", at(0.2, 0.2), 2500);
    expect(field.frame(4000, false)[0]?.opacity).toBe(1);
  });

  test("hiding removes the pointer at once", () => {
    const field = new PointerField();
    field.update("2", at(0.1, 0.1), 0);
    field.update("2", null, 5);
    expect(field.frame(6, false)).toEqual([]);
  });

  test("a pointer that changes display does not slide across", () => {
    const field = new PointerField();
    field.update("2", at(0, 0, "1"), 0);
    field.frame(0, false);
    field.update("2", at(0.9, 0.9, "2"), 20);
    expect(field.frame(21, false)[0]).toMatchObject({ displayId: "2", x: 0.9, y: 0.9 });
  });

  test("keepOnly forgets people who left", () => {
    const field = new PointerField();
    field.update("2", at(0.1, 0.1), 0);
    field.update("3", at(0.3, 0.3), 0);
    field.keepOnly(new Set(["3"]));
    expect(field.frame(1, false).map((frame) => frame.id)).toEqual(["3"]);
  });
});
