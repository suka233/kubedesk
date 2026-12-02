import { isApiError } from "@kubedesk/api-client";
import { useNavigate } from "@tanstack/react-router";
import { AlertTriangle, CheckCircle2, Info, Loader2, RefreshCw, ShieldAlert } from "lucide-react";
import { lazy, Suspense, useEffect, useState } from "react";
import type { SignInNotice } from "../app/auth";
import { useApi, useAuthActions } from "../app/context";
import { useDescribeError } from "../app/errors";
import type { QrChallenge } from "../app/qr-api";
import { QR_POLL_INTERVAL_MS } from "../config";
import { useT } from "../i18n";
import { cx } from "../lib/cx";
import { formatClock, useCountdown } from "../lib/use-countdown";
import { Button } from "../ui/button";
import { QrCode } from "../ui/qr-code";
import { Skeleton } from "../ui/states";

// Only referenced in development, so production builds drop it together with the mock layer.
const DemoHint =
  import.meta.env.DEV && import.meta.env.VITE_API_MOCK === "1"
    ? lazy(() => import("../mocks/qr-hint"))
    : null;

/** Past its end by this much, a code is replaced even if the server has not said so yet. */
const EXPIRY_GRACE_MS = 3000;
/** How long the "a new code replaced the old one" note stays. */
const REPLACED_NOTE_MS = 8000;

type Stage =
  | { kind: "starting" }
  | { kind: "ready"; challenge: QrChallenge; expiresAt: number; trackExpiry: boolean }
  | { kind: "approved" }
  | { kind: "failed"; error: unknown };

/**
 * The sign-in page for networks that require a phone scan: one code, refreshed whenever it stops
 * working, until a phone approves it and the server hands this browser a short session.
 */
