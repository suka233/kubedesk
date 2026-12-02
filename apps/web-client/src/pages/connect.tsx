import { isApiError } from "@kubedesk/api-client";
import { useQuery } from "@tanstack/react-query";
import { getRouteApi, useNavigate } from "@tanstack/react-router";
import { Eye, EyeOff, Globe, Keyboard, ShieldCheck, X } from "lucide-react";
import { type FormEvent, useEffect, useMemo, useRef, useState } from "react";
import { useApi, useConnection } from "../app/context";
import { BRAND_NAME, DEVICE_ID_PATTERN } from "../config";
import { DevicePicker } from "../features/device-picker";
import { useT } from "../i18n";
import { capabilityProblem, detectCapabilities } from "../lib/capabilities";
import { clearRecent, forgetDevice, type RecentDevice, readRecent } from "../lib/recent";
import { BrandMark } from "../ui/brand";
import { Button, IconButton } from "../ui/button";
import { Field, Input } from "../ui/form";
import { LanguageSwitch, ThemeSwitch } from "../ui/preferences";
import { FormError, Notice } from "../ui/states";

const route = getRouteApi("/");

/** Whitespace is never part of an ID; people paste "a123 4567" from chat messages. */
export function normalizeDeviceId(value: string): string {
  return value.replace(/\s+/g, "");
}

