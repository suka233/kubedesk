import * as RadixDialog from "@radix-ui/react-dialog";
import { X } from "lucide-react";
import { type FormEvent, type ReactNode, useEffect, useState } from "react";
import { useDescribeError } from "../app/errors";
import { useT } from "../i18n";
import { cx } from "../lib/cx";
import { Button, IconButton } from "./button";
import { Field, Input } from "./form";
import { FormError } from "./states";

const OVERLAY = "fixed inset-0 z-40 bg-overlay animate-[kd-fade-in_150ms_ease-out]";

interface SurfaceProps {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  title: ReactNode;
  description?: ReactNode;
  children: ReactNode;
  footer?: ReactNode;
  /** When false the dialog ignores Escape and outside clicks, so the user must act on it. */
  dismissable?: boolean;
  className?: string;
}

function Header({
  title,
  description,
  hideClose,
}: {
  title: ReactNode;
  description?: ReactNode;
  hideClose?: boolean;
}) {
  const t = useT();
  return (
    <div className="flex items-start justify-between gap-4 border-b border-line px-5 py-4">
      <div className="min-w-0">
        <RadixDialog.Title className="text-base font-semibold leading-6 text-fg">
          {title}
        </RadixDialog.Title>
        {description ? (
          <RadixDialog.Description className="mt-0.5 text-[13px] text-muted">
            {description}
          </RadixDialog.Description>
        ) : null}
      </div>
      {hideClose ? null : (
        <RadixDialog.Close asChild>
          <IconButton
            size="sm"
            label={t("action.close")}
            icon={<X className="size-4" aria-hidden />}
          />
        </RadixDialog.Close>
      )}
    </div>
  );
}

export function Modal({
  open,
  onOpenChange,
  title,
  description,
  children,
  footer,
  dismissable = true,
  className,
}: SurfaceProps) {
  return (
    <RadixDialog.Root open={open} onOpenChange={onOpenChange}>
      <RadixDialog.Portal>
        <RadixDialog.Overlay className={OVERLAY} />
        <RadixDialog.Content
          {...(description ? {} : { "aria-describedby": undefined })}
          onInteractOutside={dismissable ? undefined : (event) => event.preventDefault()}
          onEscapeKeyDown={dismissable ? undefined : (event) => event.preventDefault()}
          className={cx(
            "fixed inset-0 z-50 m-auto flex h-fit max-h-[calc(100dvh-2rem)] w-[calc(100vw-2rem)] max-w-lg flex-col overflow-hidden rounded-lg border border-line bg-surface shadow-pop animate-[kd-pop-in_160ms_ease-out]",
            className,
          )}
        >
          <Header title={title} description={description} hideClose={!dismissable} />
          <div className="scroll-thin min-h-0 flex-1 overflow-y-auto px-5 py-4">{children}</div>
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

export function Drawer({
  open,
  onOpenChange,
  title,
  description,
  children,
  footer,
  className,
}: SurfaceProps) {
  return (
    <RadixDialog.Root open={open} onOpenChange={onOpenChange}>
      <RadixDialog.Portal>
        <RadixDialog.Overlay className={OVERLAY} />
        <RadixDialog.Content
          {...(description ? {} : { "aria-describedby": undefined })}
          className={cx(
            "fixed inset-y-0 right-0 z-50 flex w-full max-w-[30rem] flex-col border-l border-line bg-surface shadow-pop animate-[kd-slide-in_200ms_ease-out]",
            className,
          )}
        >
          <Header title={title} description={description} />
          <div className="scroll-thin min-h-0 flex-1 overflow-y-auto">{children}</div>
          {footer ? (
            <div className="flex flex-wrap items-center gap-2 border-t border-line px-5 py-3">
              {footer}
            </div>
          ) : null}
        </RadixDialog.Content>
      </RadixDialog.Portal>
    </RadixDialog.Root>
  );
}

/**
 * Two-step confirmation for destructive actions. `confirmText` makes the user type a value
 * (such as a device ID) before the button enables, for operations that cannot be undone.
 */
export function ConfirmDialog({
  open,
  onOpenChange,
  title,
  description,
  confirmLabel,
  onConfirm,
  confirmText,
  tone = "danger",
}: {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  title: ReactNode;
  description: ReactNode;
  confirmLabel: string;
  onConfirm: () => Promise<unknown>;
  confirmText?: string | undefined;
  tone?: "danger" | "primary";
}) {
  const t = useT();
  const describe = useDescribeError();
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [typed, setTyped] = useState("");

  useEffect(() => {
    if (open) {
      setError(null);
      setTyped("");
    }
  }, [open]);

  const blocked = confirmText !== undefined && typed.trim() !== confirmText;

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    if (blocked) return;
    setPending(true);
    setError(null);
    try {
      await onConfirm();
      onOpenChange(false);
    } catch (e) {
      setError(describe(e));
    } finally {
      setPending(false);
    }
  };

  return (
    <Modal
      open={open}
      onOpenChange={(next) => (pending ? undefined : onOpenChange(next))}
      title={title}
      className="max-w-md"
    >
      <form onSubmit={submit} className="flex flex-col gap-4">
        <div className="text-sm text-muted">{description}</div>
        {confirmText !== undefined ? (
          <Field label={t("confirm.typeToConfirm", { value: confirmText })}>
            {(control) => (
              <Input
                {...control}
                value={typed}
                autoComplete="off"
                spellCheck={false}
                mono
                onChange={(event) => setTyped(event.target.value)}
              />
            )}
          </Field>
        ) : null}
        <FormError message={error} />
        <div className="flex justify-end gap-2 pt-1">
          <Button onClick={() => onOpenChange(false)} disabled={pending}>
            {t("action.cancel")}
          </Button>
          <Button type="submit" variant={tone} loading={pending} disabled={blocked}>
            {confirmLabel}
          </Button>
        </div>
      </form>
    </Modal>
  );
}
