import { isApiError } from "@kubedesk/api-client";
import { keepPreviousData, useQuery } from "@tanstack/react-query";
import { getRouteApi } from "@tanstack/react-router";
import {
  Ban,
  Check,
  Download,
  Lock,
  LockOpen,
  LogIn,
  ScanLine,
  ShieldQuestion,
  X,
} from "lucide-react";
import { type FormEvent, type ReactNode, useEffect, useMemo, useState } from "react";
import {
  LOGIN_RESULTS,
  type LoginLogEntry,
  type LoginLogFilter,
  type LoginResult,
  type UnlockTarget,
} from "../app/access-api";
import { useApi } from "../app/context";
import { useDescribeError } from "../app/errors";
import { keys, useAction } from "../app/queries";
import { type MessageKey, useI18n } from "../i18n";
import { cx } from "../lib/cx";
import { useDebouncedParam } from "../lib/use-debounced-param";
import { describeClient } from "../lib/user-agent";
import { Badge, type Tone } from "../ui/badge";
import { Button, IconButton } from "../ui/button";
import { Modal } from "../ui/dialog";
import { Field, Input, SearchInput, Segmented, Select } from "../ui/form";
import { Definition, DefinitionList, PageHeader, Toolbar } from "../ui/layout";
import { EmptyState, FormError } from "../ui/states";
import { type Column, DataTable, ROW_CONTROL, ROW_LINK } from "../ui/table";
import { useToast } from "../ui/toast";

const route = getRouteApi("/_authed/login-logs");

const PAGE_SIZE = 25;

const startOfDay = (date: string) => new Date(`${date}T00:00:00`).toISOString();
const endOfDay = (date: string) => new Date(`${date}T23:59:59.999`).toISOString();

const RESULT_TONE: Record<LoginResult, Tone> = {
  success: "success",
  failure: "danger",
  captcha_required: "warning",
  login_locked: "danger",
  qr_approved: "accent",
  qr_denied: "warning",
  totp_failed: "danger",
};

const RESULT_ICON: Record<LoginResult, ReactNode> = {
  success: <Check className="size-3" aria-hidden />,
  failure: <X className="size-3" aria-hidden />,
  captcha_required: <ShieldQuestion className="size-3" aria-hidden />,
  login_locked: <Lock className="size-3" aria-hidden />,
  qr_approved: <ScanLine className="size-3" aria-hidden />,
  qr_denied: <Ban className="size-3" aria-hidden />,
  totp_failed: <X className="size-3" aria-hidden />,
};

/** The result as a labelled badge: an icon and a word, never colour alone. */
export function ResultBadge({ result }: { result: LoginResult }) {
  const { t } = useI18n();
  return (
    <Badge tone={RESULT_TONE[result]} className="whitespace-nowrap">
      {RESULT_ICON[result]}
      {t(`loginLogs.result.${result}` as MessageKey)}
    </Badge>
  );
}

/** Words for a machine-readable reason, or the reason itself when it is not one we know. */
function useReasonText() {
  const { t } = useI18n();
  return (reason: string | null) => {
    if (!reason) return "";
    const key = `loginLogs.reason.${reason}` as MessageKey;
    return t(key) !== key ? t(key) : reason;
  };
}

