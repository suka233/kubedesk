import type { CollaborationState } from "@kubedesk/web-sdk";
import { useCallback, useEffect, useMemo, useRef, useState, useSyncExternalStore } from "react";
import type { SessionApi } from "../../app/connection";
import { type CollaborationView, deriveView } from "./model";
import { NoticeBoard, type Toast } from "./notice-board";

export interface CollaborationActions {
  request(): void;
  giveBack(): void;
  /** Withdraws this viewer's pending request for control. */
  cancel(): void;
  setLocked(locked: boolean): void;
  answer(participantId: string, accept: boolean): void;
}

export interface Collaboration {
  view: CollaborationView;
  toasts: readonly Toast[];
  dismissToast(id: number): void;
  actions: CollaborationActions;
  /** Tells the person that `name` cleared all the ink. */
  inkCleared(name: string): void;
  /** Tells the person that the picture moved to display number `display` after `name`. */
  followed(name: string, display: number): void;
}

/**
 * The roster and control state of a session, the short-lived notices it produces, and the
 * actions a person can take. A failed action shows up as a notice rather than an exception.
 */
export function useCollaboration(session: SessionApi): Collaboration {
  const [state, setState] = useState<CollaborationState>(() => session.collaboration);
  const latest = useRef(state);
  const board = useMemo(() => new NoticeBoard(), []);

  useEffect(() => {
    const offState = session.on("collaborationState", (next) => {
      latest.current = next;
      setState(next);
    });
    const offNotice = session.on("collaborationNotice", (notice) =>
      board.push(notice, latest.current),
    );
    return () => {
      offState();
      offNotice();
      board.dispose();
    };
  }, [session, board]);

  const toasts = useSyncExternalStore(board.subscribe, board.getSnapshot);

  const attempt = useCallback(
    (work: () => Promise<void>) => {
      void (async () => {
        try {
          await work();
        } catch {
          board.fail();
        }
      })();
    },
    [board],
  );

  const actions = useMemo<CollaborationActions>(
    () => ({
      request: () => attempt(() => session.requestControl()),
      giveBack: () => attempt(() => session.giveBackControl()),
      cancel: () => attempt(() => session.cancelRequest()),
      setLocked: (locked) => attempt(() => session.setControlLocked(locked)),
      answer: (participantId, accept) =>
        attempt(() => session.answerControlRequest(participantId, accept)),
    }),
    [session, attempt],
  );

  const view = useMemo(() => deriveView(state), [state]);
  const dismissToast = useCallback((id: number) => board.dismiss(id), [board]);
  const inkCleared = useCallback((name: string) => board.inkCleared(name), [board]);
  const followed = useCallback(
    (name: string, display: number) => board.followed(name, display),
    [board],
  );
  return { view, toasts, dismissToast, actions, inkCleared, followed };
}
