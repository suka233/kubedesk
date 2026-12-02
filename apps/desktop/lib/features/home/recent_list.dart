import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../account/account_support.dart';
import '../account/add_to_address_book.dart';
import '../connect/connect_flow.dart';
import '../connect/saved_password.dart';
import 'home_styles.dart';
import 'recent_actions.dart';
import 'relative_time.dart';

/// Sends a wake-up signal to [entry] and tells the user how it went. A device
/// that never connected before has no remembered address, which is explained
/// in a dialog because the user can fix it.
Future<void> wakeRecent(BuildContext context, RecentConnection entry) async {
  final client = KubeDeskClient.instance;
  if (client is! ClientAssistance) return;
  final l = context.l10n;
  try {
    await client.assistance.wake(entry.peerId);
    if (context.mounted) showKdToast(context, l.homeWakeSent(entry.name));
  } on KdError catch (e) {
    if (!context.mounted) return;
    if (e.code != KdErrorCode.notFound) {
      showKdToast(context, l.homeWakeFailed(entry.name), tone: KdTone.danger);
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (context) => KdDialog(
        title: l.homeWakeNotFoundTitle(entry.name),
        icon: Icons.power_settings_new_rounded,
        maxWidth: 440,
        actions: [
          FilledButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: Text(l.actionOk),
          ),
        ],
        child: Text(
          l.homeWakeNotFoundBody,
          style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: context.kd.textPrimary),
        ),
      ),
    );
  }
}

/// Card listing the most recent connections.
class RecentCard extends StatelessWidget {
  const RecentCard({super.key, required this.onFill, required this.onConnect});

  /// Puts the ID of the entry into the connect field.
  final ValueChanged<RecentConnection> onFill;

  /// Connects to the entry; `viewOnly` forces a view-only session.
  final void Function(RecentConnection entry, {bool viewOnly}) onConnect;

