import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../account/account_support.dart';
import '../account/add_to_address_book.dart';
import '../connect/saved_password.dart';
import 'device_tile.dart';
import 'home_styles.dart';
import 'recent_alias_sheet.dart';
import 'relative_time.dart';

/// What the user picked in the actions sheet of a recent connection.
enum RecentAction {
  connect,
  connectViewOnly,
  openApp,
  alias,
  togglePin,
  addToBook,
  fill,
  forgetPassword,
  remove,
}

/// The name a recent connection goes by: its alias, else its own name.
String recentTitle(AppLocalizations l, RecentConnection r) => r.alias.trim().isNotEmpty
    ? r.alias.trim()
    : deviceDisplayName(l, name: r.name, id: r.peerId, platform: r.platform);

/// The recent-connections list; follows the client's stream.
class RecentSection extends StatelessWidget {
  const RecentSection({
    super.key,
    required this.onConnect,
    required this.onFill,
    this.onOpenApp,
    this.now,
  });

  /// Connects to [peerId], optionally view-only.
  final void Function(RecentConnection recent, {bool viewOnly}) onConnect;

  /// Connects to pick an application to use on the phone; null leaves the entry out.
  final ValueChanged<RecentConnection>? onOpenApp;

  /// Puts the ID of the entry into the ID field.
  final ValueChanged<RecentConnection> onFill;

  /// Clock for the relative times; tests fix it.
  final DateTime Function()? now;

