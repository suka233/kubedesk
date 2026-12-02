import type { GroupChatMessage, GroupChatState } from "@kubedesk/web-sdk";
import {
  type Dispatch,
  type SetStateAction,
  useCallback,
  useEffect,
  useRef,
  useState,
} from "react";
import type { SessionApi } from "../../app/connection";

/** The messages kept, newest last. The host keeps no history of its own to ask for. */
export const MAX_MESSAGES = 128;

type ChatSession = Pick<SessionApi, "on" | "groupChat" | "sendGroupChat">;

export interface GroupChat {
  /** The device offers chat and this viewer is in it: only then is there anything to show. */
  available: boolean;
  /** This viewer's ID in the chat, to tell their messages from the others'. */
  selfId: string | null;
  /** What has been said since this viewer joined, oldest first. */
  messages: readonly GroupChatMessage[];
  open: boolean;
  setOpen(open: boolean): void;
  /** Messages from others that arrived while the panel was shut. */
  unread: number;
  /** The newest message from somebody else, while the panel is shut and it is still news. */
  preview: GroupChatMessage | null;
  dismissPreview(): void;
  /** The newest message from somebody else, whatever the panel is doing: read out by screen readers. */
  latest: GroupChatMessage | null;
  /** What has been typed and not sent. It outlives the panel, which is gone while it is shut. */
  draft: string;
  setDraft: Dispatch<SetStateAction<string>>;
  /** Resolves when the device accepted the message; rejects with its reason, such as `rate_limited`. */
  send(text: string): Promise<void>;
}

/**
 * The messages of a session's chat, whether the panel is shut or open, with the unread count and
 * the newest message for a short preview. It lives as long as the session so that messages
 * arriving with the panel shut are not lost.
 */
export function useGroupChat(session: ChatSession): GroupChat {
  const [state, setState] = useState<GroupChatState>(() => session.groupChat);
  const [messages, setMessages] = useState<readonly GroupChatMessage[]>([]);
  const [open, setOpenState] = useState(false);
  const [unread, setUnread] = useState(0);
  const [preview, setPreview] = useState<GroupChatMessage | null>(null);
  const [latest, setLatest] = useState<GroupChatMessage | null>(null);
  const [draft, setDraft] = useState("");
  const available = state.supported && state.joined !== null;

  const live = useRef({
    open: false,
    selfId: state.joined?.selfId ?? null,
    generation: state.joined?.generation ?? null,
  });

  useEffect(() => {
    const offState = session.on("groupChatState", (next) => {
      const joined = next.supported ? next.joined : null;
      live.current.selfId = joined?.selfId ?? null;
      // Another desktop or a new grant starts a conversation of its own.
      if ((joined?.generation ?? null) !== live.current.generation) {
        live.current.generation = joined?.generation ?? null;
        setMessages([]);
        setUnread(0);
        setPreview(null);
        setLatest(null);
      }
      if (!joined) {
        live.current.open = false;
        setOpenState(false);
        setPreview(null);
      }
      setState(next);
    });
    const offMessage = session.on("groupChatMessage", (message) => {
      setMessages((current) =>
        current.some((known) => known.sequence === message.sequence)
          ? current
          : [...current, message].slice(-MAX_MESSAGES),
      );
      if (message.sender.id === live.current.selfId) return;
      setLatest(message);
      if (!live.current.open) {
        setUnread((count) => count + 1);
        setPreview(message);
      }
    });
    return () => {
      offState();
      offMessage();
    };
  }, [session]);

  const setOpen = useCallback((next: boolean) => {
    live.current.open = next;
    setOpenState(next);
    // Whatever was waiting is read by opening the panel; a shut one has nothing to preview.
    if (next) setUnread(0);
    setPreview(null);
  }, []);

  const dismissPreview = useCallback(() => setPreview(null), []);
  const send = useCallback((text: string) => session.sendGroupChat(text), [session]);

  return {
    available,
    selfId: state.joined?.selfId ?? null,
    messages,
    open: available && open,
    setOpen,
    unread,
    preview,
    dismissPreview,
    latest,
    draft,
    setDraft,
    send,
  };
}
