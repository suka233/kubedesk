import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../connect/connect_flow.dart';
import '../connect/saved_password.dart';
import '../home/device_tile.dart';
import '../home/home_styles.dart';
import '../home/list_refresh.dart';
import 'account_support.dart';
import 'add_to_address_book.dart' show addressBookErrorText;
import 'address_book_controller.dart';
import 'address_book_sheets.dart';
import 'sign_in_sheet.dart';
import 'stale_notice.dart';

/// How often the open book is read again to keep the online states current.
const Duration kAddressBookRefreshInterval = Duration(seconds: 30);

/// Starts a connection to [deviceId]; the page's default opens the usual
/// connection flow. Tests replace it.
typedef AddressBookConnect = void Function(BuildContext context, String deviceId, {bool viewOnly});

void _connectWithFlow(BuildContext context, String deviceId, {bool viewOnly = false}) {
  unawaited(
    ConnectFlow.run(
      context,
      ConnectRequest(peerId: deviceId, path: ConnectPath.auto, viewOnly: viewOnly),
    ),
  );
}

/// What the actions sheet of an entry returns.
enum _EntryAction { connect, connectViewOnly, alias, forgetPassword, remove }

/// The signed-in account's address books: the chosen book's devices with their
/// online state, one tap to connect, and the ways to fill a book from the
/// recent connections. Asks to sign in when nobody is, but not while the
/// account of the previous run is still being restored. Pulling the page down tries the server
/// again and reads the books again; the books also read themselves every half minute, when the
/// server comes back and when the app returns to the foreground, and a failed read keeps the
/// last list on screen with a line that says so.
class AddressBookPage extends StatefulWidget {
  const AddressBookPage({super.key, this.onConnect = _connectWithFlow});

  final AddressBookConnect onConnect;

  @override
  State<AddressBookPage> createState() => _AddressBookPageState();
}

class _AddressBookPageState extends State<AddressBookPage> with WidgetsBindingObserver {
  AccountService? _account;
  StreamSubscription<AccountUser?>? _sub;
  StreamSubscription<ServerStatus>? _statusSub;
  bool _serverOnline = false;
  AddressBookController? _controller;
  Timer? _refresh;
  AccountUser? _user;
  bool _restoring = false;

  /// The server answered `not_signed_in` although a user is remembered.
  bool _expired = false;

  bool get _signedIn => _user != null && !_expired;

