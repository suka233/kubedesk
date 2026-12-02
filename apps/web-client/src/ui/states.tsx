import { AlertTriangle } from "lucide-react";
import type { ReactNode } from "react";
import { cx } from "../lib/cx";

export function Skeleton({ className }: { className?: string }) {
  return (
    <div
      aria-hidden
      className={cx(
        "rounded-md bg-[linear-gradient(90deg,var(--c-surface-2)_25%,var(--c-line)_50%,var(--c-surface-2)_75%)] bg-[length:200%_100%] animate-[kd-shimmer_1.4s_linear_infinite]",
        className,
      )}
    />
  );
}

/** Inline banner for errors raised inside forms and panels. */
export function FormError({ message }: { message: string | null | undefined }) {
  if (!message) return null;
  return (
    <p
      role="alert"
      className="flex items-start gap-2 rounded-md border border-danger/30 bg-danger-soft px-3 py-2 text-[13px] text-danger"
    >
      <AlertTriangle className="mt-0.5 size-4 shrink-0" aria-hidden />
      <span>{message}</span>
    </p>
  );
}

/** A heads-up that does not block the page; `tone` picks the colour, the icon carries the meaning. */
export function Notice({
  tone,
  icon,
  title,
  children,
}: {
  tone: "warning" | "danger";
  icon: ReactNode;
  title: string;
  children: ReactNode;
}) {
  return (
    <div
      role="alert"
      className={cx(
        "flex gap-3 rounded-lg border px-4 py-3",
        tone === "warning"
          ? "border-warning/30 bg-warning-soft text-warning"
          : "border-danger/30 bg-danger-soft text-danger",
      )}
    >
      <span className="mt-0.5 shrink-0">{icon}</span>
      <div className="min-w-0">
        <p className="text-sm font-semibold">{title}</p>
        <p className="mt-0.5 text-[13px] leading-relaxed text-fg/80">{children}</p>
      </div>
    </div>
  );
}
