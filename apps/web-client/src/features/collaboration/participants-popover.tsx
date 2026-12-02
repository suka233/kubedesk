import type { CollaborationParticipant } from "@kubedesk/web-sdk";
import {
  Bot,
  Computer,
  Eye,
  Hand,
  Loader2,
  Lock,
  LockOpen,
  type LucideIcon,
  Undo2,
} from "lucide-react";
import type { ReactNode } from "react";
import { type Translate, useT } from "../../i18n";
import { cx } from "../../lib/cx";
import { Button } from "../../ui/button";
import { Popover } from "../../ui/popover";
import { Avatar, AvatarStack } from "./avatars";
import { participantStyle } from "./colors";
import { FollowRow } from "./follow-row";
import { nameOf, platformIcon, platformLabel } from "./labels";
import type { CollaborationView } from "./model";
import type { CollaborationActions } from "./use-collaboration";
import type { Follow } from "./use-follow";

export function operatingId(view: CollaborationView): string | null {
  const { control } = view;
  if (control.kind === "self") return view.self?.id ?? null;
  if (control.kind === "other") return control.holder.id;
  if (control.kind === "local") return view.people.find((p) => p.kind === "local")?.id ?? null;
  return null;
}

type Role = "operating" | "locked" | "local" | "agent" | "viewing";

function roleOf(participant: CollaborationParticipant, view: CollaborationView): Role {
  if (participant.kind === "local") return "local";
  const { control } = view;
  const operates =
    (control.kind === "self" && participant.id === view.self?.id) ||
    (control.kind === "other" && participant.id === control.holder.id);
  if (operates && (control.kind === "self" || control.kind === "other")) {
    return control.locked ? "locked" : "operating";
  }
  return participant.kind === "agent" ? "agent" : "viewing";
}

function Chip({
  tone = "plain",
  icon: Icon,
  dot,
  children,
}: {
  tone?: "plain" | "warning";
  icon?: LucideIcon;
  dot?: boolean;
  children: ReactNode;
}) {
  return (
    <span
      className={cx(
        "inline-flex shrink-0 items-center gap-1 rounded-full px-2 py-0.5 text-xs font-medium",
        tone === "warning" ? "bg-warning-soft text-warning" : "bg-surface-2 text-muted",
      )}
    >
      {dot ? <span aria-hidden className="size-2 rounded-full bg-[var(--p)]" /> : null}
      {Icon ? <Icon className="size-3" aria-hidden /> : null}
      {children}
    </span>
  );
}

function RoleChip({ role, requesting, t }: { role: Role; requesting: boolean; t: Translate }) {
  if (requesting)
    return (
      <Chip tone="warning" icon={Hand}>
        {t("collab.role.requesting")}
      </Chip>
    );
  switch (role) {
    case "operating":
      return (
        <Chip dot>
          <span className="text-fg">{t("collab.role.operating")}</span>
        </Chip>
      );
    case "locked":
      return (
        <Chip icon={Lock}>
          <span className="text-fg">{t("collab.role.locked")}</span>
        </Chip>
      );
    case "local":
      return (
        <Chip icon={Computer}>
          <span className="text-fg">{t("collab.role.local")}</span>
        </Chip>
      );
    case "agent":
      return <Chip icon={Bot}>{t("collab.role.agent")}</Chip>;
    default:
      return <Chip icon={Eye}>{t("collab.role.viewing")}</Chip>;
  }
}

function Row({
  participant,
  view,
  actions,
}: {
  participant: CollaborationParticipant;
  view: CollaborationView;
  actions: CollaborationActions;
}) {
  const t = useT();
  const role = roleOf(participant, view);
  const isSelf = participant.id === view.state.selfId;
  const requesting = view.requesting.some((p) => p.id === participant.id);
  const canAnswer = requesting && view.control.kind === "self";
  const name = nameOf(participant, t);
  const PlatformIcon = platformIcon(participant);
  return (
    <li
      style={participantStyle(participant.colorIndex)}
      data-role={role}
      className="flex flex-col gap-1.5 rounded-md px-1.5 py-1.5"
    >
      <div className="flex items-center gap-3">
        <Avatar
          participant={participant}
          size="lg"
          operating={role === "operating" || role === "locked" || role === "local"}
        />
        <div className="min-w-0 flex-1">
          <p className="flex items-center gap-1.5 text-[13px] font-medium">
            <span className="truncate">{name}</span>
            {isSelf ? (
              <span className="shrink-0 rounded bg-surface-2 px-1 text-[11px] font-medium text-muted">
                {t("collab.you")}
              </span>
            ) : null}
          </p>
          {participant.kind !== "local" ? (
            <p className="flex items-center gap-1 text-xs text-muted">
              <PlatformIcon className="size-3 shrink-0" aria-hidden />
              <span className="truncate">{platformLabel(participant.platform, t)}</span>
            </p>
          ) : null}
        </div>
        <RoleChip role={role} requesting={requesting} t={t} />
      </div>
      {canAnswer ? (
        <div className="flex gap-2 pl-11">
          <Button
            size="sm"
            variant="primary"
            aria-label={t("collab.action.allowFor", { name })}
            onClick={() => actions.answer(participant.id, true)}
            className="[@media(pointer:coarse)]:h-11"
          >
            {t("collab.action.allow")}
          </Button>
          <Button
            size="sm"
            aria-label={t("collab.action.declineFor", { name })}
            onClick={() => actions.answer(participant.id, false)}
            className="[@media(pointer:coarse)]:h-11"
          >
            {t("collab.action.decline")}
          </Button>
        </div>
      ) : null}
    </li>
  );
}

