import { Loader2, Lock } from "lucide-react";
import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import type { ConnectionState } from "../../app/connection";
import { useConnection } from "../../app/context";
import { BRAND_NAME } from "../../config";
import { useT } from "../../i18n";
import { cx } from "../../lib/cx";
import { InkLayer } from "../annotation/ink-layer";
import { ChatPanel } from "../chat/chat-panel";
import { ChatAnnouncer, ChatPreview } from "../chat/chat-preview";
import { useGroupChat } from "../chat/use-group-chat";
import { CollaborationHud } from "../collaboration/hud";
import { nameOf } from "../collaboration/labels";
import { CollaborationStage } from "../collaboration/stage";
import { useCollaboration } from "../collaboration/use-collaboration";
import { useFollow, useFollowDisplay } from "../collaboration/use-follow";
import { useReducedMotion } from "../collaboration/use-reduced-motion";
import { DisplayCrossfade, useDisplayCrossfade } from "./display-crossfade";
import { useFullscreen, useKeyboardCapture, useSessionSnapshot } from "./hooks";
import {
  CTRL_ALT_DEL,
  hasCoarsePointer,
  releaseRemoteKeyboard,
  sendKeyChord,
  sendWheel,
  setSoftKeyboard,
} from "./remote-input";
import { ScrollLayer } from "./scroll-layer";
import { SessionToolbar } from "./toolbar";

type Live = Extract<ConnectionState, { phase: "live" }>;
type Preset = "low" | "balanced" | "high";

