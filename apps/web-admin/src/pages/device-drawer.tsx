import { type Device, isApiError } from "@kubedesk/api-client";
import { useQuery } from "@tanstack/react-query";
import { Link, useRouter, useSearch } from "@tanstack/react-router";
import { Check, ExternalLink, PlugZap, Unlink } from "lucide-react";
import { type ReactNode, useState } from "react";
import { useApi } from "../app/context";
import { useDescribeError } from "../app/errors";
import { deviceLabel, keys, useAction, useGroups, useNameLookups, useUsers } from "../app/queries";
import { WEB_CLIENT_PATH } from "../config";
import { type MessageKey, useI18n } from "../i18n";
import { AUDIT_TONE, summarizeDetail } from "../lib/audit";
import { platformIcon, platformKey } from "../lib/platform";
import { Badge, PendingBadge, PresenceBadge } from "../ui/badge";
import { Button, buttonClass } from "../ui/button";
import { CopyButton, CopyField } from "../ui/copy";
import { ConfirmDialog, Drawer } from "../ui/dialog";
import { Field, Input, Select, TagInput } from "../ui/form";
import { Definition, DefinitionList, DrawerSection } from "../ui/layout";
import { EmptyState, ErrorState, FormError, Skeleton } from "../ui/states";
import { useToast } from "../ui/toast";
import { DeviceSessions } from "./device-sessions";

/**
 * A link that opens a device in the detail drawer on top of whichever page is showing. The device
 * goes into the address (`?id=`), so the link can be shared and survives a reload.
 *
 * `to="."` keeps the current page. Navigation that omits `to` drops the base path in the
 * router version used here, which is why every search-only navigation names its target.
 * `unsafeRelative="path"` resolves the dot against the address instead of the page that rendered
 * the link, so a page that is on its way out does not log a warning for each link it still shows.
 */
export function DeviceLink({
  id,
  className,
  onClick,
  children,
}: {
  id: string;
  className?: string;
  onClick?: () => void;
  children: ReactNode;
}) {
  return (
    <Link
      to="."
      unsafeRelative="path"
      search={(prev) => ({ ...prev, id })}
      className={className}
      onClick={onClick}
    >
      {children}
    </Link>
  );
}

/** Mounted once in the shell: shows the drawer for the device named in the address, if any. */
export function DeviceDrawerHost() {
  const { id } = useSearch({ from: "/_authed" });
  const router = useRouter();
  return (
    <DeviceDrawer
      deviceId={id}
      onClose={() =>
        void router.navigate({ to: ".", search: (prev) => ({ ...prev, id: undefined }) })
      }
    />
  );
}

/** Side panel for one device: facts, remote control, sessions, settings and the destructive actions. */
export function DeviceDrawer({
  deviceId,
  onClose,
}: {
  deviceId: string | undefined;
  onClose: () => void;
}) {
  const { t } = useI18n();
  const api = useApi();
  const query = useQuery({
    queryKey: [...keys.devices, "detail", deviceId],
    queryFn: () => api.devices.get(deviceId as string),
    enabled: deviceId !== undefined,
    retry: false,
  });
  const device = query.data;

  return (
    <Drawer
      open={deviceId !== undefined}
      onOpenChange={(open) => !open && onClose()}
      title={device ? deviceLabel(device) : (deviceId ?? "")}
      description={
        device ? (
          <span className="inline-flex flex-wrap items-center gap-x-3 gap-y-1">
            <span className="font-mono">{device.id}</span>
            <PresenceBadge
              online={device.online}
              label={device.online ? t("status.online") : t("status.offline")}
            />
            {device.pending_approval ? <PendingBadge label={t("devices.pending")} /> : null}
          </span>
        ) : undefined
      }
    >
      {query.isPending ? (
        <div className="flex flex-col gap-3 p-5" aria-busy>
          <span className="sr-only">{t("common.loading")}</span>
          <Skeleton className="h-5 w-40" />
          <Skeleton className="h-24 w-full" />
          <Skeleton className="h-32 w-full" />
        </div>
      ) : query.isError ? (
        isApiError(query.error) && query.error.status === 404 ? (
          <EmptyState title={t("devices.drawer.notFound")} />
        ) : (
          <ErrorState error={query.error} onRetry={() => void query.refetch()} />
        )
      ) : device ? (
        <DrawerBody device={device} onClose={onClose} />
      ) : null}
    </Drawer>
  );
}