  @override
  Widget build(BuildContext context) {
    final client = KubeDeskClient.instance;
    final l = context.l10n;
    return KdCard(
      padding: const EdgeInsets.fromLTRB(KdTokens.s8, KdTokens.s20, KdTokens.s8, KdTokens.s8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16),
            child: KdSectionHeader(l.homeRecentTitle.toUpperCase()),
          ),
          StreamBuilder<List<RecentConnection>>(
            initialData: client.currentRecentConnections,
            stream: client.recentConnections,
            builder: (context, snapshot) {
              final items = sortedRecents(snapshot.data ?? const <RecentConnection>[]);
              if (items.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: KdTokens.s16),
                  child: KdEmptyState(
                    icon: Icons.history_rounded,
                    title: l.homeRecentEmptyTitle,
                    message: l.homeRecentEmptyBody,
                  ),
                );
              }
              return FocusTraversalGroup(
                child: Column(
                  children: [
                    for (final r in items)
                      _RecentRow(
                        key: ValueKey(r.peerId),
                        entry: r,
                        onFill: () => onFill(r),
                        onConnect: (viewOnly) => onConnect(r, viewOnly: viewOnly),
                        onRemove: () => client.removeRecentConnection(r.peerId),
                      ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _FillIntent extends Intent {
  const _FillIntent();
}

class _ConnectIntent extends Intent {
  const _ConnectIntent();
}

class _RecentRow extends StatefulWidget {
  const _RecentRow({
    super.key,
    required this.entry,
    required this.onFill,
    required this.onConnect,
    required this.onRemove,
  });

  final RecentConnection entry;
  final VoidCallback onFill;
  final void Function(bool viewOnly) onConnect;
  final VoidCallback onRemove;

  @override
  State<_RecentRow> createState() => _RecentRowState();
}

class _RecentRowState extends State<_RecentRow> {
  bool _hovered = false;
  bool _focused = false;
  bool _menuOpen = false;
  bool _waking = false;

  Future<void> _wake() async {
    setState(() => _waking = true);
    try {
      await wakeRecent(context, widget.entry);
    } finally {
      if (mounted) setState(() => _waking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final r = widget.entry;
    final active = _hovered || _focused || _menuOpen;

    return ValueListenableBuilder<bool>(
      valueListenable: ConnectFlow.running,
      builder: (context, busy, _) => MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: FocusableActionDetector(
          onShowFocusHighlight: (v) => setState(() => _focused = v),
          mouseCursor: SystemMouseCursors.click,
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.enter): _ConnectIntent(),
            SingleActivator(LogicalKeyboardKey.numpadEnter): _ConnectIntent(),
            SingleActivator(LogicalKeyboardKey.space): _FillIntent(),
          },
          actions: {
            _ConnectIntent: CallbackAction<_ConnectIntent>(
              onInvoke: (_) {
                if (!busy) widget.onConnect(false);
                return null;
              },
            ),
            _FillIntent: CallbackAction<_FillIntent>(
              onInvoke: (_) {
                widget.onFill();
                return null;
              },
            ),
          },
          child: Semantics(
            button: true,
            label: '${recentTitle(l, r)}, ${r.peerId}${r.pinned ? ', ${l.recentPinned}' : ''}',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onFill,
              onDoubleTap: busy ? null : () => widget.onConnect(false),
              child: AnimatedContainer(
                duration: KdTokens.fast,
                constraints: const BoxConstraints(minHeight: 60),
                padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: 10),
                decoration: BoxDecoration(
                  color: active ? t.surfaceSunken : Colors.transparent,
                  borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
                  border: Border.all(color: _focused ? t.accent : Colors.transparent, width: 1.5),
                ),
                child: Row(
                  children: [
                    _Avatar(platform: r.platform, online: r.online),
                    const SizedBox(width: KdTokens.s12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  recentTitle(l, r),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: text.bodyLarge!.copyWith(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 14,
                                  ),
                                ),
                              ),
                              if (r.pinned)
                                Padding(
                                  padding: const EdgeInsets.only(left: 6),
                                  child: Tooltip(
                                    message: l.recentPinned,
                                    child: Icon(Icons.push_pin_rounded, size: 13, color: t.accent),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 1),
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  r.peerId,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: monoStyle(
                                    context,
                                    size: 12,
                                    weight: FontWeight.w400,
                                    color: t.textTertiary,
                                  ),
                                ),
                              ),
                              if (r.alias.trim().isNotEmpty &&
                                  hasDistinctName(r.name, r.peerId)) ...[
                                const SizedBox(width: KdTokens.s8),
                                Flexible(
                                  child: Text(
                                    r.name.trim(),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: text.bodySmall!.copyWith(
                                      color: t.textTertiary,
                                      fontSize: 11.5,
                                    ),
                                  ),
                                ),
                              ],
                              if (r.online != null) ...[
                                const SizedBox(width: KdTokens.s8),
                                Flexible(
                                  child: Text(
                                    r.online! ? l.homeRecentOnline : l.homeRecentOffline,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: text.bodySmall!.copyWith(
                                      color: r.online! ? t.success : t.textTertiary,
                                      fontSize: 11.5,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: KdTokens.s12),
                    // The time and the actions share one slot, so a narrow row
                    // keeps its name readable and rows do not shift on hover.
                    Stack(
                      alignment: Alignment.centerRight,
                      children: [
                        AnimatedOpacity(
                          duration: KdTokens.fast,
                          opacity: active ? 0 : 1,
                          child: Text(
                            relativeTime(l, r.lastConnectedAt, DateTime.now()),
                            style: text.bodySmall!.copyWith(color: t.textTertiary),
                          ),
                        ),
                        AnimatedOpacity(
                          duration: KdTokens.fast,
                          opacity: active ? 1 : 0,
                          child: IgnorePointer(
                            ignoring: !active,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                TextButton(
                                  style: TextButton.styleFrom(
                                    minimumSize: const Size(0, 30),
                                    padding: const EdgeInsets.symmetric(horizontal: 12),
                                  ),
                                  onPressed: busy ? null : () => widget.onConnect(false),
                                  child: Text(l.homeRecentConnect),
                                ),
                                if (connectTargetsOrNull() != null)
                                  KdIconButton(
                                    icon: r.pinned
                                        ? Icons.push_pin_rounded
                                        : Icons.push_pin_outlined,
                                    tooltip: r.pinned ? l.recentUnpinAction : l.recentPinAction,
                                    tone: r.pinned ? KdTone.accent : KdTone.neutral,
                                    onPressed: () => unawaited(toggleRecentPinned(context, r)),
                                  ),
                                _MoreMenu(
                                  entry: r,
                                  busy: busy,
                                  wake: KubeDeskClient.instance is ClientAssistance
                                      ? (waking: _waking, offline: r.online == false, run: _wake)
                                      : null,
                                  onOpenChanged: (v) => setState(() => _menuOpen = v),
                                  onConnectViewOnly: () => widget.onConnect(true),
                                  onFill: widget.onFill,
                                  onRemove: widget.onRemove,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.platform, required this.online});

  final DevicePlatform platform;
  final bool? online;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return SizedBox(
      width: 40,
      height: 40,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: t.accentSoft,
              borderRadius: BorderRadius.circular(KdTokens.rControl),
            ),
            child: Icon(platformIcon(platform), size: 19, color: t.accent),
          ),
          if (online != null)
            Positioned(
              right: -3,
              bottom: -3,
              child: Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: online! ? t.success : t.outlineStrong,
                  shape: BoxShape.circle,
                  border: Border.all(color: t.surface, width: 2),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _MoreMenu extends StatelessWidget {
  const _MoreMenu({
    required this.entry,
    required this.busy,
    required this.wake,
    required this.onOpenChanged,
    required this.onConnectViewOnly,
    required this.onFill,
    required this.onRemove,
  });

  final RecentConnection entry;
  final bool busy;

  /// The wake-up entry; null when the client cannot send wake-up signals.
  /// An entry known to be offline gets it first, since that is why one looks.
  final ({bool waking, bool offline, VoidCallback run})? wake;
  final ValueChanged<bool> onOpenChanged;
  final VoidCallback onConnectViewOnly;
  final VoidCallback onFill;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final wakeItem = wake == null
        ? null
        : MenuItemButton(
            leadingIcon: const Icon(Icons.power_settings_new_rounded, size: 18),
            onPressed: wake!.waking ? null : wake!.run,
            child: Text(wake!.waking ? l.homeWakeSending : l.homeWakeAction),
          );
    return MenuAnchor(
      onOpen: () => onOpenChanged(true),
      onClose: () => onOpenChanged(false),
      menuChildren: [
        if (wakeItem != null && wake!.offline) wakeItem,
        MenuItemButton(
          leadingIcon: const Icon(Icons.visibility_outlined, size: 18),
          onPressed: busy ? null : onConnectViewOnly,
          child: Text(l.homeRecentConnectViewOnly),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.input_rounded, size: 18),
          onPressed: onFill,
          child: Text(l.homeRecentFill),
        ),
        if (wakeItem != null && !wake!.offline) wakeItem,
        if (connectTargetsOrNull() != null) ...[
          const Divider(height: 8),
          MenuItemButton(
            leadingIcon: const Icon(Icons.label_outline_rounded, size: 18),
            onPressed: () => unawaited(editRecentAlias(context, entry)),
            child: Text(entry.alias.trim().isEmpty ? l.recentSetAlias : l.recentEditAlias),
          ),
          MenuItemButton(
            leadingIcon: Icon(
              entry.pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
              size: 18,
            ),
            onPressed: () => unawaited(toggleRecentPinned(context, entry)),
            child: Text(entry.pinned ? l.recentUnpinAction : l.recentPinAction),
          ),
        ],
        if (accountServiceOrNull() != null)
          MenuItemButton(
            leadingIcon: const Icon(Icons.collections_bookmark_outlined, size: 18),
            onPressed: () => unawaited(addRecentToAddressBook(context, entry)),
            child: Text(l.recentAddToBook),
          ),
        const Divider(height: 8),
        SavedPasswordMenuItem(
          peerId: entry.peerId,
          onForget: () => unawaited(
            forgetSavedPassword(context, peerId: entry.peerId, name: recentTitle(l, entry)),
          ),
        ),
        MenuItemButton(
          leadingIcon: Icon(Icons.delete_outline_rounded, size: 18, color: t.danger),
          onPressed: onRemove,
          child: Text(l.homeRecentRemove, style: TextStyle(color: t.danger)),
        ),
      ],
      builder: (context, controller, _) => KdIconButton(
        icon: Icons.more_horiz_rounded,
        tooltip: l.homeRecentMore,
        onPressed: () => controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }
}
