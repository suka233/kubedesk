import { type AddressBook, type AddressBookEntry, collectAll } from "@kubedesk/api-client";
import { useQuery } from "@tanstack/react-query";
import { getRouteApi } from "@tanstack/react-router";
import { BookUser, Pencil, Plus, Trash2 } from "lucide-react";
import { type FormEvent, useState } from "react";
import { useApi, useCurrentUser } from "../app/context";
import { useDescribeError } from "../app/errors";
import { deviceLabel, keys, useAction, useAllDevices, useUsers } from "../app/queries";
import { useI18n } from "../i18n";
import { cx } from "../lib/cx";
import { Badge } from "../ui/badge";
import { Button, IconButton } from "../ui/button";
import { ConfirmDialog, Modal } from "../ui/dialog";
import { CheckboxGroup, Field, Input, TagInput, Textarea } from "../ui/form";
import { Card, CardHeader, PageHeader } from "../ui/layout";
import { EmptyState, ErrorState, FormError, Skeleton } from "../ui/states";
import { type Column, DataTable, ROW_CONTROL } from "../ui/table";
import { useToast } from "../ui/toast";

const route = getRouteApi("/_authed/address-books");

export function AddressBooksPage() {
  const { t } = useI18n();
  const api = useApi();
  const toast = useToast();
  const search = route.useSearch();
  const navigate = route.useNavigate();
  const [editingBook, setEditingBook] = useState<AddressBook | "new" | null>(null);
  const [deletingBook, setDeletingBook] = useState<AddressBook | null>(null);

  const books = useQuery({
    queryKey: keys.addressBooks,
    queryFn: async () =>
      (await collectAll((cursor) => api.addressBooks.list({ limit: 200, cursor }))).items,
  });
  const selected = books.data?.find((b) => b.id === search.book) ?? books.data?.[0];

  const removeBook = useAction((id: string) => api.addressBooks.remove(id), {
    invalidate: [keys.addressBooks],
  });
  const entryCount = useQuery({
    queryKey: [...keys.addressBooks, selected?.id, "entries"],
    queryFn: async () =>
      (
        await collectAll((cursor) =>
          api.addressBooks.entries.list(selected?.id ?? "", { limit: 200, cursor }),
        )
      ).items,
    enabled: selected !== undefined,
  });

  return (
    <>
      <PageHeader
        title={t("ab.title")}
        description={t("ab.description")}
        actions={
          <Button
            variant="primary"
            icon={<Plus className="size-4" aria-hidden />}
            onClick={() => setEditingBook("new")}
          >
            {t("ab.newBook")}
          </Button>
        }
      />

      {books.isPending ? (
        <div className="grid grid-cols-[minmax(0,1fr)] gap-4 lg:grid-cols-[16rem_minmax(0,1fr)]">
          <Skeleton className="h-48" />
          <Skeleton className="h-64" />
        </div>
      ) : books.isError ? (
        <Card>
          <ErrorState error={books.error} onRetry={() => void books.refetch()} />
        </Card>
      ) : books.data.length === 0 ? (
        <Card>
          <EmptyState
            icon={<BookUser className="size-5" aria-hidden />}
            title={t("ab.empty.title")}
            description={t("ab.empty.body")}
            action={
              <Button variant="primary" onClick={() => setEditingBook("new")}>
                {t("ab.newBook")}
              </Button>
            }
          />
        </Card>
      ) : (
        <div className="grid grid-cols-[minmax(0,1fr)] items-start gap-4 lg:grid-cols-[16rem_minmax(0,1fr)]">
          <nav aria-label={t("ab.books")}>
            <ul className="m-0 flex list-none flex-col gap-1 rounded-lg border border-line bg-surface p-1.5 shadow-card">
              {books.data.map((book) => {
                const active = book.id === selected?.id;
                return (
                  <li key={book.id}>
                    <button
                      type="button"
                      aria-current={active ? "true" : undefined}
                      onClick={() =>
                        void navigate({
                          to: "/address-books",
                          search: { book: book.id },
                          replace: true,
                        })
                      }
                      className={cx(
                        "flex w-full flex-col rounded-md px-3 py-2 text-left transition-colors",
                        active ? "bg-accent-soft" : "hover:bg-surface-2",
                      )}
                    >
                      <span
                        className={cx(
                          "truncate text-sm font-medium",
                          active ? "text-accent-text" : "text-fg",
                        )}
                      >
                        {book.name}
                      </span>
                      <span className="text-xs text-muted">
                        {book.shared_with.length > 0
                          ? t("ab.sharedWith", { n: book.shared_with.length })
                          : t("ab.private")}
                      </span>
                    </button>
                  </li>
                );
              })}
            </ul>
          </nav>

          {selected ? (
            <Card>
              <CardHeader
                title={selected.name}
                description={
                  selected.shared_with.length > 0
                    ? t("ab.sharedWith", { n: selected.shared_with.length })
                    : t("ab.private")
                }
                actions={
                  <>
                    <IconButton
                      label={t("ab.editBook")}
                      onClick={() => setEditingBook(selected)}
                      icon={<Pencil className="size-4" aria-hidden />}
                    />
                    <IconButton
                      label={t("ab.deleteBook")}
                      variant="danger-ghost"
                      onClick={() => setDeletingBook(selected)}
                      icon={<Trash2 className="size-4" aria-hidden />}
                    />
                  </>
                }
              />
              <EntriesPanel book={selected} />
            </Card>
          ) : null}
        </div>
      )}

      <Modal
        open={editingBook !== null}
        onOpenChange={(open) => !open && setEditingBook(null)}
        title={editingBook === "new" ? t("ab.book.createTitle") : t("ab.book.editTitle")}
      >
        {editingBook ? (
          <BookForm
            book={editingBook === "new" ? null : editingBook}
            onClose={() => setEditingBook(null)}
            onSaved={(book, created) => {
              toast.success(created ? t("ab.book.created") : t("toast.saved"));
              if (created)
                void navigate({ to: "/address-books", search: { book: book.id }, replace: true });
            }}
          />
        ) : null}
      </Modal>

      <ConfirmDialog
        open={deletingBook !== null}
        onOpenChange={(open) => !open && setDeletingBook(null)}
        title={t("ab.book.delete.title")}
        description={
          deletingBook
            ? t("ab.book.delete.body", { name: deletingBook.name, n: entryCount.data?.length ?? 0 })
            : ""
        }
        confirmLabel={t("ab.book.delete.action")}
        onConfirm={async () => {
          if (!deletingBook) return;
          await removeBook.mutateAsync(deletingBook.id);
          toast.success(t("ab.book.deleted"));
          void navigate({ to: "/address-books", search: {}, replace: true });
        }}
      />
    </>
  );
}

