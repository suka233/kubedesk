import { type RefObject, useCallback, useEffect, useRef, useState } from "react";
import type { SessionApi } from "../../app/connection";
import { cx } from "../../lib/cx";
import { CROSSFADE_MS } from "../collaboration/follow";

/** The old picture is held this long at most while the new display's first frame is on its way. */
const HOLD_MAX_MS = 1500;
const POLL_MS = 40;

export interface Fade {
  key: number;
  /** The last picture of the display that was shown, copied before the SDK cleared the canvas. */
  picture: HTMLCanvasElement;
  /** Frames decoded so far; one more means the new display has been drawn. */
  decoded: number;
}

/**
 * A cross-fade for a display switch that the person did not ask for. The SDK blanks the canvas the
 * moment another display is selected, so the old picture is copied first and laid over the canvas
 * until the new display's first frame is in, then faded out. `begin` must be called right before
 * the switch. With reduced motion, or before any frame was shown, there is nothing to fade from.
 */
export function useDisplayCrossfade(
  canvas: RefObject<HTMLCanvasElement | null>,
  session: Pick<SessionApi, "stats">,
  reduced: boolean,
) {
  const [fade, setFade] = useState<Fade | null>(null);
  const counter = useRef(0);

  const begin = useCallback(() => {
    const source = canvas.current;
    const decoded = session.stats.decodedFrames;
    if (reduced || !source || source.width === 0 || decoded === 0) return;
    const picture = document.createElement("canvas");
    picture.width = source.width;
    picture.height = source.height;
    const context = picture.getContext("2d");
    if (!context) return;
    context.drawImage(source, 0, 0);
    setFade({ key: ++counter.current, picture, decoded });
  }, [canvas, session, reduced]);

  const done = useCallback(() => setFade(null), []);
  return { fade, begin, done };
}

export function DisplayCrossfade({
  fade,
  session,
  onDone,
}: {
  fade: Fade;
  session: Pick<SessionApi, "stats">;
  onDone(): void;
}) {
  const host = useRef<HTMLDivElement>(null);
  const [fading, setFading] = useState(false);

  useEffect(() => {
    const element = host.current;
    fade.picture.className = "block size-full object-contain";
    element?.append(fade.picture);
    const started = Date.now();
    const poll = window.setInterval(() => {
      if (session.stats.decodedFrames > fade.decoded || Date.now() - started >= HOLD_MAX_MS) {
        window.clearInterval(poll);
        setFading(true);
      }
    }, POLL_MS);
    return () => {
      window.clearInterval(poll);
      fade.picture.remove();
    };
  }, [fade, session]);

  useEffect(() => {
    if (!fading) return;
    const timer = window.setTimeout(onDone, CROSSFADE_MS);
    return () => window.clearTimeout(timer);
  }, [fading, onDone]);

  return (
    <div
      ref={host}
      aria-hidden
      data-testid="display-crossfade"
      data-fading={fading || undefined}
      style={{ transitionDuration: `${CROSSFADE_MS}ms` }}
      className={cx(
        "pointer-events-none absolute inset-0 z-[5] transition-opacity ease-out",
        fading && "opacity-0",
      )}
    />
  );
}
