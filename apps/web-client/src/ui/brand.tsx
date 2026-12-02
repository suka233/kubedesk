import { cx } from "../lib/cx";

/**
 * The app icon. It shows the generated `public/favicon.svg` (a 16-cell pixel grid, so 32 or 48
 * pixels keep its edges hard), which means a new icon needs no change here. The URL goes through
 * the base path because the page is served under `/web/`.
 */
export function BrandMark({ className }: { className?: string }) {
  return (
    <img
      src={`${import.meta.env.BASE_URL}favicon.svg`}
      alt=""
      aria-hidden
      draggable={false}
      className={cx("size-8 shrink-0 select-none", className)}
    />
  );
}
