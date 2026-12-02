import { BRAND_NAME } from "../config";
import { cx } from "../lib/cx";

export function BrandMark({ className }: { className?: string }) {
  return (
    <span
      aria-hidden
      className={cx(
        "grid size-8 shrink-0 place-items-center rounded-lg bg-accent text-sm font-bold text-accent-fg",
        className,
      )}
    >
      {BRAND_NAME.slice(0, 1).toUpperCase()}
    </span>
  );
}
