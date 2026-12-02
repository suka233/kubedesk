import {
  AUDIT_TYPES,
  type AuditEvent,
  type AuditFilter,
  type AuditType,
} from "@kubedesk/api-client";
import { useInfiniteQuery } from "@tanstack/react-query";
import { getRouteApi } from "@tanstack/react-router";
import { Download, ScrollText } from "lucide-react";
import { useMemo, useState } from "react";
import { useApi } from "../app/context";
import { useDescribeError } from "../app/errors";
import { keys, useNameLookups } from "../app/queries";
import { type MessageKey, useI18n } from "../i18n";
import { AUDIT_TONE, summarizeDetail } from "../lib/audit";
import { cx } from "../lib/cx";
import { useDebouncedParam } from "../lib/use-debounced-param";
import { Badge } from "../ui/badge";
import { Button } from "../ui/button";
import { Modal } from "../ui/dialog";
import { Field, Input, SearchInput, Select } from "../ui/form";
import { Definition, DefinitionList, PageHeader, Toolbar } from "../ui/layout";
import { EmptyState } from "../ui/states";
import { type Column, DataTable, ROW_LINK } from "../ui/table";
import { useToast } from "../ui/toast";
import { DeviceLink } from "./device-drawer";

const route = getRouteApi("/_authed/audit");

const startOfDay = (date: string) => new Date(`${date}T00:00:00`).toISOString();
const endOfDay = (date: string) => new Date(`${date}T23:59:59.999`).toISOString();

