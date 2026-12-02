import type { Display, Statistics } from "@kubedesk/web-sdk";
import { type RefObject, useCallback, useEffect, useState } from "react";
import type { SessionApi } from "../../app/connection";
import {
  captureRemoteKeyboard,
  isRemoteInput,
  keyboardLockApi,
  releaseRemoteKeyboard,
} from "./remote-input";

export interface KeyboardCapture {
  /** The remote keyboard has focus: key presses go to the device. */
  captured: boolean;
  /** The browser agreed to hand over system shortcuts as well (Keyboard Lock API). */
  locked: boolean;
  capture(): void;
  release(): void;
}

/**
 * Tracks whether the remote keyboard holds focus and, while it does, asks the browser to deliver
 * reserved shortcuts to the page. Escape from the capture with Ctrl+Alt+Esc (handled by the SDK)
 * or `release()`.
 */
export function useKeyboardCapture(
  canvasRef: RefObject<HTMLCanvasElement | null>,
): KeyboardCapture {
  const [captured, setCaptured] = useState(false);
  const [locked, setLocked] = useState(false);

  useEffect(() => {
    const canvas = () => canvasRef.current;
    const onIn = (event: FocusEvent) => setCaptured(isRemoteInput(event.target, canvas()));
    const onOut = (event: FocusEvent) => setCaptured(isRemoteInput(event.relatedTarget, canvas()));
    setCaptured(isRemoteInput(document.activeElement, canvas()));
    document.addEventListener("focusin", onIn);
    document.addEventListener("focusout", onOut);
    return () => {
      document.removeEventListener("focusin", onIn);
      document.removeEventListener("focusout", onOut);
    };
  }, [canvasRef]);

  useEffect(() => {
    const api = keyboardLockApi();
    if (!captured || !api) return;
    let cancelled = false;
    api
      .lock()
      .then(() => {
        if (!cancelled) setLocked(true);
      })
      .catch(() => {
        // Not allowed here (for instance outside full screen); plain capture still works.
      });
    return () => {
      cancelled = true;
      api.unlock();
      setLocked(false);
    };
  }, [captured]);

  const capture = useCallback(() => captureRemoteKeyboard(canvasRef.current), [canvasRef]);
  const release = useCallback(() => releaseRemoteKeyboard(canvasRef.current), [canvasRef]);
  return { captured, locked, capture, release };
}

/**
 * Full-screen state of the whole page, with a toggle. The page rather than the stage goes full
 * screen because the SDK keeps its text field directly under <body>, and keyboard and IME input
 * must still reach it.
 */
export function useFullscreen() {
  const [active, setActive] = useState(() => Boolean(document.fullscreenElement));
  useEffect(() => {
    const onChange = () => setActive(Boolean(document.fullscreenElement));
    document.addEventListener("fullscreenchange", onChange);
    return () => document.removeEventListener("fullscreenchange", onChange);
  }, []);
  const toggle = useCallback(() => {
    if (document.fullscreenElement) void document.exitFullscreen().catch(() => {});
    else void document.documentElement.requestFullscreen?.().catch(() => {});
  }, []);
  return {
    active,
    toggle,
    supported: typeof document.documentElement.requestFullscreen === "function",
  };
}

export interface SessionSnapshot {
  stats: Readonly<Statistics>;
  displays: readonly Display[];
  /** Whether the device currently lets this browser see and drive the screen. */
  canView: boolean;
  canInput: boolean;
}

/** Live view of the session's statistics, displays and grants. */
export function useSessionSnapshot(session: SessionApi): SessionSnapshot {
  const [stats, setStats] = useState(() => session.stats);
  const [displays, setDisplays] = useState(() => session.displays);
  useEffect(() => {
    const offStats = session.on("stats", setStats);
    const offDisplays = session.on("displays", setDisplays);
    return () => {
      offStats();
      offDisplays();
    };
  }, [session]);
  // Grants have no event of their own; the statistics tick re-renders this often enough.
  const grants = session.permissions;
  return { stats, displays, canView: grants.includes(1), canInput: grants.includes(2) };
}
