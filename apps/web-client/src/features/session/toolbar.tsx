import type { Display, QualityOptions } from "@kubedesk/web-sdk";
import {
  Check,
  ChevronDown,
  Command,
  Gauge,
  Info,
  Keyboard,
  Maximize2,
  MessageSquare,
  Minimize2,
  Monitor,
  MoveVertical,
  Power,
  ShieldCheck,
  TextCursorInput,
  View,
} from "lucide-react";
import {
  type MouseEvent,
  type ReactNode,
  type RefObject,
  useEffect,
  useRef,
  useState,
} from "react";
import { useT } from "../../i18n";
import { cx } from "../../lib/cx";
import { formatBitrate, formatFps, formatRtt, formatSas } from "../../lib/format";
import { Popover } from "../../ui/popover";
import { CHAT_PANEL_ID } from "../chat/chat-panel";
import { UnreadBadge } from "../chat/unread-badge";
import type { GroupChat } from "../chat/use-group-chat";
import { AvatarStack } from "../collaboration/avatars";
import { operatingId, ParticipantsPopover } from "../collaboration/participants-popover";
import type { Collaboration } from "../collaboration/use-collaboration";
import type { Follow } from "../collaboration/use-follow";
import type { KeyboardCapture, SessionSnapshot } from "./hooks";

type Preset = NonNullable<QualityOptions["preset"]>;

export interface ToolbarProps {
  peerId: string;
  deviceName: string;
  snapshot: SessionSnapshot;
  selectedDisplay: string | undefined;
  onSelectDisplay(id: string): void;
  preset: Preset;
  adaptive: boolean;
  onQuality(preset: Preset, adaptive: boolean): void;
  viewOnly: boolean;
  /** The device itself only grants viewing, so view-only cannot be switched off. */
  viewOnlyLocked: boolean;
  onViewOnly(value: boolean): void;
  capture: KeyboardCapture;
  fullscreen: { active: boolean; toggle(): void; supported: boolean };
  touch: boolean;
  softKeyboard: boolean;
  onSoftKeyboard(value: boolean): void;
  scrollMode: boolean;
  onScrollMode(value: boolean): void;
  onCtrlAltDel(): void;
  onDisconnect(): void;
  sas: string;
  fingerprint: string;
  firstUse: boolean;
  /** Present when the session can be shared; the people controls only show for two or more. */
  collaboration?: Collaboration | undefined;
  /** Whether this viewer follows the operator; shown in the people list. */
  follow?: Follow | undefined;
  /** Somebody else is operating: key presses from here do nothing until they stop. */
  keyboardPaused?: boolean;
  /** Present when the device has a chat this viewer is in: the button, and the unread count on it. */
  chat?: Pick<GroupChat, "available" | "open" | "unread" | "setOpen"> | undefined;
  /** Where the chat button puts its node, so that the chat can hand focus back to it. */
  chatButtonRef?: RefObject<HTMLButtonElement | null> | undefined;
}

const COLLAPSE_AFTER_MS = 4000;

/** A square toolbar button. Pressed toggles are announced with `aria-pressed`. */
function ToolButton({
  label,
  icon,
  pressed,
  danger,
  disabled,
  onClick,
  onMouseDown,
  children,
  className,
  ...rest
}: {
  label: string;
  icon: ReactNode;
  pressed?: boolean;
  danger?: boolean;
  disabled?: boolean;
  onClick?: () => void;
  onMouseDown?: (event: MouseEvent<HTMLButtonElement>) => void;
  children?: ReactNode;
  className?: string;
  "aria-expanded"?: boolean;
  "aria-controls"?: string | undefined;
  "aria-haspopup"?: "dialog" | "listbox";
  ref?: (node: HTMLButtonElement | null) => void;
}) {
  return (
    <button
      type="button"
      aria-label={label}
      title={label}
      aria-pressed={pressed}
      disabled={disabled}
      onClick={onClick}
      onMouseDown={onMouseDown}
      className={cx(
        "inline-flex h-9 min-w-9 shrink-0 items-center justify-center gap-1.5 rounded-full px-2.5 text-[13px] font-medium transition-colors disabled:opacity-40 [@media(pointer:coarse)]:h-11 [@media(pointer:coarse)]:min-w-11",
        danger
          ? "bg-danger text-danger-fg hover:bg-danger-hover"
          : pressed
            ? "bg-accent-soft text-accent-text"
            : "text-muted hover:bg-surface-2 hover:text-fg",
        className,
      )}
      {...rest}
    >
      {icon}
      {children}
    </button>
  );
}

