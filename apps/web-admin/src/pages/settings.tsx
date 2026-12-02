import type { RegistrationMode, ServerSettings, TrustedIssuer } from "@kubedesk/api-client";
import { useQuery } from "@tanstack/react-query";
import { Plus, X } from "lucide-react";
import { useState } from "react";
import { useApi } from "../app/context";
import { useDescribeError } from "../app/errors";
import { keys, useAction } from "../app/queries";
import { type MessageKey, useI18n } from "../i18n";
import { cx } from "../lib/cx";
import { Button, IconButton } from "../ui/button";
import { CopyField } from "../ui/copy";
import { Field, Input } from "../ui/form";
import { Card, CardBody, CardHeader, Definition, DefinitionList, PageHeader } from "../ui/layout";
import { ErrorState, FormError, Skeleton } from "../ui/states";
import { useToast } from "../ui/toast";

let rowKeyCounter = 0;
const newRowKey = () => `issuer-${rowKeyCounter++}`;

const MODES: RegistrationMode[] = ["open", "approval", "closed"];

const isHttpUrl = (value: string) => {
  try {
    const url = new URL(value);
    return url.protocol === "https:" || url.protocol === "http:";
  } catch {
    return false;
  }
};

export function SettingsPage() {
  const { t } = useI18n();
  const api = useApi();
  const settings = useQuery({ queryKey: keys.settings, queryFn: () => api.settings.get() });

  return (
    <>
      <PageHeader title={t("settings.title")} description={t("settings.description")} />
      {settings.isPending ? (
        <div className="flex flex-col gap-4">
          <Skeleton className="h-64" />
          <Skeleton className="h-40" />
        </div>
      ) : settings.isError ? (
        <Card>
          <ErrorState error={settings.error} onRetry={() => void settings.refetch()} />
        </Card>
      ) : (
        <div className="grid grid-cols-[minmax(0,1fr)] items-start gap-4 xl:grid-cols-[minmax(0,3fr)_minmax(0,2fr)]">
          <SettingsForm key={JSON.stringify(settings.data)} initial={settings.data} />
          <div className="flex flex-col gap-4">
            <IdentityCard />
            <WellKnownCard publicUrl={settings.data.public_url} />
          </div>
        </div>
      )}
    </>
  );
}

