import { badgeText } from "./chat-labels";

/** A small number on the corner of the chat button. It is decoration: the button's name says it. */
export function UnreadBadge({ count, className }: { count: number; className?: string }) {
  if (count <= 0) return null;
  return (
    <span
      aria-hidden
      data-testid="chat-unread"
      className={`tabular pointer-events-none inline-grid h-4 min-w-4 place-items-center rounded-full bg-accent px-1 text-[10px] font-semibold leading-none text-accent-fg ${className ?? ""}`}
    >
      {badgeText(count)}
    </span>
  );
}
