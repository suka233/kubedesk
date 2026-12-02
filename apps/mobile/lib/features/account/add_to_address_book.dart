import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../home/device_tile.dart';
import '../home/home_styles.dart';
import 'account_support.dart';
import 'sign_in_sheet.dart';

/// Adds a recent connection to one of the signed-in account's address books.
/// Asks to sign in first when needed, then which book (a first one can be made
/// on the spot), and confirms with a short message. Does nothing when the client
/// has no accounts.
Future<void> addRecentToAddressBook(BuildContext context, RecentConnection recent) async {
  final account = accountServiceOrNull();
  if (account == null) return;
  final l = context.l10n;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (account.currentUser == null) {
    final wantsSignIn = await showKdSheet<bool>(
      context,
      title: l.targetsBookSignInTitle,
      builder: (_) => const _SignInNeeded(),
    );
    if (wantsSignIn != true || !context.mounted) return;
    if (!await showSignInSheet(context) || !context.mounted) return;
  }
  final book = await showKdSheet<AddressBook>(
    context,
    title: l.targetsBookTitle,
    builder: (_) => AddressBookPickSheet(recent: recent, account: account),
  );
  if (book != null) showToastOn(messenger, l.targetsBookAdded(book.name));
}

/// Words for a failed address book request.
String addressBookErrorText(AppLocalizations l, KdError error) => switch (error.code) {
  KdErrorCode.network => l.targetsBookErrNetwork,
  KdErrorCode.exists => l.targetsBookErrExists,
  KdErrorCode.notSignedIn => l.targetsBookErrSignedOut,
  AccountErrorCode.forbidden => l.targetsBookErrForbidden,
  _ => l.targetsBookErrOther,
};

class _SignInNeeded extends StatelessWidget {
  const _SignInNeeded();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: t.accentSoft,
                  borderRadius: BorderRadius.circular(KdTokens.rControl),
                ),
                child: Icon(Icons.contacts_outlined, size: 20, color: t.accent),
              ),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Text(
                  l.targetsBookSignInBody,
                  style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
                ),
              ),
            ],
          ),
          const SizedBox(height: KdTokens.s20),
          FilledButton(
            key: const ValueKey('book-sign-in'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l.targetsBookSignInAction),
          ),
          const SizedBox(height: KdTokens.s8),
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l.targetsBookNotNow),
          ),
        ],
      ),
    );
  }
}

class _Book {
  const _Book(this.book, {required this.hasDevice});

  final AddressBook book;
  final bool hasDevice;
}

/// Content of the sheet that chooses the address book for [recent] and adds
/// it. Pops with the book it was added to.
class AddressBookPickSheet extends StatefulWidget {
  const AddressBookPickSheet({super.key, required this.recent, required this.account});

  final RecentConnection recent;
  final AccountService account;

  @override
  State<AddressBookPickSheet> createState() => _AddressBookPickSheetState();
}

class _AddressBookPickSheetState extends State<AddressBookPickSheet> {
  late final TextEditingController _alias = TextEditingController(
    text: widget.recent.alias.trim().isNotEmpty
        ? widget.recent.alias.trim()
        : (hasDistinctName(widget.recent.name, widget.recent.peerId)
              ? widget.recent.name.trim()
              : ''),
  );
  final TextEditingController _newName = TextEditingController();
  List<_Book>? _books;
  String? _selected;
  AddressBook? _created;
  bool _loadFailed = false;
  bool _busy = false;
  KdError? _error;

  @override
  void initState() {
    super.initState();
    _alias.addListener(() => setState(() => _error = null));
    _newName.addListener(() => setState(() => _error = null));
    unawaited(_load());
  }

  @override
  void dispose() {
    _alias.dispose();
    _newName.dispose();
    super.dispose();
  }

  bool _isSame(String deviceId) => deviceId.toLowerCase() == widget.recent.peerId.toLowerCase();

  Future<void> _load() async {
    setState(() {
      _books = null;
      _loadFailed = false;
    });
    try {
      final books = await widget.account.addressBooks();
      final loaded = await Future.wait([
        for (final book in books)
          () async {
            try {
              final entries = await widget.account.entries(book.id);
              return _Book(book, hasDevice: entries.any((e) => _isSame(e.deviceId)));
            } on KdError {
              return _Book(book, hasDevice: false);
            }
          }(),
      ]);
      if (!mounted) return;
      setState(() {
        _books = loaded;
        _selected = loaded.where((b) => !b.hasDevice).firstOrNull?.book.id;
        if (loaded.isEmpty && _newName.text.isEmpty) {
          _newName.text = context.l10n.targetsBookNameDefault;
        }
      });
    } on Object {
      if (mounted) setState(() => _loadFailed = true);
    }
  }

  bool get _noBooks => _books != null && _books!.isEmpty;

  bool get _canAdd => !_busy && (_noBooks ? _newName.text.trim().isNotEmpty : _selected != null);

