import { isApiError } from "@kubedesk/api-client";
import { useQuery } from "@tanstack/react-query";
import { getRouteApi, useNavigate } from "@tanstack/react-router";
import { ArrowLeft, Eye, EyeOff, ShieldCheck, TerminalSquare } from "lucide-react";
import { type FormEvent, lazy, Suspense, useCallback, useEffect, useRef, useState } from "react";
import { LoginError } from "../app/access-api";
import { useApi, useAuthActions, useAuthState } from "../app/context";
import { useDescribeError } from "../app/errors";
import { BOOTSTRAP_ADMIN_ENV, BRAND_NAME, SERVER_BINARY } from "../config";
import { useT } from "../i18n";
import { LanguageSwitch, ThemeSwitch } from "../layout/preferences";
import { BrandMark } from "../layout/shell";
import { Button, IconButton } from "../ui/button";
import { CopyField } from "../ui/copy";
import { Field, Input } from "../ui/form";
import { ErrorState, FormError, Skeleton } from "../ui/states";
import {
  CaptchaField,
  type CaptchaState,
  LockNotice,
  useFocusOnNewImage,
} from "./login-protection";
import { QrLogin } from "./login-qr";

const route = getRouteApi("/login");

// Only referenced in development, so production builds drop it together with the mock layer.
const DemoHint =
  import.meta.env.DEV && import.meta.env.VITE_API_MOCK === "1"
    ? lazy(() => import("../mocks/hint"))
    : null;

/** Accepts only same-app absolute paths, so a crafted link cannot bounce the user off-site. */
function safeRedirect(value: string | undefined): string {
  return value?.startsWith("/") && !value.startsWith("//") ? value : "/";
}