export function LoginLogsPage() {
  const { t, formatDateTime } = useI18n();
  const api = useApi();
  const toast = useToast();
  const describe = useDescribeError();
  const reasonText = useReasonText();
  const search = route.useSearch();
  const navigate = route.useNavigate();
  const [selected, setSelected] = useState<LoginLogEntry | null>(null);
  const [unlocking, setUnlocking] = useState<UnlockDraft | null>(null);
  const [exporting, setExporting] = useState(false);

  const setFilter = (patch: Partial<typeof search>) =>
    void navigate({ to: "/login-logs", search: (prev) => ({ ...prev, ...patch }), replace: true });

  const [usernameInput, setUsernameInput] = useDebouncedParam(search.username, (username) =>
    setFilter({ username }),
  );
  const [ipInput, setIpInput] = useDebouncedParam(search.ip, (ip) => setFilter({ ip }));

  const filter = useMemo<LoginLogFilter>(
    () => ({
      username: search.username,
      ip: search.ip,
      result: LOGIN_RESULTS.includes(search.result as LoginResult)
        ? (search.result as LoginResult)
        : undefined,
      from: search.from ? startOfDay(search.from) : undefined,
      to: search.to ? endOfDay(search.to) : undefined,
    }),
    [search.username, search.ip, search.result, search.from, search.to],
  );
  const hasFilter = Boolean(
    search.username || search.ip || search.result || search.from || search.to,
  );

  // The server pages with cursors, so the way back is the list of cursors already visited.
  // A different filter starts again from the first page.
  const filterKey = JSON.stringify(filter);
  const [paging, setPaging] = useState<{ key: string; cursors: Array<string | undefined> }>({
    key: filterKey,
    cursors: [undefined],
  });
  const cursors = paging.key === filterKey ? paging.cursors : [undefined];
  const pageIndex = cursors.length - 1;

  const list = useQuery({
    queryKey: [...keys.loginLogs, "list", filter, cursors[pageIndex]],
    queryFn: () =>
      api.access.loginLogs.list({ ...filter, limit: PAGE_SIZE, cursor: cursors[pageIndex] }),
    placeholderData: keepPreviousData,
  });
  const rows = list.data?.items;
  const nextCursor = list.data?.next_cursor ?? null;

  const exportCsv = async () => {
    setExporting(true);
    try {
      // The server starts the file with a BOM, which keeps spreadsheet apps from garbling
      // non-ASCII text; adding another here would show up as a stray character in the first cell.
      const blob = await api.access.loginLogs.exportCsv(filter);
      const url = URL.createObjectURL(blob);
      const link = document.createElement("a");
      link.href = url;
      link.download = `login-log-${new Date().toISOString().slice(0, 10)}.csv`;
      document.body.append(link);
      link.click();
      link.remove();
      window.setTimeout(() => URL.revokeObjectURL(url), 10_000);
      toast.success(t("loginLogs.exported"));
    } catch (e) {
      toast.error(describe(e));
    } finally {
      setExporting(false);
    }
  };

  const columns: Array<Column<LoginLogEntry>> = [
    {
      id: "time",
      header: t("loginLogs.col.time"),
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
      id: "account",
      header: t("loginLogs.col.account"),
      cell: (e) => (
        <div className="min-w-0">
          {e.username ? (
            <span className="block max-w-[12rem] truncate font-medium">{e.username}</span>
          ) : (
            <span className="text-faint">—</span>
          )}
          <span
            className="block max-w-[12rem] truncate text-xs text-muted"
            title={e.user_agent ?? undefined}
          >
            {describeClient(e.user_agent)}
          </span>
        </div>
      ),
    },
    {
      id: "ip",
      header: t("loginLogs.col.ip"),
      hideBelow: "sm",
      cell: (e) =>
        e.ip ? (
          <span className="font-mono text-[13px]">{e.ip}</span>
        ) : (
          <span className="text-faint">—</span>
        ),
    },
    {
      id: "method",
      header: t("loginLogs.col.method"),
      hideBelow: "md",
      cell: (e) => (
        <Badge className="whitespace-nowrap">
          {t(`loginLogs.method.${e.method}` as MessageKey)}
        </Badge>
      ),
    },
    {
      id: "result",
      header: t("loginLogs.col.result"),
      cell: (e) => <ResultBadge result={e.result} />,
    },
    {
      id: "reason",
      header: t("loginLogs.col.reason"),
      hideBelow: "lg",
      cell: (e) => (
        <span className="block max-w-[13rem] truncate text-[13px] text-muted">
          {reasonText(e.reason) || "—"}
        </span>
      ),
    },
    {
      id: "actions",
      header: <span className="sr-only">{t("common.actions")}</span>,
      align: "right",
      cell: (e) => {
        const target = e.username ?? e.ip;
        if (e.result !== "login_locked" || !target) return null;
        return (
          <IconButton
            size="sm"
            className={ROW_CONTROL}
            label={t("loginLogs.unlock.row", { target })}
            icon={<LockOpen className="size-4" aria-hidden />}
            onClick={() =>
              setUnlocking(
                e.username ? { by: "account", value: e.username } : { by: "ip", value: target },
              )
            }
          />
        );
      },
    },
  ];

  const clear = () => {
    setUsernameInput("");
    setIpInput("");
    setFilter({
      username: undefined,
      ip: undefined,
      result: undefined,
      from: undefined,
      to: undefined,
    });
  };

  return (
    <>
      <PageHeader
        title={t("loginLogs.title")}
        description={t("loginLogs.description")}
        actions={
          <>
            <Button
              icon={<LockOpen className="size-4" aria-hidden />}
              onClick={() =>
                setUnlocking({
                  by: search.ip && !search.username ? "ip" : "account",
                  value: search.username ?? search.ip ?? "",
                })
              }
            >
              {t("loginLogs.unlock")}
            </Button>
            <Button
              icon={<Download className="size-4" aria-hidden />}
              loading={exporting}
              onClick={() => void exportCsv()}
            >
              {exporting ? t("loginLogs.exporting") : t("loginLogs.export")}
            </Button>
          </>
        }
      />

      <Toolbar className="items-end">
        <Field label={t("loginLogs.filter.result")} className="w-full sm:w-48">
          {(control) => (
            <Select
              {...control}
              value={search.result ?? ""}
              onChange={(e) => setFilter({ result: e.target.value || undefined })}
            >
              <option value="">{t("loginLogs.filter.allResults")}</option>
              {LOGIN_RESULTS.map((result) => (
                <option key={result} value={result}>
                  {t(`loginLogs.result.${result}` as MessageKey)}
                </option>
              ))}
            </Select>
          )}
        </Field>
        <div className="flex w-full flex-col gap-1.5 sm:w-52">
          <span className="text-[13px] font-medium">{t("loginLogs.filter.username")}</span>
          <SearchInput
            label={t("loginLogs.filter.username")}
            placeholder={t("loginLogs.filter.usernamePlaceholder")}
            value={usernameInput}
            onChange={setUsernameInput}
          />
        </div>
        <div className="flex w-full flex-col gap-1.5 sm:w-44">
          <span className="text-[13px] font-medium">{t("loginLogs.filter.ip")}</span>
          <SearchInput label={t("loginLogs.filter.ip")} value={ipInput} onChange={setIpInput} />
        </div>
        <Field label={t("loginLogs.filter.from")} className="w-[calc(50%-0.25rem)] sm:w-40">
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
        <Field label={t("loginLogs.filter.to")} className="w-[calc(50%-0.25rem)] sm:w-40">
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
        caption={t("loginLogs.title")}
        columns={columns}
        rows={rows}
        rowKey={(e) => e.id}
        loading={list.isPending}
        error={list.isError ? list.error : undefined}
        onRetry={() => void list.refetch()}
        empty={
          <EmptyState
            icon={<LogIn className="size-5" aria-hidden />}
            title={hasFilter ? t("loginLogs.noMatches.title") : t("loginLogs.empty.title")}
            description={hasFilter ? t("loginLogs.noMatches.body") : t("loginLogs.empty.body")}
            action={
              hasFilter ? <Button onClick={clear}>{t("action.clearFilters")}</Button> : undefined
            }
          />
        }
        footer={
          rows && (rows.length > 0 || pageIndex > 0) ? (
            <div className="flex flex-wrap items-center justify-between gap-3">
              <span className="tabular">
                {t("loginLogs.page", { n: pageIndex + 1 })} ·{" "}
                {t("loginLogs.pageRows", { n: rows.length })}
              </span>
              <div className="flex gap-2">
                <Button
                  size="sm"
                  disabled={pageIndex === 0 || list.isFetching}
                  onClick={() =>
                    setPaging({ key: filterKey, cursors: cursors.slice(0, pageIndex) })
                  }
                >
                  {t("loginLogs.prev")}
                </Button>
                <Button
                  size="sm"
                  disabled={!nextCursor || list.isFetching}
                  onClick={() =>
                    setPaging({ key: filterKey, cursors: [...cursors, nextCursor ?? undefined] })
                  }
                >
                  {t("loginLogs.next")}
                </Button>
              </div>
            </div>
          ) : null
        }
      />

      <Modal
        open={selected !== null}
        onOpenChange={(open) => !open && setSelected(null)}
        title={selected ? t(`loginLogs.result.${selected.result}` as MessageKey) : ""}
        description={selected ? formatDateTime(selected.at) : undefined}
        className="max-w-xl"
      >
        {selected ? (
          <DefinitionList>
            <Definition term={t("loginLogs.col.account")}>{selected.username ?? "—"}</Definition>
            <Definition term={t("loginLogs.col.ip")}>
              <span className="font-mono text-[13px]">{selected.ip ?? "—"}</span>
            </Definition>
            <Definition term={t("loginLogs.col.method")}>
              {t(`loginLogs.method.${selected.method}` as MessageKey)}
            </Definition>
            <Definition term={t("loginLogs.col.reason")}>
              {reasonText(selected.reason) || "—"}
            </Definition>
            <Definition term={t("loginLogs.detail.client")}>
              {selected.user_agent ? (
                <>
                  <span className="block">{describeClient(selected.user_agent)}</span>
                  <span className="mt-0.5 block break-all font-mono text-xs text-muted">
                    {selected.user_agent}
                  </span>
                </>
              ) : (
                "—"
              )}
            </Definition>
            <Definition term={t("loginLogs.detail.id")}>
              <span className="font-mono text-[13px]">{selected.id}</span>
            </Definition>
          </DefinitionList>
        ) : null}
      </Modal>

      <UnlockDialog draft={unlocking} onClose={() => setUnlocking(null)} />
    </>
  );
}

