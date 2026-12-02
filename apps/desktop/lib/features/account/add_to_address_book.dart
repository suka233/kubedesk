import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../home/home_styles.dart';
import 'account_support.dart';
import 'address_book_controller.dart';
import 'devices_widgets.dart';
import 'sign_in_dialog.dart';

/// The address book chosen last, offered first the next time.
String? _lastBookId;

/// Forgets the remembered choice; for tests that must not depend on each other.
@visibleForTesting
void resetAddToAddressBookMemory() => _lastBookId = null;

/// Value of the "new address book" choice.
const String _kNewBook = '\u0000new';

/// What the dialog completes with when the sign-in ran out underneath it.
const String _kSignedOut = '\u0001signed-out';

/// Adds the recent connection [entry] to an address book of the signed-in
/// account. Without an account it explains why one is needed and offers to sign
/// in first; after signing in the flow carries on.
Future<void> addRecentToAddressBook(BuildContext context, RecentConnection entry) async {
  if (accountServiceOrNull() == null) return;
  if (accountServiceOrNull()!.currentUser == null) {
    final wantsSignIn = await showDialog<bool>(
      context: context,
      builder: (_) => const _SignInPrompt(),
    );
    if (wantsSignIn != true || !context.mounted) return;
    if (!await showSignInDialog(context) || !context.mounted) return;
  }
  final added = await showDialog<String>(
    context: context,
    builder: (_) => _AddToBookDialog(entry: entry),
  );
  if (added == null || !context.mounted) return;
  showKdToast(
    context,
    added == _kSignedOut ? context.l10n.addToBookSignedOut : context.l10n.addToBookDone(added),
    tone: added == _kSignedOut ? KdTone.warning : KdTone.neutral,
  );
}

class _SignInPrompt extends StatelessWidget {
  const _SignInPrompt();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return KdDialog(
      title: l.addToBookSignInTitle,
      icon: Icons.account_circle_outlined,
      maxWidth: 440,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l.addToBookSignIn),
        ),
      ],
      child: Text(
        l.addToBookSignInBody,
        style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: context.kd.textSecondary),
      ),
    );
  }
}

class _AddToBookDialog extends StatefulWidget {
  const _AddToBookDialog({required this.entry});

  final RecentConnection entry;

  @override
  State<_AddToBookDialog> createState() => _AddToBookDialogState();
}

class _AddToBookDialogState extends State<_AddToBookDialog> {
  final AccountService _account = accountServiceOrNull()!;
  late final TextEditingController _alias = TextEditingController(
    text: widget.entry.alias.trim().isNotEmpty
        ? widget.entry.alias.trim()
        : (hasDistinctName(widget.entry.name, widget.entry.peerId) ? widget.entry.name.trim() : ''),
  );
  final TextEditingController _newName = TextEditingController();

