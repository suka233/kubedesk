import { isApiError } from "@kubedesk/api-client";
import { useQuery } from "@tanstack/react-query";
import {
  AlertTriangle,
  Globe,
  Laptop,
  LogOut,
  Monitor,
  Search,
  Smartphone,
  UserRound,
} from "lucide-react";
import { type FormEvent, useEffect, useId, useRef, useState } from "react";
import { useAccount, useApi } from "../app/context";
import { useT } from "../i18n";
import { cx } from "../lib/cx";
import { Button } from "../ui/button";
import { Field, Input } from "../ui/form";
import { FormError, Skeleton } from "../ui/states";
import { filterItems, loadPickerData, type PickItem } from "./picker-data";

/** Optional sign-in that lets a person choose a device instead of typing its ID. */
export function DevicePicker({ onPick }: { onPick: (deviceId: string) => void }) {
  const t = useT();
  const account = useAccount();
  const { store } = account;

  useEffect(() => {
    store.restore();
  }, [store]);

  return (
    <section aria-labelledby="picker-title" className="flex flex-col gap-3">
      <div className="flex items-center justify-between gap-3">
        <h2 id="picker-title" className="text-sm font-semibold text-fg">
          {t("picker.title")}
        </h2>
        {account.user ? (
          <div className="flex min-w-0 items-center gap-1 text-[13px] text-muted">
            <span className="truncate">
              {t("picker.signedInAs", { name: account.user.display_name || account.user.username })}
            </span>
            <button
              type="button"
              onClick={() => void store.logout()}
              className="inline-flex shrink-0 items-center gap-1 rounded px-1.5 py-1 font-medium text-accent-text hover:bg-accent-soft"
            >
              <LogOut className="size-3.5" aria-hidden />
              {t("picker.signOut")}
            </button>
          </div>
        ) : null}
      </div>
      {account.restoring ? (
        <Skeleton className="h-24 w-full" />
      ) : account.user ? (
        <DeviceList onPick={onPick} />
      ) : (
        <SignIn />
      )}
    </section>
  );
}

function SignIn() {
  const t = useT();
  const { store } = useAccount();
  const [open, setOpen] = useState(false);
  const [step, setStep] = useState<"credentials" | "totp">("credentials");
  const [username, setUsername] = useState("");
  const [password, setPassword] = useState("");
  const [code, setCode] = useState("");
  const [pending, setPending] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const userRef = useRef<HTMLInputElement>(null);
  const codeRef = useRef<HTMLInputElement>(null);

  useEffect(() => {
    if (open) userRef.current?.focus();
  }, [open]);
  useEffect(() => {
    if (step === "totp") codeRef.current?.focus();
  }, [step]);

  const attempt = async (totp?: string) => {
    setPending(true);
    setError(null);
    try {
      await store.login(username.trim(), password, totp);
      setPassword("");
    } catch (e) {
      if (isApiError(e) && e.code === "totp_required") {
        setStep("totp");
        setCode("");
      } else if (isApiError(e) && e.status === 429) setError(t("picker.error.rateLimited"));
      else if (isApiError(e) && e.status === 401)
        setError(step === "totp" ? t("picker.error.invalidTotp") : t("picker.error.invalid"));
      else if (isApiError(e) && e.status === 0) setError(t("picker.error.network"));
      else setError(t("picker.error.generic"));
    } finally {
      setPending(false);
    }
  };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!pending) void attempt(step === "totp" ? code : undefined);
  };

  if (!open) {
    return (
      <div className="flex flex-col items-start gap-3 rounded-lg border border-dashed border-line-strong bg-surface p-4">
        <div className="flex items-start gap-3">
          <span className="grid size-9 shrink-0 place-items-center rounded-full bg-accent-soft text-accent-text">
            <UserRound className="size-4" aria-hidden />
          </span>
          <p className="text-[13px] leading-relaxed text-muted">{t("picker.signedOut.body")}</p>
        </div>
        <Button onClick={() => setOpen(true)} size="sm">
          {t("picker.signedOut.cta")}
        </Button>
      </div>
    );
  }

  return (
    <form
      onSubmit={submit}
      noValidate
      className="flex flex-col gap-3 rounded-lg border border-line bg-surface p-4 shadow-card"
    >
      {step === "credentials" ? (
        <>
          <Field label={t("picker.username")}>
            {(control) => (
              <Input
                {...control}
                ref={userRef}
                name="username"
                autoComplete="username"
                autoCapitalize="none"
                spellCheck={false}
                value={username}
                onChange={(event) => setUsername(event.target.value)}
              />
            )}
          </Field>
          <Field label={t("picker.password")}>
            {(control) => (
              <Input
                {...control}
                name="account-password"
                type="password"
                autoComplete="current-password"
                value={password}
                onChange={(event) => setPassword(event.target.value)}
              />
            )}
          </Field>
        </>
      ) : (
        <Field label={t("picker.totp")} hint={t("picker.totp.body")}>
          {(control) => (
            <Input
              {...control}
              ref={codeRef}
              name="totp"
              inputMode="numeric"
              autoComplete="one-time-code"
              maxLength={6}
              placeholder="000000"
              className="text-center font-mono tracking-[0.4em]"
              value={code}
              onChange={(event) => {
                const digits = event.target.value.replace(/\D/g, "").slice(0, 6);
                setCode(digits);
                if (digits.length === 6 && !pending) void attempt(digits);
              }}
            />
          )}
        </Field>
      )}
      <FormError message={error} />
      <Button
        type="submit"
        variant="primary"
        loading={pending}
        disabled={step === "credentials" ? !username || !password : code.length !== 6}
      >
        {t("picker.signIn")}
      </Button>
    </form>
  );
}

