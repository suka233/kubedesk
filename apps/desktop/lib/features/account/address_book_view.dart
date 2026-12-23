import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../connect/saved_password.dart';
import '../home/home_styles.dart';
import '../rdp/rdp_open.dart';
import 'address_book_controller.dart';
import 'address_book_dialogs.dart';
import 'address_book_recent_picker.dart';
import 'devices_view.dart' show kAccountListCap;
import 'devices_widgets.dart';

/// The account's address books: a book chooser, the entries of the chosen
/// book and the actions to add, edit, remove and connect.
class AddressBookView extends StatefulWidget {
  const AddressBookView({
    super.key,
    required this.controller,
    required this.onConnect,
  });

  final AddressBookController controller;

  /// Starts a connection to the device with this ID.
  final ValueChanged<String> onConnect;

  @override
  State<AddressBookView> createState() => _AddressBookViewState();
}

class _AddressBookViewState extends State<AddressBookView> {
  bool _showAll = false;

  AddressBookController get _c => widget.controller;

  Future<void> _deleteBook(AddressBook book) async {
    final l = context.l10n;
    final done = await showAddressBookConfirmDialog(
      context,
      title: l.addressBookDeleteTitle(book.name),
      body: l.addressBookDeleteBody,
      confirmLabel: l.actionDelete,
      run: _c.deleteSelected,
    );
    if (done && mounted) setState(() => _showAll = false);
  }

  Future<void> _addFromRecent() async {
    final added = await showAddFromRecentDialog(context, _c);
    if (added > 0 && mounted) showKdToast(context, context.l10n.bookPickerDone(added));
  }

