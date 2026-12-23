import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../connect/saved_password.dart';
import '../home/home_styles.dart';
import '../home/list_refresh.dart';
import '../home/relative_time.dart';
import 'account_support.dart';
import 'address_book_link.dart';
import 'address_book_sheets.dart' show confirmBookChange;
import 'sign_in_sheet.dart';
import 'stale_notice.dart';

/// How many devices the list shows before "Show all".
const int kMyDevicesCollapsedCount = 6;

/// The devices of the signed-in account, or a quiet note that signing in is optional, with a
/// small button to do it. While the account of the previous run is being restored it shows the
/// loading state instead of the note. Tapping a device connects to it; this
/// phone comes first and cannot be connected to, nor can an iPhone or iPad, and a device the
/// user owns can be taken out of the list from its "..." menu. When the list cannot be read
/// again it stays as it was, with a line that says so. While this phone is not in it, a line
/// above the list adds it or says why it is not there. Reads itself again when the server
/// comes back, when adding this phone finished later, and with the home page's pull-to-refresh.
/// Renders nothing when the client has no accounts.
class MyDevicesSection extends StatefulWidget {
  const MyDevicesSection({
    super.key,
    required this.onConnect,
    this.onOpenApp,
    this.gap = KdTokens.s24,
    this.now,
  });

  /// Starts a connection to the device with this ID.
  final ValueChanged<String> onConnect;

  /// Connects to the device with this ID to pick an application to use on the phone; null
  /// leaves the entry out.
  final ValueChanged<String>? onOpenApp;

  /// Space below the section, drawn only while the section shows something.
  final double gap;

  /// Clock for the "last seen" times; tests fix it.
  final DateTime Function()? now;

  @override
  State<MyDevicesSection> createState() => _MyDevicesSectionState();
}

class _MyDevicesSectionState extends State<MyDevicesSection> {
  AccountService? _account;
  StreamSubscription<AccountUser?>? _sub;
  StreamSubscription<ServerStatus>? _statusSub;
  StreamSubscription<DeviceClaimResult>? _claimSub;
  void Function()? _unregister;
  AccountUser? _user;
  bool _restoring = false;
  List<AccountDevice>? _devices;

  /// Why nothing can be shown: the first read failed, or the sign-in has expired.
  KdError? _error;

