import type {
  AnnotationPoint,
  AnnotationStroke,
  AnnotationStyle,
  AnnotationUpdate,
} from "@kubedesk/web-sdk";

/** Ink that is set to fade goes from solid to nothing over this long. */
export const FADE_MS = 400;
/** A name tag stays this long after its author lifts the pen, then fades over `FADE_MS`. */
export const TAG_HOLD_MS = 1200;
/** More strokes than this and the oldest is dropped, as the SDK's own board does. */
const MAX_STROKES = 512;
const MAX_POINTS = 4096;

export interface InkStroke {
  id: string;
  participantId: string;
  displayId: string;
  style: AnnotationStyle;
  points: readonly AnnotationPoint[];
  /** `Date.now()` when the stroke was finished; null while it is being drawn. */
  endedAt: number | null;
}

export interface ShownStroke {
  stroke: InkStroke;
  /** 1 while solid, going to 0 as it fades. */
  opacity: number;
}

export interface ShownTag {
  participantId: string;
  displayId: string;
  /** The author's latest point. */
  point: AnnotationPoint;
  opacity: number;
}

/** What to draw at one moment, and when to look again. */
export interface InkFrame {
  strokes: readonly ShownStroke[];
  tags: readonly ShownTag[];
  /** Something is fading: draw again on the next frame. */
  animating: boolean;
  /** `Date.now()` of the next moment something starts to fade or goes; null if nothing will. */
  wakeAt: number | null;
}

export interface InkContext {
  now: number;
  /** This viewer's own ID: their strokes never get a tag. */
  selfId: string | null;
  /** The display being looked at; ink on the others is not on screen. */
  displayId: string | undefined;
  /** The person asked for less motion: ink and tags vanish instead of fading. */
  reduced: boolean;
}

/** Everything was cleared by `by`. `hadInk` tells whether any of it had been on the screen. */
export interface InkCleared {
  by: string;
  hadInk: boolean;
}

interface Tag {
  displayId: string;
  strokeId: string;
  point: AnnotationPoint;
  endedAt: number | null;
}

const isShape = (style: AnnotationStyle) => style.tool === "arrow" || style.tool === "rectangle";

/** When a thing that ended at `endedAt` starts to fade, or null if it never does. */
function fadeStart(endedAt: number | null, waitMs: number): number | null {
  return endedAt === null || waitMs <= 0 ? null : endedAt + waitMs;
}

/** 1 before the fade starts, then down to 0. Without a fade it simply goes at `start`. */
function opacityAt(start: number | null, now: number, reduced: boolean): number {
  if (start === null || now < start) return 1;
  return reduced ? 0 : Math.max(0, 1 - (now - start) / FADE_MS);
}

/**
 * The strokes everybody has drawn and the name tags of the people drawing them. It applies
 * the updates the SDK reports and says what is on the screen at any moment; it knows nothing
 * of React or the page.
 */
export class InkModel {
  private strokes = new Map<string, InkStroke>();
  private tags = new Map<string, Tag>();

  constructor(initial: readonly AnnotationStroke[] = []) {
    this.replace(initial);
  }

  /** Takes the SDK's whole picture. Strokes that arrive like this have no tags: nobody saw them drawn. */
  replace(strokes: readonly AnnotationStroke[]): void {
    this.strokes = new Map();
    this.tags = new Map();
    for (const stroke of strokes) {
      if (stroke.style.tool === "eraser") continue;
      this.strokes.set(stroke.strokeId, {
        id: stroke.strokeId,
        participantId: stroke.participantId,
        displayId: stroke.displayId,
        style: stroke.style,
        points: stroke.points,
        endedAt: stroke.endedAtMs,
      });
    }
  }

