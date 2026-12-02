import type { CollaborationState, GroupChatMessage, GroupChatState } from "@kubedesk/web-sdk";
import { act, fireEvent, screen, within } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { afterEach, describe, expect, test, vi } from "vitest";
import {
  CHAT_START_MS,
  chatMessage,
  chatState,
  LOCAL,
  person,
  roomState,
} from "../../test/collaboration";
import { FakeSession } from "../../test/fakes";
import { goLive } from "../../test/live";
import { findRemoteEditor, isRemoteInput } from "../session/remote-input";
import { RATE_NOTICE_MS } from "./chat-panel";
import { PREVIEW_MS } from "./chat-preview";

const me = person("1", "Me", { platform: "web" });
const alice = person("2", "Alice", { platform: "macos" });
const bob = person("3", "Bob", { platform: "android" });
const helper = person("4", "Helper", { platform: "cli", kind: "agent" });

/** Three people at the computer, this viewer among them. */
const crowd = roomState({ participants: [LOCAL, me, alice, bob] });
/** Only this viewer and the computer. */
const alone = roomState({ participants: [LOCAL, me] });

async function live(
  options: {
    state?: CollaborationState;
    chat?: GroupChatState;
    locale?: "en" | "zh";
    parksEditor?: boolean;
  } = {},
) {
  const session = new FakeSession();
  session.collaboration = options.state ?? crowd;
  session.groupChat = options.chat ?? chatState();
  session.parksEditor = options.parksEditor ?? false;
  await goLive(session, options.locale);
  return session;
}

const say = (session: FakeSession, message: GroupChatMessage) => act(() => session.say(message));

const chatButton = (name: RegExp | string = /^(Group chat|Chat|群聊|聊天)(,|，|$)/) =>
  screen.getByRole("button", { name });
const panel = () => screen.getByRole("dialog");
const field = () => within(panel()).getByRole("textbox");
const groups = () => within(panel()).getAllByTestId("chat-group");

async function openChat() {
  const user = userEvent.setup();
  await user.click(chatButton());
  return user;
}

afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllGlobals();
  for (const editor of document.body.querySelectorAll(":scope > textarea")) editor.remove();
});

describe("the chat button", () => {
  test("a device without group chat has no chat anywhere", async () => {
    await live({ chat: chatState({ supported: false, joined: null }) });
    expect(screen.queryByRole("button", { name: /chat/i })).not.toBeInTheDocument();
    expect(screen.queryByTestId("chat-announcer")).not.toBeInTheDocument();
  });

  test("a viewer who is not in the chat has no way into it either", async () => {
    await live({ chat: chatState({ joined: null }) });
    expect(screen.queryByRole("button", { name: /chat/i })).not.toBeInTheDocument();
  });

  test("a supported chat that the viewer has joined gets a button named for what it is", async () => {
    await live();
    expect(chatButton("Group chat")).toHaveAttribute("aria-expanded", "false");
  });

  test("with only the computer to talk to the button is plain 'Chat'", async () => {
    await live({ state: alone });
    expect(chatButton("Chat")).toBeVisible();
  });

  test("the button comes and goes with the chat, and the open panel goes with it", async () => {
    const session = await live({ chat: chatState({ joined: null }) });
    expect(screen.queryByRole("button", { name: /chat/i })).not.toBeInTheDocument();
    act(() => session.setGroupChat(chatState()));
    const user = userEvent.setup();
    await user.click(chatButton());
    expect(panel()).toBeVisible();
    act(() => session.setGroupChat(chatState({ joined: null })));
    expect(screen.queryByRole("dialog")).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /chat/i })).not.toBeInTheDocument();
    // Joining again does not bring a panel back that nobody asked for.
    act(() => session.setGroupChat(chatState()));
    expect(screen.queryByRole("dialog")).not.toBeInTheDocument();
  });
});