  Future<void> _add() async {
    if (!_canAdd) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      var book = _created ?? _books!.where((b) => b.book.id == _selected).firstOrNull?.book;
      if (_noBooks && book == null) {
        // Kept, so that a retry after a failed add does not make a second one.
        book = _created = await widget.account.createAddressBook(_newName.text.trim());
      }
      final alias = _alias.text.trim();
      await widget.account.addEntry(
        book!.id,
        deviceId: widget.recent.peerId,
        alias: alias.isEmpty ? null : alias,
      );
      if (mounted) Navigator.of(context).pop(book);
    } on Object catch (e) {
      if (!mounted) return;
      final error = e is KdError ? e : KdError('unknown', '$e');
      setState(() {
        _busy = false;
        _error = error;
        if (error.code == KdErrorCode.exists) {
          _books = [
            for (final b in _books ?? const <_Book>[])
              if (b.book.id == _selected) _Book(b.book, hasDevice: true) else b,
          ];
          _selected = null;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final recent = widget.recent;
    final books = _books;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              DeviceTile(icon: platformIcon(recent.platform), online: recent.online),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      recent.alias.trim().isNotEmpty
                          ? recent.alias.trim()
                          : deviceDisplayName(
                              l,
                              name: recent.name,
                              id: recent.peerId,
                              platform: recent.platform,
                            ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
                    ),
                    Text(
                      recent.peerId,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: monoStyle(
                        context,
                        size: 12,
                        weight: FontWeight.w400,
                        color: t.textTertiary,
                        letterSpacing: 0,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: KdTokens.s16),
          if (_loadFailed)
            KdBanner(
              key: const ValueKey('book-load-failed'),
              tone: KdTone.danger,
              title: l.targetsBookLoadFailed,
              icon: Icons.error_outline_rounded,
              actions: [
                TextButton(onPressed: () => unawaited(_load()), child: Text(l.actionRetry)),
              ],
            )
          else if (books == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: KdTokens.s24),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2.4)),
            )
          else ...[
            if (books.isEmpty) ...[
              Text(
                l.targetsBookNone,
                style: text.bodyMedium!.copyWith(color: t.textSecondary),
              ),
              const SizedBox(height: KdTokens.s16),
              TextField(
                key: const ValueKey('book-new-name'),
                controller: _newName,
                enabled: !_busy,
                maxLength: 64,
                buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: l.targetsBookNameLabel,
                  prefixIcon: const Icon(Icons.contacts_outlined),
                ),
              ),
            ] else ...[
              Padding(
                padding: const EdgeInsets.only(bottom: KdTokens.s8),
                child: Text(
                  l.targetsBookPick,
                  style: text.labelLarge!.copyWith(color: t.textSecondary),
                ),
              ),
              KdListGroup(
                children: [
                  for (final item in books)
                    _BookRow(
                      key: ValueKey('book-${item.book.id}'),
                      item: item,
                      selected: _selected == item.book.id,
                      onTap: _busy || item.hasDevice
                          ? null
                          : () => setState(() {
                              _selected = item.book.id;
                              _error = null;
                            }),
                    ),
                ],
              ),
            ],
            const SizedBox(height: KdTokens.s12),
            TextField(
              key: const ValueKey('book-alias'),
              controller: _alias,
              enabled: !_busy,
              maxLength: 64,
              buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
              autocorrect: false,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => unawaited(_add()),
              decoration: InputDecoration(
                labelText: l.targetsBookAlias,
                hintText: l.targetsBookAliasHint,
                prefixIcon: const Icon(Icons.label_outline_rounded),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: KdTokens.s12),
              Semantics(
                liveRegion: true,
                child: Row(
                  key: const ValueKey('book-error'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(Icons.error_outline_rounded, size: 16, color: t.danger),
                    ),
                    const SizedBox(width: KdTokens.s8),
                    Expanded(
                      child: Text(
                        addressBookErrorText(l, _error!),
                        style: text.bodySmall!.copyWith(color: t.danger),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
          const SizedBox(height: KdTokens.s16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : () => Navigator.of(context).pop(),
                  child: Text(l.actionCancel),
                ),
              ),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: FilledButton(
                  key: const ValueKey('book-add'),
                  onPressed: _canAdd ? () => unawaited(_add()) : null,
                  child: _busy
                      ? SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2.2, color: t.textTertiary),
                        )
                      : Text(_noBooks ? l.targetsBookCreate : l.targetsBookAdd),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BookRow extends StatelessWidget {
  const _BookRow({super.key, required this.item, required this.selected, required this.onTap});

  final _Book item;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final added = item.hasDevice;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      selected: selected,
      enabled: !added,
      child: KdNavRow(
        title: item.book.name,
        subtitle: added ? l.targetsBookAlreadyAdded : null,
        leading: Icon(
          added
              ? Icons.check_circle_rounded
              : (selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded),
          color: added ? t.success : (selected ? t.accent : t.textTertiary),
        ),
        trailing: const SizedBox.shrink(),
        onTap: onTap,
      ),
    );
  }
}
