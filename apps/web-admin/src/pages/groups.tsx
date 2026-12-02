import type { Group } from "@kubedesk/api-client";
import { useQuery } from "@tanstack/react-query";
import { Link } from "@tanstack/react-router";
import { Pencil, Plus, Trash2, Workflow } from "lucide-react";
import { type FormEvent, useMemo, useState } from "react";
import { useApi } from "../app/context";
import { useDescribeError } from "../app/errors";
import { keys, useAction, useGroups } from "../app/queries";
import { useI18n } from "../i18n";
import { cx } from "../lib/cx";
import { Badge } from "../ui/badge";
import { Button, IconButton } from "../ui/button";
import { ConfirmDialog, Modal } from "../ui/dialog";
import { Field, Input, Textarea } from "../ui/form";
import { Card, CardBody, CardHeader, PageHeader } from "../ui/layout";
import { EmptyState, ErrorState, FormError, Skeleton } from "../ui/states";
import { type Column, DataTable, ROW_CONTROL, ROW_LINK } from "../ui/table";
import { useToast } from "../ui/toast";

export function GroupsPage() {
  const { t, formatNumber } = useI18n();
  const api = useApi();
  const toast = useToast();
  const groups = useGroups();
  const tags = useQuery({ queryKey: keys.tags, queryFn: () => api.tags.list() });
  const [editing, setEditing] = useState<Group | "new" | null>(null);
  const [deleting, setDeleting] = useState<Group | null>(null);

  const remove = useAction((id: string) => api.groups.remove(id), {
    invalidate: [keys.groups, keys.devices, keys.policies, keys.tags],
  });

  const columns = useMemo<Array<Column<Group>>>(
    () => [
      {
        id: "name",
        header: t("groups.col.name"),
        sort: (a, b) => a.name.localeCompare(b.name),
        cell: (g) => (
          <button
            type="button"
            onClick={() => setEditing(g)}
            className={cx(ROW_LINK, "rounded text-left font-medium text-fg hover:text-accent-text")}
          >
            {g.name}
          </button>
        ),
      },
      {
        id: "description",
        header: t("groups.col.description"),
        hideBelow: "md",
        cell: (g) => (
          <span className="block max-w-[28rem] truncate text-muted">{g.description || "—"}</span>
        ),
      },
      {
        id: "devices",
        header: t("groups.col.devices"),
        align: "right",
        sort: (a, b) => a.device_count - b.device_count,
        cell: (g) => (
          <Link
            to="/devices"
            search={{ group: g.id }}
            title={t("groups.viewDevices")}
            className={cx(ROW_CONTROL, "tabular text-accent-text hover:underline")}
          >
            {formatNumber(g.device_count)}
          </Link>
        ),
      },
      {
        id: "actions",
        header: <span className="sr-only">{t("common.actions")}</span>,
        align: "right",
        cell: (g) => (
          <span className={cx(ROW_CONTROL, "inline-flex gap-0.5")}>
            <IconButton
              size="sm"
              label={`${t("action.edit")}: ${g.name}`}
              onClick={() => setEditing(g)}
              icon={<Pencil className="size-4" aria-hidden />}
            />
            <IconButton
              size="sm"
              variant="danger-ghost"
              label={`${t("action.delete")}: ${g.name}`}
              onClick={() => setDeleting(g)}
              icon={<Trash2 className="size-4" aria-hidden />}
            />
          </span>
        ),
      },
    ],
    [t, formatNumber],
  );

  return (
    <>
      <PageHeader
        title={t("groups.title")}
        description={t("groups.description")}
        actions={
          <Button
            variant="primary"
            icon={<Plus className="size-4" aria-hidden />}
            onClick={() => setEditing("new")}
          >
            {t("groups.new")}
          </Button>
        }
      />

      <DataTable
        caption={t("groups.title")}
        columns={columns}
        rows={groups.data}
        rowKey={(g) => g.id}
        loading={groups.isPending}
        error={groups.isError ? groups.error : undefined}
        onRetry={() => void groups.refetch()}
        defaultSort={{ id: "name", direction: "asc" }}
        empty={
          <EmptyState
            icon={<Workflow className="size-5" aria-hidden />}
            title={t("groups.empty.title")}
            description={t("groups.empty.body")}
            action={
              <Button variant="primary" onClick={() => setEditing("new")}>
                {t("groups.new")}
              </Button>
            }
          />
        }
      />

      <Card className="mt-6">
        <CardHeader title={t("groups.tags.title")} description={t("groups.tags.description")} />
        <CardBody>
          {tags.isPending ? (
            <Skeleton className="h-8 w-64" />
          ) : tags.isError ? (
            <ErrorState error={tags.error} onRetry={() => void tags.refetch()} className="py-4" />
          ) : tags.data.length === 0 ? (
            <p className="text-sm text-muted">{t("groups.tags.empty")}</p>
          ) : (
            <ul className="m-0 flex list-none flex-wrap gap-2 p-0">
              {tags.data.map((tag) => (
                <li key={tag.tag}>
                  <Link
                    to="/devices"
                    search={{ tag: tag.tag }}
                    className="inline-flex items-center gap-2 rounded-full border border-line bg-surface px-3 py-1 text-[13px] hover:border-accent hover:text-accent-text"
                  >
                    {tag.tag}
                    <Badge>{formatNumber(tag.count)}</Badge>
                  </Link>
                </li>
              ))}
            </ul>
          )}
        </CardBody>
      </Card>

      <GroupForm
        group={editing === "new" ? null : editing}
        open={editing !== null}
        onClose={() => setEditing(null)}
        onCreated={() => toast.success(t("groups.created"))}
      />
      <ConfirmDialog
        open={deleting !== null}
        onOpenChange={(open) => !open && setDeleting(null)}
        title={t("groups.delete.title")}
        description={
          deleting ? t("groups.delete.body", { name: deleting.name, n: deleting.device_count }) : ""
        }
        confirmLabel={t("groups.delete.action")}
        onConfirm={async () => {
          if (!deleting) return;
          await remove.mutateAsync(deleting.id);
          toast.success(t("groups.deleted"));
        }}
      />
    </>
  );
}

