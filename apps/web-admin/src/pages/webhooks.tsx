import { AUDIT_TYPES, type AuditType, type Webhook } from "@kubedesk/api-client";
import { useQuery } from "@tanstack/react-query";
import { Plus, Trash2, Webhook as WebhookIcon } from "lucide-react";
import { type FormEvent, useMemo, useState } from "react";
import { useApi } from "../app/context";
import { useDescribeError } from "../app/errors";
import { keys, useAction } from "../app/queries";
import { WEBHOOK_SIGNATURE_HEADER } from "../config";
import { type MessageKey, useI18n } from "../i18n";
import { Badge } from "../ui/badge";
import { Button, IconButton } from "../ui/button";
import { CopyField } from "../ui/copy";
import { ConfirmDialog, Modal } from "../ui/dialog";
import { CheckboxGroup, Field, Input } from "../ui/form";
import { Card, CardBody, PageHeader } from "../ui/layout";
import { SecretReveal } from "../ui/secret-reveal";
import { EmptyState, FormError } from "../ui/states";
import { type Column, DataTable } from "../ui/table";
import { useToast } from "../ui/toast";

function randomSecret(): string {
  const bytes = new Uint8Array(24);
  crypto.getRandomValues(bytes);
  return `whsec_${Array.from(bytes, (b) => b.toString(16).padStart(2, "0")).join("")}`;
}

function isHttpUrl(value: string): boolean {
  try {
    const url = new URL(value);
    return url.protocol === "https:" || url.protocol === "http:";
  } catch {
    return false;
  }
}

export function WebhooksPage() {
  const { t } = useI18n();
  const api = useApi();
  const toast = useToast();
  const hooks = useQuery({
    queryKey: keys.webhooks,
    queryFn: async () => (await api.webhooks.list()).items,
  });
  const [creating, setCreating] = useState(false);
  const [deleting, setDeleting] = useState<Webhook | null>(null);
  const [revealed, setRevealed] = useState<Webhook | null>(null);

  const remove = useAction((id: string) => api.webhooks.remove(id), {
    invalidate: [keys.webhooks],
  });

  const columns = useMemo<Array<Column<Webhook>>>(
    () => [
      {
        id: "url",
        header: t("webhooks.col.url"),
        sort: (a, b) => a.url.localeCompare(b.url),
        cell: (w) => (
          <span
            className="block max-w-[26rem] truncate font-mono text-[13px] text-fg"
            title={w.url}
          >
            {w.url}
          </span>
        ),
      },
      {
        id: "events",
        header: t("webhooks.col.events"),
        cell: (w) => (
          <span className="flex flex-wrap gap-1">
            {w.events.slice(0, 3).map((event) => (
              <Badge key={event}>{t(`audit.type.${event}` as MessageKey)}</Badge>
            ))}
            {w.events.length > 3 ? (
              <Badge>{t("common.moreItems", { n: w.events.length - 3 })}</Badge>
            ) : null}
          </span>
        ),
      },
      {
        id: "actions",
        header: <span className="sr-only">{t("common.actions")}</span>,
        align: "right",
        cell: (w) => (
          <IconButton
            size="sm"
            variant="danger-ghost"
            label={`${t("action.delete")}: ${w.url}`}
            onClick={() => setDeleting(w)}
            icon={<Trash2 className="size-4" aria-hidden />}
          />
        ),
      },
    ],
    [t],
  );

  return (
    <>
      <PageHeader
        title={t("webhooks.title")}
        description={t("webhooks.description")}
        actions={
          <Button
            variant="primary"
            icon={<Plus className="size-4" aria-hidden />}
            onClick={() => setCreating(true)}
          >
            {t("webhooks.new")}
          </Button>
        }
      />
      <DataTable
        caption={t("webhooks.title")}
        columns={columns}
        rows={hooks.data}
        rowKey={(w) => w.id}
        loading={hooks.isPending}
        error={hooks.isError ? hooks.error : undefined}
        onRetry={() => void hooks.refetch()}
        empty={
          <EmptyState
            icon={<WebhookIcon className="size-5" aria-hidden />}
            title={t("webhooks.empty.title")}
            description={t("webhooks.empty.body")}
            action={
              <Button variant="primary" onClick={() => setCreating(true)}>
                {t("webhooks.new")}
              </Button>
            }
          />
        }
      />

      <Card className="mt-6">
        <CardBody>
          <h2 className="text-sm font-semibold">{t("webhooks.verify.title")}</h2>
          <p className="mt-1 max-w-3xl text-[13px] text-muted">
            {t("webhooks.verify.body", { header: WEBHOOK_SIGNATURE_HEADER })}
          </p>
          <CopyField
            className="mt-3 max-w-xl"
            label={WEBHOOK_SIGNATURE_HEADER}
            value={`${WEBHOOK_SIGNATURE_HEADER}: sha256=<hmac>`}
          />
        </CardBody>
      </Card>

      <Modal open={creating} onOpenChange={setCreating} title={t("webhooks.form.title")}>
        <WebhookForm
          onClose={() => setCreating(false)}
          onCreated={(hook) => {
            toast.success(t("webhooks.created"));
            if (hook.secret) setRevealed(hook);
          }}
        />
      </Modal>

      <SecretReveal
        open={revealed !== null}
        title={t("webhooks.secret.title")}
        description={t("webhooks.secret.body")}
        label={t("webhooks.secret.label")}
        value={revealed?.secret ?? ""}
        onDone={() => setRevealed(null)}
      />

      <ConfirmDialog
        open={deleting !== null}
        onOpenChange={(open) => !open && setDeleting(null)}
        title={t("webhooks.delete.title")}
        description={deleting ? t("webhooks.delete.body", { url: deleting.url }) : ""}
        confirmLabel={t("webhooks.delete.action")}
        onConfirm={async () => {
          if (!deleting) return;
          await remove.mutateAsync(deleting.id);
          toast.success(t("webhooks.deleted"));
        }}
      />
    </>
  );
}

