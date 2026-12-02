import type { CollaborationParticipant, CollaborationPoint, Display } from "@kubedesk/web-sdk";
import {
  type PointerEvent as ReactPointerEvent,
  useCallback,
  useEffect,
  useRef,
  useState,
} from "react";
import type { SessionApi } from "../../app/connection";
import { useT } from "../../i18n";
import { participantStyle } from "./colors";
import { toDisplayFraction } from "./geometry";
import { nameOf } from "./labels";
import type { CollaborationView } from "./model";
import { PointerField } from "./pointer-field";
import { useReducedMotion } from "./use-reduced-motion";

type StageSession = Pick<SessionApi, "on" | "movePointer" | "hidePointer" | "signal">;

/** How long a ripple stays in the tree: the animation takes 0.8 s plus the second ring's delay. */
export const RIPPLE_MS = 960;
const MAX_RIPPLES = 12;
/** Pointer samples go out at most this often. */
const SEND_INTERVAL_MS = 33;

interface Ripple {
  key: number;
  participant: CollaborationParticipant;
  /** Who it was, as written next to the ripple. */
  name: string;
  x: number;
  y: number;
}

function Arrow() {
  return (
    <svg
      width="16"
      height="22"
      viewBox="0 0 16 22"
      aria-hidden
      className="block drop-shadow-[0_1px_1.5px_rgb(0_0_0/0.55)]"
    >
      <path
        d="M1.5 1.5v16l4.2-4 3 6.8 2.6-1.2-3-6.6h5.6z"
        fill="var(--p)"
        stroke="#fff"
        strokeWidth="1.4"
        strokeLinejoin="round"
      />
    </svg>
  );
}

/** The small coloured label with a person's name that sits beside a pointer or a pen. */
export function NameTag({ name, className }: { name: string; className?: string }) {
  return (
    <span
      className={`whitespace-nowrap rounded-full bg-[var(--p)] px-1.5 py-px text-[11px] font-semibold leading-4 text-[var(--p-fg)] shadow-[0_1px_3px_rgb(0_0_0/0.35)] ${className ?? ""}`}
    >
      {name}
    </span>
  );
}

function RippleMark({ ripple }: { ripple: Ripple }) {
  const reduced = useReducedMotion();
  const [dim, setDim] = useState(false);
  useEffect(() => {
    if (!reduced) return;
    const id = window.setTimeout(() => setDim(true), RIPPLE_MS / 2);
    return () => window.clearTimeout(id);
  }, [reduced]);
  const { participant } = ripple;
  return (
    <span
      data-testid="ripple"
      data-reduced={reduced || undefined}
      style={{
        ...participantStyle(participant.colorIndex),
        left: `${ripple.x * 100}%`,
        top: `${ripple.y * 100}%`,
      }}
      className="absolute"
    >
      {reduced ? (
        <span
          className="absolute size-10 -translate-x-1/2 -translate-y-1/2 rounded-full border-[3px] border-[var(--p)] bg-[color-mix(in_srgb,var(--p)_18%,transparent)]"
          style={{ opacity: dim ? 0.4 : 1 }}
        />
      ) : (
        <>
          <span className="absolute left-0 top-0 size-24 rounded-full border-[3px] border-[var(--p)] opacity-0 animate-[kd-ripple_800ms_ease-out_both]" />
          <span className="absolute left-0 top-0 size-24 rounded-full border-2 border-[var(--p)] opacity-0 animate-[kd-ripple_800ms_ease-out_160ms_both]" />
        </>
      )}
      <NameTag
        name={ripple.name}
        className="absolute left-3 top-3 animate-[kd-fade-in_120ms_ease-out]"
      />
    </span>
  );
}

/**
 * Everything the other people add on top of the picture: their pointers, the ripples of their
 * "look here" clicks, a note for pointers that are on another display, and, for a viewer who
 * cannot use the keyboard and mouse, a layer that sends this viewer's own pointer.
 */
