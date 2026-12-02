import type { GroupChatMessage } from "@kubedesk/web-sdk";
import { MessageSquare } from "lucide-react";
import { useEffect, useState } from "react";
import { useT } from "../../i18n";
import { Avatar } from "../collaboration/avatars";
import { identityStyle } from "../collaboration/colors";
import { senderName } from "./chat-labels";

/** A new message is previewed this long, unless the pointer is on it. */
export const PREVIEW_MS = 6500;
/** Screen readers get at most this much of a long message. */
const ANNOUNCE_CHARS = 240;

/**
 * A small card with the newest message while the chat is shut. It sits in the stack of notices
 * at the bottom of the picture, takes no room from the picture around it, and a press on it
 * opens the chat. Screen readers are told by `ChatAnnouncer`, so the card itself is not a live
 * region.
 */
export function ChatPreview({
  message,
  multi,
  deviceName,
  onOpen,
  onDismiss,
}: {
  message: GroupChatMessage | null;
  /** Several people share the chat: the card shows the sender's avatar. */
  multi: boolean;
  deviceName: string;
  onOpen(): void;
  onDismiss(): void;
}) {
  const t = useT();
  const [held, setHeld] = useState(false);

  // A message that is being read, or about to be pressed, is not taken away.
  useEffect(() => {
    if (!message || held) return;
    const id = window.setTimeout(onDismiss, PREVIEW_MS);
    return () => window.clearTimeout(id);
  }, [message, held, onDismiss]);

  if (!message) return null;
  const name = senderName(message.sender, deviceName, t);
  return (
    <button
      type="button"
      data-testid="chat-preview"
      style={identityStyle(message.sender)}
      aria-label={t("chat.preview.open", { name, text: message.text.slice(0, ANNOUNCE_CHARS) })}
      onClick={onOpen}
      onPointerEnter={() => setHeld(true)}
      onPointerLeave={() => setHeld(false)}
      onFocus={() => setHeld(true)}
      onBlur={() => setHeld(false)}
      className="pointer-events-auto flex w-80 max-w-full items-start gap-2.5 rounded-2xl border border-line bg-hud px-3 py-2 text-left shadow-pop animate-[kd-pop-in_160ms_ease-out] transition-colors hover:bg-surface"
    >
      {multi ? (
        <Avatar participant={message.sender} size="lg" />
      ) : (
        <span
          aria-hidden
          className="grid size-8 shrink-0 place-items-center rounded-full bg-surface-2 text-muted"
        >
          <MessageSquare className="size-4" />
        </span>
      )}
      <span className="min-w-0 flex-1">
        <span className="block truncate text-xs font-semibold leading-4 text-muted">{name}</span>
        <span className="line-clamp-2 block text-[13px] leading-snug text-fg [overflow-wrap:anywhere]">
          {message.text}
        </span>
      </span>
    </button>
  );
}

/**
 * Says each new message from somebody else to screen readers, whether the chat is shut or open.
 * It stays in the page so that the reader is already listening when the text changes.
 */
export function ChatAnnouncer({
  message,
  deviceName,
}: {
  message: GroupChatMessage | null;
  deviceName: string;
}) {
  const t = useT();
  const text = message
    ? t("chat.announce", {
        name: senderName(message.sender, deviceName, t),
        text: message.text.slice(0, ANNOUNCE_CHARS),
      })
    : "";
  return (
    <div
      role="status"
      aria-live="polite"
      aria-atomic="true"
      data-testid="chat-announcer"
      className="sr-only"
    >
      {text}
    </div>
  );
}
