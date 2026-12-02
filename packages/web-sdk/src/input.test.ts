// @vitest-environment jsdom
import { readFileSync } from "node:fs";
import { URL as FileURL } from "node:url";
import { afterEach, beforeAll, expect, test, vi } from "vitest";
import { initSync, key_usage } from "../wasm/kd_web.js";
import { CanvasInput, pointerPosition } from "./input";
import type { Display, InputAction } from "./types";

beforeAll(() => {
  initSync({ module: readFileSync(new FileURL("../wasm/kd_web_bg.wasm", import.meta.url)) });
});
afterEach(() => {
  document.body.replaceChildren();
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});
const display: Display = {
  id: "1",
  name: "Display",
  width: 320,
  height: 180,
  scale: 2,
  x: 0,
  y: 0,
  primary: true,
};

test("pointer mapping excludes borders and uses physical display pixels", () => {
  const rect = { left: 10, top: 20, width: 640, height: 480 };
  expect(pointerPosition(rect, display, 10, 20)).toBeUndefined();
  expect(pointerPosition(rect, display, 330, 260)).toEqual({ x: 160, y: 90 });
  expect(pointerPosition(rect, display, 1000, -10, true)).toEqual({ x: 319, y: 0 });
});

test("physical modifiers and IME commits are ordered, and blur releases held keys", () => {
  const canvas = document.createElement("canvas");
  document.body.append(canvas);
  const received: InputAction[] = [];
  const input = new CanvasInput(
    canvas,
    () => display,
    key_usage,
    (event) => received.push(event),
  );
  const editor = document.querySelector("textarea") as HTMLTextAreaElement;
  editor.dispatchEvent(new KeyboardEvent("keydown", { code: "ControlLeft" }));
  editor.dispatchEvent(new KeyboardEvent("keydown", { code: "KeyA" }));
  editor.dispatchEvent(new Event("blur"));
  expect(received).toEqual([
    { type: "key", code: "ControlLeft", down: true, modifiers: 1 },
    { type: "key", code: "KeyA", down: true, modifiers: 1 },
    { type: "key", code: "ControlLeft", down: false, modifiers: 0 },
    { type: "key", code: "KeyA", down: false, modifiers: 0 },
  ]);
  received.length = 0;
  editor.dispatchEvent(new CompositionEvent("compositionstart"));
  editor.dispatchEvent(new KeyboardEvent("keydown", { code: "KeyA", isComposing: true }));
  editor.dispatchEvent(new CompositionEvent("compositionend", { data: "中文🙂" }));
  editor.value = "中文🙂";
  editor.dispatchEvent(new InputEvent("input", { data: "中文🙂" }));
  expect(received).toEqual([{ type: "text", text: "中文🙂" }]);
  input.detach();
  editor.dispatchEvent(new KeyboardEvent("keydown", { code: "KeyA" }));
  expect(received).toHaveLength(1);
  expect(document.querySelector("textarea")).toBeNull();
});

test("permission revocation forgets held input while the host releases its own state", () => {
  const canvas = document.createElement("canvas");
  document.body.append(canvas);
  const received: InputAction[] = [];
  const input = new CanvasInput(
    canvas,
    () => display,
    key_usage,
    (event) => received.push(event),
  );
  canvas.dispatchEvent(new KeyboardEvent("keydown", { code: "KeyA" }));
  input.setEnabled(false);
  canvas.dispatchEvent(new KeyboardEvent("keyup", { code: "KeyA" }));
  input.detach();
  expect(received).toEqual([{ type: "key", code: "KeyA", down: true, modifiers: 0 }]);
});

test("chorded mouse buttons follow pointermove transitions and release outside the canvas", () => {
  const canvas = document.createElement("canvas");
  document.body.append(canvas);
  vi.spyOn(canvas, "getBoundingClientRect").mockReturnValue(new DOMRect(0, 0, 320, 180));
  const captured = new Set<number>();
  canvas.setPointerCapture = (id) => {
    captured.add(id);
  };
  canvas.hasPointerCapture = (id) => captured.has(id);
  canvas.releasePointerCapture = (id) => {
    captured.delete(id);
  };
  vi.stubGlobal("requestAnimationFrame", () => 1);
  vi.stubGlobal("cancelAnimationFrame", () => {});
  const received: InputAction[] = [];
  const input = new CanvasInput(
    canvas,
    () => display,
    key_usage,
    (event) => received.push(event),
  );
  const pointer = (type: string, button: number, buttons: number, x = 10) => {
    const event = new MouseEvent(type, { button, buttons, clientX: x, clientY: 20 });
    Object.defineProperties(event, { isPrimary: { value: true }, pointerId: { value: 1 } });
    canvas.dispatchEvent(event);
  };
  pointer("pointerdown", 0, 1);
  pointer("pointermove", 2, 3);
  pointer("pointermove", 0, 2, 500);
  pointer("pointerup", 2, 0, 500);
  expect(received.filter((event) => event.type === "button")).toEqual([
    { type: "button", button: 1, down: true },
    { type: "button", button: 2, down: true },
    { type: "button", button: 1, down: false },
    { type: "button", button: 2, down: false },
  ]);
  expect(received).toContainEqual({ type: "move", displayId: "1", x: 319, y: 20 });
  expect(captured.size).toBe(0);
  const count = received.length;
  input.detach();
  expect(received).toHaveLength(count);
});