export function CollaborationStage({
  session,
  view,
  displays,
  selectedDisplay,
  sendPointer,
}: {
  session: StageSession;
  view: CollaborationView;
  displays: readonly Display[];
  selectedDisplay: string | undefined;
  /** This viewer cannot operate the computer, so their pointer is shown to the others instead. */
  sendPointer: boolean;
}) {
  const t = useT();
  const reduced = useReducedMotion();
  const display = displays.find((candidate) => candidate.id === selectedDisplay);
  const people = useRef(new Map<string, CollaborationParticipant>());
  people.current = new Map(view.state.participants.map((p) => [p.id, p]));
  const shown = useRef({ display: selectedDisplay, reduced, selfId: view.state.selfId, t });
  shown.current = { display: selectedDisplay, reduced, selfId: view.state.selfId, t };

  const field = useRef(new PointerField()).current;
  const elements = useRef(new Map<string, HTMLElement>());
  const raf = useRef<number | undefined>(undefined);
  const [entries, setEntries] = useState<Record<string, string>>({});
  const [ripples, setRipples] = useState<Ripple[]>([]);
  const rippleKey = useRef(0);

  const tick = useCallback(() => {
    raf.current = undefined;
    const frames = field.frame(performance.now(), shown.current.reduced);
    const next: Record<string, string> = {};
    for (const frame of frames) {
      next[frame.id] = frame.displayId;
      const element = elements.current.get(frame.id);
      if (!element) continue;
      element.style.left = `${frame.x * 100}%`;
      element.style.top = `${frame.y * 100}%`;
      element.style.opacity = String(frame.opacity);
      element.style.setProperty("--flip-x", frame.x > 0.8 ? "1" : "0");
      element.style.setProperty("--flip-y", frame.y > 0.92 ? "1" : "0");
    }
    setEntries((previous) => {
      const keys = Object.keys(next);
      const same =
        keys.length === Object.keys(previous).length &&
        keys.every((id) => previous[id] === next[id]);
      return same ? previous : next;
    });
    if (frames.length > 0) raf.current = requestAnimationFrame(tick);
  }, [field]);

  const wake = useCallback(() => {
    if (raf.current === undefined) raf.current = requestAnimationFrame(tick);
  }, [tick]);

  useEffect(() => {
    const offPointer = session.on("collaborationPointer", ({ participantId, point }) => {
      field.update(participantId, point, performance.now());
      wake();
    });
    const offSignal = session.on("collaborationSignal", ({ participantId, point }) => {
      const participant = people.current.get(participantId);
      if (!point || !participant || point.displayId !== shown.current.display) return;
      const key = ++rippleKey.current;
      const { selfId, t: say } = shown.current;
      const name = participantId === selfId ? say("collab.pointer.you") : nameOf(participant, say);
      const ripple = { key, participant, name, x: point.x, y: point.y };
      setRipples((current) => [...current, ripple].slice(-MAX_RIPPLES));
      window.setTimeout(
        () => setRipples((current) => current.filter((ripple) => ripple.key !== key)),
        RIPPLE_MS,
      );
    });
    return () => {
      offPointer();
      offSignal();
      if (raf.current !== undefined) cancelAnimationFrame(raf.current);
      raf.current = undefined;
    };
  }, [session, field, wake]);

  // People who left take their pointers with them.
  useEffect(() => {
    field.keepOnly(new Set(view.state.participants.map((p) => p.id)));
  }, [view.state.participants, field]);

  const here = Object.entries(entries).filter(
    ([id, displayId]) => displayId === selectedDisplay && people.current.has(id),
  );
  const elsewhere = Object.entries(entries).filter(
    ([id, displayId]) => displayId !== selectedDisplay && people.current.has(id),
  );
  const ratio = display ? display.width / display.height : 16 / 9;

  return (
    <div
      aria-hidden={!sendPointer}
      className="pointer-events-none absolute inset-0 z-[12] [container-type:size]"
      data-testid="collaboration-stage"
    >
      {display ? (
        <div
          className="absolute left-1/2 top-1/2 -translate-x-1/2 -translate-y-1/2"
          style={{ width: `min(100cqw, calc(100cqh * ${ratio}))`, aspectRatio: String(ratio) }}
        >
          {here.map(([id]) => {
            const participant = people.current.get(id);
            if (!participant) return null;
            return (
              <div
                key={id}
                data-pointer={id}
                ref={(node) => {
                  if (node) elements.current.set(id, node);
                  else elements.current.delete(id);
                }}
                style={{ ...participantStyle(participant.colorIndex), opacity: 0 }}
                className="absolute left-0 top-0"
              >
                <Arrow />
                <NameTag
                  name={nameOf(participant, t)}
                  className="absolute left-3.5 top-4 [transform:translate(calc(var(--flip-x,0)*(-100%_-_1.75rem)),calc(var(--flip-y,0)*(-100%_-_1.75rem)))]"
                />
              </div>
            );
          })}
          {ripples.map((ripple) => (
            <RippleMark key={ripple.key} ripple={ripple} />
          ))}
        </div>
      ) : null}
      {elsewhere.length > 0 ? (
        <ul className="absolute right-3 top-1/2 m-0 flex -translate-y-1/2 list-none flex-col items-end gap-1.5 p-0">
          {elsewhere.map(([id, displayId]) => {
            const participant = people.current.get(id);
            if (!participant) return null;
            const target = displays.find((candidate) => candidate.id === displayId);
            return (
              <li
                key={id}
                data-testid="pointer-elsewhere"
                style={participantStyle(participant.colorIndex)}
                className="flex items-center gap-1.5 rounded-full border border-line bg-hud px-2.5 py-1 text-xs font-medium text-fg shadow-pop animate-[kd-fade-in_160ms_ease-out]"
              >
                <span aria-hidden className="size-2 rounded-full bg-[var(--p)]" />
                {t("collab.elsewhere", {
                  name: nameOf(participant, t),
                  display: target?.name ?? displayId,
                })}
              </li>
            );
          })}
        </ul>
      ) : null}
      {sendPointer && display ? <PointerSender session={session} display={display} /> : null}
    </div>
  );
}

