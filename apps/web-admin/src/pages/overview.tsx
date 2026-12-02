import type { AuditEvent, Device, Session } from "@kubedesk/api-client";
import { useQuery } from "@tanstack/react-query";
import { Link } from "@tanstack/react-router";
import { ArrowRight, MonitorCheck, MonitorSmartphone, Radio } from "lucide-react";
import { useApi } from "../app/context";
import { deviceLabel, keys, useAllDevices } from "../app/queries";
import { type MessageKey, useI18n } from "../i18n";
import { AUDIT_TONE, summarizeDetail } from "../lib/audit";
import { platformIcon, platformKey } from "../lib/platform";
import { Badge } from "../ui/badge";
import { Button } from "../ui/button";
import { Card, CardBody, CardHeader, PageHeader, StatCard } from "../ui/layout";
import { ErrorState, Skeleton } from "../ui/states";

const REFRESH_MS = 15_000;

export function OverviewPage() {
  const { t, formatNumber } = useI18n();
  const api = useApi();
  const devices = useAllDevices(5);
  const sessions = useQuery({
    queryKey: [...keys.sessions, "active"],
    queryFn: () => api.sessions.list({ active: true, limit: 200 }),
    refetchInterval: REFRESH_MS,
  });
  const events = useQuery({
    queryKey: [...keys.audit, "recent"],
    queryFn: () => api.audit.list({ limit: 8 }),
    refetchInterval: REFRESH_MS,
  });

  const list = devices.data?.items ?? [];
  const online = list.filter((d) => d.online).length;
  const capped = devices.data?.truncated === true;
  const count = (n: number) =>
    capped ? t("overview.stat.capped", { n: formatNumber(n) }) : formatNumber(n);
  const live = sessions.data?.items ?? [];
  const relayed = live.filter((s) => s.path === "relay").length;

  return (
    <>
      <PageHeader
        title={t("overview.title")}
        description={t("overview.description")}
        actions={
          <Button
            onClick={() => {
              void devices.refetch();
              void sessions.refetch();
              void events.refetch();
            }}
            loading={devices.isFetching || sessions.isFetching || events.isFetching}
          >
            {t("action.refresh")}
          </Button>
        }
      />

      <div className="grid grid-cols-1 gap-4 sm:grid-cols-2 xl:grid-cols-3">
        {devices.isError ? (
          <Card className="sm:col-span-2 xl:col-span-3">
            <ErrorState
              error={devices.error}
              onRetry={() => void devices.refetch()}
              className="py-8"
            />
          </Card>
        ) : devices.isPending ? (
          <>
            <Skeleton className="h-[8.5rem]" />
            <Skeleton className="h-[8.5rem]" />
            <Skeleton className="h-[8.5rem] sm:col-span-2 xl:col-span-1" />
          </>
        ) : (
          <>
            <StatCard
              label={t("overview.stat.online")}
              value={count(online)}
              detail={t("overview.stat.onlineDetail", { total: count(list.length) })}
              icon={<MonitorCheck className="size-4" aria-hidden />}
            />
            <StatCard
              label={t("overview.stat.sessions")}
              value={sessions.data ? formatNumber(live.length) : "—"}
              detail={
                sessions.data
                  ? t("overview.stat.sessionsDetail", {
                      direct: live.length - relayed,
                      relay: relayed,
                    })
                  : undefined
              }
              icon={<Radio className="size-4" aria-hidden />}
            />
            <StatCard
              label={t("overview.stat.total")}
              value={count(list.length)}
              detail={t("overview.stat.totalDetail", { offline: count(list.length - online) })}
              icon={<MonitorSmartphone className="size-4" aria-hidden />}
            />
          </>
        )}
      </div>

      <div className="mt-4 grid grid-cols-[minmax(0,1fr)] gap-4 lg:grid-cols-[minmax(0,3fr)_minmax(0,2fr)]">
        <Card>
          <CardHeader
            title={t("overview.recentEvents")}
            actions={
              <Link
                to="/audit"
                className="inline-flex items-center gap-1 text-[13px] font-medium text-accent-text hover:underline"
              >
                {t("overview.viewAll")}
                <ArrowRight className="size-3.5" aria-hidden />
              </Link>
            }
          />
          {events.isPending ? (
            <CardBody className="flex flex-col gap-3">
              <Skeleton className="h-8" />
              <Skeleton className="h-8" />
              <Skeleton className="h-8" />
            </CardBody>
          ) : events.isError ? (
            <ErrorState error={events.error} onRetry={() => void events.refetch()} />
          ) : events.data.items.length === 0 ? (
            <p className="p-5 text-sm text-muted">{t("overview.recentEventsEmpty")}</p>
          ) : (
            <RecentEvents events={events.data.items} />
          )}
        </Card>

        <div className="flex flex-col gap-4">
          <Card>
            <CardHeader
              title={t("overview.liveSessions")}
              actions={
                <Link
                  to="/sessions"
                  className="inline-flex items-center gap-1 text-[13px] font-medium text-accent-text hover:underline"
                >
                  {t("overview.viewAll")}
                  <ArrowRight className="size-3.5" aria-hidden />
                </Link>
              }
            />
            {sessions.isPending ? (
              <CardBody>
                <Skeleton className="h-16" />
              </CardBody>
            ) : sessions.isError ? (
              <ErrorState
                error={sessions.error}
                onRetry={() => void sessions.refetch()}
                className="py-8"
              />
            ) : live.length === 0 ? (
              <p className="p-5 text-sm text-muted">{t("overview.liveSessionsEmpty")}</p>
            ) : (
              <ul className="m-0 flex list-none flex-col divide-y divide-line p-0">
                {live.slice(0, 5).map((session) => (
                  <LiveSessionRow
                    key={session.id}
                    session={session}
                    device={list.find((d) => d.id === session.device_id)}
                  />
                ))}
              </ul>
            )}
          </Card>

          <Card>
            <CardHeader title={t("overview.platforms")} />
            <CardBody>
              {devices.isPending ? (
                <Skeleton className="h-24" />
              ) : list.length === 0 ? (
                <p className="text-sm text-muted">{t("overview.platformsEmpty")}</p>
              ) : (
                <PlatformBars devices={list} />
              )}
              {capped ? (
                <p className="mt-3 text-xs text-muted">
                  {t("overview.capped", { n: formatNumber(list.length) })}
                </p>
              ) : null}
            </CardBody>
          </Card>
        </div>
      </div>
    </>
  );
}