  /// The latest read failed while an older list is on screen.
  bool _stale = false;
  bool _loading = false;
  bool _showAll = false;
  bool _serverOnline = false;
  bool _claiming = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    final account = accountServiceOrNull();
    _account = account;
    if (account == null) return;
    _user = account.currentUser;
    _restoring = account.restoring;
    _sub = account.userChanges.listen(_userChanged);
    _claimSub = account.deviceClaimResults.listen(_claimResult);
    final client = KubeDeskClient.instance;
    _serverOnline = client.currentServerStatus.isOnline;
    _statusSub = client.serverStatus.listen(_serverChanged);
    _unregister = ListRefresh.home.add(_refreshFromOutside);
    if (_user != null) unawaited(_load());
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    unawaited(_statusSub?.cancel());
    unawaited(_claimSub?.cancel());
    _unregister?.call();
    super.dispose();
  }

  /// The server link came back: whatever the list missed in the meantime is read now.
  void _serverChanged(ServerStatus status) {
    final wasOnline = _serverOnline;
    _serverOnline = status.isOnline;
    if (!wasOnline && status.isOnline && mounted && _user != null && !_restoring) {
      unawaited(_load(quiet: true));
    }
  }

  /// Adding this phone finished, perhaps later than the sign-in (after the server came back):
  /// the list gains it without a word, and the line above the list follows the result.
  void _claimResult(DeviceClaimResult result) {
    if (!mounted) return;
    if (result == DeviceClaimResult.added && _user != null) unawaited(_load(quiet: true));
    setState(() {});
  }

  /// The home page's pull-to-refresh and its return to the foreground ask for this.
  Future<void> _refreshFromOutside({required bool quiet}) async {
    if (_user == null || _restoring) return;
    await _load(quiet: quiet);
  }

  void _userChanged(AccountUser? user) {
    if (!mounted) return;
    _restoring = _account?.restoring ?? false;
    if (user == null) {
      _generation++;
      setState(() {
        _user = null;
        _devices = null;
        _error = null;
        _stale = false;
        _loading = false;
        _showAll = false;
      });
    } else {
      setState(() => _user = user);
      unawaited(_load());
    }
  }

  /// Reads the list. A [quiet] read shows no progress. A read that fails keeps the list that is
  /// on screen and says so in a line above it; only with nothing to keep, or when the sign-in
  /// has expired, is the failure shown on its own.
  Future<void> _load({bool quiet = false}) async {
    final account = _account;
    if (account == null) return;
    final generation = ++_generation;
    if (!quiet) {
      setState(() {
        _loading = true;
        if (_devices == null) _error = null;
      });
    }
    try {
      final list = await account.devices();
      if (!mounted || generation != _generation) return;
      setState(() {
        _devices = _sorted(list);
        _loading = false;
        _error = null;
        _stale = false;
      });
    } on Object catch (e) {
      if (!mounted || generation != _generation) return;
      final error = e is KdError ? e : KdError('unknown', '$e');
      final keepList = _devices != null && error.code != KdErrorCode.notSignedIn;
      setState(() {
        _loading = false;
        _stale = keepList;
        _error = keepList ? null : error;
      });
    }
  }

  /// This device first, then the online devices, then the offline ones.
  List<AccountDevice> _sorted(List<AccountDevice> list) => [
    for (final d in list)
      if (d.isLocal) d,
    for (final d in list)
      if (!d.isLocal && d.online) d,
    for (final d in list)
      if (!d.isLocal && !d.online) d,
  ];

  /// Whether the signed-in user owns [device]; only then it can be taken out of the list.
  bool _owns(AccountDevice device) {
    final user = _user;
    return user != null && device.ownerId != null && device.ownerId == user.id;
  }

  Future<void> _addThisDevice() async {
    final account = _account;
    if (account == null || _claiming) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final l = context.l10n;
    setState(() => _claiming = true);
    DeviceClaimResult result;
    try {
      result = await account.claimThisDevice();
    } on KdError {
      result = DeviceClaimResult.failed;
    }
    if (mounted) setState(() => _claiming = false);
    announceClaimResult(
      messenger,
      l,
      result,
      retry: () => unawaited(retryDeviceClaim(messenger, l, account)),
    );
    // A phone that was already in the account is missing from a list that is out of date.
    if (result == DeviceClaimResult.alreadyOwned && mounted) unawaited(_load(quiet: true));
  }

  Future<void> _remove(AccountDevice device, String name) async {
    final account = _account;
    if (account == null) return;
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final sure = await confirmBookChange(
      context,
      title: l.myDevicesRemoveTitle(name),
      body: l.myDevicesRemoveBody,
      action: l.myDevicesRemoveConfirm,
    );
    if (!sure) return;
    try {
      await account.releaseDevice(device.id);
    } on Object catch (e) {
      final expired = e is KdError && e.code == KdErrorCode.notSignedIn;
      showToastOn(messenger, expired ? l.myDevicesErrorExpired : l.myDevicesRemoveFailed);
      return;
    }
    showToastOn(messenger, l.myDevicesRemoved);
    if (!mounted) return;
    // The row goes at once; the list is read again to be sure of the rest.
    setState(() => _devices = _devices?.where((d) => d.id != device.id).toList());
    unawaited(_load(quiet: true));
  }

  @override
  Widget build(BuildContext context) {
    if (_account == null) return const SizedBox.shrink();
    final l = context.l10n;
    final t = context.kd;
    final signedIn = _user != null;
    return Padding(
      padding: EdgeInsets.only(bottom: widget.gap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(
                    l.myDevicesTitle,
                    style: Theme.of(
                      context,
                    ).textTheme.labelMedium!.copyWith(color: t.textTertiary, letterSpacing: 0.4),
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: const AddressBookLink(),
              ),
              if (signedIn) _refreshButton(context),
            ],
          ),
          const SizedBox(height: KdTokens.s4),
          if (_restoring)
            const _LoadingCard()
          else if (!signedIn)
            _SignedOutNote(onSignIn: () => unawaited(showSignInSheet(context))),
          if (signedIn) ..._signedInBody(context),
        ],
      ),
    );
  }

  Widget _refreshButton(BuildContext context) {
    final l = context.l10n;
    if (_loading && _devices != null) {
      return const SizedBox.square(
        dimension: kdMinTouchTarget,
        child: Center(
          child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
        ),
      );
    }
    return KdIconButton(
      key: const ValueKey('my-devices-refresh'),
      icon: Icons.refresh_rounded,
      tooltip: l.actionRefresh,
      size: kdMinTouchTarget,
      iconSize: 20,
      onPressed: _loading ? null : () => unawaited(_load()),
    );
  }

  List<Widget> _signedInBody(BuildContext context) {
    final l = context.l10n;
    final devices = _devices;
    final error = _error;
    return [
      if (error != null) ...[
        _ErrorBanner(error: error, onRetry: () => unawaited(_load())),
        if (devices != null) const SizedBox(height: KdTokens.s12),
      ],
      if (devices == null && error == null) const _LoadingCard(),
      if (devices != null) ...[
        AnimatedSize(
          duration: KdTokens.fast,
          curve: KdTokens.curve,
          alignment: Alignment.topCenter,
          child: _stale
              ? Padding(
                  padding: const EdgeInsets.only(bottom: KdTokens.s8),
                  child: StaleNotice(onRetry: () => unawaited(_load())),
                )
              : const SizedBox(width: double.infinity),
        ),
        AnimatedSize(
          duration: KdTokens.fast,
          curve: KdTokens.curve,
          alignment: Alignment.topCenter,
          child: devices.any((d) => d.isLocal) || _restoring
              ? const SizedBox(width: double.infinity)
              : Padding(
                  padding: const EdgeInsets.only(bottom: KdTokens.s8),
                  child: _ClaimRow(
                    result: _account?.lastDeviceClaimResult,
                    busy: _claiming,
                    onAdd: () => unawaited(_addThisDevice()),
                  ),
                ),
        ),
      ],
      if (devices != null && devices.isEmpty)
        KdCard(
          padding: const EdgeInsets.symmetric(vertical: KdTokens.s16),
          child: KdEmptyState(
            icon: Icons.devices_other_rounded,
            title: l.myDevicesEmptyTitle,
            message: l.myDevicesEmptyBody,
          ),
        ),
      if (devices != null && devices.isNotEmpty) _list(context, devices),
    ];
  }

  Widget _list(BuildContext context, List<AccountDevice> devices) {
    final l = context.l10n;
    final clock = (widget.now ?? DateTime.now)();
    final capped = devices.length > kMyDevicesCollapsedCount;
    final shown = capped && !_showAll ? devices.take(kMyDevicesCollapsedCount) : devices;
    return KdListGroup(
      children: [
        for (final d in shown)
          _DeviceRow(
            key: ValueKey('device-${d.id}'),
            device: d,
            now: clock,
            canRemove: _owns(d),
            onTap: () => widget.onConnect(d.id),
            onOpenApp:
                widget.onOpenApp == null ||
                    d.isLocal ||
                    devicePlatformFromName(d.platform) != DevicePlatform.macos
                ? null
                : () => widget.onOpenApp!(d.id),
            onRemove: (name) => unawaited(_remove(d, name)),
          ),
        if (capped)
          _ToggleRow(
            label: _showAll ? l.myDevicesShowFewer : l.myDevicesShowAll(devices.length),
            expanded: _showAll,
            onTap: () => setState(() => _showAll = !_showAll),
          ),
      ],
    );
  }
}