describe("a chat of several people", () => {
  test("opens with the title, the count, the people and a cursor in the field", async () => {
    await live();
    await openChat();
    const dialog = screen.getByRole("dialog", { name: "Group chat, 3 people" });
    expect(within(dialog).getByRole("heading", { level: 2 })).toHaveTextContent("Group chat");
    expect(within(dialog).getByText("3 people")).toBeVisible();
    // This viewer, Alice and Bob: one small avatar each, and the computer is not counted.
    const header = dialog.firstElementChild as HTMLElement;
    expect(header.querySelectorAll("span[style*='box-shadow']")).toHaveLength(3);
    expect(within(dialog).getByRole("textbox", { name: "Message everyone" })).toHaveFocus();
    expect(chatButton()).toHaveAttribute("aria-expanded", "true");
  });

  test("shows only four small avatars however many people there are", async () => {
    const many = Array.from({ length: 6 }, (_, i) => person(String(i + 1), `P${i + 1}`));
    await live({ state: roomState({ participants: [LOCAL, ...many] }) });
    await openChat();
    const header = panel().firstElementChild as HTMLElement;
    expect(header.querySelectorAll("span[style*='box-shadow']")).toHaveLength(5);
    expect(within(header).getByTestId("avatar-more")).toHaveTextContent("+2");
    expect(within(header).getByText("6 people")).toBeVisible();
  });

  test("says so when nobody has spoken yet, and that earlier talk is not shown", async () => {
    await live();
    await openChat();
    expect(within(panel()).getByText("No messages yet")).toBeVisible();
    expect(
      within(panel()).getByText("Messages here go to everyone connected to this computer"),
    ).toBeVisible();
    expect(
      within(panel()).getByText("Messages from before you joined are not shown"),
    ).toBeVisible();
  });

  test("with messages the note about earlier talk is the first thing in the list", async () => {
    const session = await live();
    await say(session, chatMessage(1, alice, "hello"));
    await openChat();
    const log = within(panel()).getByRole("log", { name: "Messages" });
    expect(log.firstElementChild).toHaveTextContent(
      "Messages from before you joined are not shown",
    );
    expect(within(panel()).queryByText("No messages yet")).not.toBeInTheDocument();
  });

  test("one person's messages that follow each other make one group, under one name", async () => {
    const session = await live();
    await openChat();
    await say(session, chatMessage(1, alice, "hi", CHAT_START_MS));
    await say(session, chatMessage(2, alice, "are you there?", CHAT_START_MS + 10_000));
    await say(session, chatMessage(3, bob, "yes", CHAT_START_MS + 20_000));
    await say(session, chatMessage(4, alice, "good", CHAT_START_MS + 30_000));
    expect(groups()).toHaveLength(3);
    const [first, second, third] = groups();
    expect(first).toHaveTextContent("Alice");
    expect(within(first as HTMLElement).getAllByText(/hi|are you there\?/)).toHaveLength(2);
    expect(second).toHaveTextContent("Bob");
    expect(third).toHaveTextContent("Alice");
    // The name is above the group once, not above each message.
    expect(within(panel()).getAllByText("Alice")).toHaveLength(2);
  });

  test("a pause of three minutes, or a new day, starts a new group", async () => {
    const session = await live();
    await openChat();
    await say(session, chatMessage(1, alice, "one", CHAT_START_MS));
    await say(session, chatMessage(2, alice, "two", CHAT_START_MS + 179_999));
    await say(session, chatMessage(3, alice, "three", CHAT_START_MS + 179_999 + 180_000));
    expect(groups()).toHaveLength(2);
    expect(within(groups()[0] as HTMLElement).getByText("two")).toBeVisible();

    const lateNight = new Date(2024, 0, 1, 23, 59, 40).getTime();
    await say(session, chatMessage(4, bob, "before midnight", lateNight));
    await say(session, chatMessage(5, bob, "after midnight", lateNight + 40_000));
    expect(groups()).toHaveLength(4);
  });

  test("the time is under the last message of each group", async () => {
    const session = await live();
    await openChat();
    const sentAt = new Date(2024, 4, 6, 14, 5, 0).getTime();
    await say(session, chatMessage(1, alice, "one", sentAt));
    await say(session, chatMessage(2, alice, "two", sentAt + 61_000));
    const times = within(groups()[0] as HTMLElement).getAllByText(/\d:\d\d/);
    expect(times).toHaveLength(1);
    expect(times[0]).toHaveTextContent(/2:06\s?PM/);
  });

  test("this viewer's own messages are on the right, in the accent colour, with no avatar or name", async () => {
    const session = await live();
    await openChat();
    await say(session, chatMessage(1, me, "my words"));
    const own = groups()[0] as HTMLElement;
    expect(own).toHaveAttribute("data-mine");
    expect(own.className).toContain("items-end");
    expect(own.querySelector("span[style*='box-shadow']")).toBeNull();
    expect(within(own).queryByText("Me")).not.toBeInTheDocument();
    expect(within(own).getByText("my words").className).toContain("bg-accent");
  });

  test("somebody else's messages have an avatar in their colour and stay a neutral grey", async () => {
    const session = await live();
    await openChat();
    await say(session, chatMessage(1, bob, "hello"));
    const group = groups()[0] as HTMLElement;
    const avatar = group.querySelector("span[style*='box-shadow']") as HTMLElement;
    expect(avatar).toHaveTextContent("B");
    expect(avatar.style.getPropertyValue("--p")).toBe("var(--c-p3)");
    expect(within(group).getByText("hello").className).toContain("bg-surface-2");
  });

  test("the person at the computer goes by the device's name, with a tag, in slate", async () => {
    const session = await live();
    await openChat();
    await say(session, chatMessage(1, LOCAL, "hi from the desk"));
    const group = groups()[0] as HTMLElement;
    expect(within(group).getByText("a1234567")).toBeVisible();
    expect(within(group).getByText("This computer")).toBeVisible();
    const avatar = group.querySelector("span[style*='box-shadow']") as HTMLElement;
    expect(avatar.style.getPropertyValue("--p")).toBe("var(--c-pl)");
  });

  test("an agent is tagged as one", async () => {
    const session = await live();
    await openChat();
    await say(session, chatMessage(1, helper, "I can do that"));
    expect(within(groups()[0] as HTMLElement).getByText("Agent")).toBeVisible();
    expect(within(groups()[0] as HTMLElement).queryByText("This computer")).not.toBeInTheDocument();
  });

  test("in Chinese: title, count, note, empty text and tags", async () => {
    const session = await live({ locale: "zh" });
    await openChat();
    const dialog = screen.getByRole("dialog", { name: "群聊，3 人" });
    expect(within(dialog).getByText("群聊")).toBeVisible();
    expect(within(dialog).getByText("3 人")).toBeVisible();
    expect(within(dialog).getByText("你加入之前的消息不会显示")).toBeVisible();
    expect(within(dialog).getByText("还没有消息")).toBeVisible();
    expect(within(dialog).getByText("这里的消息会发给所有连着这台电脑的人")).toBeVisible();
    await say(session, chatMessage(1, LOCAL, "你好"));
    expect(within(dialog).getByText("本机")).toBeVisible();
    // No typed middle dot in a Chinese sentence: the dot is drawn.
    expect(dialog.textContent).not.toContain("·");
  });

  test("when people leave the chat becomes a plain one and keeps what was said", async () => {
    const session = await live();
    await openChat();
    await say(session, chatMessage(1, alice, "hello"));
    await say(session, chatMessage(2, me, "hi"));
    expect(panel()).toHaveAccessibleName("Group chat, 3 people");
    act(() => session.setCollaboration(alone));
    expect(panel()).toHaveAccessibleName("Chat");
    expect(within(panel()).queryByText("Group chat")).not.toBeInTheDocument();
    expect(within(panel()).getByText("hello")).toBeVisible();
    expect(within(panel()).getByText("hi")).toBeVisible();
    act(() => session.setCollaboration(crowd));
    expect(within(panel()).getByText("Alice")).toBeVisible();
  });
});

