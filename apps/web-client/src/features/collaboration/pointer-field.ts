/** How long a pointer may sit still before it starts to fade, and how long the fade takes. */
export const POINTER_IDLE_MS = 3000;
export const POINTER_FADE_MS = 400;
/** Time constant of the smoothing between two samples; samples arrive about every 33 ms. */
const SMOOTHING_MS = 45;
const MAX_STEP_MS = 100;

export interface PointerFrame {
  id: string;
  displayId: string;
  x: number;
  y: number;
  /** 1 while the pointer is live, fading to 0 once it has been still for a while. */
  opacity: number;
}

interface Tracked {
  displayId: string;
  targetX: number;
  targetY: number;
  x: number;
  y: number;
  movedAt: number;
  drawnAt: number;
}

/**
 * The pointers of the other people, as the screen should show them: moved smoothly between the
 * samples the host sends, faded out when they have been still for three seconds, gone when the
 * sender hides them. It holds no timers; whoever draws calls `frame` with a clock.
 */
export class PointerField {
  private readonly pointers = new Map<string, Tracked>();

  get size(): number {
    return this.pointers.size;
  }

  /** A new sample, or `null` to hide the pointer. */
  update(id: string, point: { displayId: string; x: number; y: number } | null, now: number): void {
    if (point === null) {
      this.pointers.delete(id);
      return;
    }
    const known = this.pointers.get(id);
    // A pointer that was gone, or that jumped to another display, appears where it is.
    const fresh = !known || known.displayId !== point.displayId || this.faded(known, now);
    this.pointers.set(id, {
      displayId: point.displayId,
      targetX: point.x,
      targetY: point.y,
      x: fresh ? point.x : known.x,
      y: fresh ? point.y : known.y,
      movedAt: now,
      drawnAt: fresh ? now : known.drawnAt,
    });
  }

  remove(id: string): void {
    this.pointers.delete(id);
  }

  /** Drops pointers whose sender is no longer there. */
  keepOnly(ids: ReadonlySet<string>): void {
    for (const id of [...this.pointers.keys()]) if (!ids.has(id)) this.pointers.delete(id);
  }

  /** Advances to `now` and returns what to draw; faded-out pointers are forgotten. */
  frame(now: number, reducedMotion: boolean): PointerFrame[] {
    const frames: PointerFrame[] = [];
    for (const [id, pointer] of [...this.pointers]) {
      const idle = now - pointer.movedAt;
      if (idle >= POINTER_IDLE_MS + POINTER_FADE_MS) {
        this.pointers.delete(id);
        continue;
      }
      const step = Math.min(MAX_STEP_MS, Math.max(0, now - pointer.drawnAt));
      const share = reducedMotion ? 1 : 1 - Math.exp(-step / SMOOTHING_MS);
      pointer.x += (pointer.targetX - pointer.x) * share;
      pointer.y += (pointer.targetY - pointer.y) * share;
      pointer.drawnAt = now;
      const opacity = idle < POINTER_IDLE_MS ? 1 : 1 - (idle - POINTER_IDLE_MS) / POINTER_FADE_MS;
      frames.push({
        id,
        displayId: pointer.displayId,
        x: pointer.x,
        y: pointer.y,
        // Reduced motion: no gradual fade, the pointer is simply there or not.
        opacity: reducedMotion ? (idle < POINTER_IDLE_MS ? 1 : 0) : opacity,
      });
    }
    return frames;
  }

  private faded(pointer: Tracked, now: number): boolean {
    return now - pointer.movedAt >= POINTER_IDLE_MS + POINTER_FADE_MS;
  }
}
