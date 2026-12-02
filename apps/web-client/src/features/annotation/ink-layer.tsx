import type { CollaborationParticipant, Display } from "@kubedesk/web-sdk";
import { memo, useCallback, useEffect, useRef, useState } from "react";
import type { SessionApi } from "../../app/connection";
import { useT } from "../../i18n";
import { identityStyle } from "../collaboration/colors";
import { nameOf } from "../collaboration/labels";
import { NameTag } from "../collaboration/stage";
import { useReducedMotion } from "../collaboration/use-reduced-motion";
import {
  estimateTagSize,
  inkColor,
  pictureFraction,
  type Size,
  strokePath,
  TAG_GAP,
  tagFlip,
} from "./ink-geometry";
import { InkModel, type InkStroke } from "./ink-model";

type InkSession = Pick<SessionApi, "on" | "annotationSnapshot">;

/** One stroke. Only a stroke whose points or opacity changed is drawn again. */
const StrokeShape = memo(function StrokeShape({
  stroke,
  opacity,
  width,
  height,
}: {
  stroke: InkStroke;
  opacity: number;
  width: number;
  height: number;
}) {
  const { rgb, alpha } = inkColor(stroke.style);
  return (
    <path
      data-stroke={stroke.id}
      data-author={stroke.participantId}
      data-tool={stroke.style.tool}
      d={strokePath(stroke.style, stroke.points, { width, height })}
      fill="none"
      stroke={rgb}
      strokeOpacity={alpha * opacity}
      strokeWidth={stroke.style.widthPx}
      strokeLinecap="round"
      strokeLinejoin="round"
    />
  );
});

/**
 * The ink everybody has drawn on the computer, over the picture, and a tag with the author's
 * name by each pen that is drawing. Viewing only: nothing here takes a pointer event.
 *
 * The strokes are SVG in the controlled display's own pixels, so they stay in step with the
 * picture however it is scaled. The model is read in the first render, so a viewer who joins
 * late sees what is already there without a blank frame first.
 */
export function InkLayer({
  session,
  participants,
  selfId,
  display,
  onClearedAll,
}: {
  session: InkSession;
  participants: readonly CollaborationParticipant[];
  selfId: string | null;
  /** The display being looked at. Until it is known there is nowhere to put any ink. */
  display: Display | undefined;
  /** Somebody cleared the whole screen while there was ink on it. */
  onClearedAll(participant: CollaborationParticipant): void;
}) {
  const t = useT();
  const reduced = useReducedMotion();
  const [model] = useState(() => new InkModel(session.annotationSnapshot));
  const [frame, setFrame] = useState(() => model.frame(Date.now(), reduced));
  const [boxElement, setBoxElement] = useState<HTMLDivElement | null>(null);
  const [measured, setMeasured] = useState<Size | null>(null);

  const people = new Map(participants.map((participant) => [participant.id, participant]));
  const live = useRef({ people, selfId, displayId: display?.id, reduced, onClearedAll });
  live.current = { people, selfId, displayId: display?.id, reduced, onClearedAll };
  const handles = useRef<{ raf: number | undefined; wake: number | undefined }>({
    raf: undefined,
    wake: undefined,
  });

  // Draws what is on the screen now, and arranges to draw again when something is about to change.
  const refresh = useCallback(() => {
    const timers = handles.current;
    timers.raf = undefined;
    window.clearTimeout(timers.wake);
    timers.wake = undefined;
    const next = model.frame(Date.now(), live.current.reduced);
    setFrame(next);
    if (next.animating) timers.raf = requestAnimationFrame(refresh);
    else if (next.wakeAt !== null) {
      timers.wake = window.setTimeout(refresh, Math.max(0, next.wakeAt - Date.now()));
    }
  }, [model]);

  // Updates come in faster than frames; they are drawn together on the next one.
  const schedule = useCallback(() => {
    if (handles.current.raf === undefined) handles.current.raf = requestAnimationFrame(refresh);
  }, [refresh]);

  useEffect(() => {
    const off = session.on("annotationUpdate", (update) => {
      const { selfId: self, displayId, reduced: calm, people: roster } = live.current;
      const cleared = model.apply(update, {
        now: Date.now(),
        selfId: self,
        displayId,
        reduced: calm,
      });
      schedule();
      const author = cleared?.hadInk ? roster.get(cleared.by) : undefined;
      if (author && author.id !== self) live.current.onClearedAll(author);
    });
    const timers = handles.current;
    return () => {
      off();
      if (timers.raf !== undefined) cancelAnimationFrame(timers.raf);
      window.clearTimeout(timers.wake);
      timers.raf = undefined;
      timers.wake = undefined;
    };
  }, [session, model, schedule]);

  // Whether ink fades or vanishes depends on the motion setting: look again when it changes.
  // biome-ignore lint/correctness/useExhaustiveDependencies: `reduced` is the trigger
  useEffect(() => schedule(), [reduced, schedule]);

  useEffect(() => {
    if (!boxElement || typeof ResizeObserver === "undefined") return;
    const observer = new ResizeObserver(([entry]) => {
      if (entry) setMeasured({ width: entry.contentRect.width, height: entry.contentRect.height });
    });
    observer.observe(boxElement);
    return () => observer.disconnect();
  }, [boxElement]);

  const strokes = frame.strokes.filter(({ stroke }) => stroke.displayId === display?.id);
  const tags = frame.tags.filter(
    ({ displayId, participantId }) => displayId === display?.id && people.has(participantId),
  );
  if (!display || (strokes.length === 0 && tags.length === 0)) return null;

  const ratio = display.width / display.height;
  const picture = measured ?? { width: display.width, height: display.height };
  return (
    <div
      aria-hidden
      data-testid="ink-layer"
      className="pointer-events-none absolute inset-0 z-[11] [container-type:size]"
    >
      <div
        ref={setBoxElement}
        className="absolute left-1/2 top-1/2 -translate-x-1/2 -translate-y-1/2"
        style={{ width: `min(100cqw, calc(100cqh * ${ratio}))`, aspectRatio: String(ratio) }}
      >
        {/* biome-ignore lint/a11y/noSvgWithoutTitle: the whole layer is hidden from readers */}
        <svg
          viewBox={`0 0 ${display.width} ${display.height}`}
          className="absolute inset-0 size-full"
        >
          {strokes.map(({ stroke, opacity }) => (
            <StrokeShape
              key={stroke.id}
              stroke={stroke}
              opacity={opacity}
              width={display.width}
              height={display.height}
            />
          ))}
        </svg>
        {tags.map(({ participantId, point, opacity }) => {
          const person = people.get(participantId);
          if (!person) return null;
          const name = nameOf(person, t);
          const fraction = pictureFraction(point, display);
          const { flipX, flipY } = tagFlip(fraction, picture, estimateTagSize(name));
          const offset = (flip: boolean) => (flip ? `calc(-100% - ${TAG_GAP}px)` : `${TAG_GAP}px`);
          return (
            <div
              key={participantId}
              data-testid="ink-tag"
              data-author={participantId}
              data-flip={`${flipX ? "x" : ""}${flipY ? "y" : ""}` || undefined}
              style={{
                ...identityStyle(person),
                left: `${fraction.x * 100}%`,
                top: `${fraction.y * 100}%`,
                opacity,
              }}
              className="absolute left-0 top-0"
            >
              <span
                className="absolute left-0 top-0 block w-max max-w-36"
                style={{ transform: `translate(${offset(flipX)}, ${offset(flipY)})` }}
              >
                <NameTag name={name} className="block truncate ring-1 ring-white/85" />
              </span>
            </div>
          );
        })}
      </div>
    </div>
  );
}