function DrawerBody({ device, onClose }: { device: Device; onClose: () => void }) {
  const { t, formatDateTime, formatRelative, formatBytes } = useI18n();
  const api = useApi();
  const toast = useToast();

  const recent = useQuery({
    queryKey: [...keys.audit, "device", device.id],
    queryFn: () => api.audit.list({ device_id: device.id, limit: 5 }),
  });

  const [confirm, setConfirm] = useState<"disconnect" | "unbind" | null>(null);
  const disconnect = useAction(() => api.devices.disconnect(device.id), {
    invalidate: [keys.sessions, keys.audit],
  });
  const unbind = useAction(() => api.devices.unbind(device.id), {
    invalidate: [keys.devices, keys.groups, keys.tags, keys.audit],
  });

  return (
    <>
      {device.pending_approval ? <ApprovalNotice device={device} /> : null}
      <RemoteControl device={device} />
      <Details device={device} />
      <DeviceSessions device={device} />

      <DrawerSection title={t("devices.drawer.settings")}>
        <DeviceForm
          key={`${device.id}:${device.alias}:${device.group_id}:${device.owner?.id}:${device.tags.join("|")}`}
          device={device}
        />
      </DrawerSection>

      <DrawerSection title={t("audit.recent")}>
        {recent.isPending ? (
          <Skeleton className="h-20 w-full" />
        ) : recent.isError ? (
          <ErrorState error={recent.error} onRetry={() => void recent.refetch()} className="py-6" />
        ) : recent.data.items.length === 0 ? (
          <p className="text-[13px] text-muted">{t("audit.recentEmpty")}</p>
        ) : (
          <>
            <ul className="m-0 flex list-none flex-col gap-2.5 p-0">
              {recent.data.items.map((event) => (
                <li key={event.id} className="flex items-start gap-3 text-[13px]">
                  <Badge tone={AUDIT_TONE[event.type]} className="mt-0.5 shrink-0">
                    {t(`audit.type.${event.type}` as MessageKey)}
                  </Badge>
                  <div className="min-w-0">
                    <p
                      className="truncate text-muted"
                      title={summarizeDetail(event.detail, formatBytes)}
                    >
                      {summarizeDetail(event.detail, formatBytes)}
                    </p>
                    <p className="text-xs text-faint" title={formatDateTime(event.at)}>
                      {formatRelative(event.at)}
                    </p>
                  </div>
                </li>
              ))}
            </ul>
            <Link
              to="/audit"
              search={{ device: device.id }}
              className="mt-3 inline-block text-[13px] font-medium text-accent-text hover:underline"
            >
              {t("audit.viewAll")}
            </Link>
          </>
        )}
      </DrawerSection>

      <DrawerSection title={t("devices.drawer.danger")}>
        <div className="flex flex-col gap-4">
          <div className="flex flex-wrap items-center justify-between gap-x-4 gap-y-2">
            <p className="min-w-0 flex-1 basis-48 text-[13px] text-muted">
              {t("devices.disconnect.hint")}
            </p>
            <Button
              icon={<PlugZap className="size-4" aria-hidden />}
              onClick={() => setConfirm("disconnect")}
            >
              {t("devices.disconnect.action")}
            </Button>
          </div>
          <div className="flex flex-wrap items-center justify-between gap-x-4 gap-y-2">
            <p className="min-w-0 flex-1 basis-48 text-[13px] text-muted">
              {t("devices.unbind.hint")}
            </p>
            <Button
              variant="danger"
              icon={<Unlink className="size-4" aria-hidden />}
              onClick={() => setConfirm("unbind")}
            >
              {t("devices.unbind.action")}
            </Button>
          </div>
        </div>
      </DrawerSection>

      <ConfirmDialog
        open={confirm === "disconnect"}
        onOpenChange={(open) => !open && setConfirm(null)}
        title={t("devices.disconnect.title")}
        description={t("devices.disconnect.body", { name: deviceLabel(device) })}
        confirmLabel={t("devices.disconnect.action")}
        onConfirm={async () => {
          await disconnect.mutateAsync(undefined);
          toast.success(t("devices.disconnect.done"));
        }}
      />
      <ConfirmDialog
        open={confirm === "unbind"}
        onOpenChange={(open) => !open && setConfirm(null)}
        title={t("devices.unbind.title")}
        description={t("devices.unbind.body", { name: deviceLabel(device) })}
        confirmLabel={t("devices.unbind.action")}
        confirmText={device.id}
        onConfirm={async () => {
          await unbind.mutateAsync(undefined);
          toast.success(t("devices.unbind.done"));
          onClose();
        }}
      />
    </>
  );
}

