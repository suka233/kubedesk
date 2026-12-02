import {
  type AgentToken,
  ALL_SCOPES,
  type CreatedAgentToken,
  type Scope,
} from "@kubedesk/api-client";
import { useQuery } from "@tanstack/react-query";
import { KeyRound, Plus, Trash2 } from "lucide-react";
import { type FormEvent, useMemo, useState } from "react";
import { useApi } from "../app/context";
import { useDescribeError } from "../app/errors";
import { deviceLabel, keys, useAction, useAllDevices } from "../app/queries";
import { type MessageKey, useI18n } from "../i18n";
import { Badge } from "../ui/badge";
import { Button, IconButton } from "../ui/button";
import { ConfirmDialog, Modal } from "../ui/dialog";
import { Checkbox, CheckboxGroup, Field, Input, SearchInput, Select } from "../ui/form";
import { PageHeader } from "../ui/layout";
import { SecretReveal } from "../ui/secret-reveal";
import { EmptyState, FormError } from "../ui/states";
import { type Column, DataTable } from "../ui/table";
import { useToast } from "../ui/toast";

const DAY_MS = 86_400_000;

export function AgentTokensPage() {
  const { t, formatDate, formatDateTime, formatRelative } = useI18n();
  const api = useApi();
  const toast = useToast();
  const tokens = useQuery({
    queryKey: keys.agentTokens,
    queryFn: async () => (await api.agentTokens.list()).items,
  });
  const [creating, setCreating] = useState(false);
  const [revealed, setRevealed] = useState<CreatedAgentToken | null>(null);
  const [deleting, setDeleting] = useState<AgentToken | null>(null);

  const remove = useAction((id: string) => api.agentTokens.remove(id), {
    invalidate: [keys.agentTokens],
  });

  const columns = useMemo<Array<Column<AgentToken>>>(
    () => [
      {
        id: "name",
        header: t("tokens.col.name"),
        sort: (a, b) => a.name.localeCompare(b.name),
        cell: (token) => <span className="font-medium text-fg">{token.name}</span>,
      },
      {
        id: "scopes",
        header: t("tokens.col.scopes"),
        cell: (token) => (
          <span className="flex flex-wrap gap-1">
            {token.scopes.map((scope) => (
              <Badge key={scope} mono tone={scope === "admin" ? "danger" : "neutral"}>
                {scope}
              </Badge>
            ))}
          </span>
        ),
      },
      {
        id: "devices",
        header: t("tokens.col.devices"),
        hideBelow: "md",
        cell: (token) =>
          token.device_ids.length === 0
            ? t("tokens.devices.all")
            : t("tokens.devices.some", { n: token.device_ids.length }),
      },
      {
        id: "expires",
        header: t("tokens.col.expires"),
        hideBelow: "sm",
        sort: (a, b) => (a.expires_at ?? "9999").localeCompare(b.expires_at ?? "9999"),
        cell: (token) =>
          !token.expires_at ? (
            <span className="text-muted">{t("tokens.expires.never")}</span>
          ) : new Date(token.expires_at).getTime() < Date.now() ? (
            <Badge tone="danger">{t("tokens.expires.expired")}</Badge>
          ) : (
            <time
              dateTime={token.expires_at}
              title={formatDateTime(token.expires_at)}
              className="whitespace-nowrap text-muted"
            >
              {formatDate(token.expires_at)}
            </time>
          ),
      },
      {
        id: "lastUsed",
        header: t("tokens.col.lastUsed"),
        hideBelow: "lg",
        sort: (a, b) => (a.last_used_at ?? "").localeCompare(b.last_used_at ?? ""),
        cell: (token) => (
          <span className="whitespace-nowrap text-muted">
            {token.last_used_at ? formatRelative(token.last_used_at) : t("common.never")}
          </span>
        ),
      },
      {
        id: "actions",
        header: <span className="sr-only">{t("common.actions")}</span>,
        align: "right",
        cell: (token) => (
          <IconButton
            size="sm"
            variant="danger-ghost"
            label={`${t("tokens.delete.action")}: ${token.name}`}
            onClick={() => setDeleting(token)}
            icon={<Trash2 className="size-4" aria-hidden />}
          />
        ),
      },
    ],
    [t, formatDate, formatDateTime, formatRelative],
  );

  return (
    <>
      <PageHeader
        title={t("tokens.title")}
        description={t("tokens.description")}
        actions={
          <Button
            variant="primary"
            icon={<Plus className="size-4" aria-hidden />}
            onClick={() => setCreating(true)}
          >
            {t("tokens.new")}
          </Button>
        }
      />
      <DataTable
        caption={t("tokens.title")}
        columns={columns}
        rows={tokens.data}
        rowKey={(token) => token.id}
        loading={tokens.isPending}
        error={tokens.isError ? tokens.error : undefined}
        onRetry={() => void tokens.refetch()}
        defaultSort={{ id: "name", direction: "asc" }}
        empty={
          <EmptyState
            icon={<KeyRound className="size-5" aria-hidden />}
            title={t("tokens.empty.title")}
            description={t("tokens.empty.body")}
            action={
              <Button variant="primary" onClick={() => setCreating(true)}>
                {t("tokens.new")}
              </Button>
            }
          />
        }
      />

      <Modal
        open={creating}
        onOpenChange={setCreating}
        title={t("tokens.form.title")}
        className="max-w-xl"
      >
        <TokenForm
          onClose={() => setCreating(false)}
          onCreated={(created) => {
            toast.success(t("tokens.created"));
            setRevealed(created);
          }}
        />
      </Modal>

      <SecretReveal
        open={revealed !== null}
        title={t("tokens.secret.title")}
        description={revealed ? t("tokens.secret.body", { name: revealed.name }) : ""}
        label={t("tokens.secret.label")}
        value={revealed?.token ?? ""}
        onDone={() => setRevealed(null)}
      />

      <ConfirmDialog
        open={deleting !== null}
        onOpenChange={(open) => !open && setDeleting(null)}
        title={t("tokens.delete.title")}
        description={deleting ? t("tokens.delete.body", { name: deleting.name }) : ""}
        confirmLabel={t("tokens.delete.action")}
        onConfirm={async () => {
          if (!deleting) return;
          await remove.mutateAsync(deleting.id);
          toast.success(t("tokens.deleted"));
        }}
      />
    </>
  );
}