  Future<void> _more(BuildContext context, RecentConnection r) async {
    final l = context.l10n;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final client = KubeDeskClient.instance;
    final local = client is ConnectTargets;
    final hasAlias = r.alias.trim().isNotEmpty;
    final hasPassword = await SavedPasswords.has(r.peerId);
    if (!context.mounted) return;
    final action = await showKdSheet<RecentAction>(
      context,
      title: recentTitle(l, r),
      builder: (sheet) => SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(KdTokens.s16, 0, KdTokens.s16, KdTokens.s16),
        child: KdListGroup(
          children: [
            KdNavRow(
              icon: Icons.arrow_forward_rounded,
              title: l.homeRecentConnect,
              onTap: () => Navigator.pop(sheet, RecentAction.connect),
            ),
            KdNavRow(
              icon: Icons.visibility_outlined,
              title: l.homeRecentConnectViewOnly,
              onTap: () => Navigator.pop(sheet, RecentAction.connectViewOnly),
            ),
            if (onOpenApp != null && r.platform == DevicePlatform.macos)
              KdNavRow(
                key: const ValueKey('action-open-app'),
                icon: Icons.web_asset_rounded,
                title: l.remoteAppsOpen,
                onTap: () => Navigator.pop(sheet, RecentAction.openApp),
              ),
            if (local)
              KdNavRow(
                key: const ValueKey('action-alias'),
                icon: Icons.label_outline_rounded,
                title: hasAlias ? l.targetsActionAliasEdit : l.targetsActionAlias,
                onTap: () => Navigator.pop(sheet, RecentAction.alias),
              ),
            if (local)
              KdNavRow(
                key: const ValueKey('action-pin'),
                icon: r.pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
                title: r.pinned ? l.targetsActionUnpin : l.targetsActionPin,
                onTap: () => Navigator.pop(sheet, RecentAction.togglePin),
              ),
            if (accountServiceOrNull() != null)
              KdNavRow(
                key: const ValueKey('action-add-book'),
                icon: Icons.contacts_outlined,
                title: l.targetsActionAddBook,
                onTap: () => Navigator.pop(sheet, RecentAction.addToBook),
              ),
            KdNavRow(
              icon: Icons.edit_outlined,
              title: l.homeRecentFill,
              onTap: () => Navigator.pop(sheet, RecentAction.fill),
            ),
            if (hasPassword)
              KdNavRow(
                key: const ValueKey('action-forget-password'),
                icon: Icons.key_off_outlined,
                title: l.forgetPasswordAction,
                onTap: () => Navigator.pop(sheet, RecentAction.forgetPassword),
              ),
            KdNavRow(
              icon: Icons.delete_outline_rounded,
              tone: KdTone.danger,
              title: l.homeRecentRemove,
              onTap: () => Navigator.pop(sheet, RecentAction.remove),
            ),
          ],
        ),
      ),
    );
    if (!context.mounted) return;
    switch (action) {
      case RecentAction.connect:
        onConnect(r, viewOnly: false);
      case RecentAction.connectViewOnly:
        onConnect(r, viewOnly: true);
      case RecentAction.openApp:
        onOpenApp?.call(r);
      case RecentAction.alias:
        final alias = await showKdSheet<String>(
          context,
          title: l.targetsAliasTitle,
          builder: (_) => RecentAliasSheet(recent: r),
        );
        if (alias != null) {
          showToastOn(messenger, alias.isEmpty ? l.targetsAliasRemoved : l.targetsAliasSaved);
        }
      case RecentAction.togglePin:
        try {
          await (client as ConnectTargets).setRecentPinned(r.peerId, !r.pinned);
          final name = recentTitle(l, r);
          showToastOn(messenger, r.pinned ? l.targetsUnpinned(name) : l.targetsPinned(name));
        } on Object {
          showToastOn(messenger, l.targetsPinFailed);
        }
      case RecentAction.addToBook:
        await addRecentToAddressBook(context, r);
      case RecentAction.fill:
        onFill(r);
      case RecentAction.forgetPassword:
        await forgetSavedPassword(context, peerId: r.peerId, name: recentTitle(l, r));
      case RecentAction.remove:
        unawaited(client.removeRecentConnection(r.peerId));
      case null:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final client = KubeDeskClient.instance;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KdSectionHeader(l.homeRecentTitle),
        StreamBuilder<List<RecentConnection>>(
          initialData: client.currentRecentConnections,
          stream: client.recentConnections,
          builder: (context, snapshot) {
            final data = snapshot.data ?? const <RecentConnection>[];
            // Pinned entries first; the client already orders each group.
            final items = [...data.where((r) => r.pinned), ...data.where((r) => !r.pinned)];
            if (items.isEmpty) {
              return KdCard(
                padding: const EdgeInsets.symmetric(vertical: KdTokens.s16),
                child: KdEmptyState(
                  icon: Icons.history_rounded,
                  title: l.homeRecentEmptyTitle,
                  message: l.homeRecentEmptyBody,
                ),
              );
            }
            final clock = (now ?? DateTime.now)();
            return KdListGroup(
              children: [
                for (final r in items)
                  _RecentRow(
                    key: ValueKey('recent-${r.peerId}'),
                    recent: r,
                    now: clock,
                    onTap: () => onConnect(r, viewOnly: false),
                    onMore: () => unawaited(_more(context, r)),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _RecentRow extends StatelessWidget {
  const _RecentRow({
    super.key,
    required this.recent,
    required this.now,
    required this.onTap,
    required this.onMore,
  });

  final RecentConnection recent;
  final DateTime now;
  final VoidCallback onTap;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final online = recent.online;
    final time = relativeTime(l, recent.lastConnectedAt, now);
    final status = online == null ? '' : (online ? l.homeRecentOnline : l.homeRecentOffline);
    final name = recentTitle(l, recent);
    // With an alias the device's own name moves to the second line.
    final ownName = recent.alias.trim().isNotEmpty && hasDistinctName(recent.name, recent.peerId)
        ? recent.name.trim()
        : null;
    final row = Row(
      children: [
        DeviceTile(icon: platformIcon(recent.platform), online: online),
        const SizedBox(width: KdTokens.s12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  if (recent.pinned) ...[
                    const SizedBox(width: KdTokens.s4),
                    Tooltip(
                      message: l.targetsRecentPinned,
                      child: Icon(
                        Icons.push_pin_rounded,
                        key: const ValueKey('recent-pin-mark'),
                        size: 14,
                        color: t.accent,
                      ),
                    ),
                  ],
                ],
              ),
              if (ownName != null) ...[
                const SizedBox(height: 1),
                Text(
                  ownName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodySmall!.copyWith(color: t.textSecondary),
                ),
              ],
              const SizedBox(height: 2),
              Text(
                l.homeRecentSubtitle(recent.peerId, time),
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
        name,
        ?ownName,
        recent.peerId,
        if (recent.pinned) l.targetsRecentPinned,
        status,
        time,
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
