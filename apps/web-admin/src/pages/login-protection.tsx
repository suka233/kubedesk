import { Clock3, RefreshCw } from "lucide-react";
import { type Ref, useEffect } from "react";
import type { LoginCaptcha } from "../app/access-api";
import { useT } from "../i18n";
import { cx } from "../lib/cx";
import { useCountdown } from "../lib/use-countdown";
import { Field, Input } from "../ui/form";
import { Skeleton } from "../ui/states";

/** What the sign-in form knows about the verification image. */
export type CaptchaState =
  | { status: "loading" }
  | { status: "ready"; captcha: LoginCaptcha }
  | { status: "failed" };

/** `45 seconds`, or `2 min 05 s` once it is a minute or more. */
export function useWaitText() {
  const t = useT();
  return (seconds: number) => {
    const s = Math.max(1, Math.round(seconds));
    if (s === 1) return t("auth.lock.one");
    if (s < 60) return t("auth.lock.seconds", { n: s });
    return t("auth.lock.minutes", { m: Math.floor(s / 60), s: String(s % 60).padStart(2, "0") });
  };
}

/**
 * The image the visitor has to read once several attempts have failed. Selecting the image or
 * "Try another" asks for a new one. The answer ignores case, so the field does not touch it.
 */
export function CaptchaField({
  state,
  answer,
  onAnswer,
  onRefresh,
  inputRef,
  disabled,
}: {
  state: CaptchaState;
  answer: string;
  onAnswer: (value: string) => void;
  onRefresh: () => void;
  inputRef: Ref<HTMLInputElement>;
  disabled?: boolean;
}) {
  const t = useT();
  const ready = state.status === "ready";
  return (
    <div className="flex flex-col gap-2">
      <Field label={t("auth.captcha.label")}>
        {(control) => (
          <div className="flex items-stretch gap-2">
            <Input
              {...control}
              ref={inputRef}
              name="captcha"
              autoComplete="off"
              autoCapitalize="none"
              autoCorrect="off"
              spellCheck={false}
              maxLength={8}
              placeholder={t("auth.captcha.placeholder")}
              className="h-12 min-w-0 flex-1 font-mono text-lg tracking-[0.2em] placeholder:font-sans placeholder:text-sm placeholder:tracking-normal"
              value={answer}
              disabled={disabled || !ready}
              onChange={(event) => onAnswer(event.target.value)}
            />
            <button
              type="button"
              onClick={onRefresh}
              disabled={state.status === "loading"}
              aria-label={t("auth.captcha.imageLabel")}
              title={t("auth.captcha.refresh")}
              className={cx(
                "relative grid h-12 w-40 shrink-0 place-items-center overflow-hidden rounded-md border border-line-strong bg-white transition-opacity hover:border-faint disabled:cursor-wait",
                state.status === "loading" && "opacity-70",
              )}
            >
              {state.status === "ready" ? (
                <img
                  alt=""
                  draggable={false}
                  className="size-full select-none object-contain"
                  src={`data:${state.captcha.content_type};base64,${state.captcha.image_base64}`}
                />
              ) : state.status === "loading" ? (
                <Skeleton className="size-full rounded-none" />
              ) : (
                <span className="px-2 text-center text-xs text-[#667085]">
                  {t("auth.captcha.loadFailed")}
                </span>
              )}
            </button>
          </div>
        )}
      </Field>
      <div className="flex items-center justify-between gap-3">
        <p className="text-xs text-muted">{t("auth.captcha.hint")}</p>
        <button
          type="button"
          onClick={onRefresh}
          disabled={state.status === "loading"}
          className="inline-flex shrink-0 items-center gap-1.5 rounded text-[13px] font-medium text-accent-text hover:underline disabled:opacity-60"
        >
          <RefreshCw
            className={cx(
              "size-3.5",
              state.status === "loading" && "animate-[kd-spin_0.8s_linear_infinite]",
            )}
            aria-hidden
          />
          {t("auth.captcha.refresh")}
        </button>
      </div>
    </div>
  );
}

/** Focuses the answer box whenever a new image arrives. */
export function useFocusOnNewImage(
  state: CaptchaState | null,
  input: { current: HTMLInputElement | null },
  enabled: boolean,
) {
  const id = state?.status === "ready" ? state.captcha.captcha_id : null;
  // biome-ignore lint/correctness/useExhaustiveDependencies: a new image id is the trigger
  useEffect(() => {
    if (enabled && id) input.current?.focus();
  }, [id, enabled]);
}

/** Says how long passwords are not being looked at, counting down until the form opens again. */
export function LockNotice({ until, onOver }: { until: number; onOver: () => void }) {
  const t = useT();
  const wait = useWaitText();
  const left = useCountdown(until);
  useEffect(() => {
    if (left <= 0) onOver();
  }, [left, onOver]);
  return (
    <div className="flex items-start gap-2 rounded-md border border-warning/30 bg-warning-soft px-3 py-2 text-[13px] text-warning">
      {/* The countdown changes every second, so assistive tech gets one steady sentence instead. */}
      <p role="status" className="sr-only">
        {t("auth.lock.status")}
      </p>
      <Clock3 className="mt-0.5 size-4 shrink-0" aria-hidden />
      <span aria-hidden className="tabular">
        {t("auth.lock.body", { wait: wait(left) })}
      </span>
    </div>
  );
}
