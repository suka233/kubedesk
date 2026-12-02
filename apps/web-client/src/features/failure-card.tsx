import {
  AlertTriangle,
  Ban,
  CircleCheck,
  Clock,
  Hourglass,
  KeyRound,
  Lock,
  PowerOff,
  SearchX,
  ShieldAlert,
  WifiOff,
} from "lucide-react";
import type { ReactNode } from "react";
import { type MessageKey, useT } from "../i18n";
import { type Failure, type FailureKind, isRetryable } from "../lib/failures";
import { Button } from "../ui/button";

const ICONS: Record<FailureKind, ReactNode> = {
  deviceOffline: <PowerOff className="size-5" aria-hidden />,
  deviceNotFound: <SearchX className="size-5" aria-hidden />,
  wrongPassword: <KeyRound className="size-5" aria-hidden />,
  passwordRequired: <KeyRound className="size-5" aria-hidden />,
  denied: <Ban className="size-5" aria-hidden />,
  guestInvalid: <Ban className="size-5" aria-hidden />,
  approvalTimeout: <Clock className="size-5" aria-hidden />,
  rateLimited: <Hourglass className="size-5" aria-hidden />,
  unsupportedAuth: <KeyRound className="size-5" aria-hidden />,
  verificationCancelled: <ShieldAlert className="size-5" aria-hidden />,
  keyChangeRejected: <ShieldAlert className="size-5" aria-hidden />,
  timeout: <Clock className="size-5" aria-hidden />,
  serverUnreachable: <WifiOff className="size-5" aria-hidden />,
  serverTrust: <ShieldAlert className="size-5" aria-hidden />,
  insecureContext: <Lock className="size-5" aria-hidden />,
  policyBlocked: <ShieldAlert className="size-5" aria-hidden />,
  unsupportedBrowser: <AlertTriangle className="size-5" aria-hidden />,
  storage: <AlertTriangle className="size-5" aria-hidden />,
  connectionLost: <WifiOff className="size-5" aria-hidden />,
  idleTimeout: <Clock className="size-5" aria-hidden />,
  protocol: <AlertTriangle className="size-5" aria-hidden />,
  ended: <CircleCheck className="size-5" aria-hidden />,
  unknown: <AlertTriangle className="size-5" aria-hidden />,
};

/** The error page: what happened, what to try, and the raw detail for support. */
export function FailureCard({
  failure,
  peerId,
  onRetry,
  onBack,
}: {
  failure: Failure;
  peerId: string;
  onRetry?(): void;
  onBack(): void;
}) {
  const t = useT();
  const calm = failure.kind === "ended";
  const title = t(`failure.${failure.kind}.title` as MessageKey);
  const body = t(`failure.${failure.kind}.body` as MessageKey, { id: peerId });
  const retry = onRetry && isRetryable(failure.kind);
  return (
    <div
      role={calm ? "status" : "alert"}
      className="w-full max-w-md rounded-xl border border-line bg-surface p-6 shadow-pop"
    >
      <span
        className={
          calm
            ? "grid size-11 place-items-center rounded-full bg-success-soft text-success"
            : "grid size-11 place-items-center rounded-full bg-danger-soft text-danger"
        }
      >
        {ICONS[failure.kind]}
      </span>
      <h1 className="mt-4 text-lg font-semibold tracking-tight">{title}</h1>
      <p className="mt-1.5 text-sm leading-relaxed text-muted">{body}</p>
      {failure.detail && failure.kind !== "ended" ? (
        <details className="mt-4 rounded-md border border-line bg-surface-2 px-3 py-2 text-[13px]">
          <summary className="cursor-pointer select-none font-medium text-muted">
            {t("failure.details")}
          </summary>
          <p className="mt-2 break-words font-mono text-xs text-fg">{failure.detail}</p>
        </details>
      ) : null}
      <div className="mt-6 flex flex-wrap justify-end gap-2">
        <Button onClick={onBack} variant={retry ? "secondary" : "primary"}>
          {t("failure.back")}
        </Button>
        {retry ? (
          <Button variant="primary" onClick={onRetry}>
            {t("failure.retry")}
          </Button>
        ) : null}
      </div>
    </div>
  );
}
