import { type ReactNode, useEffect, useId, useRef, useState } from "react";
import { cx } from "../lib/cx";

/**
 * A small disclosure panel anchored under its trigger. It closes on Escape or an outside press
 * and hands focus back to the trigger. The panel is not a modal: the rest of the page stays live.
 */
export function Popover({
  trigger,
  children,
  panelClassName,
  onOpenChange,
}: {
  trigger: (props: {
    open: boolean;
    toggle: () => void;
    panelId: string;
    ref: (node: HTMLButtonElement | null) => void;
  }) => ReactNode;
  children: ReactNode;
  panelClassName?: string;
  onOpenChange?: (open: boolean) => void;
}) {
  const [open, setOpen] = useState(false);
  const wrapRef = useRef<HTMLDivElement>(null);
  const triggerRef = useRef<HTMLButtonElement | null>(null);
  const panelId = useId();

  const change = (next: boolean) => {
    setOpen(next);
    onOpenChange?.(next);
  };

  // A panel that is removed while open still tells its owner that it is gone.
  const openRef = useRef(open);
  openRef.current = open;
  const onOpenChangeRef = useRef(onOpenChange);
  onOpenChangeRef.current = onOpenChange;
  useEffect(
    () => () => {
      if (openRef.current) onOpenChangeRef.current?.(false);
    },
    [],
  );

  useEffect(() => {
    if (!open) return;
    const onPress = (event: PointerEvent) => {
      if (!wrapRef.current?.contains(event.target as Node)) {
        setOpen(false);
        onOpenChange?.(false);
      }
    };
    const onKey = (event: KeyboardEvent) => {
      if (event.key !== "Escape") return;
      setOpen(false);
      onOpenChange?.(false);
      triggerRef.current?.focus();
    };
    document.addEventListener("pointerdown", onPress);
    document.addEventListener("keydown", onKey);
    return () => {
      document.removeEventListener("pointerdown", onPress);
      document.removeEventListener("keydown", onKey);
    };
  }, [open, onOpenChange]);

  return (
    <div ref={wrapRef} className="relative">
      {trigger({
        open,
        toggle: () => change(!open),
        panelId,
        ref: (node) => {
          triggerRef.current = node;
        },
      })}
      {open ? (
        <div
          id={panelId}
          className={cx(
            "fixed inset-x-2 top-16 z-30 rounded-lg border border-line bg-surface p-3 text-fg shadow-pop animate-[kd-pop-in_140ms_ease-out] sm:absolute sm:inset-x-auto sm:left-1/2 sm:top-full sm:mt-2 sm:w-72 sm:-translate-x-1/2",
            panelClassName,
          )}
        >
          {children}
        </div>
      ) : null}
    </div>
  );
}
