import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../../util/line_separator.dart';
import '../../util/second_clock.dart';
import '../chat/chat_panel.dart';
import '../collaboration/participant_avatar.dart';
import '../collaboration/participant_style.dart';
import 'host_live.dart';

/// Name of the controlling person to show for [info]: its own name, or a plain
/// description when the name is missing or only repeats the ID.
String hostControllerName(AppLocalizations l, HostSessionInfo info) => deviceDisplayName(
  l,
  name: info.controllerName,
  id: info.controllerId,
  platform: info.controllerPlatform,
);

/// Icon box of a controlling device: its operating system.
class HostControllerIcon extends StatelessWidget {
  const HostControllerIcon({super.key, required this.info});

  final HostSessionInfo info;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: t.warningSoft,
        borderRadius: BorderRadius.circular(KdTokens.rControl),
      ),
      child: Icon(platformIcon(info.controllerPlatform), size: 19, color: t.warning),
    );
  }
}

/// "You allowed it · LAN direct": who let this session in and how its media
/// travels. The path is left out while unknown.
class HostSessionSourceLine extends StatelessWidget {
  const HostSessionSourceLine({super.key, required this.info, this.style});

  final HostSessionInfo info;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final auto = info.approval == SessionApproval.automatic;
    final text = Theme.of(context).textTheme.bodySmall!.copyWith(color: t.textSecondary);
    final line = Text.rich(
      TextSpan(
        children: [
          TextSpan(text: auto ? l.hostPanelSourceAuto : l.hostPanelSourceUser),
          if (info.path != null) ...[
            factSeparator(context),
            TextSpan(text: hostPathLabel(l, info.path!, route: info.directRoute)),
          ],
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: style ?? text,
    );
    return auto ? Tooltip(message: l.hostPanelSourceAutoTip, child: line) : line;
  }
}

/// "Traffic (approx.): ↑ 12.3 MB  ↓ 1.24 GB": what this computer has sent and
/// received in the session so far. A line of its own, cut with an ellipsis
/// where the room runs out; the tooltip says what the figures count.
class HostSessionTrafficLine extends StatelessWidget {
  const HostSessionTrafficLine({super.key, required this.info, this.style});

  final HostSessionInfo info;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme.bodySmall!.copyWith(
      color: t.textSecondary,
      fontFeatures: KdTheme.tabularFigures,
    );
    final spoken = trafficSpoken(l, sent: info.bytesSent, received: info.bytesReceived);
    return Tooltip(
      message: l.hostTrafficHint,
      child: Semantics(
        container: true,
        label: '${l.sessionInfoTraffic}: $spoken',
        excludeSemantics: true,
        child: Text(
          l.hostTrafficLine(trafficFigure(info.bytesSent), trafficFigure(info.bytesReceived)),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style ?? text,
        ),
      ),
    );
  }
}

/// The window of this computer that a phone controller resized, as shown to
/// the person sitting here: [HostWorkspaceAdjustment.title], or the name of
/// its app, or a plain word when there is neither.
String hostWorkspaceWindowName(AppLocalizations l, HostWorkspaceAdjustment adjustment) {
  final title = adjustment.title.trim();
  if (title.isNotEmpty) return title;
  final app = adjustment.appName.trim();
  return app.isNotEmpty ? app : l.hostWorkspaceAnyWindow;
}

/// Says that a window of this computer was resized to a phone's proportions
/// and will be restored when the session ends; or, when the windows of the
/// phone live on a virtual display, that this is so and that they will be
/// restored too: one note, not two. Nothing for a session that has not changed
/// a window. With [slim] it is one line for the bar.
class HostWorkspaceNote extends StatelessWidget {
  const HostWorkspaceNote({super.key, required this.adjustment, this.slim = false});

  final HostWorkspaceAdjustment adjustment;
  final bool slim;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final name = hostWorkspaceWindowName(l, adjustment);
    final virtual = adjustment.virtualDisplay;
    final text = virtual ? l.hostWorkspaceVirtual(name) : l.hostWorkspaceAdjusted(name);
    final style = Theme.of(
      context,
    ).textTheme.bodySmall!.copyWith(color: t.textSecondary, fontSize: 12);
    final line = Row(
      crossAxisAlignment: slim ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.only(top: slim ? 0 : 1),
          child: Icon(Icons.smartphone_rounded, size: slim ? 13 : 15, color: t.warning),
        ),
        SizedBox(width: slim ? 5 : 8),
        Expanded(
          child: Text(
            slim
                ? (virtual ? l.hostWorkspaceVirtualShort : l.hostWorkspaceAdjustedShort(name))
                : text,
            maxLines: slim ? 1 : 2,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
      ],
    );
    return Semantics(
      container: true,
      liveRegion: true,
      label: text,
      excludeSemantics: true,
      child: slim ? Tooltip(message: text, child: line) : line,
    );
  }
}

/// What the controller of the session is doing, lit for a moment after each
/// burst of activity and gone otherwise. Meant to be quiet: it fades, it does
/// not blink.
class HostActivityPill extends StatelessWidget {
  const HostActivityPill({
    super.key,
    required this.live,
    required this.sessionIds,
    this.compact = false,
  });

  final HostLive live;
  final List<String> sessionIds;

  /// Only the icon, for the slim bar.
  final bool compact;

