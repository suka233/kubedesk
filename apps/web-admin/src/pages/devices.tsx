import type { Device, DeviceFilter } from "@kubedesk/api-client";
import { useInfiniteQuery, useQuery } from "@tanstack/react-query";
import { getRouteApi } from "@tanstack/react-router";
import { Monitor } from "lucide-react";
import { useMemo } from "react";
import { useApi } from "../app/context";
import { deviceLabel, keys, useGroups, useNameLookups, useUsers } from "../app/queries";
import { useI18n } from "../i18n";
import { cx } from "../lib/cx";
import { platformIcon, platformKey } from "../lib/platform";
import { useDebouncedParam } from "../lib/use-debounced-param";
import { Badge, PendingBadge, PresenceBadge } from "../ui/badge";
import { Button } from "../ui/button";
import { SearchInput, Select } from "../ui/form";
import { PageHeader, Toolbar } from "../ui/layout";
import { EmptyState } from "../ui/states";
import { type Column, DataTable, ROW_LINK } from "../ui/table";
import { DeviceLink } from "./device-drawer";

const route = getRouteApi("/_authed/devices");
const PAGE_SIZE = 50;

export function DevicesPage() {
  const { t, formatRelative } = useI18n();
  const api = useApi();
  const search = route.useSearch();
  const navigate = route.useNavigate();
  const lookups = useNameLookups();
  const groups = useGroups();
  const users = useUsers();
  const tags = useQuery({ queryKey: keys.tags, queryFn: () => api.tags.list() });

  const setFilter = (patch: Partial<typeof search>) =>
    void navigate({ to: "/devices", search: (prev) => ({ ...prev, ...patch }), replace: true });

  const [qInput, setQInput] = useDebouncedParam(search.q, (q) => setFilter({ q }));

  const filter: DeviceFilter = {
    q: search.q,
    online: search.status === undefined ? undefined : search.status === "online",
    group_id: search.group,
    tag: search.tag,
    pending: search.approval === "pending" ? true : undefined,
    owner_id: search.owner,
  };
  const hasFilter = Boolean(
    search.q || search.status || search.approval || search.group || search.tag || search.owner,
  );

  const list = useInfiniteQuery({
    queryKey: keys.deviceList(filter),
    initialPageParam: undefined as string | undefined,
    queryFn: ({ pageParam }) =>
      api.devices.list({ ...filter, limit: PAGE_SIZE, cursor: pageParam }),
    getNextPageParam: (last) => last.next_cursor ?? undefined,
    refetchInterval: 20_000,
  });
  const rows = useMemo(() => list.data?.pages.flatMap((page) => page.items), [list.data]);

  const columns: Array<Column<Device>> = [
    {
      id: "device",
      header: t("devices.col.device"),
      sort: (a, b) => deviceLabel(a).localeCompare(deviceLabel(b)),
      cell: (d) => (
        <div className="min-w-0 max-w-[18rem]">
          <div className="flex min-w-0 flex-wrap items-center gap-x-2 gap-y-1">
            <DeviceLink
              id={d.id}
              className={cx(
                ROW_LINK,
                "block min-w-0 max-w-full truncate rounded text-left font-medium text-fg hover:text-accent-text",
              )}
            >
              {deviceLabel(d)}
            </DeviceLink>
            {d.pending_approval ? <PendingBadge label={t("devices.pending")} /> : null}
          </div>
          <p className="mt-0.5 flex items-center gap-1.5 truncate text-xs text-muted">
            <span className="font-mono">{d.id}</span>
            {d.alias ? <span className="truncate">· {d.name}</span> : null}
          </p>
        </div>
      ),
    },
    {
      id: "status",
      header: t("devices.col.status"),
      sort: (a, b) => Number(b.online) - Number(a.online),
      cell: (d) => (
        <PresenceBadge
          online={d.online}
          label={d.online ? t("status.online") : t("status.offline")}
        />
      ),
    },
    {
      id: "platform",
      header: t("devices.col.platform"),
      hideBelow: "md",
      sort: (a, b) => a.platform.localeCompare(b.platform),
      cell: (d) => {
        const key = platformKey(d.platform);
        return (
          <span className="inline-flex items-center gap-2 text-fg">
            <span className="text-muted">{platformIcon(d.platform)}</span>
            <span>
              {key ? t(key) : d.platform}
              <span className="ml-1.5 text-xs text-muted">{d.os_version}</span>
            </span>
          </span>
        );
      },
    },
    {
      id: "group",
      header: t("devices.col.group"),
      hideBelow: "lg",
      sort: (a, b) =>
        (lookups.group(a.group_id)?.name ?? "").localeCompare(
          lookups.group(b.group_id)?.name ?? "",
        ),
      cell: (d) => lookups.group(d.group_id)?.name ?? <span className="text-faint">—</span>,
    },
    {
      id: "owner",
      header: t("devices.col.owner"),
      hideBelow: "lg",
      sort: (a, b) => (a.owner?.username ?? "~").localeCompare(b.owner?.username ?? "~"),
      cell: (d) => d.owner?.username ?? <span className="text-faint">{t("devices.noOwner")}</span>,
    },
    {
      id: "tags",
      header: t("devices.col.tags"),
      hideBelow: "lg",
      cell: (d) =>
        d.tags.length === 0 ? (
          <span className="text-faint">—</span>
        ) : (
          <span className="flex flex-wrap gap-1">
            {d.tags.slice(0, 2).map((tag) => (
              <Badge key={tag}>{tag}</Badge>
            ))}
            {d.tags.length > 2 ? (
              <Badge>{t("common.moreItems", { n: d.tags.length - 2 })}</Badge>
            ) : null}
          </span>
        ),
    },
    {
      id: "lastSeen",
      header: t("devices.col.lastSeen"),
      hideBelow: "sm",
      align: "right",
      sort: (a, b) => (a.last_seen_at ?? "").localeCompare(b.last_seen_at ?? ""),
      cell: (d) => (
        <span className="tabular whitespace-nowrap text-muted">
          {d.online ? t("devices.onlineNow") : formatRelative(d.last_seen_at)}
        </span>
      ),
    },
  ];

  const clear = () => {
    setQInput("");
    setFilter({
      q: undefined,
      status: undefined,
      approval: undefined,
      group: undefined,
      tag: undefined,
      owner: undefined,
    });
  };

  return (
    <>
      <PageHeader title={t("devices.title")} description={t("devices.description")} />

      <Toolbar>
        <SearchInput
          label={t("common.search")}
          placeholder={t("devices.search")}
          value={qInput}
          onChange={setQInput}
          className="w-full sm:w-72"
        />
        <Select
          aria-label={t("devices.filter.status")}
          className="w-[calc(50%-0.25rem)] sm:w-40"
          value={search.status ?? ""}
          onChange={(e) =>
            setFilter({ status: (e.target.value || undefined) as typeof search.status })
          }
        >
          <option value="">{t("devices.filter.allStatus")}</option>
          <option value="online">{t("status.online")}</option>
          <option value="offline">{t("status.offline")}</option>
        </Select>
        <Select
          aria-label={t("devices.filter.approval")}
          className="w-[calc(50%-0.25rem)] sm:w-44"
          value={search.approval ?? ""}
          onChange={(e) =>
            setFilter({ approval: (e.target.value || undefined) as typeof search.approval })
          }
        >
          <option value="">{t("devices.filter.allApproval")}</option>
          <option value="pending">{t("devices.pending")}</option>
        </Select>
        <Select
          aria-label={t("devices.filter.group")}
          className="w-[calc(50%-0.25rem)] sm:w-44"
          value={search.group ?? ""}
          onChange={(e) => setFilter({ group: e.target.value || undefined })}
        >
          <option value="">{t("devices.filter.allGroups")}</option>
          {groups.data?.map((g) => (
            <option key={g.id} value={g.id}>
              {g.name}
            </option>
          ))}
        </Select>
        <Select
          aria-label={t("devices.filter.tag")}
          className="w-[calc(50%-0.25rem)] sm:w-40"
          value={search.tag ?? ""}
          onChange={(e) => setFilter({ tag: e.target.value || undefined })}
        >
          <option value="">{t("devices.filter.allTags")}</option>
          {tags.data?.map((tag) => (
            <option key={tag.tag} value={tag.tag}>
              {tag.tag} ({tag.count})
            </option>
          ))}
        </Select>
        <Select
          aria-label={t("devices.filter.owner")}
          className="w-[calc(50%-0.25rem)] sm:w-44"
          value={search.owner ?? ""}
          onChange={(e) => setFilter({ owner: e.target.value || undefined })}
        >
          <option value="">{t("devices.filter.allOwners")}</option>
          {users.data?.map((u) => (
            <option key={u.id} value={u.id}>
              {u.display_name || u.username}
            </option>
          ))}
        </Select>
        {hasFilter ? (
          <Button variant="ghost" onClick={clear}>
            {t("action.clearFilters")}
          </Button>
        ) : null}
      </Toolbar>

      <DataTable
        caption={t("devices.title")}
        columns={columns}
        rows={rows}
        rowKey={(d) => d.id}
        loading={list.isPending}
        error={list.isError ? list.error : undefined}
        onRetry={() => void list.refetch()}
        highlightKey={search.id ?? null}
        defaultSort={{ id: "device", direction: "asc" }}
        empty={
          hasFilter ? (
            <EmptyState
              icon={<Monitor className="size-5" aria-hidden />}
              title={t("devices.noMatches.title")}
              description={t("devices.noMatches.body")}
              action={<Button onClick={clear}>{t("action.clearFilters")}</Button>}
            />
          ) : (
            <EmptyState
              icon={<Monitor className="size-5" aria-hidden />}
              title={t("devices.empty.title")}
              description={t("devices.empty.body")}
            />
          )
        }
        footer={
          rows && rows.length > 0 ? (
            <div className="flex items-center justify-between gap-3">
              <span>{t("devices.count", { n: rows.length })}</span>
              {list.hasNextPage ? (
                <Button
                  size="sm"
                  loading={list.isFetchingNextPage}
                  onClick={() => void list.fetchNextPage()}
                >
                  {t("action.loadMore")}
                </Button>
              ) : null}
            </div>
          ) : null
        }
      />
    </>
  );
}
