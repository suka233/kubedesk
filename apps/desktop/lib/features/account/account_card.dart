import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'account_support.dart';
import 'address_book_controller.dart';
import 'address_book_view.dart';
import 'devices_controller.dart';
import 'devices_view.dart';
import 'sign_in_dialog.dart';

/// How often the device list (and the open address book) refreshes itself while
/// the card is on screen.
const Duration kDevicesRefreshInterval = Duration(seconds: 30);

enum _Tab { devices, books }

/// Home card with the account's devices and address books, or, when signed
/// out, a quiet note that signing in is optional with a small button to do it.
/// While the account of the previous run is being restored it shows a loading
/// state instead of the note. Renders nothing when the client has no accounts.
class AccountCard extends StatefulWidget {
  const AccountCard({super.key, required this.gap, required this.onConnect});

  /// Space above the card, drawn only while the card shows something.
  final double gap;

  /// Starts a connection to the device with this ID.
  final ValueChanged<String> onConnect;

  @override
  State<AccountCard> createState() => _AccountCardState();
}

class _AccountCardState extends State<AccountCard> {
  AccountService? _account;
  StreamSubscription<AccountUser?>? _userSub;
  StreamSubscription<ServerStatus>? _serverSub;
  StreamSubscription<DeviceClaimResult>? _claimSub;
  bool _serverOnline = false;
  AccountUser? _user;
  bool _restoring = false;

  /// The server answered `not_signed_in` although a user is remembered; the
  /// invitation shows until a sign-in happens.
  bool _expired = false;

  DevicesController? _devices;
  AddressBookController? _books;
  String? _controllersFor;
  Timer? _refresh;

  _Tab _tab = _Tab.devices;

  /// The address books load when their tab opens for the first time.
  bool _booksOpened = false;

  @override
  void initState() {
    super.initState();
    final account = accountServiceOrNull();
    _account = account;
    if (account == null) return;
    _user = account.currentUser;
    _restoring = account.restoring;
    _userSub = account.userChanges.listen((user) {
      if (!mounted) return;
      setState(() {
        _expired = false;
        _user = user;
        _restoring = account.restoring;
        _syncControllers();
      });
    });
    // The lists are read again, quietly, once the server is reachable again, and
    // once this computer has been added to the account.
    _serverOnline = KubeDeskClient.instance.currentServerStatus.isOnline;
    _serverSub = KubeDeskClient.instance.serverStatus.listen((status) {
      final back = status.isOnline && !_serverOnline;
      _serverOnline = status.isOnline;
      if (back && mounted) _refreshQuietly();
    });
    _claimSub = account.deviceClaimResults.listen((result) {
      if (result == DeviceClaimResult.added && mounted) unawaited(_devices?.load(quiet: true));
    });
    _syncControllers();
  }

  @override
  void dispose() {
    unawaited(_userSub?.cancel());
    unawaited(_serverSub?.cancel());
    unawaited(_claimSub?.cancel());
    _dropControllers();
    super.dispose();
  }

  bool get _signedIn => _user != null && !_expired;

  void _syncControllers() {
    final account = _account;
    final user = _user;
    if (account == null || user == null || _expired) {
      _dropControllers();
      return;
    }
    if (_controllersFor == user.id && _devices != null) return;
    _dropControllers();
    _controllersFor = user.id;
    void expired() {
      if (mounted) {
        setState(() {
          _expired = true;
          _syncControllers();
        });
      }
    }

    final devices = DevicesController(account, onNotSignedIn: expired);
    final books = AddressBookController(account, onNotSignedIn: expired);
    _devices = devices;
    _books = books;
    unawaited(devices.load());
    if (_booksOpened) unawaited(books.load());
    _refresh = Timer.periodic(kDevicesRefreshInterval, (_) {
      unawaited(devices.load(quiet: true));
      // Online states of the address book come with its entries.
      if (_booksOpened && _tab == _Tab.books) unawaited(books.refreshQuietly());
    });
  }

  /// Reads the device list and, once it has been opened, the address book again
  /// without showing progress.
  void _refreshQuietly() {
    unawaited(_devices?.load(quiet: true));
    if (_booksOpened) unawaited(_books?.refreshQuietly());
  }

  void _dropControllers() {
    _refresh?.cancel();
    _refresh = null;
    _devices?.dispose();
    _books?.dispose();
    _devices = null;
    _books = null;
    _controllersFor = null;
  }

  void _showTab(_Tab tab) {
    if (tab == _tab) return;
    final firstOpen = tab == _Tab.books && !_booksOpened;
    setState(() {
      _tab = tab;
      if (firstOpen) _booksOpened = true;
    });
    if (firstOpen) unawaited(_books?.load());
  }