  List<AddressBook>? _books;
  final Map<String, bool> _has = {};
  String? _selected;
  bool _loadFailed = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _alias.dispose();
    _newName.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _loadFailed = false);
    try {
      final books = await _account.addressBooks();
      final lists = await Future.wait([for (final b in books) _account.entries(b.id)]);
      if (!mounted) return;
      final id = widget.entry.peerId.toLowerCase();
      setState(() {
        _books = books;
        for (var i = 0; i < books.length; i++) {
          _has[books[i].id] = lists[i].any((e) => e.deviceId.toLowerCase() == id);
        }
        final free = books.where((b) => _has[b.id] != true).toList();
        final last = free.where((b) => b.id == _lastBookId).firstOrNull;
        _selected = books.isEmpty ? _kNewBook : (last ?? free.firstOrNull)?.id;
      });
    } on KdError catch (e) {
      if (!mounted) return;
      if (e.code == KdErrorCode.notSignedIn) {
        Navigator.of(context).pop(_kSignedOut);
        return;
      }
      setState(() => _loadFailed = true);
    }
  }

  bool get _creating => _selected == _kNewBook;

  bool get _canAdd {
    if (_busy || _books == null || _selected == null) return false;
    return !_creating || _newName.text.trim().isNotEmpty;
  }

  Future<void> _add() async {
    if (!_canAdd) return;
    final l = context.l10n;
    setState(() {
      _busy = true;
      _error = null;
    });
    final alias = _alias.text.trim();
    try {
      var book = _selected!;
      var name = '';
      if (_creating) {
        final created = await _account.createAddressBook(_newName.text.trim());
        book = created.id;
        name = created.name;
        // The book exists now; a retry after a failed add must not create another.
        _books = [...?_books, created];
        _has[book] = false;
        _selected = book;
      } else {
        name = _books!.firstWhere((b) => b.id == book).name;
      }
      await _account.addEntry(
        book,
        deviceId: widget.entry.peerId,
        alias: alias.isEmpty ? null : alias,
      );
      _lastBookId = book;
      AddressBookSync.changed();
      if (mounted) Navigator.of(context).pop(name);
    } on KdError catch (e) {
      if (!mounted) return;
      if (e.code == KdErrorCode.notSignedIn) {
        Navigator.of(context).pop(_kSignedOut);
        return;
      }
      setState(() {
        _busy = false;
        if (e.code == KdErrorCode.exists && _selected != null) {
          _has[_selected!] = true;
          _selected = null;
          _error = l.addressBookExists;
        } else {
          _error = e.code == KdErrorCode.invalidArgument
              ? l.addressBookInvalid
              : l.addressBookFailed;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final e = widget.entry;
    final books = _books;
    return KdDialog(
      title: l.addToBookTitle,
      icon: Icons.collections_bookmark_outlined,
      maxWidth: 460,
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          onPressed: _canAdd ? () => unawaited(_add()) : null,
          child: _busy
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const ButtonSpinner(),
                    const SizedBox(width: 8),
                    Text(l.addressBookAddAction),
                  ],
                )
              : Text(_creating ? l.addToBookCreateAndAdd : l.addressBookAddAction),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              DeviceAvatar(platform: e.platform, online: e.online, dimmed: e.online == false),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      deviceDisplayName(l, name: e.name, id: e.peerId, platform: e.platform),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600, fontSize: 14),
                    ),
                    Text(
                      e.peerId,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: monoStyle(
                        context,
                        size: 12,
                        weight: FontWeight.w400,
                        color: t.textTertiary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: KdTokens.s20),
          Text(l.addToBookChoose, style: text.labelLarge!.copyWith(color: t.textSecondary)),
          const SizedBox(height: KdTokens.s8),
          if (_loadFailed)
            KdBanner(
              tone: KdTone.warning,
              title: l.addToBookLoadFailed,
              actions: [
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, KdTokens.compactControlHeight),
                  ),
                  onPressed: () => unawaited(_load()),
                  child: Text(l.actionRetry),
                ),
              ],
            )
          else if (books == null)
            Semantics(
              label: l.myDevicesLoading,
              child: const Padding(
                padding: EdgeInsets.symmetric(vertical: KdTokens.s12),
                child: KdProgressBar(value: null, height: 4),
              ),
            )
          else ...[
            for (final b in books)
              _BookChoice(
                key: ValueKey('book-choice-${b.id}'),
                label: b.name,
                note: _has[b.id] == true ? l.addToBookAlready : null,
                selected: _selected == b.id,
                enabled: !_busy && _has[b.id] != true,
                onTap: () => setState(() {
                  _selected = b.id;
                  _error = null;
                }),
              ),
            _BookChoice(
              key: const ValueKey('book-choice-new'),
              label: l.addToBookNew,
              icon: Icons.add_rounded,
              selected: _creating,
              enabled: !_busy,
              onTap: () => setState(() {
                _selected = _kNewBook;
                _error = null;
              }),
            ),
            if (_creating) ...[
              const SizedBox(height: KdTokens.s8),
              TextField(
                controller: _newName,
                autofocus: books.isNotEmpty,
                enabled: !_busy,
                textInputAction: TextInputAction.next,
                onChanged: (_) => setState(() => _error = null),
                decoration: InputDecoration(
                  labelText: l.addToBookNewName,
                  hintText: l.addressBookNameHint,
                ),
              ),
            ],
          ],
          const SizedBox(height: KdTokens.s16),
          TextField(
            controller: _alias,
            enabled: !_busy,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => unawaited(_add()),
            decoration: InputDecoration(labelText: l.addressBookAliasLabel),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: KdTokens.s12),
              child: Semantics(
                liveRegion: true,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.error_outline_rounded, size: 16, color: t.danger),
                    const SizedBox(width: KdTokens.s8),
                    Expanded(
                      child: Text(_error!, style: text.bodySmall!.copyWith(color: t.danger)),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// One radio-style choice of the book list. A disabled one (the device is
/// already in that book) says so.
class _BookChoice extends StatelessWidget {
  const _BookChoice({
    super.key,
    required this.label,
    required this.selected,
    required this.enabled,
    required this.onTap,
    this.note,
    this.icon,
  });

  final String label;
  final String? note;
  final IconData? icon;
  final bool selected;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final color = enabled ? t.textPrimary : t.textTertiary;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      enabled: enabled,
      label: note == null ? label : '$label, $note',
      child: ExcludeSemantics(
        child: InkWell(
          borderRadius: BorderRadius.circular(KdTokens.rControl),
          onTap: enabled ? onTap : null,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: KdTokens.s8, vertical: 6),
            child: Row(
              children: [
                Icon(
                  selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                  size: 20,
                  color: selected ? t.accent : t.textTertiary,
                ),
                const SizedBox(width: KdTokens.s12),
                if (icon != null) ...[
                  Icon(icon, size: 18, color: color),
                  const SizedBox(width: 6),
                ],
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodyLarge!.copyWith(fontSize: 14, color: color),
                  ),
                ),
                if (note != null) ...[
                  const SizedBox(width: KdTokens.s8),
                  Text(note!, style: text.bodySmall!.copyWith(color: t.textTertiary)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