function SettingsForm({ initial }: { initial: ServerSettings }) {
  const { t } = useI18n();
  const api = useApi();
  const toast = useToast();
  const describe = useDescribeError();
  const [draft, setDraft] = useState<ServerSettings>(initial);
  const [touched, setTouched] = useState(false);
  // Issuer rows have no identity of their own while being edited, so give each a stable key.
  const [rowKeys, setRowKeys] = useState(() => initial.trusted_issuers.map(() => newRowKey()));

  const save = useAction((value: ServerSettings) => api.settings.put(value), {
    invalidate: [keys.settings, keys.audit],
  });

  const dirty = JSON.stringify(draft) !== JSON.stringify(initial);
  const publicUrlInvalid = draft.public_url.trim() !== "" && !isHttpUrl(draft.public_url.trim());
  const issuersInvalid = draft.trusted_issuers.some(
    (i) => !i.issuer.trim() || !isHttpUrl(i.jwks_url.trim()),
  );
  const invalid = !draft.server_name.trim() || publicUrlInvalid || issuersInvalid;

  const set = (patch: Partial<ServerSettings>) => setDraft((current) => ({ ...current, ...patch }));
  const setIssuer = (index: number, patch: Partial<TrustedIssuer>) =>
    set({
      trusted_issuers: draft.trusted_issuers.map((issuer, i) =>
        i === index ? { ...issuer, ...patch } : issuer,
      ),
    });

  const submit = async () => {
    setTouched(true);
    if (invalid) return;
    try {
      await save.mutateAsync({
        ...draft,
        server_name: draft.server_name.trim(),
        public_url: draft.public_url.trim(),
        trusted_issuers: draft.trusted_issuers.map((i) => ({
          issuer: i.issuer.trim(),
          jwks_url: i.jwks_url.trim(),
        })),
      });
    } catch {
      return;
    }
    toast.success(t("settings.saved"));
  };

  return (
    <form
      className="flex flex-col gap-4 pb-20"
      noValidate
      onSubmit={(event) => {
        event.preventDefault();
        void submit();
      }}
    >
      <Card>
        <CardHeader title={t("settings.general")} />
        <CardBody className="flex flex-col gap-5">
          <Field
            label={t("settings.serverName")}
            hint={t("settings.serverNameHint")}
            required
            error={touched && !draft.server_name.trim() ? t("error.required") : undefined}
          >
            {(control) => (
              <Input
                {...control}
                value={draft.server_name}
                onChange={(e) => set({ server_name: e.target.value })}
                maxLength={80}
              />
            )}
          </Field>
          <Field
            label={t("settings.publicUrl")}
            hint={t("settings.publicUrlHint")}
            error={touched && publicUrlInvalid ? t("settings.publicUrlInvalid") : undefined}
          >
            {(control) => (
              <Input
                {...control}
                mono
                type="url"
                placeholder="https://"
                value={draft.public_url}
                onChange={(e) => set({ public_url: e.target.value })}
                autoComplete="off"
                spellCheck={false}
              />
            )}
          </Field>
          <Field label={t("settings.bandwidth")} hint={t("settings.bandwidthHint")}>
            {(control) => (
              <div className="flex items-center gap-2">
                <Input
                  {...control}
                  type="number"
                  min={0}
                  step={256}
                  inputMode="numeric"
                  className="w-40"
                  value={draft.relay_bandwidth_kbps}
                  onChange={(e) =>
                    set({
                      relay_bandwidth_kbps: Math.max(0, Math.floor(Number(e.target.value) || 0)),
                    })
                  }
                />
                <span className="text-sm text-muted">{t("settings.bandwidthUnit")}</span>
              </div>
            )}
          </Field>
          <fieldset className="m-0 flex min-w-0 flex-col gap-2 border-0 p-0">
            <legend className="mb-1.5 p-0 text-[13px] font-medium">
              {t("settings.registration")}
            </legend>
            <div className="grid grid-cols-1 gap-2 sm:grid-cols-3">
              {MODES.map((mode) => (
                <label
                  key={mode}
                  className={cx(
                    "relative flex cursor-pointer flex-col gap-0.5 rounded-md border p-3 transition-colors has-[:focus-visible]:outline-2 has-[:focus-visible]:outline-accent",
                    draft.registration_mode === mode
                      ? "border-accent bg-accent-soft"
                      : "border-line hover:border-line-strong",
                  )}
                >
                  <input
                    type="radio"
                    name="registration_mode"
                    className="sr-only"
                    checked={draft.registration_mode === mode}
                    onChange={() => set({ registration_mode: mode })}
                  />
                  <span
                    className={cx(
                      "text-sm font-medium",
                      draft.registration_mode === mode ? "text-accent-text" : "text-fg",
                    )}
                  >
                    {t(`settings.registration.${mode}` as MessageKey)}
                  </span>
                  <span className="text-xs text-muted">
                    {t(`settings.registration.${mode}.desc` as MessageKey)}
                  </span>
                </label>
              ))}
            </div>
          </fieldset>
        </CardBody>
      </Card>

      <Card>
        <CardHeader
          title={t("settings.issuers")}
          description={t("settings.issuersHint")}
          actions={
            <Button
              size="sm"
              icon={<Plus className="size-4" aria-hidden />}
              onClick={() => {
                set({ trusted_issuers: [...draft.trusted_issuers, { issuer: "", jwks_url: "" }] });
                setRowKeys((keys) => [...keys, newRowKey()]);
              }}
            >
              {t("settings.issuerAdd")}
            </Button>
          }
        />
        <CardBody className="flex flex-col gap-4">
          {draft.trusted_issuers.length === 0 ? (
            <p className="text-sm text-muted">{t("settings.issuersEmpty")}</p>
          ) : null}
          {draft.trusted_issuers.map((issuer, index) => (
            <div
              key={rowKeys[index] ?? index}
              className="grid grid-cols-[minmax(0,1fr)] gap-3 rounded-md border border-line p-3 sm:grid-cols-[minmax(0,1fr)_minmax(0,1fr)_auto]"
            >
              <Field label={t("settings.issuer")}>
                {(control) => (
                  <Input
                    {...control}
                    mono
                    placeholder="https://id.example.com"
                    value={issuer.issuer}
                    onChange={(e) => setIssuer(index, { issuer: e.target.value })}
                    spellCheck={false}
                  />
                )}
              </Field>
              <Field label={t("settings.jwks")}>
                {(control) => (
                  <Input
                    {...control}
                    mono
                    type="url"
                    placeholder="https://id.example.com/.well-known/jwks.json"
                    value={issuer.jwks_url}
                    onChange={(e) => setIssuer(index, { jwks_url: e.target.value })}
                    spellCheck={false}
                  />
                )}
              </Field>
              <div className="flex items-end">
                <IconButton
                  variant="danger-ghost"
                  label={t("settings.issuerRemove", { n: index + 1 })}
                  onClick={() => {
                    set({ trusted_issuers: draft.trusted_issuers.filter((_, i) => i !== index) });
                    setRowKeys((keys) => keys.filter((_, i) => i !== index));
                  }}
                  icon={<X className="size-4" aria-hidden />}
                />
              </div>
            </div>
          ))}
          {touched && issuersInvalid ? (
            <p className="text-xs text-danger">{t("settings.issuerInvalid")}</p>
          ) : null}
        </CardBody>
      </Card>

      <FormError message={save.error ? describe(save.error) : null} />

      {dirty ? (
        <div className="fixed inset-x-0 bottom-0 z-20 border-t border-line bg-surface/95 px-4 py-3 shadow-pop backdrop-blur lg:left-60">
          <div className="mx-auto flex max-w-[84rem] items-center justify-between gap-3 lg:px-4">
            <p className="text-[13px] font-medium">{t("settings.unsaved")}</p>
            <div className="flex gap-2">
              <Button
                onClick={() => {
                  setDraft(initial);
                  setRowKeys(initial.trusted_issuers.map(() => newRowKey()));
                }}
                disabled={save.isPending}
              >
                {t("action.discard")}
              </Button>
              <Button type="submit" variant="primary" loading={save.isPending}>
                {t("action.save")}
              </Button>
            </div>
          </div>
        </div>
      ) : null}
    </form>
  );
}

