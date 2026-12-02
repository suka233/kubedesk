import { useNavigate } from "@tanstack/react-router";
import { useEffect, useRef } from "react";
import { useConnection } from "../app/context";
import { BRAND_NAME } from "../config";
import { ConnectingCard } from "../features/connecting";
import { FailureCard } from "../features/failure-card";
import { LiveSession } from "../features/session/live-session";
import { VerifyDialog } from "../features/verify-dialog";
import { BrandMark } from "../ui/brand";
import { LanguageSwitch, ThemeSwitch } from "../ui/preferences";

/** One route for the whole life of a connection: progress, the live screen, or what went wrong. */
export function SessionPage() {
  const { state, manager } = useConnection();
  const navigate = useNavigate();
  const lastPeer = useRef<string | undefined>(undefined);
  if (state.phase !== "idle") lastPeer.current = state.peerId;

  useEffect(() => {
    if (state.phase === "idle") {
      void navigate({ to: "/", search: lastPeer.current ? { peer: lastPeer.current } : {} });
    }
  }, [state.phase, navigate]);

  useEffect(() => {
    document.title = BRAND_NAME;
  }, []);

  if (state.phase === "live") return <LiveSession state={state} />;
  if (state.phase === "idle") return null;

  const leave = (peer: string | undefined) => {
    manager.dismiss();
    void navigate({ to: "/", search: peer ? { peer } : {} });
  };

  return (
    <div className="flex min-h-dvh flex-col bg-bg">
      <header className="flex flex-wrap items-center justify-between gap-3 px-4 py-4 sm:px-8">
        <div className="flex items-center gap-2.5">
          <BrandMark />
          <span className="text-sm font-semibold tracking-tight">{BRAND_NAME}</span>
        </div>
        <div className="flex flex-wrap gap-2">
          <ThemeSwitch />
          <LanguageSwitch />
        </div>
      </header>
      <main className="grid flex-1 place-items-center px-4 pb-16">
        {state.phase === "connecting" ? (
          <>
            <ConnectingCard state={state} onCancel={() => void manager.cancel()} />
            <VerifyDialog request={state.verify} deadline={state.deadline} />
          </>
        ) : (
          <FailureCard
            failure={state.failure}
            peerId={state.peerId}
            {...(!state.guest ? { onRetry: () => leave(state.peerId) } : {})}
            onBack={() => leave(undefined)}
          />
        )}
      </main>
    </div>
  );
}