/** Shown while the device waits for an administrator; approving refreshes the list and this panel. */
function ApprovalNotice({ device }: { device: Device }) {
  const { t } = useI18n();
  const api = useApi();
  const describe = useDescribeError();
  const approve = useAction(() => api.approveDevice(device.id), {
    invalidate: [keys.devices, keys.audit],
    success: t("devices.approve.done", { name: deviceLabel(device) }),
  });

  return (
    <section
      aria-labelledby="device-approval-title"
      className="border-b border-line bg-warning-soft px-5 py-4"
    >
      <h3 id="device-approval-title" className="text-sm font-semibold text-warning">
        {t("devices.approve.title")}
      </h3>
      <p className="mt-1 text-[13px] text-fg">{t("devices.approve.body")}</p>
      <div className="mt-3 flex flex-wrap items-center gap-x-4 gap-y-2">
        <Button
          variant="primary"
          icon={<Check className="size-4" aria-hidden />}
          loading={approve.isPending}
          onClick={() => approve.mutate(undefined)}
        >
          {t("devices.approve.action")}
        </Button>
        <FormError message={approve.error ? describe(approve.error) : null} />
      </div>
    </section>
  );
}

/**
 * Opens the web client for this device in a new tab. It does not bypass anything: the web client
 * still asks for the device password, or waits for the person at the device to approve.
 */
function RemoteControl({ device }: { device: Device }) {
  const { t } = useI18n();
  const href = `${WEB_CLIENT_PATH}?peer=${encodeURIComponent(device.id)}`;
  return (
    <DrawerSection title={t("devices.drawer.remote")}>
      <div className="flex flex-wrap items-center gap-x-4 gap-y-3">
        <a href={href} target="_blank" rel="noopener noreferrer" className={buttonClass("primary")}>
          <ExternalLink className="size-4" aria-hidden />
          {t("devices.remote.action")}
          <span className="sr-only">{t("devices.remote.newTab")}</span>
        </a>
        <p className="min-w-0 flex-1 basis-52 text-[13px] text-muted">{t("devices.remote.note")}</p>
      </div>
      {device.online ? null : (
        <p className="mt-3 text-[13px] text-warning">{t("devices.remote.offline")}</p>
      )}
    </DrawerSection>
  );
}

function Details({ device }: { device: Device }) {
  const { t, formatDateTime, formatRelative } = useI18n();
  const lookups = useNameLookups();
  const platform = platformKey(device.platform);
  const group = lookups.group(device.group_id)?.name;

  return (
    <DrawerSection title={t("devices.drawer.details")}>
      <DefinitionList>
        <Definition term={t("devices.field.id")}>
          <span className="flex h-5 items-center gap-1">
            <span className="font-mono text-[13px]">{device.id}</span>
            <CopyButton value={device.id} label={`${t("action.copy")} ${t("devices.field.id")}`} />
          </span>
        </Definition>
        <Definition term={t("devices.field.status")}>
          <PresenceBadge
            online={device.online}
            label={device.online ? t("status.online") : t("status.offline")}
          />
        </Definition>
        <Definition term={t("devices.field.lastSeen")}>
          {device.online
            ? t("devices.onlineNow")
            : `${formatRelative(device.last_seen_at)} · ${formatDateTime(device.last_seen_at)}`}
        </Definition>
        <Definition term={t("devices.field.name")}>{device.name}</Definition>
        <Definition term={t("devices.field.platform")}>
          <span className="inline-flex items-center gap-2">
            {platformIcon(device.platform)}
            {platform ? t(platform) : device.platform}
          </span>
        </Definition>
        <Definition term={t("devices.field.os")}>{device.os_version}</Definition>
        <Definition term={t("devices.field.app")}>{device.app_version}</Definition>
        <Definition term={t("devices.field.owner")}>
          {device.owner?.username ?? <span className="text-faint">{t("devices.noOwner")}</span>}
        </Definition>
        <Definition term={t("devices.field.group")}>
          {group ?? <span className="text-faint">{t("devices.noGroup")}</span>}
        </Definition>
        <Definition term={t("devices.field.registered")}>
          {formatDateTime(device.created_at)}
        </Definition>
        <Definition term={t("devices.field.fingerprint")}>
          <CopyField label={t("devices.field.fingerprint")} value={device.fingerprint} />
        </Definition>
      </DefinitionList>
    </DrawerSection>
  );
}

