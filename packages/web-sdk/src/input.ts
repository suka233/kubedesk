import type { Display, InputAction } from "./types";

/** Maps a contained image to display-local physical pixels, excluding black borders. */
export function pointerPosition(
  rect: Pick<DOMRect, "left" | "top" | "width" | "height">,
  display: Pick<Display, "width" | "height">,
  x: number,
  y: number,
  clamp = false,
): { x: number; y: number } | undefined {
  const scale = Math.min(rect.width / display.width, rect.height / display.height);
  if (!(scale > 0)) return undefined;
  const px = (x - rect.left - (rect.width - display.width * scale) / 2) / scale;
  const py = (y - rect.top - (rect.height - display.height * scale) / 2) / scale;
  if (!clamp && (px < 0 || py < 0 || px >= display.width || py >= display.height)) return undefined;
  return {
    x: Math.max(0, Math.min(display.width - 1, Math.floor(px))),
    y: Math.max(0, Math.min(display.height - 1, Math.floor(py))),
  };
}

/** Owns DOM listeners and releases all locally held input on focus or attachment changes. */
export class CanvasInput {
  private readonly abort = new AbortController();
  private readonly editor = document.createElement("textarea");
  private readonly keys = new Map<string, number>();
  private readonly buttons = new Set<number>();
  private enabled = true;
  private composing = false;
  private committed: string | undefined;
  private move: InputAction | undefined;
  private animation: number | undefined;
  private readonly previous: { tabIndex: number; objectFit: string; touchAction: string };

  constructor(
    private readonly canvas: HTMLCanvasElement,
    private readonly display: () => Display | undefined,
    private readonly usage: (code: string) => number,
    private readonly send: (action: InputAction) => void,
  ) {
    this.previous = {
      tabIndex: canvas.tabIndex,
      objectFit: canvas.style.objectFit,
      touchAction: canvas.style.touchAction,
    };
    canvas.tabIndex = 0;
    canvas.style.objectFit = "contain";
    canvas.style.touchAction = "none";
    this.editor.setAttribute("aria-label", "Remote keyboard and text input");
    this.editor.autocomplete = "off";
    this.editor.autocapitalize = "off";
    this.editor.spellcheck = false;
    this.editor.tabIndex = -1;
    Object.assign(this.editor.style, {
      position: "fixed",
      width: "1px",
      height: "1px",
      opacity: "0",
      padding: "0",
      border: "0",
      resize: "none",
      pointerEvents: "none",
    });
    document.body.append(this.editor);
    const signal = this.abort.signal;
    canvas.addEventListener("pointermove", (event) => this.pointerMove(event), { signal });
    canvas.addEventListener("pointerdown", (event) => this.pointerDown(event), { signal });
    canvas.addEventListener("pointerup", (event) => this.pointerUp(event), { signal });
    canvas.addEventListener("pointercancel", () => this.release(), { signal });
    canvas.addEventListener("lostpointercapture", () => this.releaseButtons(), { signal });
    canvas.addEventListener(
      "contextmenu",
      (event) => {
        if (this.enabled) event.preventDefault();
      },
      { signal },
    );
    canvas.addEventListener(
      "wheel",
      (event) => {
        if (!this.enabled) return;
        event.preventDefault();
        this.flushMove();
        const page = event.deltaMode === 2 ? canvas.clientHeight : 1;
        this.send({
          type: "wheel",
          dx: event.deltaX * page,
          dy: event.deltaY * page,
          pixels: event.deltaMode !== 1,
        });
      },
      { signal, passive: false },
    );
    for (const element of [canvas, this.editor]) {
      element.addEventListener("keydown", (event) => this.key(event as KeyboardEvent, true), {
        signal,
      });
      element.addEventListener("keyup", (event) => this.key(event as KeyboardEvent, false), {
        signal,
      });
      element.addEventListener("blur", () => this.release(), { signal });
    }
    this.editor.addEventListener(
      "compositionstart",
      () => {
        this.release();
        this.composing = true;
      },
      { signal },
    );
    this.editor.addEventListener(
      "compositionend",
      (event) => {
        this.composing = false;
        this.committed = event.data;
        if (this.enabled && event.data) this.send({ type: "text", text: event.data });
        this.editor.value = "";
      },
      { signal },
    );
    this.editor.addEventListener(
      "input",
      () => {
        if (this.composing) return;
        const text = this.editor.value;
        this.editor.value = "";
        if (this.enabled && text && text !== this.committed) this.send({ type: "text", text });
        this.committed = undefined;
      },
      { signal },
    );
    this.editor.addEventListener(
      "paste",
      (event) => {
        if (!this.enabled) return;
        event.preventDefault();
        const text = event.clipboardData?.getData("text/plain");
        if (text) this.send({ type: "text", text });
      },
      { signal },
    );
    window.addEventListener("blur", () => this.release(), { signal });
    document.addEventListener(
      "visibilitychange",
      () => {
        if (document.hidden) this.release();
      },
      { signal },
    );
  }