class _LoadingCard extends StatelessWidget {
  const _LoadingCard();

  @override
  Widget build(BuildContext context) => KdCard(
    padding: const EdgeInsets.all(KdTokens.s20),
    child: Row(
      children: [
        const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
        const SizedBox(width: KdTokens.s12),
        Expanded(
          child: Text(
            context.l10n.myDevicesLoading,
            style: Theme.of(
              context,
            ).textTheme.bodyMedium!.copyWith(color: context.kd.textSecondary),
          ),
        ),
      ],
    ),
  );
}

/// What signed out shows instead of the list: a short note that signing in is optional and who
/// makes accounts, with a small text button. Deliberately lighter than the connect card above it.
class _SignedOutNote extends StatelessWidget {
  const _SignedOutNote({required this.onSignIn});

  final VoidCallback onSignIn;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final small = Theme.of(context).textTheme.bodySmall!.copyWith(color: context.kd.textSecondary);
    return Row(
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
        const SizedBox(width: KdTokens.s4),
        TextButton(
          key: const ValueKey('my-devices-sign-in'),
          style: TextButton.styleFrom(
            minimumSize: const Size(0, kdMinTouchTarget),
            padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: onSignIn,
          child: Text(l.signInAction),
        ),
      ],
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.error, required this.onRetry});

  final KdError error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final expired = error.code == KdErrorCode.notSignedIn;
    final message = expired
        ? l.myDevicesErrorExpired
        : (error.code == KdErrorCode.network ? l.myDevicesErrorNetwork : l.myDevicesErrorOther);
    return KdBanner(
      key: const ValueKey('my-devices-error'),
      tone: KdTone.warning,
      title: l.myDevicesErrorTitle,
      message: message,
      icon: Icons.cloud_off_rounded,
      actions: [
        if (expired)
          FilledButton(
            onPressed: () => unawaited(showSignInSheet(context)),
            child: Text(l.signInAction),
          )
        else
          OutlinedButton(onPressed: onRetry, child: Text(l.actionRetry)),
      ],
    );
  }
}