const Divider = () => <span aria-hidden className="mx-0.5 h-5 w-px shrink-0 bg-line" />;

export function SessionToolbar(props: ToolbarProps) {
  const t = useT();
  const { snapshot, capture, fullscreen } = props;
  const [expanded, setExpanded] = useState(true);
  const [hover, setHover] = useState(false);
  const [focusWithin, setFocusWithin] = useState(false);
  const [openPanels, setOpenPanels] = useState(0);
  const barRef = useRef<HTMLDivElement>(null);
  const focusFirst = useRef(false);

  const hold = hover || focusWithin || openPanels > 0;
  useEffect(() => {
    if (!expanded || hold) return;
    const id = window.setTimeout(() => setExpanded(false), COLLAPSE_AFTER_MS);
    return () => window.clearTimeout(id);
  }, [expanded, hold]);

  useEffect(() => {
    if (expanded && focusFirst.current) {
      focusFirst.current = false;
      barRef.current?.querySelector<HTMLElement>("button:not(:disabled)")?.focus();
    }
  }, [expanded]);

  const panel = (open: boolean) => setOpenPanels((count) => Math.max(0, count + (open ? 1 : -1)));
  const stats = snapshot.stats;
  const displayIndex = snapshot.displays.findIndex((d) => d.id === props.selectedDisplay);
  const online = stats.decodedFrames > 0;
  const group = props.collaboration?.view.multi ? props.collaboration : undefined;
  const chat = props.chat?.available ? props.chat : undefined;
  const chatLabel = chat
    ? chat.unread > 0
      ? t("chat.button.unread", {
          label: group ? t("chat.button.group") : t("chat.button"),
          count: chat.unread,
        })
      : group
        ? t("chat.button.group")
        : t("chat.button")
    : "";

  return (
    <div className="pointer-events-none absolute inset-x-0 top-0 z-20 flex justify-center px-2 pt-2 [padding-top:max(0.5rem,env(safe-area-inset-top))]">
      <div
        className="pointer-events-auto max-w-full"
        onPointerEnter={(event) => {
          if (event.pointerType === "mouse") {
            setHover(true);
            setExpanded(true);
          }
        }}
        onPointerLeave={() => setHover(false)}
        onFocusCapture={() => setFocusWithin(true)}
        onBlurCapture={(event) => {
          if (!event.currentTarget.contains(event.relatedTarget)) setFocusWithin(false);
        }}
      >
        {expanded ? (
          <div
            ref={barRef}
            role="toolbar"
            aria-label={t("session.toolbar")}
            className="flex max-w-full flex-wrap items-center justify-center gap-0.5 rounded-3xl border border-line bg-hud p-1 shadow-pop animate-[kd-pop-in_160ms_ease-out]"
          >
            <InfoPopover {...props} onOpenChange={panel} />
            {group && props.follow ? (
              <ParticipantsPopover
                view={group.view}
                actions={group.actions}
                follow={props.follow}
                onOpenChange={panel}
              />
            ) : null}
            {chat ? (
              <ToolButton
                ref={(node) => {
                  if (props.chatButtonRef) props.chatButtonRef.current = node;
                }}
                label={chatLabel}
                icon={<MessageSquare className="size-4" aria-hidden />}
                pressed={chat.open}
                aria-expanded={chat.open}
                aria-controls={chat.open ? CHAT_PANEL_ID : undefined}
                aria-haspopup="dialog"
                onClick={() => chat.setOpen(!chat.open)}
                className="relative"
              >
                <UnreadBadge
                  count={chat.unread}
                  className="absolute -right-0.5 -top-0.5 ring-2 ring-surface"
                />
              </ToolButton>
            ) : null}
            <Divider />
            {snapshot.displays.length > 1 ? (
              <DisplayPopover
                displays={snapshot.displays}
                selected={props.selectedDisplay}
                index={displayIndex}
                onSelect={props.onSelectDisplay}
                onOpenChange={panel}
              />
            ) : null}
            <QualityPopover
              preset={props.preset}
              adaptive={props.adaptive}
              onChange={props.onQuality}
              onOpenChange={panel}
            />
            <ToolButton
              label={props.viewOnlyLocked ? t("session.viewOnly.host") : t("session.viewOnly")}
              icon={<View className="size-4" aria-hidden />}
              pressed={props.viewOnly || props.viewOnlyLocked}
              disabled={props.viewOnlyLocked}
              onClick={() => props.onViewOnly(!props.viewOnly)}
            />
            <ToolButton
              label={
                capture.captured
                  ? t("session.keyboard.release")
                  : props.keyboardPaused
                    ? t("collab.keyboard.paused")
                    : t("session.keyboard.idle")
              }
              icon={<Keyboard className="size-4" aria-hidden />}
              pressed={capture.captured}
              disabled={props.viewOnly || !snapshot.canInput}
              onClick={capture.captured ? capture.release : capture.capture}
              // Pressing the button must not move focus away first, or the capture it is about to
              // release would already be gone and the click would capture it again.
              onMouseDown={(event) => capture.captured && event.preventDefault()}
            />
            {props.touch ? (
              <>
                <ToolButton
                  label={
                    props.softKeyboard ? t("session.keyboard.hide") : t("session.keyboard.show")
                  }
                  icon={<TextCursorInput className="size-4" aria-hidden />}
                  pressed={props.softKeyboard}
                  disabled={props.viewOnly || !snapshot.canInput}
                  onClick={() => props.onSoftKeyboard(!props.softKeyboard)}
                />
                <ToolButton
                  label={t("session.scroll")}
                  icon={<MoveVertical className="size-4" aria-hidden />}
                  pressed={props.scrollMode}
                  disabled={props.viewOnly || !snapshot.canInput}
                  onClick={() => props.onScrollMode(!props.scrollMode)}
                />
              </>
            ) : null}
            <ToolButton
              label={t("session.cad")}
              icon={<Command className="size-4" aria-hidden />}
              disabled={props.viewOnly || !snapshot.canInput}
              onClick={props.onCtrlAltDel}
              className="font-mono"
            >
              <span className="hidden md:inline">{t("session.cad.short")}</span>
            </ToolButton>
            {fullscreen.supported ? (
              <ToolButton
                label={
                  fullscreen.active ? t("session.fullscreen.exit") : t("session.fullscreen.enter")
                }
                icon={
                  fullscreen.active ? (
                    <Minimize2 className="size-4" aria-hidden />
                  ) : (
                    <Maximize2 className="size-4" aria-hidden />
                  )
                }
                onClick={fullscreen.toggle}
              />
            ) : null}
            <Divider />
            <ToolButton
              label={t("session.disconnect")}
              icon={<Power className="size-4" aria-hidden />}
              danger
              onClick={props.onDisconnect}
            >
              <span className="hidden sm:inline">{t("session.disconnect")}</span>
            </ToolButton>
          </div>
        ) : (
          <button
            type="button"
            aria-label={
              chat && chat.unread > 0
                ? t("chat.button.unread", { label: t("session.toolbar.show"), count: chat.unread })
                : t("session.toolbar.show")
            }
            title={t("session.toolbar.show")}
            aria-expanded={false}
            onClick={() => {
              focusFirst.current = true;
              setExpanded(true);
            }}
            className="flex h-8 items-center gap-2 rounded-full border border-line bg-hud px-3 text-xs font-medium text-fg shadow-pop transition-colors hover:bg-surface"
          >
            <span
              aria-hidden
              className={cx("size-2 rounded-full", online ? "bg-success" : "bg-warning")}
            />
            <span className="max-w-32 truncate">{props.deviceName}</span>
            {group ? (
              <AvatarStack
                people={group.view.people}
                operatingId={operatingId(group.view)}
                max={3}
                size="sm"
              />
            ) : null}
            {chat && chat.unread > 0 ? (
              <span aria-hidden className="inline-flex items-center gap-1 text-accent-text">
                <MessageSquare className="size-3.5" />
                <UnreadBadge count={chat.unread} />
              </span>
            ) : null}
            <span className="tabular text-muted">
              {formatRtt(stats.rttMs)} · {t("session.fps", { fps: formatFps(stats.decodeFps) })}
            </span>
            <ChevronDown className="size-3.5 text-faint" aria-hidden />
          </button>
        )}
      </div>
    </div>
  );
}