export function ConnectPage() {
  const t = useT();
  const navigate = useNavigate();
  const { manager } = useConnection();
  const { peer, guest } = route.useSearch();
  const isGuest = guest !== undefined;
  const validGuest = isGuest && /^[A-Za-z0-9_-]{1,128}$/.test(guest);
  const api = useApi();
  const lookup = useQuery({
    queryKey: ["guest", guest],
    queryFn: () => api.resolveGuestLink(guest ?? ""),
    enabled: validGuest,
    gcTime: 0,
    retry: false,
    refetchOnWindowFocus: false,
  });

  const [deviceId, setDeviceId] = useState(peer ?? "");
  const [password, setPassword] = useState("");
  const [showPassword, setShowPassword] = useState(false);
  const [touched, setTouched] = useState(false);
  const [recent, setRecent] = useState<RecentDevice[]>(() => readRecent());
  const deviceRef = useRef<HTMLInputElement>(null);
  const passwordRef = useRef<HTMLInputElement>(null);

  const problem = useMemo(() => capabilityProblem(detectCapabilities()), []);
  const guestPeer = lookup.isSuccess ? (lookup.data?.device_id ?? "") : "";
  const normalized = isGuest ? guestPeer : normalizeDeviceId(deviceId);
  const idValid = DEVICE_ID_PATTERN.test(normalized);
  const guestInvalid =
    isGuest &&
    (!validGuest ||
      (lookup.isSuccess && !idValid) ||
      (isApiError(lookup.error) && lookup.error.status === 404));

  useEffect(() => {
    // A device chosen elsewhere (or returned to after an error) goes straight to the password.
    if (!isGuest) (peer ? passwordRef : deviceRef).current?.focus();
  }, [isGuest, peer]);

  const choose = (id: string) => {
    setDeviceId(id);
    setTouched(false);
    passwordRef.current?.focus();
  };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    setTouched(true);
    if (!idValid || problem) return;
    const secret = password;
    setPassword("");
    setShowPassword(false);
    void manager.start({
      peerId: normalized,
      password: secret,
      ...(isGuest ? { connectCode: guest } : {}),
    });
    void navigate({ to: "/session", replace: isGuest });
  };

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
          <BrandMark className="size-9" />
          <span className="text-lg font-semibold tracking-tight">{BRAND_NAME}</span>
        </div>
        <div className="relative max-w-md">
          <h2 className="text-balance text-4xl font-semibold leading-tight tracking-tight">
            {t("connect.hero.title")}
          </h2>
          <p className="mt-4 text-base text-white/70">{t("connect.hero.body")}</p>
          <ul className="mt-8 flex list-none flex-col gap-3 p-0 text-sm text-white/85">
            {(
              [
                ["connect.hero.b1", ShieldCheck],
                ["connect.hero.b2", Globe],
                ["connect.hero.b3", Keyboard],
              ] as const
            ).map(([key, Icon]) => (
              <li key={key} className="flex items-center gap-3">
                <span className="grid size-6 place-items-center rounded-full bg-white/10">
                  <Icon className="size-3.5" aria-hidden />
                </span>
                {t(key)}
              </li>
            ))}
          </ul>
        </div>
        <p className="relative text-xs text-white/40">{BRAND_NAME}</p>
      </aside>

      <main className="relative flex flex-col px-4 py-6 sm:px-8">
        <div className="flex flex-wrap justify-end gap-2">
          <ThemeSwitch />
          <LanguageSwitch />
        </div>
        <div className="mx-auto flex w-full max-w-sm flex-1 flex-col justify-center gap-8 py-8">
          <div className="flex items-center gap-3 lg:hidden">
            <BrandMark className="size-9" />
            <span className="text-lg font-semibold tracking-tight">{BRAND_NAME}</span>
          </div>

          <form onSubmit={submit} className="flex flex-col gap-5" noValidate>
            <div>
              <h1 className="text-2xl font-semibold tracking-tight">{t("connect.title")}</h1>
              <p className="mt-1.5 text-sm text-muted">
                {t(isGuest ? "connect.guest.subtitle" : "connect.subtitle")}
              </p>
            </div>

            {problem === "insecureContext" ? (
              <Notice
                tone="warning"
                icon={<ShieldCheck className="size-4" aria-hidden />}
                title={t("connect.notice.insecure.title")}
              >
                {t("connect.notice.insecure.body", { host: window.location.host })}
              </Notice>
            ) : problem === "noWebCodecs" ? (
              <Notice
                tone="warning"
                icon={<ShieldCheck className="size-4" aria-hidden />}
                title={t("connect.notice.noWebCodecs.title")}
              >
                {t("connect.notice.noWebCodecs.body")}
              </Notice>
            ) : problem === "noIndexedDb" ? (
              <Notice
                tone="warning"
                icon={<ShieldCheck className="size-4" aria-hidden />}
                title={t("connect.notice.noIndexedDb.title")}
              >
                {t("connect.notice.noIndexedDb.body")}
              </Notice>
            ) : null}

            {guestInvalid ? (
              <FormError message={t("failure.guestInvalid.body")} />
            ) : lookup.isError ? (
              <FormError message={t("failure.serverUnreachable.title")} />
            ) : validGuest && lookup.isPending ? (
              <p role="status" className="text-sm text-muted">
                {t("connect.guest.loading")}
              </p>
            ) : null}

            <Field
              label={t("connect.deviceId")}
              error={!isGuest && touched && !idValid ? t("connect.deviceId.invalid") : undefined}
            >
              {(control) => (
                <Input
                  {...control}
                  ref={deviceRef}
                  name="device"
                  mono
                  autoComplete="off"
                  autoCapitalize="none"
                  autoCorrect="off"
                  spellCheck={false}
                  placeholder={isGuest ? undefined : t("connect.deviceId.placeholder")}
                  value={isGuest ? normalized : deviceId}
                  readOnly={isGuest}
                  onChange={(event) => setDeviceId(event.target.value)}
                  onBlur={() => deviceId !== "" && setTouched(true)}
                  className="h-10"
                />
              )}
            </Field>

            <Field label={t("connect.password")} hint={t("connect.password.hint")}>
              {(control) => (
                <div className="relative">
                  <Input
                    {...control}
                    ref={passwordRef}
                    name="device-password"
                    type={showPassword ? "text" : "password"}
                    autoComplete="off"
                    disabled={isGuest && !idValid}
                    data-1p-ignore
                    data-lpignore="true"
                    spellCheck={false}
                    value={password}
                    onChange={(event) => setPassword(event.target.value)}
                    className="h-10 pr-10"
                  />
                  <IconButton
                    size="sm"
                    label={showPassword ? t("connect.hidePassword") : t("connect.showPassword")}
                    onClick={() => setShowPassword((v) => !v)}
                    className="absolute right-1 top-1"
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

            <Button
              type="submit"
              variant="primary"
              className="h-10"
              disabled={problem !== null || normalized === ""}
            >
              {t("connect.submit")}
            </Button>
          </form>

          {!isGuest && recent.length > 0 ? (
            <section aria-labelledby="recent-title" className="flex flex-col gap-2">
              <div className="flex items-center justify-between">
                <h2 id="recent-title" className="text-sm font-semibold text-fg">
                  {t("connect.recent")}
                </h2>
                <button
                  type="button"
                  onClick={() => setRecent(clearRecent())}
                  className="rounded px-1.5 py-1 text-[13px] font-medium text-accent-text hover:bg-accent-soft"
                >
                  {t("connect.recent.clear")}
                </button>
              </div>
              <ul className="m-0 flex list-none flex-wrap gap-2 p-0">
                {recent.map((device) => (
                  <li
                    key={device.id}
                    className="inline-flex items-center rounded-full border border-line bg-surface pl-3 pr-1 shadow-card"
                  >
                    <button
                      type="button"
                      onClick={() => choose(device.id)}
                      className="flex min-w-0 items-baseline gap-1.5 py-1 text-left text-[13px] hover:text-accent-text"
                    >
                      <span className="max-w-32 truncate font-medium">{device.name}</span>
                      {device.name !== device.id ? (
                        <span className="font-mono text-xs text-muted">{device.id}</span>
                      ) : null}
                    </button>
                    <IconButton
                      size="sm"
                      label={t("connect.recent.forget", { id: device.id })}
                      onClick={() => setRecent(forgetDevice(device.id))}
                      className="!size-6 rounded-full"
                      icon={<X className="size-3" aria-hidden />}
                    />
                  </li>
                ))}
              </ul>
            </section>
          ) : null}

          {!isGuest ? (
            <div className="border-t border-line pt-6">
              <DevicePicker onPick={choose} />
            </div>
          ) : null}
        </div>
      </main>
    </div>
  );
}