function GroupForm({
  group,
  open,
  onClose,
  onCreated,
}: {
  group: Group | null;
  open: boolean;
  onClose: () => void;
  onCreated: () => void;
}) {
  const { t } = useI18n();
  return (
    <Modal
      open={open}
      onOpenChange={(next) => !next && onClose()}
      title={group ? t("groups.form.editTitle") : t("groups.form.createTitle")}
    >
      {/* Mounted only while open, so the draft starts fresh every time. */}
      <GroupFormBody group={group} onClose={onClose} onCreated={onCreated} />
    </Modal>
  );
}

function GroupFormBody({
  group,
  onClose,
  onCreated,
}: {
  group: Group | null;
  onClose: () => void;
  onCreated: () => void;
}) {
  const { t } = useI18n();
  const api = useApi();
  const toast = useToast();
  const describe = useDescribeError();
  const [name, setName] = useState(group?.name ?? "");
  const [description, setDescription] = useState(group?.description ?? "");

  const save = useAction(
    () =>
      group
        ? api.groups.update(group.id, { name: name.trim(), description: description.trim() })
        : api.groups.create({ name: name.trim(), description: description.trim() }),
    { invalidate: [keys.groups] },
  );

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    try {
      await save.mutateAsync(undefined);
    } catch {
      return; // shown inline through `save.error`
    }
    if (group) toast.success(t("toast.saved"));
    else onCreated();
    onClose();
  };

  return (
    <form onSubmit={submit} className="flex flex-col gap-4">
      <Field label={t("groups.form.name")} required>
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
      <Field label={t("groups.form.description")} hint={t("groups.form.descriptionHint")}>
        {(control) => (
          <Textarea
            {...control}
            value={description}
            onChange={(e) => setDescription(e.target.value)}
            maxLength={200}
            rows={3}
          />
        )}
      </Field>
      <FormError message={save.error ? describe(save.error) : null} />
      <div className="flex justify-end gap-2">
        <Button onClick={onClose}>{t("action.cancel")}</Button>
        <Button type="submit" variant="primary" loading={save.isPending} disabled={!name.trim()}>
          {group ? t("action.saveChanges") : t("action.create")}
        </Button>
      </div>
    </form>
  );
}