function EntriesPanel({ book }: { book: AddressBook }) {
  const { t } = useI18n();
  const api = useApi();
  const toast = useToast();
  const devices = useAllDevices(5);
  const [editing, setEditing] = useState<AddressBookEntry | "new" | null>(null);
  const [deleting, setDeleting] = useState<AddressBookEntry | null>(null);

  const entries = useQuery({
    queryKey: [...keys.addressBooks, book.id, "entries"],
    queryFn: async () =>
      (await collectAll((cursor) => api.addressBooks.entries.list(book.id, { limit: 200, cursor })))
        .items,
  });
  const remove = useAction((id: string) => api.addressBooks.entries.remove(book.id, id), {
    invalidate: [[...keys.addressBooks, book.id, "entries"]],
  });

  const nameOf = (deviceId: string) => {
    const device = devices.data?.items.find((d) => d.id === deviceId);
    return device ? deviceLabel(device) : null;
  };

  const columns: Array<Column<AddressBookEntry>> = [
    {
      id: "device",
      header: t("ab.col.device"),
      sort: (a, b) => a.alias.localeCompare(b.alias),
      cell: (e) => (
        <div className="min-w-0">
          <p className="truncate font-medium">{e.alias || nameOf(e.device_id) || e.device_id}</p>
          <p className="font-mono text-xs text-muted">{e.device_id}</p>
        </div>
      ),
    },
    {
      id: "tags",
      header: t("ab.col.tags"),
      hideBelow: "sm",
      cell: (e) =>
        e.tags.length === 0 ? (
          <span className="text-faint">—</span>
        ) : (
          <span className="flex flex-wrap gap-1">
            {e.tags.map((tag) => (
              <Badge key={tag}>{tag}</Badge>
            ))}
          </span>
        ),
    },
    {
      id: "note",
      header: t("ab.col.note"),
      hideBelow: "md",
      cell: (e) => <span className="block max-w-[18rem] truncate text-muted">{e.note || "—"}</span>,
    },
    {
      id: "actions",
      header: <span className="sr-only">{t("common.actions")}</span>,
      align: "right",
      cell: (e) => (
        <span className={cx(ROW_CONTROL, "inline-flex gap-0.5")}>
          <IconButton
            size="sm"
            label={`${t("action.edit")}: ${e.alias || e.device_id}`}
            onClick={() => setEditing(e)}
            icon={<Pencil className="size-4" aria-hidden />}
          />
          <IconButton
            size="sm"
            variant="danger-ghost"
            label={`${t("action.remove")}: ${e.alias || e.device_id}`}
            onClick={() => setDeleting(e)}
            icon={<Trash2 className="size-4" aria-hidden />}
          />
        </span>
      ),
    },
  ];

  return (
    <div>
      <div className="flex items-center justify-between gap-3 px-5 py-3">
        <h3 className="text-sm font-semibold">{t("ab.entries")}</h3>
        <Button
          size="sm"
          icon={<Plus className="size-4" aria-hidden />}
          onClick={() => setEditing("new")}
        >
          {t("ab.newEntry")}
        </Button>
      </div>
      <div className="border-t border-line [&>div]:rounded-none [&>div]:border-0 [&>div]:shadow-none">
        <DataTable
          caption={t("ab.entries")}
          columns={columns}
          rows={entries.data}
          rowKey={(e) => e.id}
          loading={entries.isPending}
          error={entries.isError ? entries.error : undefined}
          onRetry={() => void entries.refetch()}
          defaultSort={{ id: "device", direction: "asc" }}
          empty={
            <EmptyState
              icon={<BookUser className="size-5" aria-hidden />}
              title={t("ab.entries.empty.title")}
              description={t("ab.entries.empty.body")}
              action={
                <Button
                  onClick={() => setEditing("new")}
                  icon={<Plus className="size-4" aria-hidden />}
                >
                  {t("ab.newEntry")}
                </Button>
              }
            />
          }
        />
      </div>

      <Modal
        open={editing !== null}
        onOpenChange={(open) => !open && setEditing(null)}
        title={editing === "new" ? t("ab.entry.createTitle") : t("ab.entry.editTitle")}
      >
        {editing ? (
          <EntryForm
            bookId={book.id}
            entry={editing === "new" ? null : editing}
            onClose={() => setEditing(null)}
            onDone={(created) => toast.success(created ? t("ab.entry.created") : t("toast.saved"))}
          />
        ) : null}
      </Modal>
      <ConfirmDialog
        open={deleting !== null}
        onOpenChange={(open) => !open && setDeleting(null)}
        title={t("ab.entry.delete.title")}
        description={
          deleting ? t("ab.entry.delete.body", { name: deleting.alias || deleting.device_id }) : ""
        }
        confirmLabel={t("ab.entry.delete.action")}
        onConfirm={async () => {
          if (!deleting) return;
          await remove.mutateAsync(deleting.id);
          toast.success(t("ab.entry.deleted"));
        }}
      />
    </div>
  );
}