describe("a chat with only the computer", () => {
  test("keeps to left and right: no title, names, avatars or note about earlier talk", async () => {
    const session = await live({ state: alone });
    await openChat();
    expect(panel()).toHaveAccessibleName("Chat");
    expect(within(panel()).getByRole("heading", { level: 2 })).toHaveTextContent("Chat");
    expect(within(panel()).queryByText("Group chat")).not.toBeInTheDocument();
    expect(within(panel()).queryByText(/people/)).not.toBeInTheDocument();
    expect(within(panel()).queryByText(/Messages from before/)).not.toBeInTheDocument();

    await say(session, chatMessage(1, LOCAL, "anything I can help with?"));
    await say(session, chatMessage(2, me, "just looking"));
    const [theirs, mine] = groups() as [HTMLElement, HTMLElement];
    expect(theirs.className).toContain("items-start");
    expect(mine.className).toContain("items-end");
    expect(within(panel()).queryByText("a1234567")).not.toBeInTheDocument();
    expect(within(panel()).queryByText("This computer")).not.toBeInTheDocument();
    expect(panel().querySelectorAll("span[style*='box-shadow']")).toHaveLength(0);
  });

  test("an empty chat says where the words go", async () => {
    await live({ state: alone });
    await openChat();
    expect(within(panel()).getByText("No messages yet")).toBeVisible();
    expect(within(panel()).getByText("Messages here show up on this computer")).toBeVisible();
    expect(within(panel()).getByRole("textbox", { name: "Message" })).toBeVisible();
  });
});

