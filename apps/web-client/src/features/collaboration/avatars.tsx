import type { CollaborationParticipant } from "@kubedesk/web-sdk";
import { Computer, MousePointer2 } from "lucide-react";
import { cx } from "../../lib/cx";
import { identityStyle } from "./colors";
import { initialOf } from "./model";

type AvatarSize = "sm" | "md" | "lg" | "xl";

const SIZES: Record<AvatarSize, string> = {
  sm: "size-5 text-[10px]",
  md: "size-6 text-[11px]",
  lg: "size-8 text-[13px]",
  xl: "size-7 text-[12px]",
};

/**
 * A coloured disc with the person's initial. The person who is operating gets a ring in their
 * colour and a small pointer badge, so the shape says it as well as the colour.
 */
export function Avatar({
  participant,
  size = "md",
  operating = false,
  className,
}: {
  participant: CollaborationParticipant;
  size?: AvatarSize;
  operating?: boolean;
  className?: string | undefined;
}) {
  return (
    <span
      aria-hidden
      data-operating={operating || undefined}
      style={{
        ...identityStyle(participant),
        boxShadow: operating
          ? "0 0 0 1.5px var(--c-surface), 0 0 0 3px var(--p)"
          : "0 0 0 2px var(--c-surface)",
      }}
      className={cx(
        "relative inline-grid shrink-0 select-none place-items-center rounded-full bg-[var(--p)] font-semibold leading-none text-[var(--p-fg)]",
        SIZES[size],
        operating && "z-10",
        className,
      )}
    >
      {participant.kind === "local" ? (
        <Computer className={size === "sm" ? "size-2.5" : "size-3.5"} aria-hidden />
      ) : (
        initialOf(participant.displayName)
      )}
      {operating && size !== "sm" ? (
        <span className="absolute -right-1.5 -bottom-1.5 grid size-3.5 place-items-center rounded-full bg-[var(--p)] text-[var(--p-fg)] shadow-[0_0_0_1.5px_var(--c-surface)]">
          <MousePointer2 className="size-2" aria-hidden />
        </span>
      ) : null}
    </span>
  );
}

/** Overlapping avatars; with more people than `max` the rest are counted in a "+N" disc. */
export function AvatarStack({
  people,
  operatingId,
  max = 5,
  size = "md",
}: {
  people: readonly CollaborationParticipant[];
  operatingId: string | null;
  max?: number;
  size?: AvatarSize;
}) {
  const shown = people.slice(0, max);
  const hidden = people.length - shown.length;
  return (
    <span aria-hidden className="flex items-center pl-1">
      {shown.map((participant, index) => (
        <Avatar
          key={participant.id}
          participant={participant}
          size={size}
          operating={participant.id === operatingId}
          className={index > 0 ? "-ml-1" : undefined}
        />
      ))}
      {hidden > 0 ? (
        <span
          data-testid="avatar-more"
          style={{ boxShadow: "0 0 0 2px var(--c-surface)" }}
          className={cx(
            "tabular -ml-1 inline-grid shrink-0 place-items-center rounded-full bg-surface-2 font-semibold leading-none text-muted",
            SIZES[size],
          )}
        >
          +{hidden}
        </span>
      ) : null}
    </span>
  );
}
