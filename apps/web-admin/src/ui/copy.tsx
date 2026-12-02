import { Check, Copy } from "lucide-react";
import { useRef, useState } from "react";
import { useT } from "../i18n";
import { cx } from "../lib/cx";
import { IconButton } from "./button";
import { useToast } from "./toast";

/** Writes to the clipboard, falling back to a hidden textarea where the async API is blocked. */
export async function copyText(text: string): Promise<boolean> {
  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch {
    const area = document.createElement("textarea");
    area.value = text;
    area.setAttribute("readonly", "");
    area.style.position = "fixed";
    area.style.opacity = "0";
    document.body.append(area);
    area.select();
    try {
      return document.execCommand("copy");
    } catch {
      return false;
    } finally {
      area.remove();
    }
  }
}

export function CopyButton({ value, label }: { value: string; label?: string }) {
  const t = useT();
  const toast = useToast();
  const [copied, setCopied] = useState(false);
  const timer = useRef<number | undefined>(undefined);

  const onClick = async () => {
    if (await copyText(value)) {
      setCopied(true);
      window.clearTimeout(timer.current);
      timer.current = window.setTimeout(() => setCopied(false), 1800);
    } else {
      toast.error(t("toast.copyFailed"));
    }
  };

  return (
    <IconButton
      size="sm"
      label={copied ? t("action.copied") : (label ?? t("action.copy"))}
      onClick={onClick}
      icon={
        copied ? (
          <Check className="size-4 text-success" aria-hidden />
        ) : (
          <Copy className="size-4" aria-hidden />
        )
      }
    />
  );
}

/** A monospace read-only value with a copy button; the main way secrets and fingerprints are shown. */
export function CopyField({
  value,
  label,
  className,
  wrap = false,
}: {
  value: string;
  label: string;
  className?: string;
  /** Let long values wrap instead of scrolling horizontally. */
  wrap?: boolean;
}) {
  const t = useT();
  return (
    <fieldset
      className={cx(
        "m-0 flex min-w-0 items-center gap-1 rounded-md border border-line bg-surface-2 py-1 pl-3 pr-1",
        className,
      )}
    >
      <legend className="sr-only">{label}</legend>
      <code
        className={cx(
          "min-w-0 flex-1 py-1 text-[13px] text-fg",
          wrap ? "break-all" : "scroll-thin overflow-x-auto whitespace-nowrap",
        )}
      >
        {value}
      </code>
      <CopyButton value={value} label={`${t("action.copy")} ${label}`} />
    </fieldset>
  );
}