function DeviceForm({ device }: { device: Device }) {
  const { t } = useI18n();
  const api = useApi();
  const describe = useDescribeError();
  const groups = useGroups();
  const users = useUsers();
  const lookups = useNameLookups();

  const [alias, setAlias] = useState(device.alias ?? "");
  const [groupId, setGroupId] = useState(device.group_id ?? "");
  const [ownerId, setOwnerId] = useState(device.owner?.id ?? "");
  const [tags, setTags] = useState(device.tags);
  const [confirming, setConfirming] = useState(false);

  const save = useAction(
    () =>
      api.devices.update(device.id, {
        alias: alias.trim() || null,
        group_id: groupId || null,
        owner_id: ownerId || null,
        tags,
      }),
    { invalidate: [keys.devices, keys.groups, keys.tags], success: t("devices.saved") },
  );

  const groupChanged = groupId !== (device.group_id ?? "");
  const ownerChanged = ownerId !== (device.owner?.id ?? "");
  const dirty =
    alias.trim() !== (device.alias ?? "") ||
    groupChanged ||
    ownerChanged ||
    tags.join("\n") !== device.tags.join("\n");

  const groupName = (id: string) => (id ? (lookups.group(id)?.name ?? id) : t("devices.noGroup"));
  const ownerName = (id: string) => {
    const user = users.data?.find((u) => u.id === id);
    return id ? ((user?.display_name || user?.username) ?? id) : t("devices.noOwner");
  };

  return (
    <>
      <form
        className="flex flex-col gap-4"
        onSubmit={(event) => {
          event.preventDefault();
          // Moving a device between groups or owners changes which policy and which person apply
          // to it, so that part asks first. Alias and tags are saved straight away.
          if (groupChanged || ownerChanged) setConfirming(true);
          else save.mutate(undefined);
        }}
      >
        <Field label={t("devices.field.alias")} hint={t("devices.field.aliasHint")}>
          {(control) => (
            <Input
              {...control}
              value={alias}
              onChange={(e) => setAlias(e.target.value)}
              placeholder={device.name}
              maxLength={80}
            />
          )}
        </Field>
        <div className="grid grid-cols-1 gap-4 sm:grid-cols-2">
          <Field label={t("devices.field.group")}>
            {(control) => (
              <Select {...control} value={groupId} onChange={(e) => setGroupId(e.target.value)}>
                <option value="">{t("devices.noGroup")}</option>
                {groups.data?.map((g) => (
                  <option key={g.id} value={g.id}>
                    {g.name}
                  </option>
                ))}
              </Select>
            )}
          </Field>
          <Field label={t("devices.field.owner")}>
            {(control) => (
              <Select {...control} value={ownerId} onChange={(e) => setOwnerId(e.target.value)}>
                <option value="">{t("devices.noOwner")}</option>
                {users.data?.map((u) => (
                  <option key={u.id} value={u.id}>
                    {u.display_name || u.username}
                  </option>
                ))}
              </Select>
            )}
          </Field>
        </div>
        <Field label={t("devices.field.tags")} hint={t("devices.field.tagsHint")}>
          {(control) => (
            <TagInput
              {...control}
              value={tags}
              onChange={setTags}
              placeholder={t("devices.field.tagsPlaceholder")}
              removeLabel={(tag) => t("devices.removeTag", { tag })}
            />
          )}
        </Field>
        <FormError message={save.error && !confirming ? describe(save.error) : null} />
        <div className="flex justify-end gap-2">
          <Button
            disabled={!dirty || save.isPending}
            onClick={() => {
              setAlias(device.alias ?? "");
              setGroupId(device.group_id ?? "");
              setOwnerId(device.owner?.id ?? "");
              setTags(device.tags);
              save.reset();
            }}
          >
            {t("action.discard")}
          </Button>
          <Button type="submit" variant="primary" disabled={!dirty} loading={save.isPending}>
            {t("action.saveChanges")}
          </Button>
        </div>
      </form>

      <ConfirmDialog
        open={confirming}
        onOpenChange={setConfirming}
        tone="primary"
        title={t("devices.confirm.title")}
        description={
          <div className="flex flex-col gap-2">
            <p>{t("devices.confirm.body")}</p>
            <ul className="m-0 flex list-none flex-col gap-1 rounded-md bg-surface-2 p-3 text-fg">
              {groupChanged ? (
                <li>
                  {t("devices.confirm.group", {
                    from: groupName(device.group_id ?? ""),
                    to: groupName(groupId),
                  })}
                </li>
              ) : null}
              {ownerChanged ? (
                <li>
                  {t("devices.confirm.owner", {
                    from: ownerName(device.owner?.id ?? ""),
                    to: ownerName(ownerId),
                  })}
                </li>
              ) : null}
            </ul>
            {groupChanged ? <p>{t("devices.confirm.groupHint")}</p> : null}
          </div>
        }
        confirmLabel={t("devices.confirm.action")}
        onConfirm={async () => {
          await save.mutateAsync(undefined);
        }}
      />
    </>
  );
}