export function AuditPage() {
  const { t, formatDateTime, formatBytes } = useI18n();
  const api = useApi();
  const toast = useToast();
  const describe = useDescribeError();
  const search = route.useSearch();
  const navigate = route.useNavigate();
  const lookups = useNameLookups();
  const [selected, setSelected] = useState<AuditEvent | null>(null);
  const [exporting, setExporting] = useState(false);

  const setFilter = (patch: Partial<typeof search>) =>
    void navigate({ to: "/audit", search: (prev) => ({ ...prev, ...patch }), replace: true });

  const [actorInput, setActorInput] = useDebouncedParam(search.actor, (actor) =>
    setFilter({ actor }),
  );
  const [deviceInput, setDeviceInput] = useDebouncedParam(search.device, (device) =>
    setFilter({ device }),
  );

  const filter: AuditFilter = {
    type: AUDIT_TYPES.includes(search.type as AuditType) ? (search.type as AuditType) : undefined,
    actor: search.actor,
    device_id: search.device,
    from: search.from ? startOfDay(search.from) : undefined,
    to: search.to ? endOfDay(search.to) : undefined,
  };
  const hasFilter = Boolean(
    search.type || search.actor || search.device || search.from || search.to,
  );

  const list = useInfiniteQuery({
    queryKey: [...keys.audit, "list", filter],
    initialPageParam: undefined as string | undefined,
    queryFn: ({ pageParam }) => api.audit.list({ ...filter, limit: 50, cursor: pageParam }),
    getNextPageParam: (last) => last.next_cursor ?? undefined,
  });
  const rows = useMemo(() => list.data?.pages.flatMap((p) => p.items), [list.data]);

  const actorLabel = (event: AuditEvent): string => {
    const { user_id, device_id, agent_token_id } = event.actor;
    if (user_id) return lookups.user(user_id)?.username ?? user_id;
    if (device_id) return t("audit.actor.device", { id: device_id });
    if (agent_token_id) return t("audit.actor.agent", { id: agent_token_id });
    return typeof event.detail.username === "string"
      ? event.detail.username
      : t("audit.actor.system");
  };

  const exportCsv = async () => {
    setExporting(true);
    try {
      const { limit: _limit, cursor: _cursor, ...exportFilter } = filter;
      const blob = await api.audit.exportCsv(exportFilter);
      const url = URL.createObjectURL(blob);
      const link = document.createElement("a");
      link.href = url;
      link.download = `audit-log-${new Date().toISOString().slice(0, 10)}.csv`;
      document.body.append(link);
      link.click();
      link.remove();
      window.setTimeout(() => URL.revokeObjectURL(url), 10_000);
      toast.success(t("audit.exported"));
    } catch (e) {
      toast.error(describe(e));
    } finally {
      setExporting(false);
    }
  };

  const columns: Array<Column<AuditEvent>> = [
    {
      id: "time",
      header: t("audit.col.time"),
      sort: (a, b) => a.at.localeCompare(b.at),
      cell: (e) => (
        <button
          type="button"
          onClick={() => setSelected(e)}
          className={cx(
            ROW_LINK,
            "tabular whitespace-nowrap rounded text-left text-fg hover:text-accent-text",
          )}
        >
          <time dateTime={e.at}>{formatDateTime(e.at)}</time>
        </button>
      ),
    },
    {
      id: "type",
      header: t("audit.col.event"),
      sort: (a, b) => a.type.localeCompare(b.type),
      cell: (e) => (
        <Badge tone={AUDIT_TONE[e.type]}>{t(`audit.type.${e.type}` as MessageKey)}</Badge>
      ),
    },
    {
      id: "actor",
      header: t("audit.col.actor"),
      hideBelow: "sm",
      sort: (a, b) => actorLabel(a).localeCompare(actorLabel(b)),
      cell: (e) => <span className="block max-w-[14rem] truncate">{actorLabel(e)}</span>,
    },
    {
      id: "device",
      header: t("audit.col.device"),
      hideBelow: "md",
      cell: (e) =>
        e.device_id ? (
          <DeviceLink
            id={e.device_id}
            className="relative z-10 font-mono text-[13px] text-accent-text hover:underline"
          >
            {e.device_id}
          </DeviceLink>
        ) : (
          <span className="text-faint">—</span>
        ),
    },
    {
      id: "detail",
      header: t("audit.col.detail"),
      hideBelow: "lg",
      cell: (e) => (
        <span
          className="block max-w-[26rem] truncate text-[13px] text-muted"
          title={summarizeDetail(e.detail, formatBytes)}
        >
          {summarizeDetail(e.detail, formatBytes)}
        </span>
      ),
    },
  ];

  const clear = () => {
    setActorInput("");
    setDeviceInput("");
    setFilter({
      type: undefined,
      actor: undefined,
      device: undefined,
      from: undefined,
      to: undefined,
    });
  };

  return (
    <>
      <PageHeader
        title={t("audit.title")}
        description={t("audit.description")}
        actions={
          <Button
            icon={<Download className="size-4" aria-hidden />}
            loading={exporting}
            onClick={() => void exportCsv()}
          >
            {exporting ? t("audit.exporting") : t("audit.export")}
          </Button>
        }
      />

      <Toolbar className="items-end">
        <Field label={t("audit.filter.type")} className="w-full sm:w-48">
          {(control) => (
            <Select
              {...control}
              value={search.type ?? ""}
              onChange={(e) => setFilter({ type: e.target.value || undefined })}
            >
              <option value="">{t("audit.filter.allTypes")}</option>
              {AUDIT_TYPES.map((type) => (
                <option key={type} value={type}>
                  {t(`audit.type.${type}` as MessageKey)}
                </option>
              ))}
            </Select>
          )}
        </Field>
        <div className="flex w-full flex-col gap-1.5 sm:w-52">
          <span className="text-[13px] font-medium">{t("audit.filter.actor")}</span>
          <SearchInput
            label={t("audit.filter.actor")}
            placeholder={t("audit.filter.actorPlaceholder")}
            value={actorInput}
            onChange={setActorInput}
          />
        </div>
        <div className="flex w-full flex-col gap-1.5 sm:w-44">
          <span className="text-[13px] font-medium">{t("audit.filter.device")}</span>
          <SearchInput
            label={t("audit.filter.device")}
            value={deviceInput}
            onChange={setDeviceInput}
          />
        </div>
        <Field label={t("audit.filter.from")} className="w-[calc(50%-0.25rem)] sm:w-40">
          {(control) => (
            <Input
              {...control}
              type="date"
              value={search.from ?? ""}
              max={search.to}
              onChange={(e) => setFilter({ from: e.target.value || undefined })}
            />
          )}
        </Field>
        <Field label={t("audit.filter.to")} className="w-[calc(50%-0.25rem)] sm:w-40">
          {(control) => (
            <Input
              {...control}
              type="date"
              value={search.to ?? ""}
              min={search.from}
              onChange={(e) => setFilter({ to: e.target.value || undefined })}
            />
          )}
        </Field>
        {hasFilter ? (
          <Button variant="ghost" onClick={clear}>
            {t("action.clearFilters")}
          </Button>
        ) : null}
      </Toolbar>

      <DataTable
        caption={t("audit.title")}
        columns={columns}
        rows={rows}
        rowKey={(e) => e.id}
        loading={list.isPending}
        error={list.isError ? list.error : undefined}
        onRetry={() => void list.refetch()}
        defaultSort={{ id: "time", direction: "desc" }}
        empty={
          <EmptyState
            icon={<ScrollText className="size-5" aria-hidden />}
            title={hasFilter ? t("audit.noMatches.title") : t("audit.empty.title")}
            description={hasFilter ? t("audit.noMatches.body") : t("audit.empty.body")}
            action={
              hasFilter ? <Button onClick={clear}>{t("action.clearFilters")}</Button> : undefined
            }
          />
        }
        footer={
          rows && rows.length > 0 ? (
            <div className="flex items-center justify-between gap-3">
              <span>{t("common.showing", { n: rows.length })}</span>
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

      <Modal
        open={selected !== null}
        onOpenChange={(open) => !open && setSelected(null)}
        title={selected ? t(`audit.type.${selected.type}` as MessageKey) : ""}
        description={selected ? formatDateTime(selected.at) : undefined}
        className="max-w-xl"
      >
        {selected ? (
          <div className="flex flex-col gap-4">
            <DefinitionList>
              <Definition term={t("audit.col.actor")}>{actorLabel(selected)}</Definition>
              <Definition term={t("audit.col.device")}>
                {selected.device_id ? (
                  <DeviceLink
                    id={selected.device_id}
                    onClick={() => setSelected(null)}
                    className="font-mono text-[13px] text-accent-text hover:underline"
                  >
                    {selected.device_id}
                  </DeviceLink>
                ) : (
                  "—"
                )}
              </Definition>
              <Definition term="ID">
                <span className="font-mono text-[13px]">{selected.id}</span>
              </Definition>
            </DefinitionList>
            <div>
              <p className="mb-1.5 text-xs font-semibold uppercase tracking-wider text-muted">
                {t("audit.detail.raw")}
              </p>
              <pre className="scroll-thin m-0 max-h-72 overflow-auto rounded-md border border-line bg-surface-2 p-3 font-mono text-xs leading-relaxed text-fg">
                {JSON.stringify(selected, null, 2)}
              </pre>
            </div>
          </div>
        ) : null}
      </Modal>
    </>
  );
}