function platformIcon(platform: string | null) {
  const className = "size-4";
  switch (platform) {
    case "android":
    case "ios":
      return <Smartphone className={className} aria-hidden />;
    case "web":
      return <Globe className={className} aria-hidden />;
    case "macos":
      return <Laptop className={className} aria-hidden />;
    default:
      return <Monitor className={className} aria-hidden />;
  }
}

function DeviceList({ onPick }: { onPick: (deviceId: string) => void }) {
  const t = useT();
  const api = useApi();
  const [query, setQuery] = useState("");
  const searchId = useId();
  const picker = useQuery({
    queryKey: ["picker"],
    queryFn: () => loadPickerData(api),
    staleTime: 10_000,
  });

  if (picker.isPending) {
    return (
      <div className="flex flex-col gap-2" role="status" aria-live="polite">
        <span className="sr-only">{t("common.loading")}</span>
        <Skeleton className="h-9 w-full" />
        <Skeleton className="h-12 w-full" />
        <Skeleton className="h-12 w-full" />
      </div>
    );
  }
  if (picker.isError) {
    return (
      <div
        role="alert"
        className="flex flex-col items-start gap-3 rounded-lg border border-danger/30 bg-danger-soft p-4 text-[13px] text-danger"
      >
        <p className="flex items-center gap-2">
          <AlertTriangle className="size-4" aria-hidden />
          {t("picker.loadError")}
        </p>
        <Button size="sm" onClick={() => void picker.refetch()}>
          {t("action.retry")}
        </Button>
      </div>
    );
  }

  const book = filterItems(picker.data.book, query);
  const devices = filterItems(picker.data.devices, query);
  const total = picker.data.book.length + picker.data.devices.length;

  return (
    <div className="flex flex-col gap-3">
      {total > 0 ? (
        <div className="relative">
          <Search
            aria-hidden
            className="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-faint"
          />
          <Input
            id={searchId}
            type="search"
            aria-label={t("picker.search")}
            placeholder={t("picker.search")}
            value={query}
            onChange={(event) => setQuery(event.target.value)}
            className="pl-9 [&::-webkit-search-cancel-button]:hidden"
          />
        </div>
      ) : null}
      {total === 0 ? (
        <p className="rounded-lg border border-dashed border-line-strong px-4 py-6 text-center text-[13px] text-muted">
          {t("picker.empty")}
        </p>
      ) : book.length + devices.length === 0 ? (
        <p className="px-1 py-4 text-center text-[13px] text-muted">
          {t("picker.emptySearch", { query: query.trim() })}
        </p>
      ) : (
        <div className="scroll-thin flex max-h-72 flex-col gap-3 overflow-y-auto pr-1">
          <Group title={t("picker.group.book")} items={book} onPick={onPick} />
          <Group title={t("picker.group.devices")} items={devices} onPick={onPick} />
        </div>
      )}
    </div>
  );
}

function Group({
  title,
  items,
  onPick,
}: {
  title: string;
  items: PickItem[];
  onPick: (deviceId: string) => void;
}) {
  if (items.length === 0) return null;
  return (
    <div>
      <h3 className="px-1 pb-1 text-[11px] font-semibold uppercase tracking-wider text-faint">
        {title}
      </h3>
      <ul className="m-0 flex list-none flex-col gap-1 p-0">
        {items.map((item) => (
          <li key={`${item.source}:${item.deviceId}`}>
            <PickRow item={item} onPick={onPick} />
          </li>
        ))}
      </ul>
    </div>
  );
}

function PickRow({ item, onPick }: { item: PickItem; onPick: (deviceId: string) => void }) {
  const t = useT();
  return (
    <button
      type="button"
      onClick={() => onPick(item.deviceId)}
      className="group flex w-full items-center gap-3 rounded-lg border border-line bg-surface px-3 py-2 text-left transition-colors hover:border-accent hover:bg-accent-soft/40"
    >
      <span className="grid size-8 shrink-0 place-items-center rounded-md bg-surface-2 text-muted group-hover:bg-surface group-hover:text-accent-text">
        {platformIcon(item.platform)}
      </span>
      <span className="min-w-0 flex-1">
        <span className="block truncate text-sm font-medium text-fg">{item.title}</span>
        <span className="block truncate text-xs text-muted">
          <span className="font-mono">{item.deviceId}</span>
          {item.detail ? ` · ${item.detail}` : ""}
        </span>
      </span>
      {item.online === null ? null : (
        <span className="inline-flex shrink-0 items-center gap-1.5 text-xs">
          <span
            aria-hidden
            className={cx("size-2 rounded-full", item.online ? "bg-success" : "bg-line-strong")}
          />
          <span className={item.online ? "text-fg" : "text-muted"}>
            {item.online ? t("picker.online") : t("picker.offline")}
          </span>
        </span>
      )}
    </button>
  );
}