function Hint({ children }: { children: ReactNode }) {
  return <p className="px-1 text-[13px] leading-snug text-muted">{children}</p>;
}

function Footer({ view, actions }: { view: CollaborationView; actions: CollaborationActions }) {
  const t = useT();
  const { control } = view;
  const coarse = "[@media(pointer:coarse)]:h-11";
  if (!view.self?.canInput) return <Hint>{t("collab.hint.viewOnly")}</Hint>;
  switch (control.kind) {
    case "self":
      return (
        <>
          <Hint>{control.locked ? t("collab.hint.mineLocked") : t("collab.hint.mine")}</Hint>
          <div className="flex flex-wrap gap-2">
            <Button
              className={coarse}
              icon={
                control.locked ? (
                  <LockOpen className="size-4" aria-hidden />
                ) : (
                  <Lock className="size-4" aria-hidden />
                )
              }
              onClick={() => actions.setLocked(!control.locked)}
            >
              {control.locked ? t("collab.action.unlock") : t("collab.action.lock")}
            </Button>
            <Button
              className={coarse}
              icon={<Undo2 className="size-4" aria-hidden />}
              onClick={actions.giveBack}
            >
              {t("collab.action.giveBack")}
            </Button>
          </div>
        </>
      );
    case "other":
      if (!control.locked) return <Hint>{t("collab.hint.takeOver")}</Hint>;
      return view.selfRequested ? (
        <div className="flex flex-wrap items-center gap-x-3 gap-y-2 px-1">
          <p
            role="status"
            className="flex min-w-40 flex-1 items-center gap-2 text-[13px] font-medium text-fg"
          >
            <Loader2
              className="size-4 shrink-0 animate-[kd-spin_0.8s_linear_infinite] text-muted"
              aria-hidden
            />
            {t("collab.action.waiting", { name: nameOf(control.holder, t) })}
          </p>
          <Button className={coarse} onClick={actions.cancel}>
            {t("follow.cancelRequest")}
          </Button>
        </div>
      ) : (
        <>
          <Hint>{t("collab.status.locked", { name: nameOf(control.holder, t) })}</Hint>
          <Button
            variant="primary"
            className={coarse}
            icon={<Hand className="size-4" aria-hidden />}
            onClick={actions.request}
          >
            {t("collab.action.request")}
          </Button>
        </>
      );
    case "local":
      return <Hint>{t("collab.hint.local")}</Hint>;
    default:
      return (
        <>
          <Hint>{t("collab.hint.idle")}</Hint>
          <Button className={coarse} onClick={actions.request}>
            {t("collab.action.take")}
          </Button>
        </>
      );
  }
}

/** The people in the session and what each of them may do; the avatars are its button. */
export function ParticipantsPopover({
  view,
  actions,
  follow,
  onOpenChange,
}: {
  view: CollaborationView;
  actions: CollaborationActions;
  follow: Follow;
  onOpenChange(open: boolean): void;
}) {
  const t = useT();
  const count = view.people.length;
  const title = t("collab.title", { count });
  const operating = operatingId(view);
  return (
    <Popover
      onOpenChange={onOpenChange}
      panelClassName="sm:left-0 sm:translate-x-0 sm:w-80"
      trigger={({ open, toggle, panelId, ref }) => (
        <button
          type="button"
          ref={ref}
          onClick={toggle}
          aria-expanded={open}
          aria-controls={open ? panelId : undefined}
          aria-haspopup="dialog"
          aria-label={t("collab.trigger", { count })}
          title={t("collab.trigger", { count })}
          className={cx(
            "flex h-9 shrink-0 items-center gap-1.5 rounded-full pr-2.5 pl-1.5 text-[13px] font-medium transition-colors hover:bg-surface-2 [@media(pointer:coarse)]:h-11",
            open && "bg-accent-soft text-accent-text",
          )}
        >
          <AvatarStack people={view.people} operatingId={operating} />
          <span className="tabular text-muted" aria-hidden>
            {count}
          </span>
        </button>
      )}
    >
      <section aria-label={title}>
        {/* The dot is drawn, not typed: the middle-dot glyph is spaced differently by every font. */}
        <p className="flex items-center gap-2 px-1 pb-2 text-xs font-semibold uppercase tracking-wider text-faint">
          <span>{t("collab.title.name")}</span>
          <span aria-hidden className="size-[3px] shrink-0 rounded-full bg-current" />
          <span>{t("collab.title.count", { count })}</span>
        </p>
        <ul
          aria-label={t("collab.list")}
          className="scroll-thin m-0 flex max-h-[min(24rem,55dvh)] list-none flex-col overflow-y-auto p-0"
        >
          {view.people.map((participant) => (
            <Row key={participant.id} participant={participant} view={view} actions={actions} />
          ))}
        </ul>
        <div className="mt-2 border-t border-line py-3">
          <FollowRow follow={follow} />
        </div>
        <div className="flex flex-col gap-2 border-t border-line pt-3">
          <Footer view={view} actions={actions} />
        </div>
      </section>
    </Popover>
  );
}