function Row({ label, children }: { label: string; children: ReactNode }) {
  return (
    <div className="flex items-baseline justify-between gap-4 py-1 text-[13px]">
      <dt className="text-muted">{label}</dt>
      <dd className="m-0 tabular text-right font-medium text-fg">{children}</dd>
    </div>
  );
}

function InfoPopover(props: ToolbarProps & { onOpenChange(open: boolean): void }) {
  const t = useT();
  const { stats } = props.snapshot;
  const live = stats.decodedFrames > 0;
  return (
    <Popover
      onOpenChange={props.onOpenChange}
      panelClassName="sm:left-0 sm:translate-x-0 sm:w-80"
      trigger={({ open, toggle, panelId, ref }) => (
        <button
          type="button"
          ref={ref}
          onClick={toggle}
          aria-expanded={open}
          aria-controls={open ? panelId : undefined}
          aria-label={t("session.info")}
          title={t("session.info")}
          className="flex h-9 min-w-0 shrink-0 items-center gap-2 rounded-full px-2.5 text-[13px] font-medium text-fg transition-colors hover:bg-surface-2 [@media(pointer:coarse)]:h-11"
        >
          <span
            aria-hidden
            className={cx(
              "size-2 shrink-0 rounded-full",
              live ? "bg-success shadow-[0_0_0_3px_var(--c-success-soft)]" : "bg-warning",
            )}
          />
          <span className="max-w-28 truncate sm:max-w-40">{props.deviceName}</span>
          <span className="tabular hidden text-xs text-muted md:inline">
            {formatRtt(stats.rttMs)} · {t("session.fps", { fps: formatFps(stats.decodeFps) })}
          </span>
          <Info className="size-3.5 text-faint" aria-hidden />
        </button>
      )}
    >
      <div className="flex items-start gap-3">
        <span className="grid size-9 shrink-0 place-items-center rounded-full bg-success-soft text-success">
          <ShieldCheck className="size-4" aria-hidden />
        </span>
        <div className="min-w-0">
          <p className="truncate text-sm font-semibold">{props.deviceName}</p>
          <p className="truncate font-mono text-xs text-muted">{props.peerId}</p>
          <p className="mt-0.5 text-xs text-success">{t("session.info.encrypted")}</p>
        </div>
      </div>
      <dl className="m-0 mt-3 divide-y divide-line border-t border-line">
        <Row label={t("session.info.path")}>{t("session.info.path.relay")}</Row>
        <Row label={t("session.info.rtt")}>{formatRtt(stats.rttMs)}</Row>
        <Row label={t("session.info.fps")}>
          {t("session.fps", { fps: formatFps(stats.decodeFps) })}
        </Row>
        <Row label={t("session.info.bitrate")}>{formatBitrate(stats.bitrateBps)}</Row>
        <Row label={t("session.info.dropped")}>{stats.droppedFrames}</Row>
      </dl>
      {props.sas ? (
        <div className="mt-3 rounded-md bg-surface-2 px-3 py-2">
          <p className="text-xs text-muted">{t("session.info.sas")}</p>
          <p className="font-mono text-lg font-semibold tracking-widest text-fg">
            {formatSas(props.sas)}
          </p>
          <p className="mt-1 text-xs text-muted">{t("session.info.fingerprint")}</p>
          <p className="break-all font-mono text-xs text-fg">{props.fingerprint}</p>
          <p className="mt-1 text-xs text-muted">
            {props.firstUse ? t("session.info.firstUse") : t("session.info.trusted")}
          </p>
        </div>
      ) : null}
    </Popover>
  );
}