  /// The newest activity of any of [sessionIds] that is still lit at [now].
  static HostActivity? litActivity(HostLive live, Iterable<String> sessionIds, DateTime now) {
    HostActivity? best;
    for (final id in sessionIds) {
      final a = live.activityOf(id);
      if (a == null || !HostLive.isLit(a, now)) continue;
      if (best == null || a.at.isAfter(best.at)) best = a;
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: live,
      builder: (context, _) => SecondTicker(
        builder: (context, now) {
          final activity = litActivity(live, sessionIds, now);
          return AnimatedSwitcher(
            duration: KdTokens.medium,
            child: activity == null
                ? const SizedBox.shrink(key: ValueKey('idle'))
                : _Lit(key: ValueKey(activity.kind), kind: activity.kind, compact: compact),
          );
        },
      ),
    );
  }
}

class _Lit extends StatelessWidget {
  const _Lit({super.key, required this.kind, required this.compact});

  final HostActivityKind kind;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final label = hostActivityLabel(l, kind);
    final icon = hostActivityIcon(kind);
    return Semantics(
      liveRegion: false,
      label: label,
      child: Tooltip(
        message: label,
        child: compact
            ? Icon(icon, size: 15, color: t.accent)
            : Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: t.accentSoft,
                  borderRadius: BorderRadius.circular(99),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 13, color: t.accent),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            Theme.of(
                              context,
                            ).textTheme.labelSmall!.copyWith(
                              color: t.accent,
                              fontWeight: FontWeight.w500,
                            ),
                      ),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

/// The permission summary: how many are on, and how many were approved.
String hostPermissionSummary(AppLocalizations l, HostSessionInfo info) {
  final allowed = info.sessionPermissions.length;
  final max = info.maxPermissions.length;
  return max == 0 ? l.hostSessionsSummaryPlain(allowed) : l.hostSessionsSummaryMax(allowed, max);
}

/// True when some permission is not part of what the host approved at the
/// start (it shows as greyed out and cannot be switched on).
bool hostHasUnapprovedPermissions(HostSessionInfo info) =>
    info.maxPermissions.isNotEmpty &&
    sessionTogglePermissions.any((p) => !info.maxPermissions.contains(p));

/// The chat of everybody who controls this computer. While it is on screen every
/// message counts as read. With one controller it is a conversation between the
/// two; with several it is a group and says who wrote what.
class HostChatArea extends StatelessWidget {
  const HostChatArea({super.key, required this.live, this.showGroupHeader = true});

  final HostLive live;

  /// Names the group over the messages while there is one, where the place has
  /// no title for it.
  final bool showGroupHeader;

  @override
  Widget build(BuildContext context) {
    final chat = live.chat;
    if (chat == null) return const SizedBox.shrink();
    final l = context.l10n;
    return ListenableBuilder(
      listenable: chat,
      builder: (context, _) => ChatPanel(
        key: const ValueKey('host-chat'),
        source: chat,
        compact: true,
        emptyText: l.hostChatEmpty,
        groupEmptyText: l.hostChatGroupEmpty,
        showGroupHeader: showGroupHeader,
      ),
    );
  }
}

/// The chat of several controllers, as one row of the sessions card: the group,
/// how many are in it, their faces, the newest message while it is unread, and
/// the button that opens it. Its box opens under the row.
class HostGroupChatRow extends StatelessWidget {
  const HostGroupChatRow({
    super.key,
    required this.live,
    required this.open,
    required this.onToggle,
  });

  final HostLive live;
  final bool open;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final chat = live.chat!;
    final members = chat.members;
    final unread = live.unread;
    final preview = live.preview;
    final sender = preview?.sender;
    final line = unread > 0 && preview != null && !open
        ? l.chatIncomingPreview(sender == null ? '' : participantName(l, sender), preview.text)
        : l.hostChatGroupHint;
    final title = members.length >= 2 ? members.length : live.client.currentHostSessions.length;
    return Semantics(
      container: true,
      label: '${l.chatGroupLabel(title)}. $line',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            key: const ValueKey('host-card-group-chat'),
            padding: const EdgeInsets.fromLTRB(8, 6, 4, 6),
            constraints: const BoxConstraints(minHeight: 48),
            decoration: BoxDecoration(
              color: t.surfaceSunken,
              borderRadius: BorderRadius.circular(KdTokens.rControl),
              border: Border.all(
                color: unread > 0 && !open ? t.accent.withValues(alpha: 0.5) : t.outline,
              ),
            ),
            child: Row(
              children: [
                if (members.isNotEmpty) ...[
                  ExcludeSemantics(
                    child: ParticipantStack(
                      people: members,
                      size: 20,
                      limit: 4,
                      surface: t.surfaceSunken,
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ChatGroupTitle(
                        count: title,
                        style: text.labelLarge!.copyWith(color: t.textPrimary),
                      ),
                      Text(
                        line,
                        key: const ValueKey('host-card-group-chat-line'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodySmall!.copyWith(
                          color: unread > 0 && !open ? t.accent : t.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                KdIconButton(
                  key: const ValueKey('host-card-group-chat-button'),
                  icon: open ? Icons.forum_rounded : Icons.forum_outlined,
                  tooltip: open
                      ? l.hostChatClose
                      : (unread > 0 ? l.hostChatUnread(unread) : l.hostChatGroupOpen),
                  selected: open,
                  badge: unread > 0 && !open ? KdCountBadge(unread) : null,
                  onPressed: onToggle,
                ),
              ],
            ),
          ),
          if (open) ...[
            const SizedBox(height: KdTokens.s8),
            Container(
              key: const ValueKey('host-card-group-chat-box'),
              height: 300,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(KdTokens.rControl),
                border: Border.all(color: t.outline),
              ),
              child: HostChatArea(live: live, showGroupHeader: false),
            ),
          ],
        ],
      ),
    );
  }
}