function RecentEvents({ events }: { events: AuditEvent[] }) {
  const { t, formatRelative, formatDateTime, formatBytes } = useI18n();
  return (
    <ul className="m-0 flex list-none flex-col divide-y divide-line p-0">
      {events.map((event) => (
        <li key={event.id} className="flex items-center gap-3 px-5 py-3 text-sm">
          <Badge tone={AUDIT_TONE[event.type]} className="w-32 shrink-0 justify-center">
            <span className="truncate">{t(`audit.type.${event.type}` as MessageKey)}</span>
          </Badge>
          <p
            className="min-w-0 flex-1 truncate text-[13px] text-muted"
            title={summarizeDetail(event.detail, formatBytes)}
          >
            {summarizeDetail(event.detail, formatBytes) || event.device_id}
          </p>
          <time
            dateTime={event.at}
            title={formatDateTime(event.at)}
            className="shrink-0 text-xs text-faint"
          >
            {formatRelative(event.at)}
          </time>
        </li>
      ))}
    </ul>
  );
}

function LiveSessionRow({ session, device }: { session: Session; device: Device | undefined }) {
  const { t, formatDuration } = useI18n();
  const who = session.controller.user?.username ?? session.controller.device_id ?? "?";
  const seconds = (Date.now() - new Date(session.started_at).getTime()) / 1000;
  return (
    <li className="flex items-center gap-3 px-5 py-3 text-sm">
      <div className="min-w-0 flex-1">
        <p className="truncate font-medium text-fg">
          {who} <span className="text-faint">→</span>{" "}
          {device ? deviceLabel(device) : session.device_id}
        </p>
        <p className="text-xs text-muted">
          <span className="font-mono">{session.device_id}</span> · {formatDuration(seconds)}
        </p>
      </div>
      <Badge tone={session.path === "direct" ? "success" : "warning"}>
        {t(`sessions.path.${session.path}` as MessageKey)}
      </Badge>
    </li>
  );
}

function PlatformBars({ devices }: { devices: Device[] }) {
  const { t, formatNumber } = useI18n();
  const counts = new Map<string, number>();
  for (const d of devices) counts.set(d.platform, (counts.get(d.platform) ?? 0) + 1);
  const rows = [...counts].sort((a, b) => b[1] - a[1]);
  const max = rows[0]?.[1] ?? 1;
  return (
    <ul className="m-0 flex list-none flex-col gap-3 p-0">
      {rows.map(([platform, n], index) => {
        const key = platformKey(platform);
        return (
          <li
            key={platform}
            className="grid grid-cols-[6.5rem_1fr_2.5rem] items-center gap-3 text-sm"
          >
            <span className="flex items-center gap-2 text-fg">
              <span className="text-muted">{platformIcon(platform)}</span>
              {key ? t(key) : platform}
            </span>
            <span className="h-2 overflow-hidden rounded-full bg-surface-2">
              <span
                className="block h-full rounded-full bg-accent"
                style={{ width: `${(n / max) * 100}%`, opacity: Math.max(0.35, 1 - index * 0.15) }}
              />
            </span>
            <span className="tabular text-right text-muted">{formatNumber(n)}</span>
          </li>
        );
      })}
    </ul>
  );
}
