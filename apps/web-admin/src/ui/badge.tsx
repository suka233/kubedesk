import { Clock } from "lucide-react";
import type { ReactNode } from "react";
import { cx } from "../lib/cx";

export type Tone = "neutral" | "accent" | "success" | "warning" | "danger";

const TONES: Record<Tone, string> = {
  neutral: "bg-surface-2 text-muted",
  accent: "bg-accent-soft text-accent-text",
  success: "bg-success-soft text-success",
  warning: "bg-warning-soft text-warning",
  danger: "bg-danger-soft text-danger",
};

export function Badge({
  tone = "neutral",
  children,
  className,
  mono = false,
}: {
  tone?: Tone;
  children: ReactNode;
  className?: string;
  mono?: boolean;
}) {
  return (
    <span
      className={cx(
        "inline-flex max-w-full items-center gap-1 rounded-full px-2 py-0.5 text-xs font-medium leading-5",
        mono && "font-mono",
        TONES[tone],
        className,
      )}
    >
      {children}
    </span>
  );
}

/** Online/offline indicator: a colored dot plus text, never color alone. */
export function PresenceBadge({ online, label }: { online: boolean; label: string }) {
  return (
    <span className="inline-flex items-center gap-1.5 text-[13px]">
      <span
        aria-hidden
        className={cx(
          "size-2 rounded-full",
          online ? "bg-success shadow-[0_0_0_3px_var(--c-success-soft)]" : "bg-line-strong",
        )}
      />
      <span className={online ? "text-fg" : "text-muted"}>{label}</span>
    </span>
  );
}

/** A device that is waiting for an administrator: warning tone plus a clock, never color alone. */
export function PendingBadge({ label, className }: { label: string; className?: string }) {
  return (
    <Badge tone="warning" className={cx("shrink-0", className)}>
      <Clock className="size-3" aria-hidden />
      {label}
    </Badge>
  );
}