describe("unread messages and the preview", () => {
  test("only other people's messages count, and opening the chat reads them", async () => {
    const session = await live();
    await say(session, chatMessage(1, alice, "one"));
    await say(session, chatMessage(2, bob, "two"));
    await say(session, chatMessage(3, me, "mine"));
    expect(screen.getByTestId("chat-unread")).toHaveTextContent("2");
    expect(chatButton("Group chat, 2 unread")).toBeVisible();

    await openChat();
    expect(screen.queryByTestId("chat-unread")).not.toBeInTheDocument();
    expect(chatButton("Group chat")).toBeVisible();
    // What was said while it was shut is there to read.
    expect(within(panel()).getByText("one")).toBeVisible();
    expect(within(panel()).getByText("mine")).toBeVisible();

    await say(session, chatMessage(4, alice, "while open"));
    expect(screen.queryByTestId("chat-unread")).not.toBeInTheDocument();
  });

  test("shutting the chat again starts the count from nothing", async () => {
    const session = await live();
    const user = await openChat();
    await user.click(chatButton());
    expect(screen.queryByRole("dialog")).not.toBeInTheDocument();
    await say(session, chatMessage(1, alice, "after"));
    expect(screen.getByTestId("chat-unread")).toHaveTextContent("1");
  });

  test("a long count fits the badge", async () => {
    const session = await live();
    for (let i = 1; i <= 120; i++) await say(session, chatMessage(i, alice, `m${i}`));
    expect(screen.getByTestId("chat-unread")).toHaveTextContent("99+");
  });

  test("with the toolbar tucked away the unread count is on the pill that brings it back", async () => {
    const session = await live();
    vi.useFakeTimers();
    // The bar tucks itself away a few seconds after the pointer leaves it.
    const bar = screen.getByRole("toolbar").parentElement as HTMLElement;
    fireEvent.pointerEnter(bar, { pointerType: "mouse" });
    fireEvent.pointerLeave(bar);
    act(() => vi.advanceTimersByTime(4500));
    await say(session, chatMessage(1, alice, "hello"));
    await say(session, chatMessage(2, alice, "again"));
    const pill = screen.getByRole("button", { name: "Show controls, 2 unread" });
    expect(within(pill).getByTestId("chat-unread")).toHaveTextContent("2");
  });

  test("a new message shows a small card with who said what, and nothing while the chat is open", async () => {
    const session = await live();
    await say(session, chatMessage(1, alice, "lunch at noon?"));
    const card = screen.getByTestId("chat-preview");
    expect(card).toHaveTextContent("Alice");
    expect(card).toHaveTextContent("lunch at noon?");
    expect(card.querySelector("span[style*='box-shadow']")).toHaveTextContent("A");
    expect(card).toHaveAccessibleName("Open chat. Alice: lunch at noon?");

    const user = userEvent.setup();
    await user.click(card);
    expect(panel()).toBeVisible();
    expect(screen.queryByTestId("chat-preview")).not.toBeInTheDocument();
    await say(session, chatMessage(2, bob, "sure"));
    expect(screen.queryByTestId("chat-preview")).not.toBeInTheDocument();
  });

  test("several messages at once show only the newest, and one's own show nothing", async () => {
    const session = await live();
    await say(session, chatMessage(1, alice, "first"));
    await say(session, chatMessage(2, bob, "second"));
    expect(screen.getAllByTestId("chat-preview")).toHaveLength(1);
    expect(screen.getByTestId("chat-preview")).toHaveTextContent("second");
    expect(screen.getByTestId("chat-unread")).toHaveTextContent("2");
  });

  test("somebody's own message is no news to them", async () => {
    const session = await live();
    await say(session, chatMessage(1, me, "talking to myself"));
    expect(screen.queryByTestId("chat-preview")).not.toBeInTheDocument();
    expect(screen.queryByTestId("chat-unread")).not.toBeInTheDocument();
  });

  test("the card goes by itself after a few seconds, unless the pointer is on it", async () => {
    const session = await live();
    vi.useFakeTimers();
    await say(session, chatMessage(1, alice, "hello"));
    act(() => vi.advanceTimersByTime(PREVIEW_MS - 200));
    expect(screen.getByTestId("chat-preview")).toBeVisible();
    act(() => vi.advanceTimersByTime(300));
    expect(screen.queryByTestId("chat-preview")).not.toBeInTheDocument();
    // The count stays: it is the card that was news, not the message.
    expect(screen.getByTestId("chat-unread")).toHaveTextContent("1");

    await say(session, chatMessage(2, bob, "hello again"));
    fireEvent.pointerEnter(screen.getByTestId("chat-preview"));
    act(() => vi.advanceTimersByTime(PREVIEW_MS * 3));
    expect(screen.getByTestId("chat-preview")).toBeVisible();
    fireEvent.pointerLeave(screen.getByTestId("chat-preview"));
    act(() => vi.advanceTimersByTime(PREVIEW_MS + 100));
    expect(screen.queryByTestId("chat-preview")).not.toBeInTheDocument();
  });

  test("a newer message gives the card a fresh few seconds", async () => {
    const session = await live();
    vi.useFakeTimers();
    await say(session, chatMessage(1, alice, "first"));
    act(() => vi.advanceTimersByTime(PREVIEW_MS - 500));
    await say(session, chatMessage(2, bob, "second"));
    act(() => vi.advanceTimersByTime(PREVIEW_MS - 500));
    expect(screen.getByTestId("chat-preview")).toHaveTextContent("second");
  });

  test("with only the computer the card still names who spoke, but has no avatar", async () => {
    const session = await live({ state: alone });
    await say(session, chatMessage(1, LOCAL, "need anything?"));
    const card = screen.getByTestId("chat-preview");
    expect(card).toHaveTextContent("a1234567");
    expect(card).toHaveTextContent("need anything?");
    expect(card.querySelector("span[style*='box-shadow']")).toBeNull();
  });

  test("the card does not catch the pointer except where it is, and is in the stack of notices", async () => {
    const session = await live();
    await say(session, chatMessage(1, alice, "hello"));
    const card = screen.getByTestId("chat-preview");
    expect(card.className).toContain("pointer-events-auto");
    expect((card.parentElement as HTMLElement).className).toContain("pointer-events-none");
  });

  test("long names and long words are cut or wrapped instead of widening the card", async () => {
    const session = await live();
    await say(
      session,
      chatMessage(1, person("2", "A name that goes on and on and on forever"), "x".repeat(400)),
    );
    const card = screen.getByTestId("chat-preview");
    expect(card.className).toContain("max-w-full");
    expect(within(card).getByText(/A name that/).className).toContain("truncate");
    expect(within(card).getByText(/^xxx/).className).toContain("line-clamp-2");
  });

  test("a screen reader is told of each new message from others, panel open or shut", async () => {
    const session = await live();
    const announcer = screen.getByTestId("chat-announcer");
    expect(announcer).toHaveAttribute("role", "status");
    expect(announcer).toHaveAttribute("aria-live", "polite");
    expect(announcer).toBeEmptyDOMElement();
    await say(session, chatMessage(1, alice, "hello there"));
    expect(announcer).toHaveTextContent("Alice: hello there");
    await say(session, chatMessage(2, me, "my own words"));
    expect(announcer).toHaveTextContent("Alice: hello there");
    await openChat();
    await say(session, chatMessage(3, bob, "now with the panel open"));
    expect(announcer).toHaveTextContent("Bob: now with the panel open");
  });

  test("the announcement is in Chinese for a Chinese viewer", async () => {
    const session = await live({ locale: "zh" });
    await say(session, chatMessage(1, alice, "你好"));
    expect(screen.getByTestId("chat-announcer")).toHaveTextContent("Alice：你好");
    expect(screen.getByRole("button", { name: "群聊，1 条未读" })).toBeVisible();
  });
});

