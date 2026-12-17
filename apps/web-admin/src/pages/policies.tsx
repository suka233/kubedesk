import {
  type ApiClient,
  isApiError,
  NEARBY_PERMISSION_KEYS,
  PERMISSION_KEYS,
  type PermissionKey,
  type Policy,
  type RecordingMode,
} from "@kubedesk/api-client";
import { useQueries, useQuery } from "@tanstack/react-query";
import { getRouteApi } from "@tanstack/react-router";
import { Globe2, Layers } from "lucide-react";
import { type ReactNode, useState } from "react";
import { useApi } from "../app/context";
import { useDescribeError } from "../app/errors";
import { keys, useAction, useGroups } from "../app/queries";
import { type MessageKey, useI18n } from "../i18n";
import { cx } from "../lib/cx";
import { Badge } from "../ui/badge";
import { Button } from "../ui/button";
import { Field, Input, Select, Switch } from "../ui/form";
import { Card, CardBody, CardHeader, PageHeader } from "../ui/layout";
import { ErrorState, FormError, Skeleton } from "../ui/states";
import { useToast } from "../ui/toast";

const route = getRouteApi("/_authed/policies");
const GLOBAL = "global";

/** Query options for a group's policy: null when the group has no override (the server answers 404). */
function groupPolicyQuery(api: ApiClient, groupId: string) {
  return {
    queryKey: [...keys.policies, "group", groupId],
    queryFn: async (): Promise<Policy | null> => {
      try {
        return await api.policies.getGroup(groupId);
      } catch (error) {
        if (isApiError(error) && error.status === 404) return null;
        throw error;
      }
    },
    retry: false,
  };
}

function countDifferences(a: Policy, b: Policy): number {
  let n = 0;
  if (a.allow_password_auth !== b.allow_password_auth) n++;
  if (a.require_approval !== b.require_approval) n++;
  if (a.allow_unattended !== b.allow_unattended) n++;
  if (a.fraud_warnings !== b.fraud_warnings) n++;
  if (a.idle_disconnect_minutes !== b.idle_disconnect_minutes) n++;
  if (a.recording !== b.recording) n++;
  for (const key of [...PERMISSION_KEYS, ...NEARBY_PERMISSION_KEYS])
    if (a.permissions[key] !== b.permissions[key]) n++;
  return n;
}

export function PoliciesPage() {
  const { t } = useI18n();
  const api = useApi();
  const search = route.useSearch();
  const navigate = route.useNavigate();
  const groups = useGroups();

  const scope =
    search.scope && groups.data?.some((g) => g.id === search.scope) ? search.scope : GLOBAL;
  const group = groups.data?.find((g) => g.id === scope) ?? null;

  const globalPolicy = useQuery({
    queryKey: [...keys.policies, GLOBAL],
    queryFn: () => api.policies.getGlobal(),
  });

  const overrideQueries = useQueries({
    queries: (groups.data ?? []).map((g) => groupPolicyQuery(api, g.id)),
  });
  const hasOverride = (index: number) => overrideQueries[index]?.data != null;

  return (
    <>
      <PageHeader title={t("policies.title")} description={t("policies.description")} />
      <div className="grid grid-cols-[minmax(0,1fr)] items-start gap-4 lg:grid-cols-[16rem_minmax(0,1fr)]">
        <nav aria-label={t("policies.scopes")}>
          <ul className="m-0 flex list-none flex-col gap-1 rounded-lg border border-line bg-surface p-1.5 shadow-card">
            <ScopeButton
              active={scope === GLOBAL}
              icon={<Globe2 className="size-4" aria-hidden />}
              title={t("policies.scope.global")}
              hint={t("policies.scope.globalHint")}
              onClick={() => void navigate({ to: "/policies", search: {}, replace: true })}
            />
            {groups.isPending ? (
              <li className="p-2">
                <Skeleton className="h-10" />
              </li>
            ) : (
              groups.data?.map((g, index) => (
                <ScopeButton
                  key={g.id}
                  active={scope === g.id}
                  icon={<Layers className="size-4" aria-hidden />}
                  title={g.name}
                  hint={t("policies.scope.groupHint", { n: g.device_count })}
                  badge={
                    overrideQueries[index]?.isPending ? null : hasOverride(index) ? (
                      <Badge tone="accent">{t("policies.scope.override")}</Badge>
                    ) : (
                      <span className="text-[11px] text-faint">{t("policies.scope.inherits")}</span>
                    )
                  }
                  onClick={() =>
                    void navigate({ to: "/policies", search: { scope: g.id }, replace: true })
                  }
                />
              ))
            )}
          </ul>
        </nav>

        <div className="min-w-0">
          {globalPolicy.isPending ? (
            <Card>
              <CardBody className="flex flex-col gap-4">
                <Skeleton className="h-6 w-48" />
                <Skeleton className="h-24" />
                <Skeleton className="h-64" />
              </CardBody>
            </Card>
          ) : globalPolicy.isError ? (
            <Card>
              <ErrorState error={globalPolicy.error} onRetry={() => void globalPolicy.refetch()} />
            </Card>
          ) : group ? (
            <GroupPolicy
              key={group.id}
              groupId={group.id}
              groupName={group.name}
              global={globalPolicy.data}
            />
          ) : (
            <PolicyEditor
              key={`global:${JSON.stringify(globalPolicy.data)}`}
              title={t("policies.scope.global")}
              base={globalPolicy.data}
              save={(policy) => api.policies.putGlobal(policy)}
            />
          )}
        </div>
      </div>
    </>
  );
}

