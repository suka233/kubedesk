import type { CollaborationNotice, CollaborationState } from "@kubedesk/web-sdk";
import { LOCAL_ID } from "./model";

export type ToastKind =
  | "joined"
  | "left"
  | "blocked"
  | "rejected"
  | "shared"
  | "inkCleared"
  | "follow"
  | "error";

export interface Toast {
  id: number;
  kind: ToastKind;
  /** Joined and left toasts carry every name that arrived within the merge window. */
  names: string[];
  /** For a blocked input: the operator has locked control. */
  locked: boolean;
  /** For a blocked input: the person at the computer is the operator. */
  local: boolean;
  /** For a shared action: which one. */
  action: string | null;
  /** For a follow notice: the number of the display the picture moved to, counting from 1. */
  display: number;
}

/** People arriving or leaving within this window are announced together. */
export const MERGE_WINDOW_MS = 600;
/** A second notice of the same kind within this window is dropped rather than stacked. */
export const REPEAT_WINDOW_MS = 4000;
const LIFETIME_MS: Record<ToastKind, number> = {
  joined: 3000,
  left: 3000,
  blocked: REPEAT_WINDOW_MS,
  rejected: 4000,
  shared: 4000,
  inkCleared: 3000,
  follow: 3000,
  error: 4000,
};
/** A toast with a button to press stays long enough to press it. */
const LOCKED_LIFETIME_MS = 6000;
const MAX_VISIBLE = 3;
const REPLACED_BY_NEWER: ReadonlySet<ToastKind> = new Set(["blocked", "follow"]);

/**
 * Turns the host's one-off events into the short-lived toasts of the interface. Joins and leaves
 * that come together are merged, a blocked input is mentioned once per few seconds however often
 * the person clicks, and everything goes away by itself. Timing uses `setTimeout` and `Date.now`.
 */
export class NoticeBoard {
  private toasts: readonly Toast[] = [];
  private nextId = 1;
  private readonly listeners = new Set<() => void>();
  private readonly timers = new Set<ReturnType<typeof setTimeout>>();
  private readonly merging = new Map<"joined" | "left", string[]>();
  private readonly lastShown = new Map<string, number>();

  subscribe = (listener: () => void): (() => void) => {
    this.listeners.add(listener);
    return () => {
      this.listeners.delete(listener);
    };
  };

  getSnapshot = (): readonly Toast[] => this.toasts;

  /** Takes one notice; `state` is the roster as it is now. */
  push(notice: CollaborationNotice, state: CollaborationState): void {
    const { participant } = notice;
    switch (notice.kind) {
      case "joined":
      case "left":
        if (participant.id === state.selfId || participant.id === LOCAL_ID) return;
        if (participant.kind === "local") return;
        this.merge(notice.kind, participant.displayName);
        return;
      case "blocked": {
        if (!this.firstWithin("blocked")) return;
        const local = participant.kind === "local";
        const locked = !local && state.mode === "locked" && state.holderId === participant.id;
        this.add({
          kind: "blocked",
          names: [participant.displayName],
          locked,
          local,
          action: null,
        });
        return;
      }
      case "requestRejected":
        if (!this.firstWithin(`rejected:${participant.id}`)) return;
        this.add({ kind: "rejected", names: [participant.displayName] });
        return;
      case "sharedAction":
        if (participant.id === state.selfId) return;
        if (!this.firstWithin(`shared:${participant.id}:${notice.action}`)) return;
        this.add({ kind: "shared", names: [participant.displayName], action: notice.action });
        return;
      default:
        // A request for control is shown from the roster, which also survives a reload.
        return;
    }
  }

  /** Somebody else wiped the ink off the screen. */
  inkCleared(name: string): void {
    this.add({ kind: "inkCleared", names: [name] });
  }

  /** The picture followed the operator to another display. */
  followed(name: string, display: number): void {
    this.add({ kind: "follow", names: [name], display });
  }

  /** An action that did not work. */
  fail(): void {
    if (this.firstWithin("error")) this.add({ kind: "error", names: [] });
  }

  dismiss(id: number): void {
    const next = this.toasts.filter((toast) => toast.id !== id);
    if (next.length === this.toasts.length) return;
    this.toasts = next;
    this.emit();
  }

  dispose(): void {
    for (const timer of this.timers) clearTimeout(timer);
    this.timers.clear();
    this.merging.clear();
  }

  private merge(kind: "joined" | "left", name: string): void {
    const waiting = this.merging.get(kind);
    if (waiting) {
      if (!waiting.includes(name)) waiting.push(name);
      return;
    }
    this.merging.set(kind, [name]);
    this.later(() => {
      const names = this.merging.get(kind) ?? [];
      this.merging.delete(kind);
      if (names.length > 0) this.add({ kind, names });
    }, MERGE_WINDOW_MS);
  }

  private firstWithin(key: string): boolean {
    const now = Date.now();
    const last = this.lastShown.get(key);
    if (last !== undefined && now - last < REPEAT_WINDOW_MS) return false;
    this.lastShown.set(key, now);
    return true;
  }

  private add(partial: Partial<Toast> & Pick<Toast, "kind" | "names">): void {
    const toast: Toast = {
      id: this.nextId++,
      locked: false,
      local: false,
      action: null,
      display: 0,
      ...partial,
    };
    // A newer blocked or follow notice replaces the older one rather than sitting beside it.
    const kept = this.toasts.filter(
      (existing) => !(REPLACED_BY_NEWER.has(toast.kind) && existing.kind === toast.kind),
    );
    this.toasts = [...kept, toast].slice(-MAX_VISIBLE);
    this.emit();
    this.later(
      () => this.dismiss(toast.id),
      toast.kind === "blocked" && toast.locked ? LOCKED_LIFETIME_MS : LIFETIME_MS[toast.kind],
    );
  }

  private later(run: () => void, ms: number): void {
    const timer = setTimeout(() => {
      this.timers.delete(timer);
      run();
    }, ms);
    this.timers.add(timer);
  }

  private emit(): void {
    for (const listener of this.listeners) listener();
  }
}