  /** Applies one update. Returns what was cleared if it was everybody's ink. */
  apply(update: AnnotationUpdate, context: InkContext): InkCleared | null {
    switch (update.kind) {
      case "snapshot":
        this.replace(update.strokes);
        return null;
      case "start": {
        // An eraser leaves nothing behind; the strokes it removes arrive as "removed".
        if (update.style.tool === "eraser") return null;
        if (this.strokes.size >= MAX_STROKES) {
          const oldest = this.strokes.keys().next().value;
          if (oldest !== undefined) this.strokes.delete(oldest);
        }
        this.strokes.set(update.strokeId, {
          id: update.strokeId,
          participantId: update.participantId,
          displayId: update.displayId,
          style: update.style,
          points: [update.point],
          endedAt: null,
        });
        this.follow(update.participantId, update.strokeId, update.displayId, update.point, context);
        return null;
      }
      case "points": {
        const stroke = this.strokes.get(update.strokeId);
        const latest = update.points[update.points.length - 1];
        if (!stroke || !latest) return null;
        const points = isShape(stroke.style)
          ? [...stroke.points.slice(0, 1), latest]
          : [...stroke.points, ...update.points.slice(0, MAX_POINTS - stroke.points.length)];
        this.strokes.set(stroke.id, { ...stroke, points });
        this.follow(stroke.participantId, stroke.id, stroke.displayId, latest, context);
        return null;
      }
      case "end": {
        const stroke = this.strokes.get(update.strokeId);
        if (!stroke) return null;
        this.strokes.set(stroke.id, { ...stroke, endedAt: context.now });
        const tag = this.tags.get(stroke.participantId);
        if (tag?.strokeId === stroke.id) tag.endedAt = context.now;
        return null;
      }
      case "clear": {
        if (update.all) {
          const hadInk = this.hasVisibleInk(context);
          this.strokes.clear();
          this.tags.clear();
          return { by: update.participantId, hadInk };
        }
        for (const [id, stroke] of this.strokes) {
          if (stroke.participantId === update.participantId) this.strokes.delete(id);
        }
        this.tags.delete(update.participantId);
        return null;
      }
      case "removed":
        for (const id of update.strokeIds) this.strokes.delete(id);
        for (const [who, tag] of this.tags) {
          if (update.strokeIds.includes(tag.strokeId)) this.tags.delete(who);
        }
        return null;
    }
  }

  /** The author is drawing right now: their tag goes to the tip of this stroke. */
  private follow(
    participantId: string,
    strokeId: string,
    displayId: string,
    point: AnnotationPoint,
    context: InkContext,
  ): void {
    if (participantId === context.selfId) return;
    this.tags.set(participantId, { displayId, strokeId, point, endedAt: null });
  }

  /** Whether ink of the display in view is on the screen right now. */
  hasVisibleInk({ now, displayId, reduced }: InkContext): boolean {
    for (const stroke of this.strokes.values()) {
      if (stroke.displayId !== displayId) continue;
      if (opacityAt(fadeStart(stroke.endedAt, stroke.style.fadeAfterMs), now, reduced) > 0) {
        return true;
      }
    }
    return false;
  }

  /** What is on the screen at `now`. Whatever has faded away is dropped for good. */
  frame(now: number, reduced: boolean): InkFrame {
    let animating = false;
    let wakeAt: number | null = null;
    const watch = (start: number | null) => {
      if (start === null) return;
      if (now < start) wakeAt = wakeAt === null ? start : Math.min(wakeAt, start);
      else if (!reduced) animating = true;
    };

    const strokes: ShownStroke[] = [];
    for (const [id, stroke] of this.strokes) {
      const start = fadeStart(stroke.endedAt, stroke.style.fadeAfterMs);
      const opacity = opacityAt(start, now, reduced);
      if (opacity <= 0) {
        this.strokes.delete(id);
        continue;
      }
      watch(start);
      strokes.push({ stroke, opacity });
    }

    const tags: ShownTag[] = [];
    for (const [participantId, tag] of this.tags) {
      const start = tag.endedAt === null ? null : tag.endedAt + TAG_HOLD_MS;
      const opacity = opacityAt(start, now, reduced);
      if (opacity <= 0) {
        this.tags.delete(participantId);
        continue;
      }
      watch(start);
      tags.push({ participantId, displayId: tag.displayId, point: tag.point, opacity });
    }
    return { strokes, tags, animating, wakeAt };
  }
}
