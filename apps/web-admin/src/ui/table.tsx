import { ArrowDown, ArrowUp, ChevronsUpDown } from "lucide-react";
import { type ReactNode, useMemo, useState } from "react";
import { useT } from "../i18n";
import { cx } from "../lib/cx";
import { ErrorState, Skeleton } from "./states";

export type SortDirection = "asc" | "desc";

export interface Column<T> {
  id: string;
  header: ReactNode;
  /** Plain-text header used for accessible sort labels; defaults to `header` when it is a string. */
  headerText?: string;
  cell: (row: T) => ReactNode;
  /** Provide a comparator to make the column sortable. */
  sort?: (a: T, b: T) => number;
  align?: "left" | "right";
  /** Hide the column below this breakpoint to keep narrow screens readable. */
  hideBelow?: "sm" | "md" | "lg";
  className?: string;
}

/** Add to the main button/link of a row so the whole row becomes clickable. */
export const ROW_LINK =
  "after:absolute after:inset-0 after:content-[''] focus-visible:after:outline-2 focus-visible:after:outline-accent";
/** Add to other controls inside a clickable row so they stay above the row overlay. */
export const ROW_CONTROL = "relative z-10";

const HIDE: Record<NonNullable<Column<unknown>["hideBelow"]>, string> = {
  sm: "hidden sm:table-cell",
  md: "hidden md:table-cell",
  lg: "hidden lg:table-cell",
};

export function DataTable<T>({
  columns,
  rows,
  rowKey,
  caption,
  loading = false,
  error,
  onRetry,
  empty,
  defaultSort,
  highlightKey,
  footer,
}: {
  columns: Array<Column<T>>;
  rows: T[] | undefined;
  rowKey: (row: T) => string;
  /** Screen-reader name for the table. */
  caption: string;
  loading?: boolean;
  error?: unknown;
  onRetry?: () => void;
  empty: ReactNode;
  defaultSort?: { id: string; direction: SortDirection };
  highlightKey?: string | null;
  footer?: ReactNode;
}) {
  const t = useT();
  const [sort, setSort] = useState<{ id: string; direction: SortDirection } | null>(
    defaultSort ?? null,
  );

  const sorted = useMemo(() => {
    if (!rows) return [];
    const column = columns.find((c) => c.id === sort?.id);
    if (!column?.sort || !sort) return rows;
    const compare = column.sort;
    const factor = sort.direction === "asc" ? 1 : -1;
    return [...rows].sort((a, b) => compare(a, b) * factor);
  }, [rows, columns, sort]);

  const toggle = (column: Column<T>) => {
    setSort((current) =>
      current?.id !== column.id
        ? { id: column.id, direction: "asc" }
        : current.direction === "asc"
          ? { id: column.id, direction: "desc" }
          : null,
    );
  };

  const colSpan = columns.length;
  const showError = !loading && error !== undefined && error !== null;
  const showEmpty = !loading && !showError && sorted.length === 0;

  return (
    <div className="overflow-hidden rounded-lg border border-line bg-surface shadow-card">
      <div className="scroll-thin relative overflow-x-auto">
        <table className="w-full border-collapse text-left text-sm" aria-busy={loading}>
          <caption className="sr-only">{caption}</caption>
          <thead>
            <tr className="border-b border-line bg-surface-2/60">
              {columns.map((column) => {
                const active = sort?.id === column.id;
                const label =
                  column.headerText ??
                  (typeof column.header === "string" ? column.header : column.id);
                return (
                  <th
                    key={column.id}
                    scope="col"
                    aria-sort={
                      active ? (sort?.direction === "asc" ? "ascending" : "descending") : undefined
                    }
                    className={cx(
                      "whitespace-nowrap px-4 py-2.5 text-xs font-medium uppercase tracking-wide text-muted",
                      column.align === "right" ? "text-right" : "text-left",
                      column.hideBelow && HIDE[column.hideBelow],
                    )}
                  >
                    {column.sort ? (
                      <button
                        type="button"
                        onClick={() => toggle(column)}
                        title={t("table.sortBy", { column: label })}
                        className={cx(
                          "-mx-1.5 inline-flex items-center gap-1 rounded px-1.5 py-0.5 uppercase tracking-wide transition-colors hover:bg-line hover:text-fg",
                          active && "text-fg",
                        )}
                      >
                        {column.header}
                        {active ? (
                          sort?.direction === "asc" ? (
                            <ArrowUp className="size-3.5" aria-hidden />
                          ) : (
                            <ArrowDown className="size-3.5" aria-hidden />
                          )
                        ) : (
                          <ChevronsUpDown className="size-3.5 opacity-50" aria-hidden />
                        )}
                      </button>
                    ) : (
                      column.header
                    )}
                  </th>
                );
              })}
            </tr>
          </thead>
          <tbody className="divide-y divide-line">
            {loading
              ? Array.from({ length: 6 }, (_, i) => (
                  // biome-ignore lint/suspicious/noArrayIndexKey: static placeholder rows
                  <tr key={i} aria-hidden>
                    {columns.map((column) => (
                      <td
                        key={column.id}
                        className={cx("px-4 py-3.5", column.hideBelow && HIDE[column.hideBelow])}
                      >
                        <Skeleton className="h-4 w-full max-w-40" />
                      </td>
                    ))}
                  </tr>
                ))
              : sorted.map((row) => {
                  const key = rowKey(row);
                  return (
                    <tr
                      key={key}
                      className={cx(
                        "relative transition-colors hover:bg-surface-2/70",
                        highlightKey === key && "bg-accent-soft/60 hover:bg-accent-soft/60",
                      )}
                    >
                      {columns.map((column) => (
                        <td
                          key={column.id}
                          className={cx(
                            "px-4 py-3 align-middle",
                            column.align === "right" && "text-right",
                            column.hideBelow && HIDE[column.hideBelow],
                            column.className,
                          )}
                        >
                          {column.cell(row)}
                        </td>
                      ))}
                    </tr>
                  );
                })}
            {showError ? (
              <tr>
                <td colSpan={colSpan}>
                  <ErrorState error={error} {...(onRetry ? { onRetry } : {})} />
                </td>
              </tr>
            ) : null}
            {showEmpty ? (
              <tr>
                <td colSpan={colSpan}>{empty}</td>
              </tr>
            ) : null}
          </tbody>
        </table>
      </div>
      {footer ? (
        <div className="border-t border-line px-4 py-2.5 text-[13px] text-muted">{footer}</div>
      ) : null}
    </div>
  );
}