describe("a new desktop or a new grant", () => {
  test("starts a fresh conversation", async () => {
    const session = await live();
    await say(session, chatMessage(1, alice, "old news"));
    await openChat();
    expect(within(panel()).getByText("old news")).toBeVisible();
    act(() =>
      session.setGroupChat(
        chatState({ joined: { selfId: "1", generation: 2, afterSequence: 40, atMs: 1 } }),
      ),
    );
    expect(within(panel()).queryByText("old news")).not.toBeInTheDocument();
    expect(within(panel()).getByText("No messages yet")).toBeVisible();
  });

  test("a message heard twice is shown once", async () => {
    const session = await live();
    await openChat();
    await say(session, chatMessage(7, alice, "just once"));
    await say(session, chatMessage(7, alice, "just once"));
    expect(within(panel()).getAllByText("just once")).toHaveLength(1);
  });

  test("only the last 128 messages are kept", async () => {
    const session = await live();
    await openChat();
    for (let i = 1; i <= 140; i++) await say(session, chatMessage(i, alice, `message ${i}`));
    expect(within(panel()).queryByText("message 12")).not.toBeInTheDocument();
    expect(within(panel()).getByText("message 13")).toBeVisible();
    expect(within(panel()).getByText("message 140")).toBeVisible();
  });
});