  void _reload() {
    if (_tab == _Tab.devices) {
      unawaited(_devices?.load());
    } else {
      unawaited(_books?.load());
    }
  }

  Future<void> _signIn() async {
    final signedIn = await showSignInDialog(context);
    if (signedIn && mounted && _expired) {
      setState(() {
        _expired = false;
        _syncControllers();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_account == null) return const SizedBox.shrink();
    final l = context.l10n;
    final devices = _devices;
    final books = _books;
    // Signed out is a plain note, not a card: signing in is optional, so it stays below the
    // connect card in weight.
    if (!_restoring && (!_signedIn || devices == null || books == null)) {
      return Padding(
        padding: EdgeInsets.only(top: widget.gap),
        child: _SignedOut(onSignIn: () => unawaited(_signIn())),
      );
    }
    return Padding(
      padding: EdgeInsets.only(top: widget.gap),
      child: KdCard(
        padding: const EdgeInsets.fromLTRB(KdTokens.s8, KdTokens.s16, KdTokens.s8, KdTokens.s8),
        // Past the check above, the controllers are missing only while the account is restored.
        child: _restoring || devices == null || books == null
            ? const _Restoring()
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(
                      left: KdTokens.s8,
                      right: KdTokens.s4,
                      bottom: KdTokens.s12,
                    ),
                    child: Row(
                      children: [
                        Flexible(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: KdSegmented<_Tab>(
                                value: _tab,
                                onChanged: _showTab,
                                options: [
                                  KdSegment(
                                    _Tab.devices,
                                    l.myDevicesTab,
                                    icon: Icons.devices_rounded,
                                  ),
                                  KdSegment(
                                    _Tab.books,
                                    l.addressBookTab,
                                    icon: Icons.collections_bookmark_outlined,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: KdTokens.s8),
                        ListenableBuilder(
                          listenable: _tab == _Tab.devices ? devices : books,
                          builder: (context, _) {
                            final busy = _tab == _Tab.devices ? devices.loading : books.loading;
                            return busy
                                ? Tooltip(
                                    message: l.myDevicesRefreshing,
                                    child: const SizedBox.square(
                                      dimension: KdTokens.compactControlHeight,
                                      child: Center(
                                        child: SizedBox.square(
                                          dimension: 16,
                                          child: CircularProgressIndicator(strokeWidth: 2),
                                        ),
                                      ),
                                    ),
                                  )
                                : KdIconButton(
                                    icon: Icons.refresh_rounded,
                                    tooltip: l.actionRefresh,
                                    onPressed: _reload,
                                  );
                          },
                        ),
                      ],
                    ),
                  ),
                  // Both tabs stay built, so the chosen book and the lists survive a switch.
                  Visibility(
                    visible: _tab == _Tab.devices,
                    maintainState: true,
                    child: DevicesView(controller: devices, onConnect: widget.onConnect),
                  ),
                  if (_booksOpened)
                    Visibility(
                      visible: _tab == _Tab.books,
                      maintainState: true,
                      child: AddressBookView(controller: books, onConnect: widget.onConnect),
                    ),
                ],
              ),
      ),
    );
  }
}

/// Same loading bar as the device list, with the words it announces.
class _Restoring extends StatelessWidget {
  const _Restoring();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s4, KdTokens.s16, KdTokens.s12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l.myDevicesLoading,
            style: Theme.of(
              context,
            ).textTheme.bodyMedium!.copyWith(color: context.kd.textSecondary),
          ),
          const SizedBox(height: KdTokens.s12),
          const KdProgressBar(value: null, height: 4),
        ],
      ),
    );
  }
}

/// What signed out shows instead of the lists: a short note that signing in is optional and who
/// makes accounts, with a small text button. Deliberately lighter than the connect card above it.
class _SignedOut extends StatelessWidget {
  const _SignedOut({required this.onSignIn});

  final VoidCallback onSignIn;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final small = Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textSecondary);
    return Padding(
      // The text lines up with the text inside the connect card; the button's own padding
      // puts its label on the card's right inner edge.
      padding: const EdgeInsets.only(left: KdTokens.s24, right: KdTokens.s12),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.myDevicesSignedOutLead, style: small.copyWith(fontWeight: FontWeight.w600)),
                const SizedBox(height: 2),
                Text(l.myDevicesSignedOutNote, style: small),
              ],
            ),
          ),
          const SizedBox(width: KdTokens.s8),
          TextButton(
            key: const ValueKey('account-card-sign-in'),
            onPressed: onSignIn,
            child: Text(l.signInAction),
          ),
        ],
      ),
    );
  }
}