  Future<void> _removeEntry(AddressBookEntry entry) {
    final l = context.l10n;
    return showAddressBookConfirmDialog(
      context,
      title: l.addressBookRemoveTitle(entry.alias ?? entry.deviceId),
      body: l.addressBookRemoveBody,
      confirmLabel: l.addressBookRemove,
      run: () => _c.removeEntry(entry.id),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: _c,
      builder: (context, _) {
        final books = _c.books;
        if (books == null) {
          if (_c.error != null) {
            return _ErrorBanner(title: l.addressBookLoadErrorTitle, onRetry: _c.load);
          }
          return const _Loading();
        }
        if (books.isEmpty) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              StaleNotice(show: _c.stale, onRetry: _c.load),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: KdTokens.s8),
                child: KdEmptyState(
                  icon: Icons.collections_bookmark_outlined,
                  title: l.addressBookNoBooksTitle,
                  message: l.addressBookNoBooksBody,
                  action: FilledButton.icon(
                    onPressed: () => unawaited(showAddressBookNameDialog(context, _c)),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: Text(l.addressBookCreateFirst),
                  ),
                ),
              ),
            ],
          );
        }
        final book = _c.selected ?? books.first;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            StaleNotice(show: _c.stale, onRetry: _c.load),
            Padding(
              padding: const EdgeInsets.fromLTRB(KdTokens.s8, 0, KdTokens.s8, KdTokens.s8),
              child: Row(
                children: [
                  Flexible(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: _BookSelector(
                        books: books,
                        selected: book,
                        onSelected: (b) {
                          setState(() => _showAll = false);
                          unawaited(_c.select(b.id));
                        },
                      ),
                    ),
                  ),
                  const SizedBox(width: KdTokens.s4),
                  KdIconButton(
                    icon: Icons.create_new_folder_outlined,
                    tooltip: l.addressBookNew,
                    onPressed: () => unawaited(showAddressBookNameDialog(context, _c)),
                  ),
                  KdIconButton(
                    icon: Icons.delete_outline_rounded,
                    tooltip: l.addressBookDelete,
                    tone: KdTone.danger,
                    onPressed: () => unawaited(_deleteBook(book)),
                  ),
                ],
              ),
            ),
            _entries(context, book),
          ],
        );
      },
    );
  }

  Widget _entries(BuildContext context, AddressBook book) {
    final l = context.l10n;
    final entries = _c.entries;
    if (entries == null) {
      if (_c.error != null) {
        return _ErrorBanner(title: l.addressBookLoadErrorTitle, onRetry: _c.reloadEntries);
      }
      return const _Loading();
    }
    final addButtons = Wrap(
      spacing: KdTokens.s8,
      runSpacing: KdTokens.s8,
      children: [
        OutlinedButton.icon(
          onPressed: () => unawaited(showAddressBookEntryDialog(context, _c)),
          icon: const Icon(Icons.add_rounded, size: 18),
          label: Text(l.addressBookAddDevice),
        ),
        OutlinedButton.icon(
          onPressed: () => unawaited(_addFromRecent()),
          icon: const Icon(Icons.history_rounded, size: 18),
          label: Text(l.bookFromRecent),
        ),
      ],
    );
    if (entries.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: KdTokens.s8),
        child: KdEmptyState(
          icon: Icons.devices_other_rounded,
          title: l.addressBookEmptyTitle,
          message: l.addressBookEmptyBody,
          action: addButtons,
        ),
      );
    }
    final shown = _showAll ? entries : entries.take(kAccountListCap).toList();
    return FocusTraversalGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final e in shown)
            _EntryRow(
              key: ValueKey('${book.id}/${e.id}'),
              entry: e,
              onConnect: () => widget.onConnect(e.deviceId),
              onEdit: () => unawaited(showAddressBookEntryDialog(context, _c, entry: e)),
              onRemove: () => unawaited(_removeEntry(e)),
            ),
          if (entries.length > kAccountListCap)
            Padding(
              padding: const EdgeInsets.fromLTRB(KdTokens.s8, KdTokens.s4, 0, 0),
              child: ShowAllToggle(
                expanded: _showAll,
                allLabel: l.myDevicesShowAll(entries.length),
                lessLabel: l.myDevicesShowLess,
                onChanged: (v) => setState(() => _showAll = v),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(KdTokens.s8, KdTokens.s8, KdTokens.s8, KdTokens.s8),
            child: Align(alignment: Alignment.centerLeft, child: addButtons),
          ),
        ],
      ),
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) => Semantics(
    label: context.l10n.myDevicesLoading,
    child: const Padding(
      padding: EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s12, KdTokens.s16, KdTokens.s16),
      child: KdProgressBar(value: null, height: 4),
    ),
  );
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.title, required this.onRetry});

  final String title;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s8, 0, KdTokens.s8, KdTokens.s8),
      child: KdBanner(
        tone: KdTone.warning,
        title: title,
        message: l.myDevicesErrorBody,
        actions: [
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, KdTokens.compactControlHeight),
            ),
            onPressed: onRetry,
            child: Text(l.actionRetry),
          ),
        ],
      ),
    );
  }
}

/// The current book's name as a menu button that lists every book.
class _BookSelector extends StatelessWidget {
  const _BookSelector({required this.books, required this.selected, required this.onSelected});

  final List<AddressBook> books;
  final AddressBook selected;
  final ValueChanged<AddressBook> onSelected;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return MenuAnchor(
      menuChildren: [
        for (final b in books)
          MenuItemButton(
            leadingIcon: Icon(
              b.id == selected.id ? Icons.check_rounded : null,
              size: 18,
              color: t.accent,
            ),
            onPressed: () => onSelected(b),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 240),
              child: Text(b.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          ),
      ],
      builder: (context, controller, _) => Tooltip(
        message: l.addressBookSelect,
        child: OutlinedButton(
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, KdTokens.compactControlHeight),
            padding: const EdgeInsets.only(left: 12, right: 6),
          ),
          onPressed: () => controller.isOpen ? controller.close() : controller.open(),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.collections_bookmark_outlined, size: 16, color: t.textSecondary),
              const SizedBox(width: 8),
              Flexible(
                child: Text(selected.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
              const SizedBox(width: 2),
              const Icon(Icons.expand_more_rounded, size: 18),
            ],
          ),
        ),
      ),
    );
  }
}