interface UnlockDraft {
  by: "account" | "ip";
  value: string;
}

/** Lets one account, or one address, try to sign in again right away. */
function UnlockDialog({ draft, onClose }: { draft: UnlockDraft | null; onClose: () => void }) {
  const { t } = useI18n();
  const api = useApi();
  const toast = useToast();
  const describe = useDescribeError();
  const [by, setBy] = useState<UnlockDraft["by"]>("account");
  const [value, setValue] = useState("");
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (draft) {
      setBy(draft.by);
      setValue(draft.value);
      setError(null);
    }
  }, [draft]);

  const unlock = useAction((target: UnlockTarget) => api.access.unlock(target), {
    invalidate: [keys.loginLogs, keys.audit],
  });

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    const target = value.trim();
    if (!target) return;
    setError(null);
    try {
      await unlock.mutateAsync(by === "account" ? { username: target } : { ip: target });
    } catch (e) {
      // From a network that may not manage the server the endpoint pretends not to exist.
      setError(isApiError(e) && e.status === 404 ? t("loginLogs.unlock.unavailable") : describe(e));
      return;
    }
    toast.success(t("loginLogs.unlock.done", { target }));
    onClose();
  };

  return (
    <Modal
      open={draft !== null}
      onOpenChange={(open) => !open && !unlock.isPending && onClose()}
      title={t("loginLogs.unlock.title")}
      description={t("loginLogs.unlock.body")}
      className="max-w-md"
    >
      <form onSubmit={submit} className="flex flex-col gap-4">
        <div className="flex flex-col gap-1.5">
          <span className="text-[13px] font-medium">{t("loginLogs.unlock.by")}</span>
          <div>
            <Segmented
              label={t("loginLogs.unlock.by")}
              value={by}
              onChange={setBy}
              options={[
                { value: "account", label: t("loginLogs.unlock.byAccount") },
                { value: "ip", label: t("loginLogs.unlock.byIp") },
              ]}
            />
          </div>
        </div>
        <Field
          label={
            by === "account" ? t("loginLogs.unlock.accountField") : t("loginLogs.unlock.ipField")
          }
        >
          {(control) => (
            <Input
              {...control}
              mono={by === "ip"}
              autoComplete="off"
              spellCheck={false}
              autoCapitalize="none"
              value={value}
              onChange={(event) => setValue(event.target.value)}
            />
          )}
        </Field>
        <FormError message={error} />
        <div className="flex justify-end gap-2 pt-1">
          <Button onClick={onClose} disabled={unlock.isPending}>
            {t("action.cancel")}
          </Button>
          <Button
            type="submit"
            variant="primary"
            loading={unlock.isPending}
            disabled={!value.trim()}
          >
            {t("loginLogs.unlock.confirm")}
          </Button>
        </div>
      </form>
    </Modal>
  );
}