function ScopeButton({
  active,
  icon,
  title,
  hint,
  badge,
  onClick,
}: {
  active: boolean;
  icon: ReactNode;
  title: string;
  hint: string;
  badge?: ReactNode;
  onClick: () => void;
}) {
  return (
    <li>
      <button
        type="button"
        aria-current={active ? "true" : undefined}
        onClick={onClick}
        className={cx(
          "flex w-full items-start gap-2.5 rounded-md px-3 py-2 text-left transition-colors",
          active ? "bg-accent-soft" : "hover:bg-surface-2",
        )}
      >
        <span className={cx("mt-0.5", active ? "text-accent-text" : "text-faint")}>{icon}</span>
        <span className="min-w-0 flex-1">
          <span
            className={cx(
              "block truncate text-sm font-medium",
              active ? "text-accent-text" : "text-fg",
            )}
          >
            {title}
          </span>
          <span className="flex items-center justify-between gap-2 text-xs text-muted">
            <span className="truncate">{hint}</span>
            {badge}
          </span>
        </span>
      </button>
    </li>
  );
}

function GroupPolicy({
  groupId,
  groupName,
  global,
}: {
  groupId: string;
  groupName: string;
  global: Policy;
}) {
  const { t } = useI18n();
  const api = useApi();
  const toast = useToast();
  const query = useQuery(groupPolicyQuery(api, groupId));
  const [creating, setCreating] = useState(false);

  const reset = useAction(() => api.policies.deleteGroup(groupId), {
    invalidate: [keys.policies],
    success: t("policies.override.resetDone"),
  });

  if (query.isPending) {
    return (
      <Card>
        <CardBody>
          <Skeleton className="h-64" />
        </CardBody>
      </Card>
    );
  }
  if (query.isError) {
    return (
      <Card>
        <ErrorState error={query.error} onRetry={() => void query.refetch()} />
      </Card>
    );
  }

  const override = query.data;
  if (!override && !creating) {
    return (
      <Card>
        <div className="flex flex-col items-center px-6 py-14 text-center">
          <div className="mb-3 grid size-11 place-items-center rounded-full bg-surface-2 text-faint">
            <Layers className="size-5" aria-hidden />
          </div>
          <p className="text-sm font-semibold">{t("policies.inherit.title")}</p>
          <p className="mt-1 max-w-sm text-[13px] text-muted">
            {t("policies.inherit.body", { name: groupName })}
          </p>
          <Button className="mt-4" variant="primary" onClick={() => setCreating(true)}>
            {t("policies.inherit.action")}
          </Button>
        </div>
      </Card>
    );
  }

  const base = override ?? global;
  const differences = countDifferences(base, global);
  return (
    <PolicyEditor
      key={`${groupId}:${JSON.stringify(override)}`}
      title={groupName}
      base={base}
      global={global}
      isNew={!override}
      banner={
        override
          ? differences > 0
            ? t("policies.override.banner", { n: differences })
            : t("policies.override.same")
          : t("policies.override.new")
      }
      headerActions={
        override ? (
          <Button
            size="sm"
            title={t("policies.override.resetNote")}
            loading={reset.isPending}
            onClick={() => reset.mutate(undefined)}
          >
            {t("policies.override.reset")}
          </Button>
        ) : (
          <Button size="sm" onClick={() => setCreating(false)}>
            {t("action.cancel")}
          </Button>
        )
      }
      save={async (policy) => {
        const saved = await api.policies.putGroup(groupId, policy);
        setCreating(false);
        return saved;
      }}
      onSaved={() => toast.success(t("policies.saved"))}
    />
  );
}