class _EntryRow extends StatelessWidget {
  const _EntryRow({
    super.key,
    required this.entry,
    required this.onConnect,
    required this.onEdit,
    required this.onRemove,
  });

  final AddressBookEntry entry;
  final VoidCallback onConnect;
  final VoidCallback onEdit;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final e = entry;
    final alias = e.alias?.trim() ?? '';
    final hasAlias = alias.isNotEmpty;
    final title = hasAlias ? alias : e.deviceId;
    // The server says which device it is: its platform and the name it reports.
    final reported = e.deviceName?.trim() ?? '';
    final deviceName = reported.isNotEmpty && reported != title ? reported : null;
    // The server's answer when the book was read: true, false, or null when it
    // could not tell (then no state is shown).
    final online = e.online;
    final platform = e.platform ?? DevicePlatform.unknown;
    final note = e.note?.trim() ?? '';
    return AccountRowShell(
      semanticsLabel: [
        hasAlias ? '$alias, ${e.deviceId}' : e.deviceId,
        if (online != null) online ? l.homeRecentOnline : l.homeRecentOffline,
      ].join(', '),
      onActivate: onConnect,
      builder: (context, active, busy) => Row(
        children: [
          DeviceAvatar(platform: platform, online: online, dimmed: online == false),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: hasAlias
                      ? text.bodyLarge!.copyWith(fontWeight: FontWeight.w600, fontSize: 14)
                      : monoStyle(context, size: 14, weight: FontWeight.w600),
                ),
                if (hasAlias || deviceName != null || online != null) ...[
                  const SizedBox(height: 1),
                  Wrap(
                    spacing: KdTokens.s8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (hasAlias)
                        Text(
                          e.deviceId,
                          style: monoStyle(
                            context,
                            size: 12,
                            weight: FontWeight.w400,
                            color: t.textTertiary,
                          ),
                        ),
                      if (deviceName != null)
                        Text(
                          deviceName,
                          style: text.bodySmall!.copyWith(color: t.textTertiary, fontSize: 11.5),
                        ),
                      if (online != null)
                        Text(
                          online ? l.homeRecentOnline : l.homeRecentOffline,
                          style: text.bodySmall!.copyWith(
                            color: online ? t.success : t.textTertiary,
                            fontSize: 11.5,
                          ),
                        ),
                    ],
                  ),
                ],
                if (e.tags.isNotEmpty) ...[
                  const SizedBox(height: 5),
                  TagChips(tags: e.tags, limit: 3),
                ],
                if (note.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    note,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall!.copyWith(color: t.textTertiary),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: KdTokens.s8),
          RowConnectButton(label: l.addressBookConnect, onPressed: busy ? null : onConnect),
          MenuAnchor(
            menuChildren: [
              if (RdpMenuItem.offeredFor(platform)) RdpMenuItem(peerId: e.deviceId, name: title),
              MenuItemButton(
                leadingIcon: const Icon(Icons.edit_outlined, size: 18),
                onPressed: onEdit,
                child: Text(l.addressBookEdit),
              ),
              const Divider(height: 8),
              SavedPasswordMenuItem(
                peerId: e.deviceId,
                onForget: () =>
                    unawaited(forgetSavedPassword(context, peerId: e.deviceId, name: title)),
              ),
              MenuItemButton(
                leadingIcon: Icon(Icons.delete_outline_rounded, size: 18, color: t.danger),
                onPressed: onRemove,
                child: Text(l.addressBookRemove, style: TextStyle(color: t.danger)),
              ),
            ],
            builder: (context, controller, _) => KdIconButton(
              icon: Icons.more_horiz_rounded,
              tooltip: l.addressBookMore,
              onPressed: () => controller.isOpen ? controller.close() : controller.open(),
            ),
          ),
        ],
      ),
    );
  }
}