describe("sending", () => {
  test("Enter sends what was written, trimmed, and empties the field", async () => {
    const session = await live();
    const user = await openChat();
    await user.type(field(), "  hello everyone  {Enter}");
    expect(session.chatSent).toEqual(["hello everyone"]);
    expect(field()).toHaveValue("");
    expect(field()).toHaveFocus();
  });

  test("Shift+Enter is a new line and sends nothing", async () => {
    const session = await live();
    const user = await openChat();
    await user.type(field(), "line one{Shift>}{Enter}{/Shift}line two");
    expect(session.chatSent).toEqual([]);
    expect(field()).toHaveValue("line one\nline two");
    await user.keyboard("{Enter}");
    expect(session.chatSent).toEqual(["line one\nline two"]);
  });

  test("the Enter that confirms an input method's candidate does not send", async () => {
    const session = await live({ locale: "zh" });
    await openChat();
    fireEvent.change(field(), { target: { value: "ni hao" } });
    fireEvent.keyDown(field(), { key: "Enter", isComposing: true });
    // Some browsers report the confirming key press as 229 once composition has just ended.
    fireEvent.keyDown(field(), { key: "Enter", keyCode: 229 });
    expect(session.chatSent).toEqual([]);
    expect(field()).toHaveValue("ni hao");
    fireEvent.keyDown(field(), { key: "Enter" });
    expect(session.chatSent).toEqual(["ni hao"]);
  });

  test("nothing but blanks is not sent, and the button waits for words", async () => {
    const session = await live();
    const user = await openChat();
    const send = within(panel()).getByRole("button", { name: "Send" });
    expect(send).toBeDisabled();
    await user.type(field(), "   {Enter}");
    expect(session.chatSent).toEqual([]);
    expect(send).toBeDisabled();
    await user.type(field(), "hi");
    expect(send).toBeEnabled();
    await user.click(send);
    expect(session.chatSent).toEqual(["hi"]);
    expect(field()).toHaveValue("");
  });

  test("a message sent comes back through the group like anybody's, and shows as one's own", async () => {
    const session = await live();
    const user = await openChat();
    await user.type(field(), "hello{Enter}");
    await say(session, chatMessage(1, me, "hello"));
    expect(groups()[0]).toHaveAttribute("data-mine");
  });

  test("what is typed and not sent is still there when the chat is opened again", async () => {
    await live();
    const user = await openChat();
    await user.type(field(), "half a thought");
    await user.click(chatButton());
    expect(screen.queryByRole("dialog")).not.toBeInTheDocument();
    await user.click(chatButton());
    expect(field()).toHaveValue("half a thought");
  });

  test("sending too fast says so above the field, keeps the words, and goes by itself", async () => {
    const session = await live();
    const user = await openChat();
    await user.type(field(), "quick one");
    vi.useFakeTimers();
    session.failNextChat = new Error("rate_limited");
    fireEvent.keyDown(field(), { key: "Enter" });
    await act(async () => {});
    const note = screen.getByText("Sending too fast. Try again in a moment.");
    expect(note).toBeVisible();
    // A live region, and not an error: no alert, no red.
    expect(note.closest("[aria-live='polite']")).not.toBeNull();
    expect(note.className).not.toContain("danger");
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
    expect(field()).toHaveValue("quick one");
    // It sits above the field, not in a dialog of its own.
    expect(note.compareDocumentPosition(field()) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();
    expect(screen.queryAllByRole("dialog")).toHaveLength(1);

    act(() => vi.advanceTimersByTime(RATE_NOTICE_MS - 100));
    expect(note).toBeVisible();
    act(() => vi.advanceTimersByTime(200));
    expect(screen.queryByText("Sending too fast. Try again in a moment.")).not.toBeInTheDocument();
    expect(field()).toHaveValue("quick one");
  });

  test("sending again clears the note, and the second try goes through", async () => {
    const session = await live();
    const user = await openChat();
    await user.type(field(), "again");
    session.failNextChat = new Error("rate_limited");
    await user.keyboard("{Enter}");
    expect(screen.getByText("Sending too fast. Try again in a moment.")).toBeVisible();
    await user.keyboard("{Enter}");
    expect(screen.queryByText("Sending too fast. Try again in a moment.")).not.toBeInTheDocument();
    expect(session.chatSent).toEqual(["again", "again"]);
    expect(field()).toHaveValue("");
  });

  test("the words go back ahead of whatever has been typed since", async () => {
    const session = await live();
    const user = await openChat();
    await user.type(field(), "first");
    session.failNextChat = new Error("rate_limited");
    fireEvent.keyDown(field(), { key: "Enter" });
    fireEvent.change(field(), { target: { value: "second" } });
    await act(async () => {});
    expect(field()).toHaveValue("first\nsecond");
  });

  test("another failure is said plainly, in red, and the words are kept", async () => {
    const session = await live();
    const user = await openChat();
    await user.type(field(), "will not go");
    session.failNextChat = new Error("timeout");
    await user.keyboard("{Enter}");
    const note = screen.getByText("The message was not sent. Please try again.");
    expect(note).toBeVisible();
    expect(note.className).toContain("text-danger");
    expect(field()).toHaveValue("will not go");
    expect(screen.queryByText(/too fast/)).not.toBeInTheDocument();
  });

  test("the notes are in Chinese for a Chinese viewer", async () => {
    const session = await live({ locale: "zh" });
    const user = await openChat();
    await user.type(field(), "快");
    session.failNextChat = new Error("rate_limited");
    await user.keyboard("{Enter}");
    expect(screen.getByText("发送太快了，请稍后再发")).toBeVisible();
    session.failNextChat = new Error("timeout");
    await user.keyboard("{Enter}");
    expect(screen.getByText("消息没有发出，请重试。")).toBeVisible();
  });
});

describe("keys typed in the chat never reach the remote computer", () => {
  const typedRemotely = (session: FakeSession) => session.keys.map((key) => key.code);

  test("keys typed with the screen focused go to the computer; in the chat field they do not", async () => {
    const session = await live({ parksEditor: true });
    const user = userEvent.setup();
    const canvas = session.attached as HTMLCanvasElement;

    // The control: with the screen focused the keys are the computer's.
    canvas.focus();
    await user.keyboard("ab");
    expect(typedRemotely(session)).toEqual(["KeyA", "KeyA", "KeyB", "KeyB"]);

    session.keys.length = 0;
    await user.click(chatButton());
    expect(field()).toHaveFocus();
    await user.keyboard("hello world{Shift>}{Enter}{/Shift}more{Backspace}{ArrowLeft}{Delete}");
    expect(field()).toHaveValue("hello world\nmo");
    expect(session.keys).toEqual([]);
    expect(session.chatSent).toEqual([]);
  });

  test("the text field the SDK parks under the page is not mistaken for the chat field, nor the other way round", async () => {
    const session = await live({ parksEditor: true });
    await openChat();
    const canvas = session.attached as HTMLCanvasElement;
    const editor = session.editor as HTMLTextAreaElement;
    expect(isRemoteInput(editor, canvas)).toBe(true);
    expect(isRemoteInput(field(), canvas)).toBe(false);
    expect(field().parentElement).not.toBe(document.body);
    expect(findRemoteEditor()).toBe(editor);
  });

  test("moving into the chat lets go of the remote keyboard, and the hint says so", async () => {
    const session = await live({ parksEditor: true, state: alone });
    const canvas = session.attached as HTMLCanvasElement;
    canvas.focus();
    expect(await screen.findByText("Keyboard captured. Ctrl+Alt+Esc releases it")).toBeVisible();
    const user = userEvent.setup();
    await user.click(chatButton());
    expect(field()).toHaveFocus();
    expect(canvas).not.toHaveFocus();
    expect(
      screen.queryByText("Keyboard captured. Ctrl+Alt+Esc releases it"),
    ).not.toBeInTheDocument();
    expect(screen.getByTestId("keyboard-hint")).toHaveTextContent("Click the screen to control it");
  });

  test("the SDK's own field keeps its keys even while the chat is open", async () => {
    const session = await live({ parksEditor: true });
    const user = await openChat();
    const editor = session.editor as HTMLTextAreaElement;
    editor.focus();
    await user.keyboard("z");
    expect(typedRemotely(session)).toEqual(["KeyZ", "KeyZ"]);
    session.keys.length = 0;
    field().focus();
    await user.keyboard("z");
    expect(session.keys).toEqual([]);
  });

  test("Escape in the chat closes it and is not sent on", async () => {
    const session = await live({ parksEditor: true });
    const user = await openChat();
    await user.keyboard("{Escape}");
    expect(screen.queryByRole("dialog")).not.toBeInTheDocument();
    expect(chatButton()).toHaveFocus();
    expect(session.keys).toEqual([]);
  });

  test("Escape that cancels an input method's candidate does not close the chat", async () => {
    await live();
    await openChat();
    fireEvent.keyDown(field(), { key: "Escape", isComposing: true });
    expect(panel()).toBeVisible();
  });
});

describe("with the keyboard", () => {
  test("the button opens and closes the chat with Enter, and focus goes in and comes back", async () => {
    await live();
    const user = userEvent.setup();
    chatButton().focus();
    await user.keyboard("{Enter}");
    expect(field()).toHaveFocus();
    await user.keyboard("{Escape}");
    expect(chatButton()).toHaveFocus();
    await user.keyboard("{Enter}");
    expect(panel()).toBeVisible();
    chatButton().focus();
    await user.keyboard("{Enter}");
    expect(screen.queryByRole("dialog")).not.toBeInTheDocument();
  });

  test("Tab goes through the panel in reading order: close, the messages, the field, send", async () => {
    const session = await live();
    await say(session, chatMessage(1, alice, "hello"));
    await openChat();
    const dialog = panel();
    const order = Array.from(
      dialog.querySelectorAll<HTMLElement>("button, [tabindex='0'], textarea"),
    ).map((element) => element.getAttribute("aria-label") ?? element.tagName);
    expect(order).toEqual(["Close chat", "Messages", "Message everyone", "Send"]);
  });

  test("the close button closes it", async () => {
    await live();
    const user = await openChat();
    await user.click(within(panel()).getByRole("button", { name: "Close chat" }));
    expect(screen.queryByRole("dialog")).not.toBeInTheDocument();
    expect(chatButton()).toHaveFocus();
  });

  test("the panel does not take room from the picture: it floats over it", async () => {
    await live();
    await openChat();
    expect(panel().className).toContain("absolute");
    expect(panel().className).toContain("md:right-3");
    // Below the toolbar, which takes two rows on a mid-sized window.
    expect(panel().className).toContain("md:top-28");
    // A sheet from the bottom on a narrow window.
    expect(panel().className).toContain("inset-x-0");
    expect(panel().className).toContain("bottom-[var(--kb)]");
  });
});
