import { Check, Loader2 } from "lucide-react";
import type { ConnectionState, ConnectStep } from "../app/connection";
import type { MessageKey } from "../i18n";
import { useT } from "../i18n";
import { cx } from "../lib/cx";
import { Button } from "../ui/button";

type Connecting = Extract<ConnectionState, { phase: "connecting" }>;

const STEPS: ReadonlyArray<{ step: ConnectStep; label: MessageKey }> = [
  { step: "server", label: "progress.server" },
  { step: "device", label: "progress.device" },
  { step: "verify", label: "progress.verify" },
  { step: "auth", label: "progress.auth" },
];

/** Progress card shown from pressing Connect until the first frame can be drawn. */
export function ConnectingCard({ state, onCancel }: { state: Connecting; onCancel(): void }) {
  const t = useT();
  const current = STEPS.findIndex((item) => item.step === state.step);
  return (
    <div className="w-full max-w-sm rounded-xl border border-line bg-surface p-6 shadow-pop">
      <h1 className="text-lg font-semibold tracking-tight">
        {t("progress.title", { device: state.peerId })}
      </h1>
      <ol className="m-0 mt-5 flex list-none flex-col gap-3 p-0" aria-live="polite">
        {STEPS.map((item, index) => {
          const done = index < current;
          const active = index === current;
          return (
            <li
              key={item.step}
              aria-current={active ? "step" : undefined}
              className="flex items-start gap-3 text-sm"
            >
              <span
                aria-hidden
                className={cx(
                  "mt-0.5 grid size-5 shrink-0 place-items-center rounded-full border",
                  done && "border-success bg-success-soft text-success",
                  active && "border-accent text-accent-text",
                  !done && !active && "border-line-strong text-faint",
                )}
              >
                {done ? (
                  <Check className="size-3" />
                ) : active ? (
                  <Loader2 className="size-3 animate-[kd-spin_0.8s_linear_infinite]" />
                ) : (
                  <span className="size-1.5 rounded-full bg-line-strong" />
                )}
              </span>
              <span
                className={cx(active ? "font-medium text-fg" : done ? "text-fg" : "text-muted")}
              >
                {t(item.label)}
                {active && item.step === "auth" ? (
                  <span className="mt-0.5 block text-[13px] font-normal text-muted">
                    {t("progress.auth.hint")}
                  </span>
                ) : null}
              </span>
            </li>
          );
        })}
      </ol>
      <div className="mt-6 flex justify-end">
        <Button onClick={onCancel}>{t("progress.cancel")}</Button>
      </div>
    </div>
  );
}
