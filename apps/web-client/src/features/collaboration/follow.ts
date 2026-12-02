import type { Control } from "./model";

/** The operator's display has to stay the same this long before the picture moves to it. */
export const FOLLOW_STABLE_MS = 400;
/** How long the old picture takes to fade out over the new display. */
export const CROSSFADE_MS = 200;

/** What the "follow the operator" row says about the viewer's situation. */
export type FollowStatus =
  | { kind: "off" }
  /** This viewer operates, so there is nobody to follow. */
  | { kind: "self" }
  | { kind: "idle" }
  | { kind: "following" }
  /** The person at the computer is the operator. */
  | { kind: "local" }
  /** Following is on but paused until the viewer resumes it. */
  | { kind: "paused" };

export function followStatus(enabled: boolean, control: Control, paused: boolean): FollowStatus {
  if (!enabled) return { kind: "off" };
  switch (control.kind) {
    case "self":
      return { kind: "self" };
    case "idle":
      return { kind: "idle" };
    default:
      return paused
        ? { kind: "paused" }
        : control.kind === "local"
          ? { kind: "local" }
          : { kind: "following" };
  }
}
