import type { Role, User } from "@kubedesk/api-client";
import { Pencil, Plus, Trash2, Users } from "lucide-react";
import { type FormEvent, useMemo, useState } from "react";
import { useApi, useCurrentUser } from "../app/context";
import { useDescribeError } from "../app/errors";
import { keys, useAction, useUsers } from "../app/queries";
import { useI18n } from "../i18n";
import { cx } from "../lib/cx";
import { Badge } from "../ui/badge";
import { Button, IconButton } from "../ui/button";
import { ConfirmDialog, Modal } from "../ui/dialog";
import { Field, Input, Select, Switch } from "../ui/form";
import { PageHeader } from "../ui/layout";
import { EmptyState, FormError } from "../ui/states";
import { type Column, DataTable, ROW_CONTROL, ROW_LINK } from "../ui/table";
import { useToast } from "../ui/toast";

export function UsersPage() {
  const { t, formatRelative } = useI18n();
  const api = useApi();
  const toast = useToast();
  const me = useCurrentUser();
  const users = useUsers();
  const [editing, setEditing] = useState<User | "new" | null>(null);
  const [deleting, setDeleting] = useState<User | null>(null);

  const remove = useAction((id: string) => api.users.remove(id), {
    invalidate: [keys.users, keys.devices, keys.addressBooks],
  });

  const columns = useMemo<Array<Column<User>>>(
    () => [
      {
        id: "user",
        header: t("users.col.user"),
        sort: (a, b) => (a.display_name || a.username).localeCompare(b.display_name || b.username),
        cell: (u) => (
          <div className="min-w-0">
            <button
              type="button"
              onClick={() => setEditing(u)}
              className={cx(
                ROW_LINK,
                "block max-w-full truncate rounded text-left font-medium text-fg hover:text-accent-text",
              )}
            >
              {u.display_name || u.username}
              {u.id === me?.id ? (
                <span className="ml-1.5 font-normal text-muted">({t("common.you")})</span>
              ) : null}
            </button>
            <p className="text-xs text-muted">@{u.username}</p>
          </div>
        ),
      },
      {
        id: "role",
        header: t("users.col.role"),
        sort: (a, b) => a.role.localeCompare(b.role),
        cell: (u) => (
          <Badge tone={u.role === "admin" ? "accent" : "neutral"}>{t(`role.${u.role}`)}</Badge>
        ),
      },
      {
        id: "twofa",
        header: t("users.col.twofa"),
        hideBelow: "md",
        sort: (a, b) => Number(a.totp_enabled) - Number(b.totp_enabled),
        cell: (u) => (
          <Badge tone={u.totp_enabled ? "success" : "neutral"}>
            {u.totp_enabled ? t("users.twofa.on") : t("users.twofa.off")}
          </Badge>
        ),
      },
      {
        id: "status",
        header: t("users.col.status"),
        hideBelow: "sm",
        sort: (a, b) => Number(a.disabled) - Number(b.disabled),
        cell: (u) => (
          <Badge tone={u.disabled ? "danger" : "success"}>
            {u.disabled ? t("users.status.disabled") : t("users.status.active")}
          </Badge>
        ),
      },
      {
        id: "last",
        header: t("users.col.lastLogin"),
        hideBelow: "lg",
        sort: (a, b) => (a.last_login_at ?? "").localeCompare(b.last_login_at ?? ""),
        cell: (u) => (
          <span className="whitespace-nowrap text-muted">
            {u.last_login_at ? formatRelative(u.last_login_at) : t("common.never")}
          </span>
        ),
      },
      {
        id: "actions",
        header: <span className="sr-only">{t("common.actions")}</span>,
        align: "right",
        cell: (u) => (
          <span className={cx(ROW_CONTROL, "inline-flex gap-0.5")}>
            <IconButton
              size="sm"
              label={`${t("action.edit")}: ${u.username}`}
              onClick={() => setEditing(u)}
              icon={<Pencil className="size-4" aria-hidden />}
            />
            <IconButton
              size="sm"
              variant="danger-ghost"
              label={`${t("action.delete")}: ${u.username}`}
              disabled={u.id === me?.id}
              onClick={() => setDeleting(u)}
              icon={<Trash2 className="size-4" aria-hidden />}
            />
          </span>
        ),
      },
    ],
    [t, formatRelative, me?.id],
  );

  return (
    <>
      <PageHeader
        title={t("users.title")}
        description={t("users.description")}
        actions={
          <Button
            variant="primary"
            icon={<Plus className="size-4" aria-hidden />}
            onClick={() => setEditing("new")}
          >
            {t("users.new")}
          </Button>
        }
      />
      <DataTable
        caption={t("users.title")}
        columns={columns}
        rows={users.data}
        rowKey={(u) => u.id}
        loading={users.isPending}
        error={users.isError ? users.error : undefined}
        onRetry={() => void users.refetch()}
        defaultSort={{ id: "user", direction: "asc" }}
        empty={
          <EmptyState
            icon={<Users className="size-5" aria-hidden />}
            title={t("users.empty.title")}
            description={t("users.empty.body")}
          />
        }
      />

      <Modal
        open={editing !== null}
        onOpenChange={(open) => !open && setEditing(null)}
        title={editing === "new" ? t("users.form.createTitle") : t("users.form.editTitle")}
      >
        {editing ? (
          <UserForm
            user={editing === "new" ? null : editing}
            isSelf={editing !== "new" && editing.id === me?.id}
            onClose={() => setEditing(null)}
            onDone={(message) => toast.success(message)}
          />
        ) : null}
      </Modal>

      <ConfirmDialog
        open={deleting !== null}
        onOpenChange={(open) => !open && setDeleting(null)}
        title={t("users.delete.title")}
        description={
          deleting
            ? t("users.delete.body", { name: deleting.display_name || deleting.username })
            : ""
        }
        confirmLabel={t("users.delete.action")}
        confirmText={deleting?.username}
        onConfirm={async () => {
          if (!deleting) return;
          await remove.mutateAsync(deleting.id);
          toast.success(t("users.deleted"));
        }}
      />
    </>
  );
}

