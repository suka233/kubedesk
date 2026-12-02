import * as RadixDialog from "@radix-ui/react-dialog";
import { X } from "lucide-react";
import type { ReactNode } from "react";
import { useT } from "../i18n";
import { cx } from "../lib/cx";
import { IconButton } from "./button";

const OVERLAY = "fixed inset-0 z-40 bg-overlay animate-[kd-fade-in_150ms_ease-out]";

/**
 * A centred dialog. When `dismissable` is false it ignores Escape and outside clicks, so the
 * person has to choose one of the buttons; that is how trust questions are asked.
 */
export function Modal({
  open,
  onOpenChange,
  title,
  description,
  children,
  footer,
  dismissable = true,
  tone = "default",
  className,
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  title: ReactNode;
  description?: ReactNode;
  children?: ReactNode;
  footer?: ReactNode;
  dismissable?: boolean;
  tone?: "default" | "warning";
  className?: string;
}) {
  const t = useT();
  return (
    <RadixDialog.Root open={open} onOpenChange={onOpenChange}>
      <RadixDialog.Portal>
        <RadixDialog.Overlay className={OVERLAY} />
        <RadixDialog.Content
          {...(description ? {} : { "aria-describedby": undefined })}
          onInteractOutside={dismissable ? undefined : (event) => event.preventDefault()}
          onEscapeKeyDown={dismissable ? undefined : (event) => event.preventDefault()}
          className={cx(
            "fixed inset-0 z-50 m-auto flex h-fit max-h-[calc(100dvh-2rem)] w-[calc(100vw-2rem)] max-w-md flex-col overflow-hidden rounded-lg border bg-surface shadow-pop animate-[kd-pop-in_160ms_ease-out]",
            tone === "warning" ? "border-warning/50" : "border-line",
            className,
          )}
        >
          <div
            className={cx(
              "flex items-start justify-between gap-4 border-b px-5 py-4",
              tone === "warning" ? "border-warning/30 bg-warning-soft" : "border-line",
            )}
          >
            <div className="min-w-0">
              <RadixDialog.Title
                className={cx(
                  "text-base font-semibold leading-6",
                  tone === "warning" ? "text-warning" : "text-fg",
                )}
              >
                {title}
              </RadixDialog.Title>
              {description ? (
                <RadixDialog.Description className="mt-1 text-[13px] leading-relaxed text-muted">
                  {description}
                </RadixDialog.Description>
              ) : null}
            </div>
            {dismissable ? (
              <RadixDialog.Close asChild>
                <IconButton
                  size="sm"
                  label={t("action.close")}
                  icon={<X className="size-4" aria-hidden />}
                />
              </RadixDialog.Close>
            ) : null}
          </div>
          {children ? (
            <div className="scroll-thin min-h-0 flex-1 overflow-y-auto px-5 py-4">{children}</div>
          ) : null}
          {footer ? (
            <div className="flex flex-wrap items-center justify-end gap-2 border-t border-line bg-surface-2/50 px-5 py-3">
              {footer}
            </div>
          ) : null}
        </RadixDialog.Content>
      </RadixDialog.Portal>
    </RadixDialog.Root>
  );
}