function PolicyEditor({
  title,
  base,
  global,
  isNew = false,
  banner,
  headerActions,
  save,
  onSaved,
}: {
  title: string;
  base: Policy;
  /** When given, rows that differ from it are flagged. */
  global?: Policy;
  isNew?: boolean;
  banner?: string;
  headerActions?: ReactNode;
  save: (policy: Policy) => Promise<Policy>;
  onSaved?: () => void;
}) {
  const { t } = useI18n();
  const describe = useDescribeError();
  const toast = useToast();
  const [draft, setDraft] = useState<Policy>(base);

  const mutation = useAction(save, {
    invalidate: [keys.policies, keys.audit],
  });

  const dirty = JSON.stringify(draft) !== JSON.stringify(base);
  const set = (patch: Partial<Policy>) => setDraft((current) => ({ ...current, ...patch }));
  const setPermission = (key: PermissionKey, value: boolean) =>
    setDraft((current) => ({ ...current, permissions: { ...current.permissions, [key]: value } }));
  const differs = (isDifferent: boolean) =>
    global && isDifferent ? <Badge tone="accent">{t("policies.differs")}</Badge> : undefined;

  const submit = async () => {
    try {
      await mutation.mutateAsync(draft);
    } catch {
      return;
    }
    (onSaved ?? (() => toast.success(t("policies.saved"))))();
  };

  return (
    <form
      onSubmit={(event) => {
        event.preventDefault();
        void submit();
      }}
      className="flex flex-col gap-4 pb-20"
    >
      <Card>
        <CardHeader title={title} description={banner} actions={headerActions} />
        <CardBody className="flex flex-col gap-5">
          <SectionTitle
            title={t("policies.section.access")}
            hint={t("policies.section.accessHint")}
          />
          <Switch
            checked={draft.allow_password_auth}
            onChange={(v) => set({ allow_password_auth: v })}
            label={t("policies.access.password")}
            description={t("policies.access.password.desc")}
            badge={differs(global?.allow_password_auth !== draft.allow_password_auth)}
          />
          <Switch
            checked={draft.require_approval}
            onChange={(v) => set({ require_approval: v })}
            label={t("policies.access.approval")}
            description={t("policies.access.approval.desc")}
            badge={differs(global?.require_approval !== draft.require_approval)}
          />
          <Switch
            checked={draft.allow_unattended}
            onChange={(v) => set({ allow_unattended: v })}
            label={t("policies.access.unattended")}
            description={t("policies.access.unattended.desc")}
            badge={differs(global?.allow_unattended !== draft.allow_unattended)}
          />
          <Switch
            checked={draft.fraud_warnings}
            onChange={(v) => set({ fraud_warnings: v })}
            label={t("policies.access.fraud")}
            description={t("policies.access.fraud.desc")}
            badge={differs(global?.fraud_warnings !== draft.fraud_warnings)}
          />
        </CardBody>
      </Card>

      <Card>
        <CardHeader
          title={t("policies.section.permissions")}
          description={t("policies.section.permissionsHint")}
        />
        <CardBody className="grid grid-cols-1 gap-x-10 gap-y-5 md:grid-cols-2">
          {PERMISSION_KEYS.map((key) => (
            <Switch
              key={key}
              checked={draft.permissions[key]}
              onChange={(v) => setPermission(key, v)}
              label={t(`policies.perm.${key}` as MessageKey)}
              description={t(`policies.perm.${key}.desc` as MessageKey)}
              badge={differs(
                global !== undefined && global.permissions[key] !== draft.permissions[key],
              )}
            />
          ))}
        </CardBody>
      </Card>

      <Card>
        <CardHeader
          title={t("policies.section.nearby")}
          description={t("policies.section.nearbyHint")}
        />
        <CardBody className="grid grid-cols-1 gap-x-10 gap-y-5 md:grid-cols-2">
          {NEARBY_PERMISSION_KEYS.map((key) => (
            <Switch
              key={key}
              checked={draft.permissions[key]}
              onChange={(v) => setPermission(key, v)}
              label={t(`policies.perm.${key}` as MessageKey)}
              description={t(`policies.perm.${key}.desc` as MessageKey)}
              badge={differs(
                global !== undefined && global.permissions[key] !== draft.permissions[key],
              )}
            />
          ))}
        </CardBody>
      </Card>

      <Card>
        <CardHeader title={t("policies.section.limits")} />
        <CardBody className="grid grid-cols-1 gap-5 md:grid-cols-2">
          <Field
            label={
              <span className="inline-flex items-center gap-2">
                {t("policies.idle")}
                {differs(
                  global !== undefined &&
                    global.idle_disconnect_minutes !== draft.idle_disconnect_minutes,
                )}
              </span>
            }
            hint={t("policies.idle.hint")}
          >
            {(control) => (
              <div className="flex items-center gap-2">
                <Input
                  {...control}
                  type="number"
                  min={0}
                  max={1440}
                  step={1}
                  inputMode="numeric"
                  className="w-28"
                  value={draft.idle_disconnect_minutes}
                  onChange={(e) =>
                    set({
                      idle_disconnect_minutes: Math.max(0, Math.floor(Number(e.target.value) || 0)),
                    })
                  }
                />
                <span className="text-sm text-muted">{t("policies.idle.unit")}</span>
              </div>
            )}
          </Field>
          <Field
            label={
              <span className="inline-flex items-center gap-2">
                {t("policies.recording")}
                {differs(global !== undefined && global.recording !== draft.recording)}
              </span>
            }
            hint={t(`policies.recording.${draft.recording}.desc` as MessageKey)}
          >
            {(control) => (
              <Select
                {...control}
                value={draft.recording}
                onChange={(e) => set({ recording: e.target.value as RecordingMode })}
              >
                <option value="off">{t("policies.recording.off")}</option>
                <option value="ask">{t("policies.recording.ask")}</option>
                <option value="always">{t("policies.recording.always")}</option>
              </Select>
            )}
          </Field>
        </CardBody>
      </Card>

      <FormError message={mutation.error ? describe(mutation.error) : null} />

      {dirty || isNew ? (
        <div className="fixed inset-x-0 bottom-0 z-20 border-t border-line bg-surface/95 px-4 py-3 shadow-pop backdrop-blur lg:left-60">
          <div className="mx-auto flex max-w-[84rem] items-center justify-between gap-3 sm:px-4 lg:px-4">
            <p className="text-[13px] font-medium text-fg">
              {dirty ? t("policies.unsaved") : t("policies.override.new")}
            </p>
            <div className="flex gap-2">
              <Button onClick={() => setDraft(base)} disabled={!dirty || mutation.isPending}>
                {t("action.discard")}
              </Button>
              <Button type="submit" variant="primary" loading={mutation.isPending}>
                {t("action.save")}
              </Button>
            </div>
          </div>
        </div>
      ) : null}
    </form>
  );
}

function SectionTitle({ title, hint }: { title: string; hint: string }) {
  return (
    <div>
      <h3 className="text-sm font-semibold text-fg">{title}</h3>
      <p className="text-[13px] text-muted">{hint}</p>
    </div>
  );
}
