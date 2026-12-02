import type { CollaborationParticipant } from "@kubedesk/web-sdk";
import { CirclePause, Computer, Lock, Monitor } from "lucide-react";
import { type ReactNode, useEffect, useRef, useState } from "react";
import { type Translate, useT } from "../../i18n";
import { cx } from "../../lib/cx";
import { Button } from "../../ui/button";
import { Avatar } from "./avatars";
import { participantStyle } from "./colors";
import { nameOf, sharedActionKey } from "./labels";
import type { CollaborationView } from "./model";
import type { Toast } from "./notice-board";
import type { Collaboration } from "./use-collaboration";

/** A request for control is shown this long; the person can still answer from the people list. */
export const REQUEST_CARD_MS = 30_000;

const PILL =
  "pointer-events-auto flex max-w-full items-center gap-2 rounded-full border border-line bg-hud px-3 py-1.5 text-xs font-medium text-fg shadow-pop";

function toastText(toast: Toast, t: Translate): string {
  const [first = "", second = ""] = toast.names;
  switch (toast.kind) {
    case "joined":
    case "left": {
      const count = toast.names.length;
      const key = count === 1 ? "one" : count === 2 ? "two" : "many";
      return t(`collab.${toast.kind}.${key}`, { a: first, b: second, count });
    }
    case "blocked":
      if (toast.local) return t("collab.blocked.local");
      return toast.locked
        ? t("collab.blocked.locked", { name: first })
        : t("collab.blocked.operating", { name: first });
    case "rejected":
      return t("collab.rejected", { name: first });
    case "shared":
      return t(sharedActionKey(toast.action), { name: first });
    case "inkCleared":
      return t("ink.cleared", { name: first });
    case "follow":
      return t("follow.switched", { name: first, n: toast.display });
    default:
      return t("collab.error");
  }
}

function ToastPill({ toast, onRequest }: { toast: Toast; onRequest(): void }) {
  const t = useT();
  const withButton = toast.kind === "blocked" && toast.locked;
  return (
    <p
      role="status"
      data-toast={toast.kind}
      className={cx(PILL, withButton && "py-1 pr-1.5", "animate-[kd-pop-in_160ms_ease-out]")}
    >
      {withButton ? <Lock className="size-3.5 shrink-0 text-muted" aria-hidden /> : null}
      {toast.kind === "follow" ? (
        <Monitor className="size-3.5 shrink-0 text-muted" aria-hidden />
      ) : null}
      <span className="min-w-0">{toastText(toast, t)}</span>
      {withButton ? (
        <Button
          size="sm"
          variant="primary"
          onClick={onRequest}
          className="h-7 rounded-full px-3 text-xs [@media(pointer:coarse)]:h-11"
        >
          {t("collab.action.request")}
        </Button>
      ) : null}
    </p>
  );
}

function StatusPill({ view }: { view: CollaborationView }) {
  const t = useT();
  const { control } = view;
  if (control.kind === "other") {
    const name = nameOf(control.holder, t);
    return (
      <p
        role="status"
        data-testid="control-status"
        style={participantStyle(control.holder.colorIndex)}
        className={PILL}
      >
        {control.locked ? (
          <Lock className="size-3.5 shrink-0 text-[var(--p)]" aria-hidden />
        ) : (
          <span aria-hidden className="size-2 shrink-0 rounded-full bg-[var(--p)]" />
        )}
        <span className="truncate">
          {control.locked
            ? t("collab.status.locked", { name })
            : t("collab.status.operating", { name })}
        </span>
      </p>
    );
  }
  if (control.kind === "local") {
    return (
      <p role="status" data-testid="control-status" className={PILL}>
        <Computer className="size-3.5 shrink-0 text-muted" aria-hidden />
        <span className="truncate">{t("collab.status.local")}</span>
      </p>
    );
  }
  return null;
}

/** Keeps `value` around for `ms` after it goes away, so that it can fade out instead of vanishing. */
function useLingering(
  value: string | null,
  ms: number,
): { value: string | null; leaving: boolean } {
  const [kept, setKept] = useState(value);
  useEffect(() => {
    if (value !== null) {
      setKept(value);
      return;
    }
    const timer = window.setTimeout(() => setKept(null), ms);
    return () => window.clearTimeout(timer);
  }, [value, ms]);
  return { value: value ?? kept, leaving: value === null && kept !== null };
}

/** Following is paused and resuming would change what the viewer sees: one button brings it back. */
function PausedPill({
  name,
  leaving,
  onResume,
}: {
  name: string;
  leaving: boolean;
  onResume(): void;
}) {
  const t = useT();
  return (
    <p
      role="status"
      data-testid="follow-paused"
      data-leaving={leaving || undefined}
      className={cx(
        PILL,
        "py-1 pr-1.5 transition-opacity duration-150",
        leaving ? "pointer-events-none opacity-0" : "animate-[kd-pop-in_160ms_ease-out]",
      )}
    >
      <CirclePause className="size-3.5 shrink-0 text-muted" aria-hidden />
      <span className="min-w-0 truncate">{t("follow.paused", { name })}</span>
      <Button
        size="sm"
        variant="primary"
        tabIndex={leaving ? -1 : undefined}
        onClick={onResume}
        className="h-7 rounded-full px-3 text-xs [@media(pointer:coarse)]:h-11"
      >
        {t("follow.resume")}
      </Button>
    </p>
  );
}