/// What the "..." sheet of a device can do.
enum _DeviceAction { openApp, forgetPassword, remove }

class _DeviceRow extends StatelessWidget {
  const _DeviceRow({
    super.key,
    required this.device,
    required this.now,
    required this.canRemove,
    required this.onTap,
    required this.onOpenApp,
    required this.onRemove,
  });

  final AccountDevice device;
  final DateTime now;

  /// The user owns the device, so it can be taken out of the list.
  final bool canRemove;
  final VoidCallback onTap;

  /// Null when the device cannot show single applications.
  final VoidCallback? onOpenApp;

  /// Takes the device out of the list; gets the name the row shows.
  final ValueChanged<String> onRemove;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final alias = device.alias?.trim() ?? '';
    final title = alias.isEmpty ? device.name : alias;
    final lastSeen = device.lastSeenAt;
    final status = device.online
        ? l.myDevicesOnline
        : (lastSeen == null
              ? l.myDevicesOffline
              : l.myDevicesLastSeen(relativeTime(l, lastSeen, now)));
    final platform = devicePlatformFromName(device.platform);
    final isLocal = device.isLocal;
    // An iPhone or iPad cannot be controlled, and this phone is the one in the user's hand.
    final controlOnly = platform == DevicePlatform.ios;
    final connectable = !isLocal && !controlOnly;
    final row = Row(
      children: [
        _DeviceTile(platform: platform, online: device.online),
        const SizedBox(width: KdTokens.s12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isLocal)
                // The tag follows the name, and moves below it when the line is too short.
                Wrap(
                  spacing: KdTokens.s8,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
                    ),
                    _LocalTag(
                      key: const ValueKey('device-local-tag'),
                      label: l.myDevicesThisDevice,
                    ),
                  ],
                )
              else
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
                ),
              const SizedBox(height: 2),
              Text(
                l.myDevicesSubtitle(device.id, status),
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
              if (controlOnly)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    l.myDevicesControlOnly,
                    key: const ValueKey('device-control-only'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall!.copyWith(color: t.textTertiary),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(width: KdTokens.s8),
        // Before the arrow, so the arrows of all rows stay on one line.
        _DeviceMenuButton(
          peerId: device.id,
          name: title,
          onOpenApp: onOpenApp,
          onRemove: canRemove ? () => onRemove(title) : null,
        ),
        if (connectable)
          Icon(Icons.arrow_forward_rounded, size: 20, color: t.textTertiary)
        else
          const SizedBox(width: 20),
        const SizedBox(width: KdTokens.s16),
      ],
    );
    return Semantics(
      button: connectable,
      label: [
        title,
        device.id,
        if (isLocal) l.myDevicesThisDevice,
        status,
        if (controlOnly) l.myDevicesControlOnly,
      ].join(', '),
      excludeSemantics: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: connectable ? onTap : null,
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

/// The small tag after the name of this phone.
class _LocalTag extends StatelessWidget {
  const _LocalTag({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s8, vertical: 2),
      decoration: BoxDecoration(color: t.accentSoft, borderRadius: BorderRadius.circular(99)),
      child: Text(
        label,
        maxLines: 1,
        style: Theme.of(
          context,
        ).textTheme.labelSmall!.copyWith(color: t.accent, fontWeight: FontWeight.w600),
      ),
    );
  }
}

