import type { CollaborationParticipant, CollaborationState } from "@kubedesk/web-sdk";

/** The person at the controlled computer is always in the roster under this ID. */
export const LOCAL_ID = "0";

/** Who may use the keyboard and mouse right now, from this viewer's point of view. */
export type Control =
  | { kind: "idle" }
  | { kind: "self"; locked: boolean }
  | { kind: "other"; holder: CollaborationParticipant; locked: boolean }
  | { kind: "local" };

export interface CollaborationView {
  state: CollaborationState;
  /** Two or more people (remote viewers and agents, this viewer included) share the computer. */
  multi: boolean;
  self: CollaborationParticipant | undefined;
  /** Who to list: this viewer first, then the operator, then the rest in join order. */
  people: CollaborationParticipant[];
  control: Control;
  /** People waiting for the operator to hand control over. */
  requesting: CollaborationParticipant[];
  /** This viewer has asked and is waiting. */
  selfRequested: boolean;
}

/** The remote people and agents only: the person at the computer does not count as "more". */
export function remoteParticipants(state: CollaborationState): CollaborationParticipant[] {
  return state.participants.filter((participant) => participant.kind !== "local");
}

export function deriveView(state: CollaborationState): CollaborationView {
  const byId = new Map(state.participants.map((participant) => [participant.id, participant]));
  const self = state.selfId === null ? undefined : byId.get(state.selfId);
  const holder = state.holderId === null ? undefined : byId.get(state.holderId);
  const localActive = state.mode === "local" || state.holderId === LOCAL_ID;
  const locked = state.mode === "locked";

  let control: Control;
  if (localActive) control = { kind: "local" };
  else if (!holder) control = { kind: "idle" };
  else if (holder.id === state.selfId) control = { kind: "self", locked };
  else control = { kind: "other", holder, locked };

  const local = state.participants.find((participant) => participant.kind === "local");
  const visible = state.participants.filter(
    (participant) => participant.kind !== "local" || (localActive && participant === local),
  );
  const operatorId = localActive ? local?.id : holder?.id;
  const people = [
    ...visible.filter((participant) => participant.id === state.selfId),
    ...visible.filter(
      (participant) => participant.id === operatorId && participant.id !== state.selfId,
    ),
    ...visible.filter(
      (participant) => participant.id !== state.selfId && participant.id !== operatorId,
    ),
  ];

  return {
    state,
    multi: state.supported && remoteParticipants(state).length >= 2,
    self,
    people,
    control,
    requesting: state.requestingIds.flatMap((id) => byId.get(id) ?? []),
    selfRequested: state.selfId !== null && state.requestingIds.includes(state.selfId),
  };
}

/** The first letter of a name, for an avatar. */
export function initialOf(name: string): string {
  const first = Array.from(name.trim())[0];
  return first ? first.toUpperCase() : "?";
}
