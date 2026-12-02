import { ShieldAlert, ShieldCheck } from "lucide-react";
import { useEffect, useState } from "react";
import type { VerifyRequest } from "../app/connection";
import { useT } from "../i18n";
import { formatSas } from "../lib/format";
import { Button } from "../ui/button";
import { Modal } from "../ui/dialog";

function secondsLeft(deadline: number, now: number): number {
  return Math.max(0, Math.ceil((deadline - now) / 1000));
}

/**
 * Asks the person to trust a device: either compare the security code on first use, or confirm
 * that a changed identity key is expected. Neither can be dismissed by accident; there is also a
 * countdown, because the connection attempt is abandoned after a fixed time.
 */
export function VerifyDialog({
  request,
  deadline,
}: {
  request: VerifyRequest | null;
  deadline: number;
}) {
  const t = useT();
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    if (!request) return;
    setNow(Date.now());
    const id = window.setInterval(() => setNow(Date.now()), 1000);
    return () => window.clearInterval(id);
  }, [request]);

  const open = request !== null;
  const changed = request?.kind === "keyChanged";
  const device =
    request?.name && request.name !== request.peerId
      ? `${request.name} (${request.peerId})`
      : request?.peerId;
  const remaining = secondsLeft(deadline, now);

  return (
    <Modal
      open={open}
      onOpenChange={(next) => {
        if (!next) request?.respond(false);
      }}
      dismissable={false}
      tone={changed ? "warning" : "default"}
      title={
        <span className="flex items-center gap-2">
          {changed ? (
            <ShieldAlert className="size-4 shrink-0" aria-hidden />
          ) : (
            <ShieldCheck className="size-4 shrink-0" aria-hidden />
          )}
          {changed ? t("verify.keyChanged.title") : t("verify.sas.title")}
        </span>
      }
      description={
        changed
          ? t("verify.keyChanged.body", { device: device ?? "" })
          : t("verify.sas.body", { device: device ?? "" })
      }
      footer={
        <>
          <Button onClick={() => request?.respond(false)}>
            {changed ? t("verify.keyChanged.cancel") : t("verify.sas.cancel")}
          </Button>
          <Button variant={changed ? "danger" : "primary"} onClick={() => request?.respond(true)}>
            {changed ? t("verify.keyChanged.confirm") : t("verify.sas.confirm")}
          </Button>
        </>
      }
    >
      {request ? (
        <div className="flex flex-col gap-4">
          {request.sas ? (
            <div className="rounded-lg border border-line bg-surface-2 px-4 py-3 text-center">
              <p className="text-xs font-medium text-muted">{t("verify.sas.code")}</p>
              <p className="mt-1 font-mono text-3xl font-semibold tracking-[0.18em] text-fg">
                <span aria-hidden>{formatSas(request.sas)}</span>
                <span className="sr-only">{request.sas.split("").join(" ")}</span>
              </p>
            </div>
          ) : null}
          <div>
            <p className="text-xs font-medium text-muted">
              {changed ? t("verify.keyChanged.fingerprint") : t("verify.sas.fingerprint")}
            </p>
            <p className="mt-1 break-all font-mono text-[13px] text-fg">{request.fingerprint}</p>
          </div>
          {changed ? null : (
            <p className="rounded-md border border-warning/30 bg-warning-soft px-3 py-2 text-[13px] text-warning">
              {t("verify.sas.warn")}
            </p>
          )}
          <p className="tabular text-right text-xs text-faint" aria-hidden>
            {t("verify.expires", { n: remaining })}
          </p>
        </div>
      ) : null}
    </Modal>
  );
}
