import { useId } from "react";
import { type Translate, useT } from "../../i18n";
import { Button } from "../../ui/button";
import type { FollowStatus } from "./follow";
import type { Follow } from "./use-follow";

export function followStatusText(status: FollowStatus, name: string | null, t: Translate): string {
  switch (status.kind) {
    case "following":
      return t("follow.status.following", { name: name ?? "" });
    case "local":
      return t("follow.status.local");
    case "idle":
      return t("follow.status.idle");
    case "self":
      return t("follow.status.self");
    case "paused":
      return t("follow.status.paused");
    default:
      return t("follow.status.off");
  }
}

/**
 * The "follow the operator" switch of the people list, with a line on what it is doing now and,
 * while following is paused, a small button to resume it. The whole row is one switch for a
 * screen reader: its name is the title and its description is the line below.
 */
export function FollowRow({ follow }: { follow: Follow }) {
  const t = useT();
  const id = useId();
  const titleId = `${id}-title`;
  const statusId = `${id}-status`;
  const text = followStatusText(follow.status, follow.name, t);
  return (
    <div
      data-testid="follow-row"
      data-status={follow.status.kind}
      className="flex items-center gap-2.5 px-1"
    >
      <label htmlFor={id} className="min-w-0 flex-1 cursor-pointer select-none">
        <span id={titleId} className="block text-[13px] font-medium">
          {t("follow.title")}
        </span>
        <span
          id={statusId}
          title={text}
          className="line-clamp-2 block text-xs leading-snug text-muted"
        >
          {text}
        </span>
      </label>
      {follow.status.kind === "paused" ? (
        <Button
          size="sm"
          aria-label={t("follow.resume")}
          onClick={follow.resume}
          className="[@media(pointer:coarse)]:h-11"
        >
          {t("follow.resumeRow")}
        </Button>
      ) : null}
      <label className="inline-flex shrink-0 cursor-pointer items-center [@media(pointer:coarse)]:p-2">
        <span className="relative block h-5 w-9">
          <input
            id={id}
            type="checkbox"
            role="switch"
            aria-checked={follow.enabled}
            checked={follow.enabled}
            onChange={(event) => follow.setEnabled(event.target.checked)}
            aria-labelledby={titleId}
            aria-describedby={statusId}
            className="peer sr-only"
          />
          <span
            aria-hidden
            className="absolute inset-0 rounded-full bg-line-strong transition-colors peer-checked:bg-accent peer-focus-visible:outline-2 peer-focus-visible:outline-offset-2 peer-focus-visible:outline-accent"
          />
          <span
            aria-hidden
            className="absolute top-0.5 left-0.5 size-4 rounded-full bg-white shadow-[0_1px_2px_rgb(0_0_0/0.3)] transition-transform peer-checked:translate-x-4"
          />
        </span>
      </label>
    </div>
  );
}