function WebhookForm({
  onClose,
  onCreated,
}: {
  onClose: () => void;
  onCreated: (hook: Webhook) => void;
}) {
  const { t } = useI18n();
  const api = useApi();
  const describe = useDescribeError();
  const [url, setUrl] = useState("https://");
  const [events, setEvents] = useState<AuditType[]>([]);
  const [secret, setSecret] = useState("");
  const [touched, setTouched] = useState(false);

  const create = useAction(
    () =>
      api.webhooks.create({
        url: url.trim(),
        events,
        ...(secret.trim() ? { secret: secret.trim() } : {}),
      }),
    { invalidate: [keys.webhooks] },
  );

  const urlInvalid = !isHttpUrl(url.trim());
  const invalid = urlInvalid || events.length === 0;

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    setTouched(true);
    if (invalid) return;
    let created: Webhook;
    try {
      created = await create.mutateAsync(undefined);
    } catch {
      return;
    }
    onCreated(created);
    onClose();
  };

  return (
    <form onSubmit={submit} className="flex flex-col gap-4" noValidate>
      <Field
        label={t("webhooks.form.url")}
        hint={t("webhooks.form.urlHint")}
        error={touched && urlInvalid ? t("webhooks.form.urlInvalid") : undefined}
        required
      >
        {(control) => (
          <Input
            {...control}
            mono
            type="url"
            value={url}
            onChange={(e) => setUrl(e.target.value)}
            autoComplete="off"
            spellCheck={false}
          />
        )}
      </Field>
      <Field
        label={t("webhooks.form.events")}
        hint={t("webhooks.form.eventsHint")}
        error={touched && events.length === 0 ? t("webhooks.form.eventsHint") : undefined}
        required
      >
        {() => (
          <div className="flex flex-col gap-2">
            <div className="flex gap-3 text-[13px]">
              <button
                type="button"
                className="text-accent-text hover:underline"
                onClick={() => setEvents([...AUDIT_TYPES])}
              >
                {t("webhooks.form.selectAll")}
              </button>
              <button
                type="button"
                className="text-accent-text hover:underline"
                onClick={() => setEvents([])}
              >
                {t("webhooks.form.clear")}
              </button>
            </div>
            <CheckboxGroup
              columns={2}
              value={events}
              onChange={setEvents}
              options={AUDIT_TYPES.map((type) => ({
                value: type,
                label: t(`audit.type.${type}` as MessageKey),
              }))}
            />
          </div>
        )}
      </Field>
      <Field label={t("webhooks.form.secret")} hint={t("webhooks.form.secretHint")}>
        {(control) => (
          <div className="flex gap-2">
            <Input
              {...control}
              mono
              value={secret}
              onChange={(e) => setSecret(e.target.value)}
              autoComplete="off"
              spellCheck={false}
            />
            <Button onClick={() => setSecret(randomSecret())}>{t("webhooks.form.generate")}</Button>
          </div>
        )}
      </Field>
      <FormError message={create.error ? describe(create.error) : null} />
      <div className="flex justify-end gap-2">
        <Button onClick={onClose}>{t("action.cancel")}</Button>
        <Button type="submit" variant="primary" loading={create.isPending}>
          {t("action.create")}
        </Button>
      </div>
    </form>
  );
}