function DisplayPopover({
  displays,
  selected,
  index,
  onSelect,
  onOpenChange,
}: {
  displays: readonly Display[];
  selected: string | undefined;
  index: number;
  onSelect(id: string): void;
  onOpenChange(open: boolean): void;
}) {
  const t = useT();
  const label = t("session.display");
  return (
    <Popover
      onOpenChange={onOpenChange}
      trigger={({ open, toggle, panelId, ref }) => (
        <ToolButton
          ref={ref}
          label={label}
          icon={<Monitor className="size-4" aria-hidden />}
          pressed={open}
          aria-expanded={open}
          aria-controls={open ? panelId : undefined}
          aria-haspopup="listbox"
          onClick={toggle}
        >
          <span className="tabular text-xs">
            {Math.max(index, 0) + 1}/{displays.length}
          </span>
        </ToolButton>
      )}
    >
      <p className="px-1 pb-2 text-xs font-semibold uppercase tracking-wider text-faint">{label}</p>
      <div role="listbox" aria-label={label} className="flex flex-col gap-1">
        {displays.map((display) => (
          <button
            key={display.id}
            type="button"
            role="option"
            aria-selected={display.id === selected}
            onClick={() => onSelect(display.id)}
            className={cx(
              "flex items-center gap-3 rounded-md px-2.5 py-2 text-left text-[13px] transition-colors hover:bg-surface-2",
              display.id === selected && "bg-accent-soft text-accent-text",
            )}
          >
            <span className="min-w-0 flex-1">
              <span className="block truncate font-medium">{display.name}</span>
              <span className="tabular block text-xs text-muted">
                {display.width} × {display.height}
                {display.primary ? ` · ${t("session.display.primary")}` : ""}
              </span>
            </span>
            {display.id === selected ? <Check className="size-4 shrink-0" aria-hidden /> : null}
          </button>
        ))}
      </div>
    </Popover>
  );
}