export function LoginPage() {
  const t = useT();
  const api = useApi();
  const auth = useAuthActions();
  const navigate = useNavigate();
  const describe = useDescribeError();
  const { redirect } = route.useSearch();

  const setup = useQuery({
    queryKey: ["setup-status"],
    queryFn: () => api.setupStatus(),
    retry: false,
    staleTime: 0,
  });

  // Which way this network allows signing in. A server too old to say still takes passwords.
  const mode = useQuery({
    queryKey: ["admin-login-mode"],
    queryFn: async () => {
      try {
        return await api.qr.adminLoginMode();
      } catch (e) {
        if (isApiError(e) && (e.status === 404 || e.status === 405)) return "password" as const;
        throw e;
      }
    },
    retry: false,
    staleTime: 0,
  });
  const { notice, loginLinkError } = useAuthState();

  const [step, setStep] = useState<"credentials" | "totp">("credentials");
  const [username, setUsername] = useState("");
  const [password, setPassword] = useState("");
  const [showPassword, setShowPassword] = useState(false);
  const [code, setCode] = useState("");
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const codeRef = useRef<HTMLInputElement>(null);

  // After several failed attempts the server wants an image answered with every password try.
  const [captcha, setCaptcha] = useState<CaptchaState | null>(null);
  const [answer, setAnswer] = useState("");
  const answerRef = useRef<HTMLInputElement>(null);
  const captchaRound = useRef(0);
  // Set while the server is refusing to look at passwords; holds the end of the wait.
  const [lockedUntil, setLockedUntil] = useState<number | null>(null);
  const [lockEnded, setLockEnded] = useState(false);

  useEffect(() => {
    if (step === "totp") codeRef.current?.focus();
  }, [step]);
  useFocusOnNewImage(captcha, answerRef, step === "credentials");

  /** Gets a new image and empties the answer; only the latest request is allowed to land. */
  const loadCaptcha = useCallback(async () => {
    const round = ++captchaRound.current;
    setCaptcha({ status: "loading" });
    setAnswer("");
    try {
      const next = await api.access.captcha();
      if (round === captchaRound.current) setCaptcha({ status: "ready", captcha: next });
    } catch {
      if (round === captchaRound.current) setCaptcha({ status: "failed" });
    }
  }, [api]);

  const onLockOver = useCallback(() => {
    setLockedUntil(null);
    setLockEnded(true);
  }, []);

  const locked = lockedUntil !== null;
  const captchaReady = captcha === null || (captcha.status === "ready" && answer.trim() !== "");

  const attempt = async (totp?: string) => {
    const image = captcha?.status === "ready" ? captcha.captcha : null;
    setPending(true);
    setError(null);
    setLockEnded(false);
    try {
      await auth.login({
        username: username.trim(),
        password,
        totp,
        captcha_id: image?.captcha_id,
        captcha_answer: image ? answer.trim() : undefined,
      });
      await navigate({ href: safeRedirect(redirect) });
    } catch (e) {
      if (e instanceof LoginError && e.code === "login_locked") {
        // The cooldown does not use up the image, so the one on screen stays.
        setLockedUntil(Date.now() + (e.retryAfter ?? 60) * 1000);
      } else if (e instanceof LoginError && e.code === "captcha_required") {
        // Either nothing was answered yet, or the answer was wrong or too late.
        await loadCaptcha();
        setError(image ? t("auth.captcha.wrong") : t("auth.captcha.required"));
      } else if (isApiError(e) && e.code === "totp_required") {
        setStep("totp");
        setCode("");
        // The image was used up by this request; the code needs a fresh one next to it.
        if (image) await loadCaptcha();
      } else if (isApiError(e) && e.code === "not_admin") {
        setError(t("auth.error.notAdmin"));
      } else if (isApiError(e) && e.status === 429) {
        setError(t("auth.error.rateLimited"));
      } else if (isApiError(e) && e.status === 401) {
        setError(
          step === "totp" ? t("auth.error.invalidTotp") : t("auth.error.invalidCredentials"),
        );
        if (step === "totp") {
          setCode("");
          codeRef.current?.focus();
        }
        // An answer is good for one try only, right or wrong.
        if (image) await loadCaptcha();
      } else {
        setError(describe(e));
      }
    } finally {
      setPending(false);
    }
  };

  const onSubmit = (event: FormEvent) => {
    event.preventDefault();
    if (pending || locked || !captchaReady) return;
    void attempt(step === "totp" ? code : undefined);
  };

  const onCodeChange = (value: string) => {
    const digits = value.replace(/\D/g, "").slice(0, 6);
    setCode(digits);
    // With an image to answer too, the sixth digit is not the last thing to fill in.
    if (digits.length === 6 && !pending && !locked && captcha === null) void attempt(digits);
  };

  const captchaField = captcha ? (
    <CaptchaField
      state={captcha}
      answer={answer}
      onAnswer={setAnswer}
      onRefresh={() => void loadCaptcha()}
      inputRef={answerRef}
      disabled={pending}
    />
  ) : null;
  const lockNotice =
    lockedUntil !== null ? (
      <LockNotice key={lockedUntil} until={lockedUntil} onOver={onLockOver} />
    ) : lockEnded ? (
      <p role="status" className="text-[13px] text-muted">
        {t("auth.lock.over")}
      </p>
    ) : null;

  const needsAdmin = setup.data?.needs_admin === true;

  return (
    <div className="grid min-h-dvh lg:grid-cols-[minmax(0,1fr)_minmax(0,1.05fr)]">
      <aside className="relative hidden overflow-hidden bg-[#0f1530] p-12 text-white lg:flex lg:flex-col lg:justify-between">
        <div
          aria-hidden
          className="pointer-events-none absolute -left-24 -top-24 size-[28rem] rounded-full bg-[#4764e8]/40 blur-3xl"
        />
        <div
          aria-hidden
          className="pointer-events-none absolute -bottom-32 right-0 size-[26rem] rounded-full bg-[#1fa67a]/25 blur-3xl"
        />
        <div className="relative flex items-center gap-3">
          <BrandMark />
          <span className="text-lg font-semibold tracking-tight">{BRAND_NAME}</span>
        </div>
        <div className="relative max-w-md">
          <h2 className="text-4xl font-semibold leading-tight tracking-tight">
            {t("auth.hero.title")}
          </h2>
          <p className="mt-4 text-base text-white/70">{t("auth.hero.body")}</p>
          <ul className="mt-8 flex list-none flex-col gap-3 p-0 text-sm text-white/85">
            {(["auth.hero.b1", "auth.hero.b2", "auth.hero.b3"] as const).map((key) => (
              <li key={key} className="flex items-center gap-3">
                <span className="grid size-6 place-items-center rounded-full bg-white/10">
                  <ShieldCheck className="size-3.5" aria-hidden />
                </span>
                {t(key)}
              </li>
            ))}
          </ul>
        </div>
        <p className="relative text-xs text-white/40">{BRAND_NAME}</p>
      </aside>

      <main className="relative flex flex-col px-4 py-6 sm:px-8">
        <div className="flex justify-end gap-2">
          <ThemeSwitch />
          <LanguageSwitch />
        </div>
        <div className="mx-auto flex w-full max-w-sm flex-1 flex-col justify-center py-10">
          <div className="mb-8 flex items-center gap-3 lg:hidden">
            <BrandMark />
            <span className="text-lg font-semibold tracking-tight">{BRAND_NAME}</span>
          </div>

          <FormError message={loginLinkError === null ? null : describe(loginLinkError)} />
          {setup.isPending || mode.isPending ? (
            <output className="flex flex-col gap-4" aria-live="polite">
              <span className="sr-only">{t("common.loading")}</span>
              <Skeleton className="h-8 w-48" />
              <Skeleton className="h-4 w-64" />
              <Skeleton className="h-9 w-full" />
              <Skeleton className="h-9 w-full" />
              <Skeleton className="h-9 w-full" />
            </output>
          ) : needsAdmin ? (
            <SetupNeeded onRecheck={() => setup.refetch()} checking={setup.isFetching} />
          ) : mode.isError ? (
            <ErrorState error={mode.error} onRetry={() => void mode.refetch()} className="px-0" />
          ) : mode.data === "qr" ? (
            <QrLogin redirect={safeRedirect(redirect)} notice={notice} />
          ) : step === "credentials" ? (
            <form onSubmit={onSubmit} className="flex flex-col gap-5" noValidate>
              <div>
                <h1 className="text-2xl font-semibold tracking-tight">
                  {t("auth.title", { brand: BRAND_NAME })}
                </h1>
                <p className="mt-1.5 text-sm text-muted">{t("auth.subtitle")}</p>
              </div>
              <Field label={t("auth.username")}>
                {(control) => (
                  <Input
                    {...control}
                    name="username"
                    autoComplete="username"
                    autoCapitalize="none"
                    spellCheck={false}
                    value={username}
                    onChange={(event) => setUsername(event.target.value)}
                    required
                  />
                )}
              </Field>
              <Field label={t("auth.password")}>
                {(control) => (
                  <div className="relative">
                    <Input
                      {...control}
                      name="password"
                      type={showPassword ? "text" : "password"}
                      autoComplete="current-password"
                      className="pr-10"
                      value={password}
                      onChange={(event) => setPassword(event.target.value)}
                      required
                    />
                    <IconButton
                      size="sm"
                      label={showPassword ? t("auth.hidePassword") : t("auth.showPassword")}
                      onClick={() => setShowPassword((v) => !v)}
                      className="absolute right-0.5 top-0.5"
                      icon={
                        showPassword ? (
                          <EyeOff className="size-4" aria-hidden />
                        ) : (
                          <Eye className="size-4" aria-hidden />
                        )
                      }
                    />
                  </div>
                )}
              </Field>
              {captchaField}
              <FormError message={error} />
              {lockNotice}
              <Button
                type="submit"
                variant="primary"
                loading={pending}
                disabled={!username || !password || locked || !captchaReady}
                className="h-10"
              >
                {t("auth.signIn")}
              </Button>
              {DemoHint ? (
                <Suspense fallback={null}>
                  <DemoHint />
                </Suspense>
              ) : null}
            </form>
          ) : (
            <form onSubmit={onSubmit} className="flex flex-col gap-5" noValidate>
              <div>
                <button
                  type="button"
                  onClick={() => {
                    setStep("credentials");
                    setError(null);
                    // Whatever image was on screen has been spent by now.
                    if (captcha) void loadCaptcha();
                  }}
                  className="mb-4 inline-flex items-center gap-1.5 rounded text-[13px] text-muted hover:text-fg"
                >
                  <ArrowLeft className="size-3.5" aria-hidden />
                  {t("auth.totp.back")}
                </button>
                <h1 className="text-2xl font-semibold tracking-tight">{t("auth.totp.title")}</h1>
                <p className="mt-1.5 text-sm text-muted">{t("auth.totp.body")}</p>
              </div>
              <Field label={t("auth.totp.label")}>
                {(control) => (
                  <Input
                    {...control}
                    ref={codeRef}
                    name="totp"
                    inputMode="numeric"
                    autoComplete="one-time-code"
                    pattern="[0-9]*"
                    maxLength={6}
                    placeholder="000000"
                    className="h-12 text-center font-mono text-2xl tracking-[0.5em]"
                    value={code}
                    onChange={(event) => onCodeChange(event.target.value)}
                  />
                )}
              </Field>
              {captchaField}
              <FormError message={error} />
              {lockNotice}
              <Button
                type="submit"
                variant="primary"
                loading={pending}
                disabled={code.length !== 6 || locked || !captchaReady}
                className="h-10"
              >
                {t("auth.totp.verify")}
              </Button>
            </form>
          )}
        </div>
      </main>
    </div>
  );
}