/** The full-screen remote desktop: canvas, floating toolbar, and a hint about who has the keyboard. */
export function LiveSession({ state }: { state: Live }) {
  const t = useT();
  const { manager } = useConnection();
  const { session } = state;
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const snapshot = useSessionSnapshot(session);
  const collaboration = useCollaboration(session);
  const chat = useGroupChat(session);
  const chatButton = useRef<HTMLButtonElement | null>(null);
  const capture = useKeyboardCapture(canvasRef);
  const fullscreen = useFullscreen();
  const touch = useMemo(() => hasCoarsePointer(), []);

  const [selectedDisplay, setSelectedDisplay] = useState<string | undefined>();
  const [preset, setPreset] = useState<Preset>("balanced");
  const [adaptive, setAdaptive] = useState(true);
  const [viewOnly, setViewOnly] = useState(false);
  const [softKeyboard, setSoft] = useState(false);
  const [scrollMode, setScrollMode] = useState(false);
  const [hintHidden, setHintHidden] = useState(false);

  // The display being looked at. The first render has none selected yet; it takes the one the
  // effect below is about to pick, so that nothing waits a frame for it.
  const shownDisplay =
    snapshot.displays.find((d) => d.id === selectedDisplay) ??
    snapshot.displays.find((d) => d.primary) ??
    snapshot.displays[0];

  // Following the operator: the picture goes where they go until the person moves it by hand.
  const reducedMotion = useReducedMotion();
  const follow = useFollow(session, collaboration);
  const crossfade = useDisplayCrossfade(canvasRef, session, reducedMotion);
  const followSwitch = useCallback(
    (id: string) => {
      try {
        crossfade.begin();
        session.selectDisplay(id);
      } catch {
        return false; // The session is closing; the closed state is about to replace this screen.
      }
      setSelectedDisplay(id);
      return true;
    },
    [session, crossfade.begin],
  );
  useFollowDisplay({
    follow,
    displays: snapshot.displays,
    shownId: shownDisplay?.id,
    switchTo: followSwitch,
    announce: collaboration.followed,
  });
  // Resuming would change what the person sees only when the operator is on another display:
  // the picture always shows a whole display, so there is no zoomed view to follow a cursor in.
  const resumeWouldMove =
    follow.paused &&
    follow.operatorDisplayId !== null &&
    shownDisplay !== undefined &&
    follow.operatorDisplayId !== shownDisplay.id;

  const closeChat = () => {
    chat.setOpen(false);
    chatButton.current?.focus();
  };

  const viewOnlyLocked = !snapshot.canInput;
  const inputOff = viewOnly || viewOnlyLocked;

  // The SDK picks the primary display (or the first) whenever its list changes under it.
  useEffect(() => {
    const list = snapshot.displays;
    if (list.length === 0) return;
    setSelectedDisplay((current) =>
      current && list.some((d) => d.id === current)
        ? current
        : (list.find((d) => d.primary) ?? list[0])?.id,
    );
  }, [snapshot.displays]);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    try {
      session.attach(canvas);
    } catch {
      return; // The session closed before the canvas mounted; the closed state takes over.
    }
    if (touch) setSoftKeyboard(false);
    return () => session.detach();
  }, [session, touch]);

  useEffect(() => {
    if (inputOff) {
      releaseRemoteKeyboard(canvasRef.current);
      setScrollMode(false);
      setSoft(false);
    }
  }, [inputOff]);

  useEffect(() => {
    const previous = document.title;
    document.title = `${state.deviceName} · ${BRAND_NAME}`;
    return () => {
      document.title = previous;
    };
  }, [state.deviceName]);

  // An open session is easy to lose to a stray Ctrl+W or back gesture.
  useEffect(() => {
    const onBeforeUnload = (event: BeforeUnloadEvent) => event.preventDefault();
    window.addEventListener("beforeunload", onBeforeUnload);
    return () => window.removeEventListener("beforeunload", onBeforeUnload);
  }, []);

  const hintKey = inputOff
    ? "viewOnly"
    : scrollMode
      ? "scroll"
      : capture.captured
        ? "captured"
        : "idle";
  const hint = {
    viewOnly: t("session.viewOnly.on"),
    scroll: t("session.scroll.on"),
    captured: t("session.keyboard.captured"),
    idle: t("session.keyboard.idle"),
  }[hintKey];
  // While somebody else is operating, "click the screen to control it" would contradict the
  // status the picture shows; the status and the people list say what to do instead.
  const { control, multi } = collaboration.view;
  const takenByOthers = multi && (control.kind === "other" || control.kind === "local");
  const hintShown = !(takenByOthers && hintKey === "idle");
  // Only the "click to control" prompt stays; the others fade once the person has seen them.
  useEffect(() => {
    setHintHidden(false);
    if (hintKey === "idle") return;
    const id = window.setTimeout(() => setHintHidden(true), 3500);
    return () => window.clearTimeout(id);
  }, [hintKey]);

  const act = (action: () => void) => {
    try {
      action();
    } catch {
      // The session is closing; the closed state is about to replace this screen.
    }
  };

  const waiting = snapshot.canView && snapshot.stats.decodedFrames === 0;
  return (
    <div className="relative h-dvh w-full overflow-hidden bg-stage">
      <canvas
        ref={canvasRef}
        inert={inputOff}
        aria-label={t("session.canvas", { device: state.deviceName })}
        className="block size-full outline-none"
      />
      {crossfade.fade ? (
        <DisplayCrossfade
          key={crossfade.fade.key}
          fade={crossfade.fade}
          session={session}
          onDone={crossfade.done}
        />
      ) : null}
      {scrollMode ? (
        <ScrollLayer
          onScroll={(dx, dy) => canvasRef.current && sendWheel(canvasRef.current, dx, dy)}
        />
      ) : null}
      <div
        aria-hidden
        data-captured={capture.captured}
        className={cx(
          "pointer-events-none absolute inset-0 z-10 transition-shadow duration-200",
          capture.captured && "shadow-[inset_0_0_0_2px_var(--c-accent)]",
        )}
      />
      {waiting ? (
        <div
          role="status"
          className="pointer-events-none absolute inset-0 grid place-items-center text-sm text-white/70"
        >
          <span className="flex items-center gap-2">
            <Loader2 className="size-4 animate-[kd-spin_0.8s_linear_infinite]" aria-hidden />
            {t("session.waitingFrame")}
          </span>
        </div>
      ) : null}
      {!snapshot.canView ? (
        <div className="absolute inset-0 grid place-items-center p-6 text-center text-sm text-white/80">
          <span className="flex max-w-xs flex-col items-center gap-2">
            <Lock className="size-5" aria-hidden />
            {t("session.noView")}
          </span>
        </div>
      ) : null}

      <InkLayer
        session={session}
        participants={collaboration.view.state.participants}
        selfId={collaboration.view.state.selfId}
        display={shownDisplay}
        onClearedAll={(who) => collaboration.inkCleared(nameOf(who, t))}
      />

      {collaboration.view.multi ? (
        <CollaborationStage
          session={session}
          view={collaboration.view}
          displays={snapshot.displays}
          selectedDisplay={selectedDisplay}
          sendPointer={inputOff}
        />
      ) : null}

      <SessionToolbar
        collaboration={collaboration}
        follow={follow}
        chat={chat}
        chatButtonRef={chatButton}
        keyboardPaused={takenByOthers}
        peerId={state.peerId}
        deviceName={state.deviceName}
        snapshot={snapshot}
        selectedDisplay={selectedDisplay}
        onSelectDisplay={(id) => {
          // Choosing a display by hand is the person taking the view back from the operator.
          if (id !== shownDisplay?.id) follow.pause();
          act(() => {
            session.selectDisplay(id);
            setSelectedDisplay(id);
          });
        }}
        preset={preset}
        adaptive={adaptive}
        onQuality={(next, auto) => {
          setPreset(next);
          setAdaptive(auto);
          act(() => session.setQuality({ preset: next, automatic: auto }));
        }}
        viewOnly={viewOnly}
        viewOnlyLocked={viewOnlyLocked}
        onViewOnly={setViewOnly}
        capture={capture}
        fullscreen={fullscreen}
        touch={touch}
        softKeyboard={softKeyboard}
        onSoftKeyboard={(value) => {
          setSoft(value);
          setSoftKeyboard(value);
        }}
        scrollMode={scrollMode}
        onScrollMode={setScrollMode}
        onCtrlAltDel={() => canvasRef.current && sendKeyChord(canvasRef.current, CTRL_ALT_DEL)}
        onDisconnect={() => void manager.disconnect()}
        sas={state.sas}
        fingerprint={state.fingerprint}
        firstUse={state.firstUse}
      />

      {chat.open ? (
        <ChatPanel
          chat={chat}
          view={collaboration.view}
          deviceName={state.deviceName}
          onClose={closeChat}
        />
      ) : null}

      {chat.available ? (
        <ChatAnnouncer message={chat.latest} deviceName={state.deviceName} />
      ) : null}

      <CollaborationHud
        collaboration={collaboration}
        hintShown={hintShown}
        pausedFollow={resumeWouldMove ? follow.name : null}
        onResumeFollow={follow.resume}
        extra={
          chat.preview ? (
            <ChatPreview
              message={chat.preview}
              multi={collaboration.view.multi}
              deviceName={state.deviceName}
              onOpen={() => chat.setOpen(true)}
              onDismiss={chat.dismissPreview}
            />
          ) : null
        }
      />

      {hintShown ? (
        <p
          role="status"
          data-testid="keyboard-hint"
          className={cx(
            "pointer-events-none absolute bottom-4 left-1/2 z-20 flex max-w-[calc(100%-2rem)] -translate-x-1/2 items-center gap-2 rounded-full border border-line bg-hud px-3.5 py-1.5 text-xs font-medium text-fg shadow-pop transition-opacity duration-300 [padding-bottom:max(0.375rem,env(safe-area-inset-bottom))]",
            hintHidden && "opacity-0",
          )}
        >
          <span
            aria-hidden
            className={cx("size-1.5 rounded-full", capture.captured ? "bg-accent" : "bg-faint")}
          />
          <span className="truncate">{hint}</span>
          {capture.captured && capture.locked && fullscreen.active ? (
            <span className="hidden text-muted sm:inline">· {t("session.keyboard.locked")}</span>
          ) : null}
        </p>
      ) : null}
    </div>
  );
}
