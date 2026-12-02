import type { AnnotationStroke, AnnotationUpdate, CoreAnnotationUpdate } from "./types";

const maxStrokes = 512;
const maxPoints = 4096;
const fadeMs = 400;

export class AnnotationBoard {
  private ink = new Map<string, AnnotationStroke>();
  private staging: Map<string, AnnotationStroke> | null = null;

  snapshot(): readonly AnnotationStroke[] {
    const now = Date.now();
    return [...this.ink.values()].filter(
      ({ style, endedAtMs }) =>
        endedAtMs === null ||
        style.fadeAfterMs === 0 ||
        now < endedAtMs + style.fadeAfterMs + fadeMs,
    );
  }

  clear(): AnnotationUpdate {
    this.ink.clear();
    this.staging = null;
    return { kind: "snapshot", strokes: [] };
  }

  apply(update: CoreAnnotationUpdate): AnnotationUpdate | null {
    switch (update.kind) {
      case "snapshotBegin":
        this.staging = new Map();
        return null;
      case "snapshotStroke":
        if (this.staging && this.staging.size < maxStrokes) {
          const { endedAgoMs, ...stroke } = update.stroke;
          if (stroke.style.tool !== "eraser") {
            this.staging.set(stroke.strokeId, {
              ...stroke,
              endedAtMs: endedAgoMs === null ? null : Date.now() - endedAgoMs,
            });
          }
        }
        return null;
      case "snapshotEnd":
        if (!this.staging) return null;
        this.ink = this.staging;
        this.staging = null;
        return { kind: "snapshot", strokes: this.snapshot() };
      case "start": {
        if (update.style.tool !== "eraser") {
          this.ink = new Map(this.snapshot().map((stroke) => [stroke.strokeId, stroke]));
          const oldest = this.ink.keys().next().value;
          if (this.ink.size >= maxStrokes && oldest !== undefined) this.ink.delete(oldest);
          const { strokeId, participantId, displayId, style, point } = update;
          this.ink.set(strokeId, {
            strokeId,
            participantId,
            displayId,
            style,
            points: [point],
            endedAtMs: null,
          });
        }
        break;
      }
      case "points": {
        const stroke = this.ink.get(update.strokeId);
        if (stroke) {
          const shape = stroke.style.tool === "arrow" || stroke.style.tool === "rectangle";
          const points = shape
            ? [...stroke.points.slice(0, 1), ...update.points.slice(-1)]
            : [...stroke.points, ...update.points.slice(0, maxPoints - stroke.points.length)];
          this.ink.set(stroke.strokeId, { ...stroke, points });
        }
        break;
      }
      case "end": {
        const stroke = this.ink.get(update.strokeId);
        if (stroke) this.ink.set(stroke.strokeId, { ...stroke, endedAtMs: Date.now() });
        break;
      }
      case "clear":
        for (const [id, stroke] of this.ink) {
          if (update.all || stroke.participantId === update.participantId) this.ink.delete(id);
        }
        break;
      case "removed":
        for (const id of update.strokeIds) this.ink.delete(id);
        break;
    }
    return update;
  }
}