function BookForm({
  book,
  onClose,
  onSaved,
}: {
  book: AddressBook | null;
  onClose: () => void;
  onSaved: (book: AddressBook, created: boolean) => void;
}) {
  const { t } = useI18n();
  const api = useApi();
  const describe = useDescribeError();
  const me = useCurrentUser();
  const users = useUsers();
  const [name, setName] = useState(book?.name ?? "");
  const [shared, setShared] = useState<string[]>(book?.shared_with ?? []);

  const save = useAction(
    () =>
      book
        ? api.addressBooks.update(book.id, { name: name.trim(), shared_with: shared })
        : api.addressBooks.create({ name: name.trim(), shared_with: shared }),
    { invalidate: [keys.addressBooks] },
  );

  const others = (users.data ?? []).filter((u) => u.id !== me?.id && !u.disabled);

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    let saved: AddressBook;
    try {
      saved = await save.mutateAsync(undefined);
    } catch {
      return;
    }
    onSaved(saved, book === null);
    onClose();
  };

  return (
    <form onSubmit={submit} className="flex flex-col gap-4">
      <Field label={t("ab.book.name")} required>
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
      <Field label={t("ab.book.share")} hint={t("ab.book.shareHint")}>
        {() =>
          others.length === 0 ? (
            <p className="text-[13px] text-muted">{t("ab.book.noUsers")}</p>
          ) : (
            <CheckboxGroup
              value={shared}
              onChange={setShared}
              options={others.map((u) => ({
                value: u.id,
                label: u.display_name || u.username,
                description: `@${u.username}`,
              }))}
            />
          )
        }
      </Field>
      <FormError message={save.error ? describe(save.error) : null} />
      <div className="flex justify-end gap-2">
        <Button onClick={onClose}>{t("action.cancel")}</Button>
        <Button type="submit" variant="primary" loading={save.isPending} disabled={!name.trim()}>
          {book ? t("action.saveChanges") : t("action.create")}
        </Button>
      </div>
    </form>
  );
}