const PRESETS: ReadonlyArray<{ value: Preset; label: "low" | "balanced" | "high" }> = [
  { value: "low", label: "low" },
  { value: "balanced", label: "balanced" },
  { value: "high", label: "high" },
];

function QualityPopover({
  preset,
  adaptive,
  onChange,
  onOpenChange,
}: {
  preset: Preset;
  adaptive: boolean;
  onChange(preset: Preset, adaptive: boolean): void;
  onOpenChange(open: boolean): void;
}) {
  const t = useT();
  const label = t("session.quality");
  return (
    <Popover
      onOpenChange={onOpenChange}
      trigger={({ open, toggle, panelId, ref }) => (
        <ToolButton
          ref={ref}
          label={label}
          icon={<Gauge className="size-4" aria-hidden />}
          pressed={open}
          aria-expanded={open}
          aria-controls={open ? panelId : undefined}
          aria-haspopup="dialog"
          onClick={toggle}
        />
      )}
    >
      <p className="px-1 pb-2 text-xs font-semibold uppercase tracking-wider text-faint">{label}</p>
      <fieldset className="m-0 flex min-w-0 flex-col gap-1 border-0 p-0">
        <legend className="sr-only">{label}</legend>
        {PRESETS.map(({ value, label: key }) => (
          <label
            key={value}
            className="relative flex cursor-pointer items-center gap-3 rounded-md px-2.5 py-2 text-left text-[13px] transition-colors hover:bg-surface-2 has-[:checked]:bg-accent-soft has-[:checked]:text-accent-text has-[:focus-visible]:outline-2 has-[:focus-visible]:outline-accent"
          >
            <input
              type="radio"
              name="quality-preset"
              className="sr-only"
              checked={preset === value}
              onChange={() => onChange(value, adaptive)}
            />
            <span className="min-w-0 flex-1">
              <span className="block font-medium">{t(`session.quality.${key}`)}</span>
              <span className="block text-xs text-muted">{t(`session.quality.${key}.hint`)}</span>
            </span>
            {preset === value ? <Check className="size-4 shrink-0" aria-hidden /> : null}
          </label>
        ))}
      </fieldset>
      <label className="mt-2 flex cursor-pointer items-start gap-2.5 rounded-md border-t border-line px-2.5 pb-1 pt-3 text-[13px]">
        <input
          type="checkbox"
          checked={adaptive}
          onChange={(event) => onChange(preset, event.target.checked)}
          className="mt-0.5 size-4 shrink-0 accent-accent"
        />
        <span>
          <span className="block font-medium">{t("session.quality.adaptive")}</span>
          <span className="block text-xs text-muted">{t("session.quality.adaptive.hint")}</span>
        </span>
      </label>
    </Popover>
  );
}
