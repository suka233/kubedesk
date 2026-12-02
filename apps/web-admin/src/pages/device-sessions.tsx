import { type AuditEvent, collectAll, type Device, type Session } from "@kubedesk/api-client";
import { useQuery } from "@tanstack/react-query";
import { Link } from "@tanstack/react-router";
import { useId, useState } from "react";
import { useApi } from "../app/context";
import { deviceLabel, keys, useAction, useNameLookups } from "../app/queries";
import { type MessageKey, useI18n } from "../i18n";
import { Badge } from "../ui/badge";
import { Button } from "../ui/button";
import { ConfirmDialog } from "../ui/dialog";
import { DrawerSection } from "../ui/layout";
import { ErrorState, Skeleton } from "../ui/states";
import { useToast } from "../ui/toast";

const LIVE_REFRESH_MS = 10_000;
const RECENT_LIMIT = 5;

function PathBadge({ path }: { path: unknown }) {
  const { t } = useI18n();
  if (path !== "direct" && path !== "relay") return null;
  return (
    <Badge tone={path === "direct" ? "success" : "warning"}>
      {t(`sessions.path.${path}` as MessageKey)}
    </Badge>
  );
}

/**
 * Sessions of one device. The sessions API cannot filter by device, so live sessions (few, and
 * always complete) come from it, while the recent ones come from the audit log, which can.
 */
export function DeviceSessions({ device }: { device: Device }) {
  const { t, formatRelative, formatDateTime, formatBytes } = useI18n();
  const api = useApi();
  const toast = useToast();
  const lookups = useNameLookups();
  const [ending, setEnding] = useState<Session | null>(null);
  const liveTitle = useId();
  const recentTitle = useId();

  const live = useQuery({
    queryKey: [...keys.sessions, "device", device.id, "live"],
    queryFn: async () => {
      const all = await collectAll(
        (cursor) => api.sessions.list({ active: true, limit: 200, cursor }),
        3,
      );
      return all.items.filter((s) => s.device_id === device.id);
    },
    refetchInterval: LIVE_REFRESH_MS,
  });
  const started = useQuery({
    queryKey: [...keys.audit, "device", device.id, "session-starts"],
    queryFn: () =>
      api.audit.list({ device_id: device.id, type: "session_start", limit: RECENT_LIMIT + 5 }),
  });

  const terminate = useAction((id: string) => api.sessions.terminate(id), {
    invalidate: [keys.sessions, keys.audit],
  });

  const controller = (s: Session) =>
    s.controller.user?.username ??
    (s.controller.device_id
      ? t("sessions.controller.device", { id: s.controller.device_id })
      : "?");

  const liveIds = new Set((live.data ?? []).map((s) => s.id));
  const recent = (started.data?.items ?? [])
    .filter((event) => !liveIds.has(String(event.detail.session_id ?? "")))
    .slice(0, RECENT_LIMIT);

  const actorLabel = ({ user_id, device_id, agent_token_id }: AuditEvent["actor"]): string => {
    if (user_id) return lookups.user(user_id)?.username ?? user_id;
    if (device_id) return t("audit.actor.device", { id: device_id });
    if (agent_token_id) return t("audit.actor.agent", { id: agent_token_id });
    return t("audit.actor.system");
  };

  return (
    <DrawerSection title={t("devices.drawer.sessions")}>
      <div className="flex flex-col gap-5">
        <div>
          <h4 id={liveTitle} className="mb-2 text-[13px] font-medium text-fg">
            {t("devices.sessions.live")}
          </h4>
          {live.isPending ? (
            <Skeleton className="h-12 w-full" />
          ) : live.isError ? (
            <ErrorState error={live.error} onRetry={() => void live.refetch()} className="py-6" />
          ) : live.data.length === 0 ? (
            <p className="text-[13px] text-muted">{t("devices.sessions.liveNone")}</p>
          ) : (
            <ul aria-labelledby={liveTitle} className="m-0 flex list-none flex-col gap-2 p-0">
              {live.data.map((session) => (
                <li
                  key={session.id}
                  className="flex flex-wrap items-center justify-between gap-x-3 gap-y-2 rounded-md border border-line bg-surface-2/50 px-3 py-2.5"
                >
                  <div className="min-w-0">
                    <p className="flex flex-wrap items-center gap-x-2 gap-y-1 text-sm font-medium text-fg">
                      <span className="truncate">{controller(session)}</span>
                      <Badge tone="accent">{t("devices.sessions.liveBadge")}</Badge>
                      <PathBadge path={session.path} />
                    </p>
                    <p className="mt-0.5 text-xs text-muted">
                      <time
                        dateTime={session.started_at}
                        title={formatDateTime(session.started_at)}
                      >
                        {formatRelative(session.started_at)}
                      </time>
                      {" · "}
                      {formatBytes(session.bytes)}
                    </p>
                  </div>
                  <Button size="sm" variant="danger-ghost" onClick={() => setEnding(session)}>
                    {t("sessions.terminate")}
                  </Button>
                </li>
              ))}
            </ul>
          )}
        </div>

        <div>
          <h4 id={recentTitle} className="mb-2 text-[13px] font-medium text-fg">
            {t("devices.sessions.recent")}
          </h4>
          {started.isPending ? (
            <Skeleton className="h-16 w-full" />
          ) : started.isError ? (
            <ErrorState
              error={started.error}
              onRetry={() => void started.refetch()}
              className="py-6"
            />
          ) : recent.length === 0 ? (
            <p className="text-[13px] text-muted">{t("devices.sessions.recentEmpty")}</p>
          ) : (
            <>
              <ul aria-labelledby={recentTitle} className="m-0 flex list-none flex-col gap-2.5 p-0">
                {recent.map((event) => (
                  <li
                    key={event.id}
                    className="flex flex-wrap items-center justify-between gap-x-3 gap-y-1 text-[13px]"
                  >
                    <span className="min-w-0 truncate text-fg">{actorLabel(event.actor)}</span>
                    <span className="flex items-center gap-2">
                      <PathBadge path={event.detail.path} />
                      <time
                        dateTime={event.at}
                        title={formatDateTime(event.at)}
                        className="text-xs text-faint"
                      >
                        {formatRelative(event.at)}
                      </time>
                    </span>
                  </li>
                ))}
              </ul>
              <Link
                to="/audit"
                search={{ device: device.id, type: "session_start" }}
                className="mt-3 inline-block text-[13px] font-medium text-accent-text hover:underline"
              >
                {t("devices.sessions.viewAll")}
              </Link>
            </>
          )}
        </div>
      </div>

      <ConfirmDialog
        open={ending !== null}
        onOpenChange={(open) => !open && setEnding(null)}
        title={t("sessions.terminate.title")}
        description={
          ending
            ? t("sessions.terminate.body", {
                who: controller(ending),
                device: deviceLabel(device),
              })
            : ""
        }
        confirmLabel={t("sessions.terminate")}
        onConfirm={async () => {
          if (!ending) return;
          await terminate.mutateAsync(ending.id);
          toast.success(t("sessions.terminate.done"));
        }}
      />
    </DrawerSection>
  );
}
