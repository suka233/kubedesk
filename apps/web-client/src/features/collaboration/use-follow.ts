import type { Display } from "@kubedesk/web-sdk";
import { useCallback, useEffect, useRef, useState } from "react";
import type { SessionApi } from "../../app/connection";
import { useT } from "../../i18n";
import { FOLLOW_STABLE_MS, type FollowStatus, followStatus } from "./follow";
import { nameOf } from "./labels";
import type { Collaboration } from "./use-collaboration";

export interface Follow {
  /** The preference: whether the picture should go where the operator goes. */
  enabled: boolean;
  /** Somebody else is operating and the preference is on: there is something to pause or resume. */
  following: boolean;
  /** The viewer moved the view by hand, so nothing moves by itself until they resume. */
  paused: boolean;
  /** The display the operator is on, while following applies and has not been paused. */
  targetDisplayId: string | null;
  /** The display the operator is on even while paused: what resuming would bring the picture to. */
  operatorDisplayId: string | null;
  status: FollowStatus;
  /** Who is being followed, as it reads in a sentence; null when nobody is. */
  name: string | null;
  /** Goes up whenever the viewer asks for the picture to move now: resuming, or turning on. */
  nudge: number;
  setEnabled(enabled: boolean): void;
  /** The viewer moved the view by hand. Does nothing unless following was in effect. */
  pause(): void;
  resume(): void;
}

/**
 * Whether this viewer follows the operator, and the part of that which is only a local mood:
 * a manual change of the view pauses following until it is resumed, turned off and on, or there
 * is nobody left to follow. Following only exists while several people share the computer.
 *
 * The preference and the operator's display both come with the roster snapshot, which changes
 * rarely. Where the cursor is on that display moves many times a second and has a stream of its
 * own that nothing here reads: the picture always shows a whole display, so the position inside
 * it decides nothing.
 */
export function useFollow(session: SessionApi, collaboration: Collaboration): Follow {
  const t = useT();
  const { view } = collaboration;
  const enabled = view.state.followOperator ?? true;
  const [pausedByHand, setPausedByHand] = useState(false);
  const [nudge, setNudge] = useState(0);

  const { control } = view;
  const following = view.multi && enabled && (control.kind === "other" || control.kind === "local");
  const followingRef = useRef(following);
  followingRef.current = following;
  // Nobody to follow, or the preference off: the next time starts fresh.
  useEffect(() => {
    if (!following) setPausedByHand(false);
  }, [following]);
  const paused = pausedByHand && following;

  const pause = useCallback(() => {
    if (followingRef.current) setPausedByHand(true);
  }, []);
  const resume = useCallback(() => {
    setPausedByHand(false);
    setNudge((count) => count + 1);
  }, []);
  const setEnabled = useCallback(
    (enabled: boolean) => {
      session.setFollowOperator(enabled);
      if (enabled) setNudge((count) => count + 1);
    },
    [session],
  );

  const operatorDisplayId = following ? (view.state.holderDisplayId ?? null) : null;
  const name =
    control.kind === "other"
      ? nameOf(control.holder, t)
      : control.kind === "local"
        ? t("follow.name.local")
        : null;
  return {
    enabled,
    following,
    paused,
    targetDisplayId: paused ? null : operatorDisplayId,
    operatorDisplayId,
    status: followStatus(enabled, control, paused),
    name,
    nudge,
    setEnabled,
    pause,
    resume,
  };
}

/**
 * Moves the picture to the display the operator is on once they have stayed there for a moment,
 * so that a cursor that only sweeps across a display does not drag the picture along. Turning
 * following on or resuming it moves the picture at once.
 */
export function useFollowDisplay({
  follow,
  displays,
  shownId,
  switchTo,
  announce,
}: {
  follow: Follow;
  displays: readonly Display[];
  /** The display being looked at. */
  shownId: string | undefined;
  /** Shows another display; false when that was not possible. */
  switchTo(id: string): boolean;
  /** Tells the viewer about a move: who it followed and the display's number, from 1. */
  announce(name: string, display: number): void;
}): void {
  const wanted = follow.targetDisplayId;
  const known = wanted !== null && displays.some((display) => display.id === wanted);
  const latest = useRef({ displays, switchTo, announce, name: follow.name });
  latest.current = { displays, switchTo, announce, name: follow.name };
  const handledNudge = useRef(follow.nudge);

  useEffect(() => {
    const immediate = handledNudge.current !== follow.nudge;
    handledNudge.current = follow.nudge;
    if (wanted === null || !known || wanted === shownId) return;
    const move = () => {
      const current = latest.current;
      const index = current.displays.findIndex((display) => display.id === wanted);
      if (index >= 0 && current.switchTo(wanted)) current.announce(current.name ?? "", index + 1);
    };
    if (immediate) {
      move();
      return;
    }
    const timer = window.setTimeout(move, FOLLOW_STABLE_MS);
    return () => window.clearTimeout(timer);
  }, [wanted, known, shownId, follow.nudge]);
}