function UserForm({
  user,
  isSelf,
  onClose,
  onDone,
}: {
  user: User | null;
  isSelf: boolean;
  onClose: () => void;
  onDone: (message: string) => void;
}) {
  const { t } = useI18n();
  const api = useApi();
  const describe = useDescribeError();
  const [username, setUsername] = useState(user?.username ?? "");
  const [displayName, setDisplayName] = useState(user?.display_name ?? "");
  const [password, setPassword] = useState("");
  const [role, setRole] = useState<Role>(user?.role ?? "user");
  const [disabled, setDisabled] = useState(user?.disabled ?? false);
  const [touched, setTouched] = useState(false);

  const save = useAction(
    () =>
      user
        ? api.users.update(user.id, {
            display_name: displayName.trim(),
            role,
            disabled,
            ...(password ? { password } : {}),
          })
        : api.users.create({
            username: username.trim(),
            display_name: displayName.trim(),
            password,
            role,
          }),
    { invalidate: [keys.users] },
  );

  const passwordTooShort = password.length > 0 && password.length < 8;
  const invalid = !user ? !username.trim() || password.length < 8 : passwordTooShort;

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    setTouched(true);
    if (invalid) return;
    try {
      await save.mutateAsync(undefined);
    } catch {
      return;
    }
    onDone(user ? t("toast.saved") : t("users.created"));
    onClose();
  };

  return (
    <form onSubmit={submit} className="flex flex-col gap-4" noValidate>
      <Field
        label={t("users.form.username")}
        hint={user ? undefined : t("users.form.usernameHint")}
        required={!user}
      >
        {(control) => (
          <Input
            {...control}
            value={username}
            onChange={(e) => setUsername(e.target.value)}
            disabled={user !== null}
            autoComplete="off"
            autoCapitalize="none"
            spellCheck={false}
          />
        )}
      </Field>
      <Field label={t("users.form.displayName")}>
        {(control) => (
          <Input
            {...control}
            value={displayName}
            onChange={(e) => setDisplayName(e.target.value)}
            maxLength={60}
          />
        )}
      </Field>
      <Field
        label={user ? t("users.form.resetPassword") : t("users.form.password")}
        hint={user ? t("users.form.resetPasswordHint") : t("users.form.passwordHint")}
        required={!user}
        error={
          touched && (passwordTooShort || (!user && password.length < 8))
            ? t("users.form.passwordHint")
            : undefined
        }
      >
        {(control) => (
          <Input
            {...control}
            type="password"
            autoComplete="new-password"
            value={password}
            onChange={(e) => setPassword(e.target.value)}
          />
        )}
      </Field>
      <Field label={t("users.form.role")}>
        {(control) => (
          <Select
            {...control}
            value={role}
            onChange={(e) => setRole(e.target.value as Role)}
            disabled={isSelf}
          >
            <option value="user">{t("role.user")}</option>
            <option value="admin">{t("role.admin")}</option>
          </Select>
        )}
      </Field>
      {user ? (
        <Switch
          checked={disabled}
          onChange={setDisabled}
          disabled={isSelf}
          label={t("users.form.disabled")}
          description={isSelf ? t("users.form.selfLocked") : t("users.form.disabledHint")}
        />
      ) : null}
      <FormError message={save.error ? describe(save.error) : null} />
      <div className="flex justify-end gap-2">
        <Button onClick={onClose}>{t("action.cancel")}</Button>
        <Button type="submit" variant="primary" loading={save.isPending}>
          {user ? t("action.saveChanges") : t("action.create")}
        </Button>
      </div>
    </form>
  );
}