function TokenForm({
  onClose,
  onCreated,
}: {
  onClose: () => void;
  onCreated: (token: CreatedAgentToken) => void;
}) {
  const { t } = useI18n();
  const api = useApi();
  const describe = useDescribeError();
  const devices = useAllDevices(5);
  const [name, setName] = useState("");
  const [scopes, setScopes] = useState<Scope[]>(["devices:read"]);
  const [limitDevices, setLimitDevices] = useState(false);
  const [deviceIds, setDeviceIds] = useState<string[]>([]);
  const [deviceFilter, setDeviceFilter] = useState("");
  const [expiry, setExpiry] = useState("90");

  const create = useAction(
    () =>
      api.agentTokens.create({
        name: name.trim(),
        scopes,
        device_ids: limitDevices ? deviceIds : [],
        expires_at:
          expiry === "never" ? null : new Date(Date.now() + Number(expiry) * DAY_MS).toISOString(),
      }),
    { invalidate: [keys.agentTokens] },
  );

  const visibleDevices = (devices.data?.items ?? []).filter((d) =>
    `${d.id} ${deviceLabel(d)} ${d.name}`.toLowerCase().includes(deviceFilter.trim().toLowerCase()),
  );
  const invalid = !name.trim() || scopes.length === 0 || (limitDevices && deviceIds.length === 0);

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    if (invalid) return;
    let created: CreatedAgentToken;
    try {
      created = await create.mutateAsync(undefined);
    } catch {
      return;
    }
    onCreated(created);
    onClose();
  };

  return (
    <form onSubmit={submit} className="flex flex-col gap-4">
      <Field label={t("tokens.form.name")} hint={t("tokens.form.nameHint")} required>
        {(control) => (
          <Input
            {...control}
            value={name}
            onChange={(e) => setName(e.target.value)}
            maxLength={60}
            required
          />
        )}
      </Field>
      <Field
        label={t("tokens.form.scopes")}
        hint={
          scopes.includes("admin") ? t("tokens.form.adminWarning") : t("tokens.form.scopesHint")
        }
        required
      >
        {() => (
          <CheckboxGroup
            columns={2}
            value={scopes}
            onChange={setScopes}
            options={ALL_SCOPES.map((scope) => ({
              value: scope,
              label: <span className="font-medium">{t(`scope.${scope}` as MessageKey)}</span>,
              description: (
                <>
                  <code className="text-[11px]">{scope}</code> ·{" "}
                  {t(`scope.${scope}.desc` as MessageKey)}
                </>
              ),
            }))}
          />
        )}
      </Field>
      <Field label={t("tokens.form.devices")}>
        {() => (
          <div className="flex flex-col gap-2">
            <Checkbox
              checked={!limitDevices}
              onChange={(v) => setLimitDevices(!v)}
              label={t("tokens.form.devicesAll")}
            />
            <Checkbox
              checked={limitDevices}
              onChange={setLimitDevices}
              label={t("tokens.form.devicesSome")}
            />
            {limitDevices ? (
              <div className="flex flex-col gap-2 rounded-md border border-line p-3">
                <SearchInput
                  label={t("tokens.form.devicesFilter")}
                  placeholder={t("tokens.form.devicesFilter")}
                  value={deviceFilter}
                  onChange={setDeviceFilter}
                />
                <div className="scroll-thin flex max-h-44 flex-col gap-2 overflow-y-auto pr-1">
                  {visibleDevices.length === 0 ? (
                    <p className="text-[13px] text-muted">{t("tokens.form.devicesNone")}</p>
                  ) : (
                    visibleDevices.map((d) => (
                      <Checkbox
                        key={d.id}
                        checked={deviceIds.includes(d.id)}
                        onChange={(v) =>
                          setDeviceIds(
                            v ? [...deviceIds, d.id] : deviceIds.filter((id) => id !== d.id),
                          )
                        }
                        label={
                          <span>
                            {deviceLabel(d)}{" "}
                            <span className="font-mono text-xs text-muted">{d.id}</span>
                          </span>
                        }
                      />
                    ))
                  )}
                </div>
              </div>
            ) : null}
          </div>
        )}
      </Field>
      <Field label={t("tokens.form.expiry")}>
        {(control) => (
          <Select {...control} value={expiry} onChange={(e) => setExpiry(e.target.value)}>
            <option value="30">{t("tokens.form.expiry30")}</option>
            <option value="90">{t("tokens.form.expiry90")}</option>
            <option value="365">{t("tokens.form.expiry365")}</option>
            <option value="never">{t("tokens.form.expiryNever")}</option>
          </Select>
        )}
      </Field>
      <FormError message={create.error ? describe(create.error) : null} />
      <div className="flex justify-end gap-2">
        <Button onClick={onClose}>{t("action.cancel")}</Button>
        <Button type="submit" variant="primary" loading={create.isPending} disabled={invalid}>
          {t("action.create")}
        </Button>
      </div>
    </form>
  );
}
