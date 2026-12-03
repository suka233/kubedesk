import type { Session } from "@kubedesk/api-client";
import { useInfiniteQuery } from "@tanstack/react-query";
import { getRouteApi } from "@tanstack/react-router";
import { Terminal } from "lucide-react";
import { useMemo, useState } from "react";
import { useApi } from "../app/context";
import { deviceLabel, keys, useAction, useAllDevices } from "../app/queries";
import { type MessageKey, useI18n } from "../i18n";
import { Badge } from "../ui/badge";
import { Button } from "../ui/button";
import { ConfirmDialog } from "../ui/dialog";
import { PageHeader } from "../ui/layout";
import { EmptyState } from "../ui/states";
import { type Column, DataTable } from "../ui/table";
import { Tabs } from "../ui/tabs";
import { useToast } from "../ui/toast";
import { DeviceLink } from "./device-drawer";

const route = getRouteApi("/_authed/sessions");
type Tab = "active" | "history";

export function SessionsPage() {
  const { t } = useI18n();
  const { tab = "active" } = route.useSearch();
  const navigate = route.useNavigate();
  return (
    <>
      <PageHeader title={t("sessions.title")} description={t("sessions.description")} />
      <Tabs<Tab>
        label={t("sessions.tabs")}
        value={tab}
        onChange={(next) =>
          void navigate({
            to: "/sessions",
            search: { tab: next === "active" ? undefined : next },
            replace: true,
          })
        }
        items={[
          { value: "active", label: t("sessions.tab.active") },
          { value: "history", label: t("sessions.tab.history") },
        ]}
      >
        <SessionList active={tab === "active"} />
      </Tabs>
    </>
  );
}

function SessionList({ active }: { active: boolean }) {
  const { t, formatRelative, formatDateTime, formatBytes, formatDuration } = useI18n();
  const api = useApi();
  const toast = useToast();
  const devices = useAllDevices(5);
  const [ending, setEnding] = useState<Session | null>(null);

  const list = useInfiniteQuery({
    queryKey: [...keys.sessions, "list", active ? "active" : "history"],
    initialPageParam: undefined as string | undefined,
    queryFn: ({ pageParam }) => api.sessions.list({ active, limit: 50, cursor: pageParam }),
    getNextPageParam: (last) => last.next_cursor ?? undefined,
    refetchInterval: active ? 5_000 : false,
  });
  const rows = useMemo(() => list.data?.pages.flatMap((p) => p.items), [list.data]);

  const terminate = useAction((id: string) => api.sessions.terminate(id), {
    invalidate: [keys.sessions, keys.audit],
  });

  const deviceName = (id: string) => {
    const device = devices.data?.items.find((d) => d.id === id);
    return device ? deviceLabel(device) : id;
  };
  const who = (s: Session) =>
    s.controller.user?.username ??
    (s.controller.device_id
      ? t("sessions.controller.device", { id: s.controller.device_id })
      : "?");

  const columns: Array<Column<Session>> = [
    {
      id: "controller",
      header: t("sessions.col.controller"),
      sort: (a, b) => who(a).localeCompare(who(b)),
      cell: (s) => <span className="font-medium text-fg">{who(s)}</span>,
    },
    {
      id: "device",
      header: t("sessions.col.device"),
      sort: (a, b) => deviceName(a.device_id).localeCompare(deviceName(b.device_id)),
      cell: (s) => (
        <div className="min-w-0">
          <DeviceLink
            id={s.device_id}
            className="block truncate font-medium text-fg hover:text-accent-text hover:underline"
          >
            {deviceName(s.device_id)}
          </DeviceLink>
          <p className="font-mono text-xs text-muted">{s.device_id}</p>
        </div>
      ),
    },
    {
      id: "path",
      header: t("sessions.col.path"),
      hideBelow: "sm",
      sort: (a, b) => a.path.localeCompare(b.path),
      cell: (s) => (
        <Badge tone={s.path === "direct" ? "success" : "warning"}>
          {t(`sessions.path.${s.path}` as MessageKey)}
        </Badge>
      ),
    },
    {
      id: "started",
      header: t("sessions.col.started"),
      sort: (a, b) => a.started_at.localeCompare(b.started_at),
      cell: (s) => (
        <time
          dateTime={s.started_at}
          title={formatDateTime(s.started_at)}
          className="whitespace-nowrap text-muted"
        >
          {formatRelative(s.started_at)}
        </time>
      ),
    },
    {
      id: "duration",
      header: t("sessions.col.duration"),
      hideBelow: "md",
      sort: (a, b) => duration(a) - duration(b),
      cell: (s) => <span className="tabular text-muted">{formatDuration(duration(s))}</span>,
    },
    {
      id: "data",
      header: t("sessions.col.data"),
      hideBelow: "md",
      align: "right",
      sort: (a, b) => a.bytes - b.bytes,
      cell: (s) => <span className="tabular text-muted">{formatBytes(s.bytes)}</span>,
    },
    ...(active
      ? [
          {
            id: "actions",
            header: <span className="sr-only">{t("common.actions")}</span>,
            align: "right" as const,
            cell: (s: Session) => (
              <Button size="sm" variant="danger-ghost" onClick={() => setEnding(s)}>
                {t("sessions.terminate")}
              </Button>
            ),
          },
        ]
      : []),
  ];

  return (
    <>
      <DataTable
        caption={t(active ? "sessions.tab.active" : "sessions.tab.history")}
        columns={columns}
        rows={rows}
        rowKey={(s) => s.id}
        loading={list.isPending}
        error={list.isError ? list.error : undefined}
        onRetry={() => void list.refetch()}
        defaultSort={{ id: "started", direction: "desc" }}
        empty={
          <EmptyState
            icon={<Terminal className="size-5" aria-hidden />}
            title={t(active ? "sessions.empty.active.title" : "sessions.empty.history.title")}
            description={t(active ? "sessions.empty.active.body" : "sessions.empty.history.body")}
          />
        }
        footer={
          list.hasNextPage ? (
            <Button
              size="sm"
              loading={list.isFetchingNextPage}
              onClick={() => void list.fetchNextPage()}
            >
              {t("action.loadMore")}
            </Button>
          ) : active && rows && rows.length > 0 ? (
            t("sessions.autoRefresh")
          ) : null
        }
      />
      <ConfirmDialog
        open={ending !== null}
        onOpenChange={(open) => !open && setEnding(null)}
        title={t("sessions.terminate.title")}
        description={
          ending
            ? t("sessions.terminate.body", {
                who: who(ending),
                device: deviceName(ending.device_id),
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
    </>
  );
}

function duration(session: Session): number {
  const end = session.ended_at ? new Date(session.ended_at).getTime() : Date.now();
  return (end - new Date(session.started_at).getTime()) / 1000;
}
