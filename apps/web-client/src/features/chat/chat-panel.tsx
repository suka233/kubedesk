import type { CollaborationParticipant } from "@kubedesk/web-sdk";
import {
  ArrowDown,
  Bot,
  CircleAlert,
  Computer,
  MessageSquare,
  SendHorizontal,
  Timer,
  X,
} from "lucide-react";
import {
  type CSSProperties,
  type KeyboardEvent,
  type RefObject,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from "react";
import { type Locale, useI18n, useT } from "../../i18n";
import { cx } from "../../lib/cx";
import { Avatar, AvatarStack } from "../collaboration/avatars";
import { identityStyle } from "../collaboration/colors";
import { type CollaborationView, remoteParticipants } from "../collaboration/model";
import { hasCoarsePointer } from "../session/remote-input";
import { clockTime, senderName } from "./chat-labels";
import { groupMessages, type MessageGroup } from "./chat-model";
import type { GroupChat } from "./use-group-chat";

/** The panel's ID, for the button that opens it. There is never more than one. */
export const CHAT_PANEL_ID = "kd-chat-panel";
/** How long the "sending too fast" note stays. */
export const RATE_NOTICE_MS = 3000;
const STICK_DISTANCE_PX = 48;

/** How far the on-screen keyboard covers the bottom of the page, so that the panel can sit above it. */
function useKeyboardInset(): number {
  const [inset, setInset] = useState(0);
  useEffect(() => {
    const viewport = window.visualViewport;
    if (!viewport) return;
    const update = () =>
      setInset(Math.max(0, Math.round(window.innerHeight - viewport.height - viewport.offsetTop)));
    update();
    viewport.addEventListener("resize", update);
    viewport.addEventListener("scroll", update);
    return () => {
      viewport.removeEventListener("resize", update);
      viewport.removeEventListener("scroll", update);
    };
  }, []);
  return inset;
}

function Tag({ sender }: { sender: CollaborationParticipant }) {
  const t = useT();
  if (sender.kind !== "local" && sender.kind !== "agent") return null;
  const Icon = sender.kind === "local" ? Computer : Bot;
  return (
    <span className="inline-flex shrink-0 items-center gap-0.5 rounded bg-surface-2 px-1 text-[10px] font-medium leading-4 text-muted">
      <Icon className="size-2.5" aria-hidden />
      {sender.kind === "local" ? t("chat.tag.local") : t("chat.tag.agent")}
    </span>
  );
}

function Bubble({ text, mine, last }: { text: string; mine: boolean; last: boolean }) {
  return (
    <p
      className={cx(
        "m-0 w-fit whitespace-pre-wrap rounded-2xl px-3 py-1.5 text-[13.5px] leading-snug [overflow-wrap:anywhere]",
        mine ? "max-w-[85%] bg-accent text-accent-fg" : "max-w-[92%] bg-surface-2 text-fg",
        last && (mine ? "rounded-br-md" : "rounded-bl-md"),
      )}
    >
      {text}
    </p>
  );
}

function Group({
  group,
  mine,
  multi,
  deviceName,
  locale,
}: {
  group: MessageGroup;
  mine: boolean;
  multi: boolean;
  deviceName: string;
  locale: Locale;
}) {
  const t = useT();
  const { sender } = group;
  const time = (
    <p
      className={cx(
        "m-0 text-[11px] leading-4 text-faint tabular",
        mine ? "text-right" : "text-left",
      )}
    >
      {clockTime(group.sentAtMs, locale)}
    </p>
  );
  const bubbles = group.messages.map((message, index) => (
    <Bubble
      key={message.sequence}
      text={message.text}
      mine={mine}
      last={index === group.messages.length - 1}
    />
  ));

  if (mine) {
    return (
      <li data-testid="chat-group" data-mine className="flex flex-col items-end gap-0.5">
        <span className="sr-only">{t("chat.you")}</span>
        {bubbles}
        {time}
      </li>
    );
  }
  if (!multi) {
    return (
      <li data-testid="chat-group" className="flex flex-col items-start gap-0.5">
        {bubbles}
        {time}
      </li>
    );
  }
  return (
    <li
      data-testid="chat-group"
      data-sender={sender.id}
      style={identityStyle(sender)}
      className="grid grid-cols-[1.75rem_minmax(0,1fr)] gap-x-2 gap-y-0.5"
    >
      <p className="col-start-2 m-0 flex min-w-0 items-center gap-1.5 text-[11px] font-semibold leading-4 text-muted">
        <span className="truncate">{senderName(sender, deviceName, t)}</span>
        <Tag sender={sender} />
      </p>
      <span className="col-start-1 row-start-2 self-start">
        <Avatar participant={sender} size="xl" />
      </span>
      <div className="col-start-2 row-start-2 flex min-w-0 flex-col items-start gap-0.5">
        {bubbles}
      </div>
      <div className="col-start-2 row-start-3">{time}</div>
    </li>
  );
}

function Empty({ multi }: { multi: boolean }) {
  const t = useT();
  return (
    <div className="flex flex-col items-center gap-1.5 px-4 py-8 text-center">
      <span className="mb-1 grid size-10 place-items-center rounded-full bg-surface-2 text-faint">
        <MessageSquare className="size-5" aria-hidden />
      </span>
      <p className="m-0 text-sm font-medium text-fg">{t("chat.empty.title")}</p>
      <p className="m-0 max-w-64 text-[13px] leading-snug text-muted">
        {multi ? t("chat.empty.group") : t("chat.empty.direct")}
      </p>
    </div>
  );
}

function Messages({
  chat,
  multi,
  deviceName,
}: {
  chat: GroupChat;
  multi: boolean;
  deviceName: string;
}) {
  const t = useT();
  const { locale } = useI18n();
  const { messages, selfId } = chat;
  const groups = useMemo(() => groupMessages(messages), [messages]);
  const listRef = useRef<HTMLDivElement>(null);
  const stuck = useRef(true);
  const seen = useRef(0);
  const [hasNew, setHasNew] = useState(false);

  // Stay at the newest message, unless the person has scrolled up to read: then say there is more.
  useLayoutEffect(() => {
    const list = listRef.current;
    if (!list) return;
    const last = messages[messages.length - 1];
    if (stuck.current || last?.sender.id === selfId) {
      list.scrollTop = list.scrollHeight;
      stuck.current = true;
      setHasNew(false);
    } else if (messages.length > seen.current) {
      setHasNew(true);
    }
    seen.current = messages.length;
  }, [messages, selfId]);

  const onScroll = () => {
    const list = listRef.current;
    if (!list) return;
    stuck.current = list.scrollHeight - list.scrollTop - list.clientHeight < STICK_DISTANCE_PX;
    if (stuck.current) setHasNew(false);
  };

  const note = multi ? (
    <p
      data-testid="chat-join-note"
      className="m-0 text-balance text-center text-[11px] leading-4 text-faint"
    >
      {t("chat.joinNote")}
    </p>
  ) : null;

  return (
    <div className="relative flex min-h-0 flex-1 flex-col">
      <div
        ref={listRef}
        onScroll={onScroll}
        // The live announcement of new messages is made apart from the list, so it is not
        // read twice and does not read out what the viewer has just written.
        role="log"
        aria-live="off"
        aria-label={t("chat.messages")}
        // A scrolling area must be reachable from the keyboard to be read.
        // biome-ignore lint/a11y/noNoninteractiveTabindex: the log is the scrolling region
        tabIndex={0}
        className="scroll-thin min-h-0 flex-1 overflow-y-auto overscroll-contain px-3 py-3 focus-visible:outline-offset-[-2px]"
      >
        {messages.length === 0 ? (
          <>
            <Empty multi={multi} />
            {note}
          </>
        ) : (
          <>
            {note ? <div className="mb-3">{note}</div> : null}
            <ol className="m-0 flex list-none flex-col gap-3 p-0">
              {groups.map((group) => (
                <Group
                  key={group.key}
                  group={group}
                  mine={group.sender.id === selfId}
                  multi={multi}
                  deviceName={deviceName}
                  locale={locale}
                />
              ))}
            </ol>
          </>
        )}
      </div>
      {hasNew ? (
        <button
          type="button"
          onClick={() => {
            const list = listRef.current;
            if (list) list.scrollTop = list.scrollHeight;
          }}
          className="absolute bottom-2 left-1/2 flex h-8 -translate-x-1/2 items-center gap-1.5 rounded-full bg-accent px-3 text-xs font-medium text-accent-fg shadow-pop animate-[kd-pop-in_140ms_ease-out] hover:bg-accent-hover [@media(pointer:coarse)]:h-11"
        >
          <ArrowDown className="size-3.5" aria-hidden />
          {t("chat.newMessages")}
        </button>
      ) : null}
    </div>
  );
}

type Notice = "rate" | "failed";

function Composer({
  chat,
  multi,
  inputRef,
}: {
  chat: GroupChat;
  multi: boolean;
  inputRef: RefObject<HTMLTextAreaElement | null>;
}) {
  const t = useT();
  const { draft, setDraft } = chat;
  const [notice, setNotice] = useState<Notice | null>(null);
  const timer = useRef<number | undefined>(undefined);
  useEffect(() => () => window.clearTimeout(timer.current), []);

  // The field grows with what is typed, up to a few lines.
  // biome-ignore lint/correctness/useExhaustiveDependencies: `draft` is what changes the height
  useLayoutEffect(() => {
    const field = inputRef.current;
    if (!field) return;
    field.style.height = "auto";
    field.style.height = `${Math.min(field.scrollHeight, 128)}px`;
  }, [draft, inputRef]);

  const submit = () => {
    const text = draft.trim();
    if (!text) return;
    setDraft("");
    window.clearTimeout(timer.current);
    setNotice(null);
    chat.send(text).catch((error: unknown) => {
      // The words go back where they were, ahead of anything typed since.
      setDraft((current) => (current ? `${text}\n${current}` : text));
      const tooFast = error instanceof Error && error.message === "rate_limited";
      setNotice(tooFast ? "rate" : "failed");
      if (tooFast) timer.current = window.setTimeout(() => setNotice(null), RATE_NOTICE_MS);
    });
  };

  const onKeyDown = (event: KeyboardEvent<HTMLTextAreaElement>) => {
    // Enter sends, Shift+Enter starts a new line. The Enter that confirms an IME candidate does neither.
    if (event.key !== "Enter" || event.shiftKey) return;
    if (event.nativeEvent.isComposing || event.nativeEvent.keyCode === 229) return;
    event.preventDefault();
    submit();
  };

  return (
    <div className="border-t border-line px-2.5 pt-2 [padding-bottom:max(0.625rem,env(safe-area-inset-bottom))]">
      <div role="status" aria-live="polite">
        {notice ? (
          <p
            data-notice={notice}
            className={cx(
              "m-0 mb-2 flex items-center gap-1.5 rounded-lg px-2.5 py-1.5 text-xs font-medium leading-snug",
              notice === "rate" ? "bg-warning-soft text-warning" : "bg-danger-soft text-danger",
            )}
          >
            {notice === "rate" ? (
              <Timer className="size-3.5 shrink-0" aria-hidden />
            ) : (
              <CircleAlert className="size-3.5 shrink-0" aria-hidden />
            )}
            {notice === "rate" ? t("chat.rateLimited") : t("chat.failed")}
          </p>
        ) : null}
      </div>
      <div className="flex items-end gap-2">
        <textarea
          ref={inputRef}
          rows={1}
          value={draft}
          onChange={(event) => setDraft(event.target.value)}
          onKeyDown={onKeyDown}
          aria-label={multi ? t("chat.input.group") : t("chat.input")}
          placeholder={multi ? t("chat.input.group") : t("chat.input")}
          autoComplete="off"
          enterKeyHint="send"
          className="scroll-thin block max-h-32 min-h-9 min-w-0 flex-1 resize-none rounded-xl border border-line-strong bg-surface px-3 py-[7px] text-[16px] leading-5 text-fg placeholder:text-faint md:text-sm [@media(pointer:coarse)]:min-h-11"
        />
        <button
          type="button"
          aria-label={t("chat.send")}
          title={t("chat.send")}
          disabled={draft.trim() === ""}
          onClick={submit}
          className="inline-grid size-9 shrink-0 place-items-center rounded-full bg-accent text-accent-fg transition-colors hover:bg-accent-hover disabled:opacity-40 disabled:hover:bg-accent [@media(pointer:coarse)]:size-11"
        >
          <SendHorizontal className="size-4" aria-hidden />
        </button>
      </div>
    </div>
  );
}

/**
 * The chat, over the picture: a panel down the right edge on a wide window, a sheet from the
 * bottom on a narrow one. It floats rather than takes room, so the picture keeps its size and
 * the ink and pointers over it stay where they are.
 *
 * It is plain page content: keys typed into its field never reach the remote computer, because
 * only the picture and the SDK's own text field are the remote keyboard.
 */
export function ChatPanel({
  chat,
  view,
  deviceName,
  onClose,
}: {
  chat: GroupChat;
  view: CollaborationView;
  deviceName: string;
  onClose(): void;
}) {
  const t = useT();
  const multi = view.multi;
  const count = remoteParticipants(view.state).length;
  const people = view.people.filter((person) => person.kind !== "local");
  const panelRef = useRef<HTMLElement>(null);
  const inputRef = useRef<HTMLTextAreaElement>(null);
  const inset = useKeyboardInset();

  // On a phone, raising the keyboard at once would cover what the person opened the chat to read.
  useEffect(() => {
    if (hasCoarsePointer()) panelRef.current?.focus({ preventScroll: true });
    else inputRef.current?.focus({ preventScroll: true });
  }, []);

  const onKeyDown = (event: KeyboardEvent<HTMLElement>) => {
    if (event.key !== "Escape" || event.nativeEvent.isComposing) return;
    event.preventDefault();
    onClose();
  };

  return (
    <section
      ref={panelRef}
      id={CHAT_PANEL_ID}
      role="dialog"
      aria-label={multi ? t("chat.title.groupFull", { count }) : t("chat.title.direct")}
      data-testid="chat-panel"
      tabIndex={-1}
      onKeyDown={onKeyDown}
      style={{ "--kb": `${inset}px` } as CSSProperties}
      className="absolute inset-x-0 bottom-[var(--kb)] z-[25] flex h-[min(34rem,75dvh,calc(100dvh-11rem),calc(100dvh-var(--kb)-1rem))] flex-col overflow-hidden rounded-t-2xl border border-b-0 border-line bg-surface text-fg shadow-pop outline-none animate-[kd-sheet-up_200ms_ease-out] md:inset-x-auto md:right-3 md:top-28 md:bottom-4 lg:top-16 md:h-auto md:w-[22rem] md:rounded-2xl md:border-b md:animate-[kd-slide-in_180ms_ease-out]"
    >
      <div className="flex items-center gap-2.5 border-b border-line py-2 pr-2 pl-3">
        {multi ? <AvatarStack people={people} operatingId={null} max={4} size="sm" /> : null}
        <h2 className="m-0 flex min-w-0 flex-1 items-center gap-2 text-sm font-semibold">
          {multi ? (
            <>
              <span className="truncate">{t("chat.title.group")}</span>
              {/* The dot is drawn, not typed: the middle-dot glyph is spaced differently by every font. */}
              <span aria-hidden className="size-[3px] shrink-0 rounded-full bg-faint" />
              <span className="tabular shrink-0 font-medium text-muted">
                {t("chat.title.count", { count })}
              </span>
            </>
          ) : (
            <span className="truncate">{t("chat.title.direct")}</span>
          )}
        </h2>
        <button
          type="button"
          aria-label={t("chat.close")}
          title={t("chat.close")}
          onClick={onClose}
          className="inline-grid size-8 shrink-0 place-items-center rounded-full text-muted transition-colors hover:bg-surface-2 hover:text-fg [@media(pointer:coarse)]:size-11"
        >
          <X className="size-4" aria-hidden />
        </button>
      </div>
      <Messages chat={chat} multi={multi} deviceName={deviceName} />
      <Composer chat={chat} multi={multi} inputRef={inputRef} />
    </section>
  );
}