/** Runs a call to the session and ignores a refusal: a pointer that cannot be sent is no loss. */
function safely(work: () => Promise<void> | void): void {
  try {
    void Promise.resolve(work()).catch(() => {});
  } catch {
    // The session is closing; nothing to tell anyone.
  }
}

/** A transparent layer over the picture that reports this viewer's pointer to the others. */
function PointerSender({ session, display }: { session: StageSession; display: Display }) {
  const sent = useRef({ at: 0, timer: undefined as number | undefined });

  const hide = useCallback(() => {
    window.clearTimeout(sent.current.timer);
    sent.current.timer = undefined;
    safely(() => session.hidePointer());
  }, [session]);

  // A viewer who stops being view-only, or leaves, takes their pointer back.
  useEffect(() => hide, [hide]);

  const pointAt = (event: ReactPointerEvent<HTMLDivElement>): CollaborationPoint | null => {
    const fraction = toDisplayFraction(
      event.currentTarget.getBoundingClientRect(),
      display,
      event.clientX,
      event.clientY,
    );
    return fraction ? { displayId: display.id, ...fraction } : null;
  };

  const onMove = (event: ReactPointerEvent<HTMLDivElement>) => {
    const point = pointAt(event);
    if (!point) return;
    const state = sent.current;
    window.clearTimeout(state.timer);
    const wait = state.at + SEND_INTERVAL_MS - performance.now();
    const send = () => {
      state.at = performance.now();
      state.timer = undefined;
      safely(() => session.movePointer(point));
    };
    // Samples that come faster than the limit are held back; the newest one goes out in time.
    if (wait <= 0) send();
    else state.timer = window.setTimeout(send, wait);
  };

  const onDown = (event: ReactPointerEvent<HTMLDivElement>) => {
    const point = pointAt(event);
    if (!point) return;
    window.clearTimeout(sent.current.timer);
    sent.current.timer = undefined;
    safely(() => session.movePointer(point));
    safely(() => session.signal(point));
  };

  return (
    <div
      data-testid="pointer-sender"
      className="pointer-events-auto absolute inset-0 cursor-crosshair touch-none"
      onPointerMove={onMove}
      onPointerDown={onDown}
      onPointerLeave={hide}
    />
  );
}
