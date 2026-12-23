import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../connect/saved_password.dart';
import '../home/home_styles.dart';
import '../home/relative_time.dart';
import '../rdp/rdp_open.dart';
import 'account_support.dart';
import 'address_book_dialogs.dart' show showAddressBookConfirmDialog;
import 'device_claim_row.dart';
import 'devices_controller.dart';
import 'devices_widgets.dart';

/// How many rows a list shows before "Show all".
const int kAccountListCap = 6;

/// The account's devices: loading, error, empty and the list.
class DevicesView extends StatefulWidget {
  const DevicesView({super.key, required this.controller, required this.onConnect});

  final DevicesController controller;

  /// Starts a connection to the device with this ID.
  final ValueChanged<String> onConnect;

  @override
  State<DevicesView> createState() => _DevicesViewState();
}

class _DevicesViewState extends State<DevicesView> {
  bool _showAll = false;

  /// Takes [device] out of My devices after the user confirms, and says how it went.
  Future<void> _remove(AccountDevice device, String name) async {
    final l = context.l10n;
    var failed = false;
    final removed = await showAddressBookConfirmDialog(
      context,
      title: l.myDevicesRemoveTitle(name),
      body: l.myDevicesRemoveBody,
      // The title says where from; the button needs only the verb.
      confirmLabel: l.addressBookRemove,
      run: () async {
        try {
          await widget.controller.release(device.id);
        } on KdError catch (e) {
          // The dialog leaves for a signed-out account by itself.
          if (e.code == KdErrorCode.notSignedIn) rethrow;
          failed = true;
        }
      },
    );
    if (!mounted) return;
    if (failed) {
      showKdToast(context, l.myDevicesRemoveFailed);
    } else if (removed) {
      showKdToast(context, l.myDevicesRemoved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final c = widget.controller;
        final devices = c.devices;
        if (devices == null) {
          if (c.error != null) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(KdTokens.s8, 0, KdTokens.s8, KdTokens.s8),
              child: KdBanner(
                tone: KdTone.warning,
                title: l.myDevicesErrorTitle,
                message: l.myDevicesErrorBody,
                actions: [
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, KdTokens.compactControlHeight),
                    ),
                    onPressed: c.load,
                    child: Text(l.actionRetry),
                  ),
                ],
              ),
            );
          }
          return Semantics(
            label: l.myDevicesLoading,
            child: const Padding(
              padding: EdgeInsets.fromLTRB(KdTokens.s16, KdTokens.s12, KdTokens.s16, KdTokens.s16),
              child: KdProgressBar(value: null, height: 4),
            ),
          );
        }
        final account = accountServiceOrNull();
        final userId = account?.currentUser?.id;
        final head = [
          StaleNotice(show: c.stale, onRetry: c.load),
          DeviceClaimRow(devices: devices, onReload: () => unawaited(c.load(quiet: true))),
        ];
        if (devices.isEmpty) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ...head,
              Padding(
                padding: const EdgeInsets.symmetric(vertical: KdTokens.s8),
                child: KdEmptyState(
                  icon: Icons.devices_other_rounded,
                  title: l.myDevicesEmptyTitle,
                  message: l.myDevicesEmptyBody,
                ),
              ),
            ],
          );
        }
        final shown = _showAll ? devices : devices.take(kAccountListCap).toList();
        return FocusTraversalGroup(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ...head,
              for (final d in shown)
                _DeviceRow(
                  key: ValueKey(d.id),
                  device: d,
                  isSelf: d.isLocal,
                  // Only the owner can take a device out of the account's list.
                  canRemove: userId != null && d.ownerId == userId,
                  onConnect: () => widget.onConnect(d.id),
                  onRemove: (name) => unawaited(_remove(d, name)),
                ),
              if (devices.length > kAccountListCap)
                Padding(
                  padding: const EdgeInsets.fromLTRB(KdTokens.s8, KdTokens.s4, 0, 0),
                  child: ShowAllToggle(
                    expanded: _showAll,
                    allLabel: l.myDevicesShowAll(devices.length),
                    lessLabel: l.myDevicesShowLess,
                    onChanged: (v) => setState(() => _showAll = v),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _DeviceRow extends StatelessWidget {
  const _DeviceRow({
    super.key,
    required this.device,
    required this.isSelf,
    required this.canRemove,
    required this.onConnect,
    required this.onRemove,
  });

  final AccountDevice device;
  final bool isSelf;
  final bool canRemove;
  final VoidCallback onConnect;

  /// Asks to take the device out of My devices; gets the name the user sees.
  final ValueChanged<String> onRemove;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final d = device;
    final alias = d.alias?.trim() ?? '';
    final hasAlias = alias.isNotEmpty;
    final title = hasAlias ? alias : d.name;
    final platform = devicePlatformFromName(d.platform);
    // A phone that cannot be controlled is listed, but cannot be connected to.
    final controlOnly = platform == DevicePlatform.ios;
    final connectable = d.online && !isSelf && !controlOnly;
    final rdp = connectable && RdpMenuItem.offeredFor(platform);
    final state = isSelf
        ? l.myDevicesThisComputer
        : d.online
        ? l.myDevicesOnline
        : l.myDevicesOffline;

    final tip = isSelf
        ? l.myDevicesThisComputerTip
        : d.online || controlOnly
        ? null
        : l.myDevicesOfflineTip;

    Widget trailing(bool busy) {
      if (isSelf) {
        return KdStatusPill(label: l.myDevicesThisComputer, tone: KdTone.accent, dot: false);
      }
      if (controlOnly && d.online) return const SizedBox.shrink();
      if (d.online) {
        return RowConnectButton(
          label: l.myDevicesConnect,
          onPressed: busy ? null : onConnect,
        );
      }
      final seen = d.lastSeenAt;
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 120),
        child: Text(
          seen == null
              ? l.myDevicesOffline
              : l.myDevicesLastSeen(relativeTime(l, seen, DateTime.now())),
          textAlign: TextAlign.end,
          style: text.bodySmall!.copyWith(color: t.textTertiary),
        ),
      );
    }

    final row = AccountRowShell(
      semanticsLabel: '$title, ${d.id}, $state',
      onActivate: connectable ? onConnect : null,
      builder: (context, active, busy) => Row(
        children: [
          DeviceAvatar(platform: platform, online: d.online, dimmed: !d.online),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyLarge!.copyWith(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                    color: d.online ? t.textPrimary : t.textSecondary,
                  ),
                ),
                const SizedBox(height: 1),
                Wrap(
                  spacing: KdTokens.s8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (hasAlias)
                      Text(
                        d.name,
                        style: text.bodySmall!.copyWith(color: t.textTertiary, fontSize: 11.5),
                      ),
                    Text(
                      d.id,
                      style: monoStyle(
                        context,
                        size: 12,
                        weight: FontWeight.w400,
                        color: t.textTertiary,
                      ),
                    ),
                    Text(
                      platformLabel(context, platform),
                      style: text.bodySmall!.copyWith(color: t.textTertiary, fontSize: 11.5),
                    ),
                    if (controlOnly)
                      Text(
                        l.myDevicesControlOnly,
                        style: text.bodySmall!.copyWith(color: t.textSecondary, fontSize: 11.5),
                      ),
                  ],
                ),
                if (d.tags.isNotEmpty && !isSelf) ...[
                  const SizedBox(height: 5),
                  TagChips(tags: d.tags),
                ],
              ],
            ),
          ),
          const SizedBox(width: KdTokens.s8),
          // Before the trailing part, so the connect buttons of all rows stay on one line.
          if (!canRemove && !rdp && !isSelf) SavedPasswordMenuButton(peerId: d.id, name: title),
          trailing(busy),
          // This menu ends the row, so that every row has it in the same place, as in the
          // address book.
          if (canRemove || rdp)
            _DeviceMenu(
              device: d,
              name: title,
              rdp: rdp,
              onRemove: canRemove ? () => onRemove(title) : null,
            ),
        ],
      ),
    );
    return tip == null ? row : Tooltip(message: tip, child: row);
  }
}

/// The "..." menu of a device: open it in Remote Desktop, forget its saved
/// password (when there is one) and take it out of My devices.
class _DeviceMenu extends StatelessWidget {
  const _DeviceMenu({
    required this.device,
    required this.name,
    required this.rdp,
    required this.onRemove,
  });

  final AccountDevice device;
  final String name;
  final bool rdp;

  /// Null for a device of somebody else.
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return MenuAnchor(
      menuChildren: [
        if (rdp) RdpMenuItem(peerId: device.id, name: name),
        SavedPasswordMenuItem(
          peerId: device.id,
          onForget: () => unawaited(forgetSavedPassword(context, peerId: device.id, name: name)),
        ),
        if (onRemove != null)
          MenuItemButton(
            key: const ValueKey('menu-remove-device'),
            leadingIcon: Icon(Icons.remove_circle_outline_rounded, size: 18, color: t.danger),
            onPressed: onRemove,
            child: Text(l.myDevicesRemove, style: TextStyle(color: t.danger)),
          ),
      ],
      builder: (context, controller, _) => KdIconButton(
        key: ValueKey('device-more-${device.id}'),
        icon: Icons.more_horiz_rounded,
        tooltip: l.addressBookMore,
        onPressed: () => controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }
}