/// The "..." button of a device. It shows when there is something to do: open an application of
/// it, take the device out of My devices (the user owns it), or forget the password saved for
/// it. Looks again whenever [SavedPasswords.changes] fires.
class _DeviceMenuButton extends StatefulWidget {
  const _DeviceMenuButton({
    required this.peerId,
    required this.name,
    required this.onOpenApp,
    required this.onRemove,
  });

  final String peerId;
  final String name;

  /// Null when the device cannot show single applications.
  final VoidCallback? onOpenApp;

  /// Null when the user does not own the device.
  final VoidCallback? onRemove;

  @override
  State<_DeviceMenuButton> createState() => _DeviceMenuButtonState();
}

class _DeviceMenuButtonState extends State<_DeviceMenuButton> {
  bool _saved = false;

  @override
  void initState() {
    super.initState();
    SavedPasswords.changes.addListener(_look);
    unawaited(_look());
  }

  @override
  void dispose() {
    SavedPasswords.changes.removeListener(_look);
    super.dispose();
  }

  Future<void> _look() async {
    final saved = await SavedPasswords.has(widget.peerId);
    if (mounted && saved != _saved) setState(() => _saved = saved);
  }

  Future<void> _open() async {
    final l = context.l10n;
    final canRemove = widget.onRemove != null;
    final action = await showKdSheet<_DeviceAction>(
      context,
      title: widget.name,
      builder: (sheet) => Padding(
        padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
        child: KdListGroup(
          children: [
            if (widget.onOpenApp != null)
              KdNavRow(
                key: const ValueKey('action-open-app'),
                icon: Icons.web_asset_rounded,
                title: l.remoteAppsOpen,
                onTap: () => Navigator.pop(sheet, _DeviceAction.openApp),
              ),
            if (_saved)
              KdNavRow(
                key: const ValueKey('action-forget-password'),
                icon: Icons.key_off_outlined,
                title: l.forgetPasswordAction,
                onTap: () => Navigator.pop(sheet, _DeviceAction.forgetPassword),
              ),
            if (canRemove)
              KdNavRow(
                key: const ValueKey('action-remove-device'),
                icon: Icons.playlist_remove_rounded,
                tone: KdTone.danger,
                title: l.myDevicesRemove,
                trailing: const SizedBox.shrink(),
                onTap: () => Navigator.pop(sheet, _DeviceAction.remove),
              ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case _DeviceAction.openApp:
        widget.onOpenApp?.call();
      case _DeviceAction.forgetPassword:
        await forgetSavedPassword(context, peerId: widget.peerId, name: widget.name);
      case _DeviceAction.remove:
        widget.onRemove?.call();
      case null:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_saved && widget.onOpenApp == null && widget.onRemove == null) {
      return const SizedBox.shrink();
    }
    return KdIconButton(
      key: const ValueKey('device-more'),
      icon: Icons.more_horiz_rounded,
      tooltip: context.l10n.homeRecentMore,
      size: kdMinTouchTarget,
      iconSize: 22,
      onPressed: () => unawaited(_open()),
    );
  }
}

/// The line above the list while this phone is not in it: a row that adds it, or the reason it
/// is not (waiting for the server, owned by another account) with a retry where trying again can
/// help.
class _ClaimRow extends StatelessWidget {
  const _ClaimRow({required this.result, required this.busy, required this.onAdd});

  /// The latest result of adding this phone; null before any attempt.
  final DeviceClaimResult? result;
  final bool busy;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final notice = result == DeviceClaimResult.added ? null : claimNoticeFor(l, result);
    if (notice == null) {
      return KdListGroup(
        children: [
          Semantics(
            button: true,
            label: l.deviceClaimAction,
            excludeSemantics: true,
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: const ValueKey('device-claim-add'),
                onTap: busy ? null : onAdd,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 56),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: KdTokens.s16,
                      vertical: KdTokens.s8,
                    ),
                    child: Row(
                      children: [
                        SizedBox.square(
                          dimension: 20,
                          child: busy
                              ? const CircularProgressIndicator(strokeWidth: 2)
                              : Icon(Icons.add_circle_outline_rounded, size: 20, color: t.accent),
                        ),
                        const SizedBox(width: KdTokens.s12),
                        Expanded(
                          child: Text(
                            l.deviceClaimAction,
                            style: text.bodyMedium!.copyWith(
                              color: t.accent,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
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
    final waiting = result == DeviceClaimResult.pending;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        key: const ValueKey('device-claim-notice'),
        padding: EdgeInsets.only(
          left: KdTokens.s12,
          right: notice.retry ? 0 : KdTokens.s12,
        ),
        decoration: BoxDecoration(
          color: t.surfaceSunken,
          borderRadius: BorderRadius.circular(KdTokens.rControl),
        ),
        child: Row(
          children: [
            Icon(
              waiting ? Icons.hourglass_empty_rounded : Icons.info_outline_rounded,
              size: 16,
              color: waiting ? t.textTertiary : t.warning,
            ),
            const SizedBox(width: KdTokens.s8),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: KdTokens.s12),
                child: Text(
                  notice.text,
                  style: text.bodySmall!.copyWith(color: t.textSecondary),
                ),
              ),
            ),
            if (notice.retry)
              TextButton(
                key: const ValueKey('device-claim-retry'),
                style: TextButton.styleFrom(
                  minimumSize: const Size(kdMinTouchTarget, kdMinTouchTarget),
                  padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12),
                ),
                onPressed: busy ? null : onAdd,
                child: busy
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(l.actionRetry),
              ),
          ],
        ),
      ),
    );
  }
}

class _DeviceTile extends StatelessWidget {
  const _DeviceTile({required this.platform, required this.online});

  final DevicePlatform platform;
  final bool online;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return SizedBox(
      width: 44,
      height: 44,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: online ? t.accentSoft : t.surfaceSunken,
              borderRadius: BorderRadius.circular(KdTokens.rControl),
            ),
            child: Icon(
              platformIcon(platform),
              size: 20,
              color: online ? t.accent : t.textTertiary,
            ),
          ),
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              width: 14,
              height: 14,
              decoration: BoxDecoration(shape: BoxShape.circle, color: t.surface),
              alignment: Alignment.center,
              child: Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: online ? t.success : t.textTertiary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ToggleRow extends StatelessWidget {
  const _ToggleRow({required this.label, required this.expanded, required this.onTap});

  final String label;
  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Semantics(
      button: true,
      expanded: expanded,
      label: label,
      excludeSemantics: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: const ValueKey('my-devices-toggle'),
          onTap: onTap,
          child: SizedBox(
            height: 48,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(
                      context,
                    ).textTheme.labelLarge!.copyWith(color: t.accent),
                  ),
                ),
                const SizedBox(width: KdTokens.s4),
                Icon(
                  expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                  size: 20,
                  color: t.accent,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
