import { afterEach, describe, expect, test, vi } from "vitest";
import {
  CTRL_ALT_DEL,
  findRemoteEditor,
  isRemoteInput,
  releaseRemoteKeyboard,
  sendKeyChord,
  sendWheel,
  setSoftKeyboard,
} from "./remote-input";

afterEach(() => {
  document.body.replaceChildren();
});

describe("remote input helpers", () => {
  test("the canvas and the SDK's text field count as the remote keyboard, nothing else", () => {
    const canvas = document.createElement("canvas");
    const editor = document.createElement("textarea");
    const input = document.createElement("input");
    const nested = document.createElement("textarea");
    const wrapper = document.createElement("div");
    wrapper.append(nested);
    document.body.append(canvas, editor, input, wrapper);

    expect(isRemoteInput(canvas, canvas)).toBe(true);
    expect(isRemoteInput(editor, canvas)).toBe(true);
    expect(isRemoteInput(input, canvas)).toBe(false);
    expect(isRemoteInput(nested, canvas)).toBe(false);
    expect(isRemoteInput(null, canvas)).toBe(false);
  });

  test("releasing blurs the remote keyboard but leaves other fields alone", () => {
    const canvas = document.createElement("canvas");
    canvas.tabIndex = 0;
    const input = document.createElement("input");
    document.body.append(canvas, input);

    canvas.focus();
    releaseRemoteKeyboard(canvas);
    expect(canvas).not.toHaveFocus();

    input.focus();
    releaseRemoteKeyboard(canvas);
    expect(input).toHaveFocus();
  });

  test("a chord presses in order and releases in reverse", () => {
    const canvas = document.createElement("canvas");
    const seen: string[] = [];
    canvas.addEventListener("keydown", (e) => seen.push(`+${e.code}`));
    canvas.addEventListener("keyup", (e) => seen.push(`-${e.code}`));
    sendKeyChord(canvas, CTRL_ALT_DEL);
    expect(seen).toEqual([
      "+ControlLeft",
      "+AltLeft",
      "+Delete",
      "-Delete",
      "-AltLeft",
      "-ControlLeft",
    ]);
  });

  test("scrolling arrives as a cancelable pixel wheel event", () => {
    const canvas = document.createElement("canvas");
    const handler = vi.fn((e: WheelEvent) => e.preventDefault());
    canvas.addEventListener("wheel", handler);
    sendWheel(canvas, 3, -40);
    const event = handler.mock.calls[0]?.[0];
    expect(event).toMatchObject({ deltaX: 3, deltaY: -40, deltaMode: 0, defaultPrevented: true });
  });

  test("the soft keyboard is kept down until asked for", () => {
    const editor = document.createElement("textarea");
    document.body.append(editor);
    expect(findRemoteEditor()).toBe(editor);

    setSoftKeyboard(false);
    expect(editor.inputMode).toBe("none");
    setSoftKeyboard(true);
    expect(editor.inputMode).toBe("text");
    expect(editor).toHaveFocus();
  });
});
