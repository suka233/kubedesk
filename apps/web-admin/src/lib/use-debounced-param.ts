import { useEffect, useState } from "react";

/**
 * Text state for a search box whose value lives in the URL: typing updates local state at once
 * and `commit` writes it to the URL once the user pauses.
 */
export function useDebouncedParam(
  current: string | undefined,
  commit: (next: string | undefined) => void,
  delayMs = 250,
) {
  const [text, setText] = useState(current ?? "");

  useEffect(() => {
    const next = text.trim();
    if (next === (current ?? "")) return;
    const timer = window.setTimeout(() => commit(next || undefined), delayMs);
    return () => window.clearTimeout(timer);
  }, [text, current, commit, delayMs]);

  return [text, setText] as const;
}