export function QrLogin({
  redirect,
  notice,
}: {
  redirect: string;
  /** Why the visitor is here again, when they did not choose to be. */
  notice: SignInNotice | null;
}) {
  const t = useT();
  const api = useApi();
  const auth = useAuthActions();
  const navigate = useNavigate();
  const describe = useDescribeError();

  const [stage, setStage] = useState<Stage>({ kind: "starting" });
  // Bumping this asks for a new code.
  const [round, setRound] = useState(0);
  const [replaced, setReplaced] = useState(false);
  const [offline, setOffline] = useState(false);

  // biome-ignore lint/correctness/useExhaustiveDependencies: `round` is the trigger for a new code
  useEffect(() => {
    let cancelled = false;
    let timer: ReturnType<typeof setTimeout> | undefined;
    const renew = () => {
      setStage({ kind: "starting" });
      setReplaced(true);
      setRound((n) => n + 1);
    };

    void (async () => {
      let challenge: QrChallenge;
      try {
        challenge = await api.qr.start();
      } catch (error) {
        if (!cancelled) setStage({ kind: "failed", error });
        return;
      }
      if (cancelled) return;
      const expiresAt = Date.parse(challenge.expires_at);
      // A code that is already past its end on arrival means this device's clock is off. Then only
      // the server decides when the code stops working, and no countdown is shown.
      const trackExpiry = expiresAt > Date.now();
      setStage({ kind: "ready", challenge, expiresAt, trackExpiry });
      setOffline(false);

      const poll = async () => {
        try {
          const result = await api.qr.poll(challenge.qr_id, challenge.poll_token);
          if (cancelled) return;
          if (result.status === "approved") {
            setStage({ kind: "approved" });
            auth.signInWithScan(result.tokens);
            await navigate({ href: redirect });
            return;
          }
          if (result.status === "expired") return renew();
          setOffline(false);
        } catch (error) {
          if (cancelled) return;
          // The server no longer knows this code, or does not accept this browser for it.
          if (isApiError(error) && error.status >= 400 && error.status < 500) return renew();
          setOffline(true);
        }
        if (trackExpiry && Date.now() > expiresAt + EXPIRY_GRACE_MS) return renew();
        timer = setTimeout(poll, QR_POLL_INTERVAL_MS);
      };
      timer = setTimeout(poll, QR_POLL_INTERVAL_MS);
    })();

    return () => {
      cancelled = true;
      clearTimeout(timer);
    };
  }, [round, api, auth, navigate, redirect]);

  // The note about a replaced code fades after a few seconds; the next replacement shows it again.
  useEffect(() => {
    if (!replaced) return;
    const timer = setTimeout(() => setReplaced(false), REPLACED_NOTE_MS);
    return () => clearTimeout(timer);
  }, [replaced]);

  const refresh = () => {
    setStage({ kind: "starting" });
    setReplaced(false);
    setRound((n) => n + 1);
  };

  return (
    <div className="flex flex-col gap-5">
      <div>
        <h1 className="text-2xl font-semibold tracking-tight">{t("auth.qr.title")}</h1>
        <p className="mt-1.5 text-sm text-muted">{t("auth.qr.subtitle")}</p>
      </div>

      {notice === "scanExpired" ? (
        <Note tone="warning" message={t("auth.scan.expiredNotice")} />
      ) : notice === "scanRequired" ? (
        <Note tone="info" message={t("auth.scan.requiredNotice")} />
      ) : null}

      <div className="mx-auto w-full max-w-[17rem]">
        <div
          className={cx(
            "relative aspect-square w-full overflow-hidden rounded-xl border p-2.5",
            stage.kind === "ready"
              ? // White in both themes on purpose: scanners need dark modules on a light ground.
                "border-line-strong bg-white shadow-card"
              : "border-line bg-surface",
          )}
        >
          {stage.kind === "ready" ? (
            <QrCode
              value={stage.challenge.qr_payload}
              label={t("auth.qr.imageLabel")}
              className="size-full animate-[kd-fade-in_200ms_ease-out]"
            />
          ) : stage.kind === "failed" ? (
            <div
              role="alert"
              className="flex size-full flex-col items-center justify-center gap-3 px-3 text-center"
            >
              <AlertTriangle className="size-6 text-danger" aria-hidden />
              <p className="text-[13px] text-muted">{describe(stage.error)}</p>
              <Button size="sm" onClick={refresh}>
                {t("action.retry")}
              </Button>
            </div>
          ) : stage.kind === "approved" ? (
            <div className="grid size-full place-items-center">
              <CheckCircle2 className="size-14 text-success" aria-hidden />
            </div>
          ) : (
            <output className="block size-full">
              <span className="sr-only">{t("auth.qr.starting")}</span>
              <Skeleton className="size-full" />
            </output>
          )}
        </div>
        {stage.kind === "ready" && stage.trackExpiry ? (
          <Remaining key={stage.challenge.qr_id} expiresAt={stage.expiresAt} />
        ) : (
          <div className="mt-3 h-1" aria-hidden />
        )}
      </div>

      <div className="flex flex-col items-center gap-1.5 text-center" aria-live="polite">
        {stage.kind === "approved" ? (
          <p className="flex items-center gap-2 text-sm font-medium text-success">
            <Loader2 className="size-4 animate-[kd-spin_0.8s_linear_infinite]" aria-hidden />
            {t("auth.qr.approved")}
          </p>
        ) : stage.kind === "failed" ? null : (
          <p className="text-sm font-medium text-fg">{t("auth.qr.waiting")}</p>
        )}
        {/* Reserved height, so a note appearing does not push the page around. */}
        <p className={cx("min-h-4 text-[13px]", offline ? "text-warning" : "text-muted")}>
          {stage.kind === "ready" && offline
            ? t("auth.qr.offline")
            : replaced && stage.kind !== "approved"
              ? t("auth.qr.replaced")
              : ""}
        </p>
      </div>

      {stage.kind === "ready" ? (
        <Button
          variant="ghost"
          size="sm"
          className="self-center"
          icon={<RefreshCw className="size-3.5" aria-hidden />}
          onClick={refresh}
        >
          {t("auth.qr.refresh")}
        </Button>
      ) : null}

      <p className="flex items-start gap-2 border-t border-line pt-4 text-[13px] text-muted">
        <ShieldAlert className="mt-0.5 size-4 shrink-0 text-faint" aria-hidden />
        <span>{t("auth.qr.fineprint")}</span>
      </p>

      {DemoHint ? (
        <Suspense fallback={null}>
          <DemoHint />
        </Suspense>
      ) : null}
    </div>
  );
}

/** Remaining time under the code: text plus a bar that runs down and turns amber near the end. */
function Remaining({ expiresAt }: { expiresAt: number }) {
  const t = useT();
  const [total] = useState(() => Math.max(1, (expiresAt - Date.now()) / 1000));
  const left = useCountdown(expiresAt);
  const low = left <= 20;
  return (
    <div className="mt-3">
      <div aria-hidden className="h-1 overflow-hidden rounded-full bg-surface-2">
        <div
          className={cx(
            "h-full origin-left rounded-full transition-[width] duration-1000 ease-linear",
            low ? "bg-warning" : "bg-accent",
          )}
          style={{ width: `${Math.min(100, (left / total) * 100)}%` }}
        />
      </div>
      <p
        className={cx("tabular mt-2 text-center text-[13px]", low ? "text-warning" : "text-muted")}
      >
        {t("auth.qr.remaining", { time: formatClock(left) })}
      </p>
    </div>
  );
}

function Note({ tone, message }: { tone: "warning" | "info"; message: string }) {
  return (
    <p
      role="status"
      className={cx(
        "flex items-start gap-2 rounded-md px-3 py-2 text-[13px]",
        tone === "warning" ? "bg-warning-soft text-warning" : "bg-accent-soft text-accent-text",
      )}
    >
      <Info className="mt-0.5 size-4 shrink-0" aria-hidden />
      <span>{message}</span>
    </p>
  );
}