function IdentityCard() {
  const { t } = useI18n();
  const api = useApi();
  const info = useQuery({ queryKey: keys.serverInfo, queryFn: () => api.serverInfo() });
  return (
    <Card>
      <CardHeader title={t("settings.identity")} description={t("settings.identityHint")} />
      <CardBody>
        {info.isPending ? (
          <Skeleton className="h-36" />
        ) : info.isError ? (
          <ErrorState error={info.error} onRetry={() => void info.refetch()} className="py-6" />
        ) : (
          <DefinitionList>
            <Definition term={t("settings.version")}>{info.data.version}</Definition>
            <Definition term={t("settings.fingerprint")}>
              <CopyField label={t("settings.fingerprint")} value={info.data.fingerprint} wrap />
            </Definition>
            <Definition term={t("settings.publicKey")}>
              <CopyField label={t("settings.publicKey")} value={info.data.server_key} wrap />
            </Definition>
          </DefinitionList>
        )}
      </CardBody>
    </Card>
  );
}

function WellKnownCard({ publicUrl }: { publicUrl: string }) {
  const { t } = useI18n();
  const api = useApi();
  const doc = useQuery({
    queryKey: [...keys.settings, "well-known"],
    queryFn: () => api.wellKnown(),
    retry: false,
  });
  const url = `${publicUrl || window.location.origin}/.well-known/kubedesk`;
  return (
    <Card>
      <CardHeader
        title={t("settings.wellKnown")}
        description={t("settings.wellKnownHint", { url })}
      />
      <CardBody className="flex flex-col gap-3">
        <CopyField label={t("settings.wellKnown")} value={url} wrap />
        {doc.isPending ? (
          <Skeleton className="h-24" />
        ) : doc.isError ? (
          <ErrorState error={doc.error} onRetry={() => void doc.refetch()} className="py-6" />
        ) : (
          <pre className="scroll-thin m-0 max-h-64 overflow-auto rounded-md border border-line bg-surface-2 p-3 font-mono text-xs leading-relaxed">
            {JSON.stringify(doc.data, null, 2)}
          </pre>
        )}
      </CardBody>
    </Card>
  );
}
