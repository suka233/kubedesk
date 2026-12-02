/**
 * Helpers that sit beside the SDK's own canvas input: keyboard-focus bookkeeping, key chords,
 * touch scrolling and the soft keyboard. The SDK listens for keyboard and wheel events on the
 * canvas, so chords and scroll gestures are delivered by dispatching those events there.
 */

/** Whether a focused element belongs to the remote keyboard (the canvas or the SDK's text sink). */
export function isRemoteInput(element: EventTarget | null, canvas: HTMLElement | null): boolean {
  if (!(element instanceof HTMLElement)) return false;
  if (canvas !== null && element === canvas) return true;
  // The SDK parks its invisible text field directly under <body>, outside the app's own tree.
  return element.tagName === "TEXTAREA" && element.parentElement === document.body;
}

/** Releases the remote keyboard by blurring whichever element holds it. */
export function releaseRemoteKeyboard(canvas: HTMLElement | null): void {
  const active = document.activeElement;
  if (active instanceof HTMLElement && isRemoteInput(active, canvas)) active.blur();
}

/** Puts keyboard focus on the canvas so key presses go to the remote device. */
export function captureRemoteKeyboard(canvas: HTMLElement | null): void {
  canvas?.focus({ preventScroll: true });
}

/** Presses the keys in order, then releases them in reverse, as one chord. */
export function sendKeyChord(canvas: HTMLElement, codes: readonly string[]): void {
  const init = (code: string): KeyboardEventInit => ({
    code,
    key: "",
    bubbles: true,
    cancelable: true,
  });
  for (const code of codes) canvas.dispatchEvent(new KeyboardEvent("keydown", init(code)));
  for (const code of [...codes].reverse()) {
    canvas.dispatchEvent(new KeyboardEvent("keyup", init(code)));
  }
}

export const CTRL_ALT_DEL = ["ControlLeft", "AltLeft", "Delete"] as const;

/** Scrolls the remote screen; positive `dy` scrolls down, like a mouse wheel. */
export function sendWheel(canvas: HTMLElement, dx: number, dy: number): void {
  canvas.dispatchEvent(
    new WheelEvent("wheel", {
      deltaX: dx,
      deltaY: dy,
      deltaMode: 0,
      bubbles: true,
      cancelable: true,
    }),
  );
}

/** The SDK's invisible text field, which also receives IME and soft-keyboard input. */
export function findRemoteEditor(): HTMLTextAreaElement | null {
  for (const child of document.body.children) {
    if (child instanceof HTMLTextAreaElement) return child;
  }
  return null;
}

/**
 * Chooses whether tapping the screen raises the on-screen keyboard. The SDK focuses its text
 * field on every tap, which on a tablet would pop the keyboard up constantly; `inputMode` "none"
 * keeps it down until the person asks for it.
 */
export function setSoftKeyboard(visible: boolean): void {
  const editor = findRemoteEditor();
  if (!editor) return;
  editor.inputMode = visible ? "text" : "none";
  if (visible) editor.focus({ preventScroll: true });
  else if (document.activeElement === editor) {
    // Re-focusing makes the browser re-evaluate inputmode and lower the keyboard.
    editor.blur();
    editor.focus({ preventScroll: true });
  }
}

/** True on devices whose primary pointer is a finger. */
export function hasCoarsePointer(): boolean {
  return typeof window.matchMedia === "function" && window.matchMedia("(pointer: coarse)").matches;
}

interface KeyboardLockApi {
  lock(keyCodes?: string[]): Promise<void>;
  unlock(): void;
}

/** The Keyboard Lock API where the browser provides it (Chromium); `null` elsewhere. */
export function keyboardLockApi(): KeyboardLockApi | null {
  const keyboard = (navigator as Navigator & { keyboard?: Partial<KeyboardLockApi> }).keyboard;
  return keyboard?.lock && keyboard.unlock ? (keyboard as KeyboardLockApi) : null;
}