/** Requests that are still worth a card: asked within the last half minute. */
function useRequestCards(view: CollaborationView): CollaborationParticipant[] {
  const [expired, setExpired] = useState<ReadonlySet<string>>(new Set());
  const firstSeen = useRef(new Map<string, number>());
  const asking = view.control.kind === "self" ? view.requesting : [];
  const key = asking.map((participant) => participant.id).join(",");

  useEffect(() => {
    const ids = key === "" ? [] : key.split(",");
    const seen = firstSeen.current;
    for (const id of [...seen.keys()]) if (!ids.includes(id)) seen.delete(id);
    const now = Date.now();
    const timers = ids.map((id) => {
      const since = seen.get(id) ?? now;
      seen.set(id, since);
      return setTimeout(
        () => setExpired((previous) => new Set(previous).add(id)),
        Math.max(0, REQUEST_CARD_MS - (now - since)),
      );
    });
    setExpired((previous) => {
      const kept = [...previous].filter((id) => ids.includes(id));
      return kept.length === previous.size ? previous : new Set(kept);
    });
    return () => {
      for (const timer of timers) clearTimeout(timer);
    };
  }, [key]);

  return asking.filter((participant) => !expired.has(participant.id));
}

function RequestCard({
  participant,
  onAnswer,
}: {
  participant: CollaborationParticipant;
  onAnswer(accept: boolean): void;
}) {
  const t = useT();
  const name = nameOf(participant, t);
  return (
    <section
      data-testid="control-request"
      aria-label={t("collab.request.title", { name })}
      className="pointer-events-auto flex max-w-full items-center gap-2.5 rounded-2xl border border-line bg-hud p-2 pl-3 shadow-pop animate-[kd-pop-in_160ms_ease-out]"
    >
      <Avatar participant={participant} size="md" />
      <p role="status" className="min-w-0 truncate text-[13px] font-medium text-fg">
        {t("collab.request.title", { name })}
      </p>
      <span className="flex shrink-0 gap-1.5">
        <Button
          size="sm"
          variant="primary"
          aria-label={t("collab.action.allowFor", { name })}
          onClick={() => onAnswer(true)}
          className="[@media(pointer:coarse)]:h-11"
        >
          {t("collab.action.allow")}
        </Button>
        <Button
          size="sm"
          aria-label={t("collab.action.declineFor", { name })}
          onClick={() => onAnswer(false)}
          className="[@media(pointer:coarse)]:h-11"
        >
          {t("collab.action.decline")}
        </Button>
      </span>
    </section>
  );
}

/**
 * What the picture says about control while several people share it: a request to answer, a few
 * short-lived notices, and who is operating. Nothing here appears for a single viewer.
 */
export function CollaborationHud({
  collaboration,
  hintShown = true,
  extra,
  pausedFollow,
  onResumeFollow,
}: {
  collaboration: Collaboration;
  /** The keyboard hint sits at the bottom of the picture; without it the notices drop lower. */
  hintShown?: boolean;
  /** Something else that wants a place in the stack, above the rest: the chat preview. */
  extra?: ReactNode;
  /** Whom the viewer has paused following, while resuming would change what they see. */
  pausedFollow?: string | null;
  onResumeFollow?: () => void;
}) {
  const { view, actions } = collaboration;
  const cards = useRequestCards(view);
  const paused = useLingering(pausedFollow ?? null, 180);
  // Someone clearing the ink is news to a lone viewer too; the rest is about sharing.
  const toasts = view.multi
    ? collaboration.toasts
    : collaboration.toasts.filter((toast) => toast.kind === "inkCleared");
  if (!view.multi && toasts.length === 0 && !extra) return null;
  return (
    <div
      className={cx(
        "pointer-events-none absolute inset-x-0 z-20 flex flex-col items-center gap-2 px-3",
        hintShown
          ? "bottom-[calc(3.5rem+env(safe-area-inset-bottom,0px))]"
          : "bottom-[calc(1rem+env(safe-area-inset-bottom,0px))]",
      )}
    >
      {extra}
      {view.multi && paused.value !== null ? (
        <PausedPill
          name={paused.value}
          leaving={paused.leaving}
          onResume={() => onResumeFollow?.()}
        />
      ) : null}
      {(view.multi ? cards : []).map((participant) => (
        <RequestCard
          key={participant.id}
          participant={participant}
          onAnswer={(accept) => actions.answer(participant.id, accept)}
        />
      ))}
      {toasts.map((toast) => (
        <ToastPill key={toast.id} toast={toast} onRequest={actions.request} />
      ))}
      {/* A notice about blocked input already says who is operating. */}
      {view.multi && !toasts.some((toast) => toast.kind === "blocked") ? (
        <StatusPill view={view} />
      ) : null}
    </div>
  );
}