  @override
  void initState() {
    super.initState();
    final account = accountServiceOrNull();
    _account = account;
    if (account == null) return;
    _user = account.currentUser;
    _restoring = account.restoring;
    _sub = account.userChanges.listen((user) {
      if (!mounted) return;
      setState(() {
        _user = user;
        _restoring = account.restoring;
        _expired = false;
        _sync();
      });
    });
    final client = KubeDeskClient.instance;
    _serverOnline = client.currentServerStatus.isOnline;
    _statusSub = client.serverStatus.listen((status) {
      final wasOnline = _serverOnline;
      _serverOnline = status.isOnline;
      if (!wasOnline && status.isOnline) unawaited(_controller?.refreshQuietly());
    });
    WidgetsBinding.instance.addObserver(this);
    _sync();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_sub?.cancel());
    unawaited(_statusSub?.cancel());
    _drop();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The home page asks the server to reconnect; the books are read again here.
    if (state == AppLifecycleState.resumed) unawaited(_controller?.refreshQuietly());
  }

  /// Pulling the page down: the server connection first, then the books. Ends when they are in
  /// or have failed, or after a while, so the spinner never keeps turning.
  Future<void> _pull() async {
    await requestServerReconnect();
    await _controller?.load(quiet: true).timeout(kPullRefreshTimeout, onTimeout: () {});
  }

  void _sync() {
    final account = _account;
    if (account == null || !_signedIn) {
      _drop();
      return;
    }
    if (_controller != null) return;
    final controller = AddressBookController(
      account,
      onNotSignedIn: () {
        if (mounted) {
          setState(() {
            _expired = true;
            _drop();
          });
        }
      },
    );
    _controller = controller;
    unawaited(controller.load());
    _refresh = Timer.periodic(
      kAddressBookRefreshInterval,
      (_) => unawaited(controller.refreshQuietly()),
    );
  }

  void _drop() {
    _refresh?.cancel();
    _refresh = null;
    _controller?.dispose();
    _controller = null;
  }

  Future<void> _signIn() async {
    final signedIn = await showSignInSheet(context);
    if (signedIn && mounted && _expired) {
      setState(() {
        _expired = false;
        _sync();
      });
    }
  }

  Future<void> _newBook(AddressBookController c) async {
    final l = context.l10n;
    await showKdSheet<String>(
      context,
      title: l.addressBookCreate,
      builder: (_) => BookTextSheet(
        label: l.targetsBookNameLabel,
        action: l.addressBookCreateAction,
        initial: (c.books?.isEmpty ?? true) ? l.targetsBookNameDefault : '',
        icon: Icons.collections_bookmark_outlined,
        submit: c.create,
      ),
    );
  }

  Future<void> _chooseBook(AddressBookController c) async {
    final l = context.l10n;
    final picked = await showKdSheet<Object>(
      context,
      title: l.addressBookSwitchTitle,
      builder: (_) => BookChoiceSheet(controller: c),
    );
    if (!mounted) return;
    if (picked is AddressBook) {
      unawaited(c.select(picked.id));
    } else if (picked == BookSheetResult.create) {
      await _newBook(c);
    } else if (picked == BookSheetResult.delete) {
      await _deleteBook(c);
    }
  }

  Future<void> _deleteBook(AddressBookController c) async {
    final book = c.selected;
    if (book == null) return;
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final ok = await confirmBookChange(
      context,
      title: l.addressBookDeleteTitle(book.name),
      body: l.addressBookDeleteBody,
      action: l.actionDelete,
    );
    if (!ok) return;
    try {
      await c.deleteSelected();
    } on KdError catch (e) {
      showToastOn(messenger, addressBookErrorText(l, e));
    }
  }

  Future<void> _addFromRecent(AddressBookController c) async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final added = await showKdSheet<int>(
      context,
      title: l.addressBookPickerTitle,
      builder: (_) => RecentPickerSheet(controller: c),
    );
    if (added != null && added > 0) showToastOn(messenger, l.addressBookDone(added));
  }

  Future<void> _entryActions(AddressBookController c, AddressBookEntry entry) async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final book = c.selected;
    final name = _names(entry).title;
    final hasAlias = (entry.alias ?? '').trim().isNotEmpty;
    final hasPassword = await SavedPasswords.has(entry.deviceId);
    if (!mounted) return;
    final action = await showKdSheet<_EntryAction>(
      context,
      title: name,
      builder: (sheet) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
        child: KdListGroup(
          children: [
            KdNavRow(
              icon: Icons.arrow_forward_rounded,
              title: l.homeRecentConnect,
              onTap: () => Navigator.pop(sheet, _EntryAction.connect),
            ),
            KdNavRow(
              icon: Icons.visibility_outlined,
              title: l.homeRecentConnectViewOnly,
              onTap: () => Navigator.pop(sheet, _EntryAction.connectViewOnly),
            ),
            KdNavRow(
              key: const ValueKey('entry-alias'),
              icon: Icons.label_outline_rounded,
              title: hasAlias ? l.targetsActionAliasEdit : l.targetsActionAlias,
              onTap: () => Navigator.pop(sheet, _EntryAction.alias),
            ),
            if (hasPassword)
              KdNavRow(
                key: const ValueKey('entry-forget-password'),
                icon: Icons.key_off_outlined,
                title: l.forgetPasswordAction,
                onTap: () => Navigator.pop(sheet, _EntryAction.forgetPassword),
              ),
            KdNavRow(
              key: const ValueKey('entry-remove'),
              icon: Icons.delete_outline_rounded,
              tone: KdTone.danger,
              title: l.addressBookRemove,
              onTap: () => Navigator.pop(sheet, _EntryAction.remove),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case _EntryAction.connect:
        widget.onConnect(context, entry.deviceId, viewOnly: false);
      case _EntryAction.connectViewOnly:
        widget.onConnect(context, entry.deviceId, viewOnly: true);
      case _EntryAction.alias:
        final saved = await showKdSheet<String>(
          context,
          title: l.addressBookAliasTitle(book?.name ?? ''),
          builder: (_) => BookTextSheet(
            label: l.targetsAliasLabel,
            hint: l.targetsAliasHint,
            helper: l.addressBookAliasHelper,
            action: l.actionSave,
            initial: entry.alias ?? '',
            allowEmpty: true,
            icon: Icons.label_outline_rounded,
            submit: (text) => c.setAlias(entry.id, text),
          ),
        );
        if (saved != null) {
          showToastOn(messenger, saved.isEmpty ? l.targetsAliasRemoved : l.targetsAliasSaved);
        }
      case _EntryAction.forgetPassword:
        await forgetSavedPassword(context, peerId: entry.deviceId, name: name);
      case _EntryAction.remove:
        final ok = await confirmBookChange(
          context,
          title: l.addressBookRemoveTitle(name),
          body: l.addressBookRemoveBody,
          action: l.addressBookRemove,
        );
        if (!ok) return;
        try {
          await c.removeEntry(entry.id);
          showToastOn(messenger, l.addressBookRemoved);
        } on KdError catch (e) {
          showToastOn(messenger, addressBookErrorText(l, e));
        }
      case null:
        break;
    }
  }

  /// The title and the device's own name of an entry: its alias, else the name
  /// the device reports, else the ID. The device name is the second line when an
  /// alias hides it.
  ({String title, String? ownName}) _names(AddressBookEntry e) {
    final alias = (e.alias ?? '').trim();
    final reported = (e.deviceName ?? '').trim();
    final own = hasDistinctName(reported, e.deviceId) ? reported : null;
    if (alias.isNotEmpty) return (title: alias, ownName: own != alias ? own : null);
    return (title: own ?? e.deviceId, ownName: null);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final c = _controller;
    return KdPage(
      title: l.addressBookTitle,
      actions: [
        if (c != null)
          ListenableBuilder(
            listenable: c,
            builder: (context, _) => c.books == null
                ? const SizedBox.shrink()
                : c.loading
                ? const SizedBox.square(
                    dimension: kdMinTouchTarget,
                    child: Center(
                      child: SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  )
                : KdIconButton(
                    key: const ValueKey('book-refresh'),
                    icon: Icons.refresh_rounded,
                    tooltip: l.actionRefresh,
                    size: kdMinTouchTarget,
                    iconSize: 20,
                    onPressed: () => unawaited(c.load()),
                  ),
          ),
      ],
      body: LayoutBuilder(
        builder: (context, box) {
          // Keep the content readable in landscape and on tablets.
          final side = box.maxWidth > 640 + 2 * KdTokens.s16
              ? (box.maxWidth - 640) / 2
              : KdTokens.s16;
          final t = context.kd;
          return RefreshIndicator(
            key: const ValueKey('book-pull-refresh'),
            onRefresh: _pull,
            color: t.accent,
            backgroundColor: t.surface,
            child: ListView(
              // A short page can still be pulled down.
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(side, KdTokens.s4, side, KdTokens.s32),
              children: [
                if (_restoring)
                  _Loading(label: l.addressBookLoading)
                else if (_account == null || !_signedIn || c == null)
                  _SignedOutCard(onSignIn: () => unawaited(_signIn()))
                else
                  ListenableBuilder(listenable: c, builder: (context, _) => _body(context, c)),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _body(BuildContext context, AddressBookController c) {
    final l = context.l10n;
    final books = c.books;
    final error = c.error;
    if (books == null) {
      if (error != null) return _LoadError(error: error, onRetry: () => unawaited(c.load()));
      return _Loading(label: l.addressBookLoading);
    }
    if (books.isEmpty) {
      return KdCard(
        padding: const EdgeInsets.symmetric(vertical: KdTokens.s16),
        child: KdEmptyState(
          icon: Icons.collections_bookmark_outlined,
          title: l.addressBookNoBooksTitle,
          message: l.addressBookNoBooksBody,
          action: FilledButton.icon(
            key: const ValueKey('book-create-first'),
            onPressed: () => unawaited(_newBook(c)),
            icon: const Icon(Icons.add_rounded, size: 18),
            label: Text(l.addressBookCreate),
          ),
        ),
      );
    }
    final book = c.selected ?? books.first;
    final entries = c.entries;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Nothing to show of this book: the failure on its own. With a list on screen only a
        // quiet line says that it is the last one.
        if (error != null && entries == null) ...[
          _LoadError(error: error, onRetry: () => unawaited(c.load())),
          const SizedBox(height: KdTokens.s12),
        ],
        AnimatedSize(
          duration: KdTokens.fast,
          curve: KdTokens.curve,
          alignment: Alignment.topCenter,
          child: c.stale
              ? Padding(
                  padding: const EdgeInsets.only(bottom: KdTokens.s12),
                  child: StaleNotice(onRetry: () => unawaited(c.load())),
                )
              : const SizedBox(width: double.infinity),
        ),
        _BookBar(book: book, count: entries?.length, onTap: () => unawaited(_chooseBook(c))),
        const SizedBox(height: KdTokens.s12),
        if (entries == null)
          error == null ? _Loading(label: l.addressBookLoading) : const SizedBox.shrink()
        else if (entries.isEmpty)
          KdCard(
            padding: const EdgeInsets.symmetric(vertical: KdTokens.s16),
            child: KdEmptyState(
              icon: Icons.devices_other_rounded,
              title: l.addressBookEmptyTitle,
              message: l.addressBookEmptyBody,
            ),
          )
        else
          KdListGroup(
            children: [
              for (final e in entries)
                _EntryRow(
                  key: ValueKey('entry-${e.id}'),
                  entry: e,
                  title: _names(e).title,
                  ownName: _names(e).ownName,
                  platform: e.platform ?? DevicePlatform.unknown,
                  onTap: () => widget.onConnect(context, e.deviceId, viewOnly: false),
                  onMore: () => unawaited(_entryActions(c, e)),
                ),
            ],
          ),
        if (entries != null) ...[
          const SizedBox(height: KdTokens.s16),
          OutlinedButton.icon(
            key: const ValueKey('book-add-recent'),
            onPressed: () => unawaited(_addFromRecent(c)),
            icon: const Icon(Icons.history_rounded, size: 18),
            label: Text(l.addressBookAddRecent),
          ),
        ],
      ],
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => KdCard(
    padding: const EdgeInsets.all(KdTokens.s20),
    child: Row(
      children: [
        const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
        const SizedBox(width: KdTokens.s12),
        Expanded(
          child: Text(
            label,
            style: Theme.of(
              context,
            ).textTheme.bodyMedium!.copyWith(color: context.kd.textSecondary),
          ),
        ),
      ],
    ),
  );
}

class _LoadError extends StatelessWidget {
  const _LoadError({required this.error, required this.onRetry});

  final KdError error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final message = switch (error.code) {
      KdErrorCode.notSignedIn => l.myDevicesErrorExpired,
      KdErrorCode.network => l.myDevicesErrorNetwork,
      _ => l.myDevicesErrorOther,
    };
    return KdBanner(
      key: const ValueKey('book-load-error'),
      tone: KdTone.warning,
      title: l.addressBookLoadErrorTitle,
      message: message,
      icon: Icons.cloud_off_rounded,
      actions: [OutlinedButton(onPressed: onRetry, child: Text(l.actionRetry))],
    );
  }
}

class _SignedOutCard extends StatelessWidget {
  const _SignedOutCard({required this.onSignIn});

  final VoidCallback onSignIn;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return KdCard(
      key: const ValueKey('book-signed-out'),
      padding: const EdgeInsets.all(KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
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
                child: Icon(Icons.collections_bookmark_outlined, size: 20, color: t.accent),
              ),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l.addressBookSignedOutTitle,
                      style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l.addressBookSignedOutBody,
                      style: text.bodyMedium!.copyWith(color: t.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: KdTokens.s16),
          FilledButton(
            key: const ValueKey('book-sign-in'),
            onPressed: onSignIn,
            child: Text(l.signInAction),
          ),
        ],
      ),
    );
  }
}

/// The chosen book's name and size; a tap opens the list of books.
class _BookBar extends StatelessWidget {
  const _BookBar({required this.book, required this.count, required this.onTap});

  final AddressBook book;
  final int? count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return KdListGroup(
      children: [
        Semantics(
          button: true,
          label: '${l.addressBookSwitchTip}: ${book.name}',
          excludeSemantics: true,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              key: const ValueKey('book-bar'),
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 56),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: KdTokens.s16,
                    vertical: KdTokens.s8,
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.collections_bookmark_outlined, size: 20, color: t.accent),
                      const SizedBox(width: KdTokens.s12),
                      Expanded(
                        child: Text(
                          book.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (count != null) ...[
                        const SizedBox(width: KdTokens.s8),
                        Text(
                          l.addressBookCount(count!),
                          style: text.bodySmall!.copyWith(color: t.textTertiary),
                        ),
                      ],
                      const SizedBox(width: KdTokens.s4),
                      Icon(Icons.unfold_more_rounded, size: 20, color: t.textTertiary),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// One device of the chosen book: icon with its online dot, the name, the ID and
/// the online state; a tap connects.
class _EntryRow extends StatelessWidget {
  const _EntryRow({
    super.key,
    required this.entry,
    required this.title,
    required this.ownName,
    required this.platform,
    required this.onTap,
    required this.onMore,
  });

  final AddressBookEntry entry;
  final String title;
  final String? ownName;
  final DevicePlatform platform;
  final VoidCallback onTap;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    // Three states: online, offline, and null when the server cannot tell,
    // which shows neither a dot nor a word.
    final online = entry.online;
    final status = online == null ? '' : (online ? l.homeRecentOnline : l.homeRecentOffline);
    final titleIsId = title == entry.deviceId;
    final row = Row(
      children: [
        DeviceTile(icon: platformIcon(platform), online: online),
        const SizedBox(width: KdTokens.s12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: titleIsId
                    ? monoStyle(context, size: 15, weight: FontWeight.w600, letterSpacing: 0)
                    : text.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
              ),
              if (ownName != null)
                Text(
                  ownName!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodySmall!.copyWith(color: t.textSecondary),
                ),
              if (!titleIsId || status.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text.rich(
                  TextSpan(
                    children: [
                      if (!titleIsId)
                        TextSpan(
                          text: entry.deviceId,
                          style: monoStyle(
                            context,
                            size: 12,
                            weight: FontWeight.w400,
                            color: t.textTertiary,
                            letterSpacing: 0,
                          ),
                        ),
                      if (status.isNotEmpty)
                        TextSpan(
                          text: titleIsId ? status : ' · $status',
                          style: text.bodySmall!.copyWith(
                            color: online! ? t.success : t.textTertiary,
                          ),
                        ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ],
          ),
        ),
        KdIconButton(
          icon: Icons.more_horiz_rounded,
          tooltip: l.homeRecentMore,
          size: kdMinTouchTarget + 4,
          iconSize: 22,
          onPressed: onMore,
        ),
        const SizedBox(width: KdTokens.s4),
      ],
    );
    return Semantics(
      button: true,
      label: [
        title,
        ?ownName,
        if (!titleIsId) entry.deviceId,
        status,
      ].where((s) => s.isNotEmpty).join(', '),
      onLongPress: onMore,
      excludeSemantics: true,
      // The group paints a solid surface; this Material keeps the ripple above it.
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          onLongPress: onMore,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 64),
            child: Padding(
              padding: const EdgeInsets.only(
                left: KdTokens.s16,
                top: KdTokens.s8,
                bottom: KdTokens.s8,
              ),
              child: row,
            ),
          ),
        ),
      ),
    );
  }
}