function SetupNeeded({ onRecheck, checking }: { onRecheck: () => unknown; checking: boolean }) {
  const t = useT();
  const [rechecked, setRechecked] = useState(false);
  return (
    <div className="flex flex-col gap-5">
      <div>
        <span className="mb-4 grid size-11 place-items-center rounded-full bg-accent-soft text-accent-text">
          <TerminalSquare className="size-5" aria-hidden />
        </span>
        <h1 className="text-2xl font-semibold tracking-tight">{t("auth.setup.title")}</h1>
        <p className="mt-1.5 text-sm text-muted">{t("auth.setup.body")}</p>
      </div>
      <div className="flex flex-col gap-1.5">
        <p className="text-[13px] font-medium">{t("auth.setup.step1")}</p>
        <CopyField
          label={t("auth.setup.step1")}
          value={`${SERVER_BINARY} admin create --username admin`}
          wrap
        />
      </div>
      <div className="flex flex-col gap-1.5">
        <p className="text-[13px] font-medium">{t("auth.setup.step2")}</p>
        <CopyField label={t("auth.setup.step2")} value={BOOTSTRAP_ADMIN_ENV} />
      </div>
      {rechecked && !checking ? (
        <p role="status" className="text-[13px] text-muted">
          {t("auth.setup.stillNeeded")}
        </p>
      ) : null}
      <Button
        variant="primary"
        className="h-10"
        loading={checking}
        onClick={async () => {
          await onRecheck();
          setRechecked(true);
        }}
      >
        {t("auth.setup.recheck")}
      </Button>
    </div>
  );
}