  setEnabled(enabled: boolean): void {
    this.enabled = enabled;
    this.canvas.style.touchAction = enabled ? "none" : this.previous.touchAction;
    if (!enabled) this.clearHeld();
  }

  private position(event: PointerEvent) {
    const display = this.display();
    if (!display) return undefined;
    const position = pointerPosition(
      this.canvas.getBoundingClientRect(),
      display,
      event.clientX,
      event.clientY,
      this.buttons.size > 0,
    );
    return position ? { type: "move" as const, displayId: display.id, ...position } : undefined;
  }

  private pointerMove(event: PointerEvent): void {
    if (!this.enabled || !event.isPrimary) return;
    const position = this.position(event);
    if (!position) return;
    this.move = position;
    // Additional button transitions arrive as pointermove during a captured drag.
    if (this.buttons.size > 0) this.syncButtons(event.buttons);
    if (this.move && this.animation === undefined)
      this.animation = requestAnimationFrame(() => this.flushMove());
  }

  private pointerDown(event: PointerEvent): void {
    if (!this.enabled || !event.isPrimary) return;
    const position = this.position(event);
    const button = [1, 3, 2, 4, 5][event.button];
    if (!position || !button) return;
    event.preventDefault();
    this.editor.style.left = `${event.clientX}px`;
    this.editor.style.top = `${event.clientY}px`;
    this.editor.focus({ preventScroll: true });
    this.canvas.setPointerCapture(event.pointerId);
    this.move = position;
    this.flushMove();
    this.buttons.add(button);
    this.send({ type: "button", button, down: true });
  }

  private pointerUp(event: PointerEvent): void {
    if (!this.enabled || !event.isPrimary || this.buttons.size === 0) return;
    event.preventDefault();
    this.flushMove();
    this.syncButtons(event.buttons);
    if (this.buttons.size === 0 && this.canvas.hasPointerCapture(event.pointerId)) {
      this.canvas.releasePointerCapture(event.pointerId);
    }
  }

  private syncButtons(mask: number): void {
    for (const [index, bit] of [1, 2, 4, 8, 16].entries()) {
      const button = index + 1;
      const down = (mask & bit) !== 0;
      if (down === this.buttons.has(button)) continue;
      this.flushMove();
      if (down) this.buttons.add(button);
      else this.buttons.delete(button);
      this.send({ type: "button", button, down });
    }
  }

  private key(event: KeyboardEvent, down: boolean): void {
    if (
      !this.enabled ||
      this.composing ||
      event.isComposing ||
      ["Process", "Dead"].includes(event.key)
    )
      return;
    if (event.code === "Escape" && event.ctrlKey && event.altKey) {
      event.preventDefault();
      this.release();
      this.editor.blur();
      this.canvas.blur();
      return;
    }
    const hid = this.usage(event.code);
    if (!hid) return;
    event.preventDefault();
    if (down) this.keys.set(event.code, hid);
    else if (!this.keys.delete(event.code)) return;
    let modifiers = 0;
    for (const value of this.keys.values()) {
      if (value >= 0x0700e0 && value <= 0x0700e7) modifiers |= 1 << (value - 0x0700e0);
    }
    this.send({ type: "key", code: event.code, down, modifiers });
    // Browsers may omit keyup after a reserved Meta shortcut.
    if (!down && (event.code === "MetaLeft" || event.code === "MetaRight")) this.release();
  }

  private flushMove(): void {
    if (this.animation !== undefined) cancelAnimationFrame(this.animation);
    this.animation = undefined;
    const move = this.move;
    this.move = undefined;
    if (this.enabled && move) this.send(move);
  }

  private releaseButtons(): void {
    if (this.enabled)
      for (const button of this.buttons) this.send({ type: "button", button, down: false });
    this.buttons.clear();
  }

  release(): void {
    this.flushMove();
    if (this.enabled)
      for (const code of this.keys.keys())
        this.send({ type: "key", code, down: false, modifiers: 0 });
    this.keys.clear();
    this.releaseButtons();
  }

  private clearHeld(): void {
    this.keys.clear();
    this.buttons.clear();
    this.move = undefined;
    if (this.animation !== undefined) cancelAnimationFrame(this.animation);
    this.animation = undefined;
  }

  detach(release = true): void {
    if (release) this.release();
    this.clearHeld();
    this.abort.abort();
    this.editor.remove();
    this.canvas.tabIndex = this.previous.tabIndex;
    this.canvas.style.objectFit = this.previous.objectFit;
    this.canvas.style.touchAction = this.previous.touchAction;
  }
}