function EntryForm({
  bookId,
  entry,
  onClose,
  onDone,
}: {
  bookId: string;
  entry: AddressBookEntry | null;
  onClose: () => void;
  onDone: (created: boolean) => void;
}) {
  const { t } = useI18n();
  const api = useApi();
  const describe = useDescribeError();
  const devices = useAllDevices(5);
  const [deviceId, setDeviceId] = useState(entry?.device_id ?? "");
  const [alias, setAlias] = useState(entry?.alias ?? "");
  const [tags, setTags] = useState(entry?.tags ?? []);
  const [note, setNote] = useState(entry?.note ?? "");

  const save = useAction(
    () => {
      const body = { device_id: deviceId.trim(), alias: alias.trim(), tags, note: note.trim() };
      return entry
        ? api.addressBooks.entries.update(bookId, entry.id, body)
        : api.addressBooks.entries.create(bookId, body);
    },
    { invalidate: [[...keys.addressBooks, bookId, "entries"]] },
  );

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    try {
      await save.mutateAsync(undefined);
    } catch {
      return;
    }
    onDone(entry === null);
    onClose();
  };

  const listId = `devices-${bookId}`;
  return (
    <form onSubmit={submit} className="flex flex-col gap-4">
      <Field label={t("ab.entry.device")} hint={t("ab.entry.deviceHint")} required>
        {(control) => (
          <>
            <Input
              {...control}
              mono
              list={listId}
              value={deviceId}
              onChange={(e) => setDeviceId(e.target.value)}
              autoComplete="off"
              spellCheck={false}
              required
            />
            <datalist id={listId}>
              {devices.data?.items.map((d) => (
                <option key={d.id} value={d.id}>
                  {deviceLabel(d)}
                </option>
              ))}
            </datalist>
          </>
        )}
      </Field>
      <Field label={t("ab.entry.alias")}>
        {(control) => (
          <Input
            {...control}
            value={alias}
            onChange={(e) => setAlias(e.target.value)}
            maxLength={80}
          />
        )}
      </Field>
      <Field label={t("ab.entry.tags")}>
        {(control) => (
          <TagInput
            {...control}
            value={tags}
            onChange={setTags}
            placeholder={t("devices.field.tagsPlaceholder")}
            removeLabel={(tag) => t("ab.removeTag", { tag })}
          />
        )}
      </Field>
      <Field label={t("ab.entry.note")}>
        {(control) => (
          <Textarea
            {...control}
            value={note}
            onChange={(e) => setNote(e.target.value)}
            rows={3}
            maxLength={300}
          />
        )}
      </Field>
      <FormError message={save.error ? describe(save.error) : null} />
      <div className="flex justify-end gap-2">
        <Button onClick={onClose}>{t("action.cancel")}</Button>
        <Button
          type="submit"
          variant="primary"
          loading={save.isPending}
          disabled={!deviceId.trim()}
        >
          {entry ? t("action.saveChanges") : t("action.add")}
        </Button>
      </div>
    </form>
  );
}
