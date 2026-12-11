import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../features/account/add_to_address_book.dart';
import '../features/connect/connect_flow.dart';
import '../features/home/recent_actions.dart';
import '../features/session/session_displays.dart';
import '../features/session/session_status.dart';
import '../features/session/session_streams.dart';
import '../features/session/session_view_state.dart';
import '../l10n/l10n.dart';
import '../util/labels.dart';
import 'workspace.dart';

/// What the context menu of a tab offers.
enum _TabAction {
  reconnect,
  openAnother,
  openAllDisplays,
  newWindow,
  pin,
  rename,
  copyId,
  addToBook,
  editAlias,
  info,
  showToolbar,
  close,
  closeOthers,
  closeRight,
}

/// Opens the context menu of [tab] at [at] (window coordinates of the screen),
/// and does what is chosen. The items are grouped by how often they are used:
/// the connection, the tab, the device, and closing. An item that does not
/// apply to this tab is left out; one that is only not possible now is greyed,
/// with the reason in its tooltip.
///
/// [onRename] starts editing the name in the tab itself.
Future<void> showTabMenu(
  BuildContext context, {
  required Workspace workspace,
  required WindowState window,
  required TabState tab,
  required Offset at,
  required VoidCallback onRename,
}) async {
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  final local = overlay.globalToLocal(at);
  final items = _items(context, workspace, window, tab);
  if (items.isEmpty) return;
  final action = await showMenu<_TabAction>(
    context: context,
    position: RelativeRect.fromRect(local & const Size(1, 1), Offset.zero & overlay.size),
    items: items,
  );
  if (!context.mounted || action == null) return;
  final session = tab.session;
  switch (action) {
    case _TabAction.reconnect:
      await _reconnect(context, workspace, window, tab);
    case _TabAction.openAnother:
      await _openAnother(context, workspace, window, tab);
    case _TabAction.openAllDisplays:
      final l = context.l10n;
      try {
        await workspace.openAllDisplays(tab.id, l);
      } on DisplayLimitReached {
        if (context.mounted) showKdToast(context, l.sessionDisplayLimit, tone: KdTone.warning);
      } on Object {
        if (context.mounted) {
          showKdToast(context, l.sessionDisplayActionFailed, tone: KdTone.danger);
        }
      }
    case _TabAction.newWindow:
      final snap = await workspace.host.snapshot();
      final here = snap.byViewId(window.viewId);
      final topLeft = here == null ? null : here.content.topLeft + const Offset(48, 48);
      await workspace.detachTab(tab.id, topLeft: topLeft);
    case _TabAction.pin:
      workspace.setPinned(tab.id, !tab.pinned);
    case _TabAction.rename:
      onRename();
    case _TabAction.copyId:
      await Clipboard.setData(ClipboardData(text: session!.peerId));
      if (context.mounted) showKdToast(context, context.l10n.homeIdCopied);
    case _TabAction.addToBook:
      await addRecentToAddressBook(context, _recentOf(session!));
    case _TabAction.editAlias:
      await editRecentAlias(context, _recentOf(session!));
    case _TabAction.info:
      await showDialog<void>(
        context: context,
        builder: (_) => _ConnectionInfoDialog(session: session!),
      );
    case _TabAction.showToolbar:
      SessionViewState.of(session!).toolbarHidden = false;
    case _TabAction.close:
      await workspace.closeTab(tab.id);
    case _TabAction.closeOthers:
      await workspace.closeOtherTabs(tab.id);
    case _TabAction.closeRight:
      await workspace.closeTabsToRight(tab.id);
  }
}

List<PopupMenuEntry<_TabAction>> _items(
  BuildContext context,
  Workspace workspace,
  WindowState window,
  TabState tab,
) {
  final l = context.l10n;
  final t = context.kd;

  // [why] says why an item that is greyed out cannot be used now, when that is
  // not plain to see.
  PopupMenuItem<_TabAction> item(
    _TabAction action,
    IconData icon,
    String label, {
    bool enabled = true,
    String? why,
  }) {
    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 18, color: enabled ? t.textSecondary : t.textTertiary),
        const SizedBox(width: 12),
        Flexible(
          child: Text(
            label,
            overflow: TextOverflow.ellipsis,
            style: enabled ? null : TextStyle(color: t.textTertiary),
          ),
        ),
      ],
    );
    return PopupMenuItem(
      key: ValueKey('tab-menu-${action.name}'),
      value: action,
      height: 36,
      enabled: enabled,
      child: !enabled && why != null ? Tooltip(message: why, child: row) : row,
    );
  }

  const divider = PopupMenuDivider(height: 8);
  final session = tab.session;
  final isSession = tab.kind == TabKind.session && session != null;
  final othersClosable = workspace.otherClosableTabs(tab.id).isNotEmpty;
  final closeOthers = item(
    _TabAction.closeOthers,
    Icons.clear_all_rounded,
    l.tabCloseOthers,
    enabled: othersClosable,
  );

  // The home tab has nothing of its own; it can only ask for the others to go.
  if (tab.isHome) return othersClosable ? [closeOthers] : const [];

  // The groups, each of which may end up empty.
  final connection = <PopupMenuEntry<_TabAction>>[];
  final own = <PopupMenuEntry<_TabAction>>[];
  final device = <PopupMenuEntry<_TabAction>>[];
  final closing = <PopupMenuEntry<_TabAction>>[];

  if (isSession) {
    final state = session.currentState;
    final connecting = !state.isClosed && state.kind != SessionStateKind.connected;
    // One flow at a time asks questions; a second would be turned away.
    final why = connecting
        ? l.tabWhyConnecting
        : ConnectFlow.running.value
        ? l.tabWhyBusy
        : null;
    connection
      ..add(
        item(
          _TabAction.reconnect,
          Icons.refresh_rounded,
          l.sessionReconnect,
          enabled: why == null,
          why: why,
        ),
      )
      ..add(
        item(
          _TabAction.openAnother,
          Icons.library_add_outlined,
          l.tabOpenAnother,
          enabled: why == null,
          why: why,
        ),
      );
  }
  if (workspace.canOpenAllDisplays(tab)) {
    connection.add(item(_TabAction.openAllDisplays, Icons.tab_rounded, l.tabOpenAllDisplays));
  }
  // A window of its own for a tab that already is alone in one makes no sense.
  if (workspace.canCreateWindows && (window.isMain || window.tabs.length > 1)) {
    connection.add(item(_TabAction.newWindow, Icons.open_in_new_rounded, l.tabMoveToNewWindow));
  }

  if (isSession) {
    own.add(
      item(
        _TabAction.pin,
        tab.pinned ? Icons.push_pin_rounded : Icons.push_pin_outlined,
        tab.pinned ? l.tabUnpin : l.tabPin,
      ),
    );
  }
  own.add(item(_TabAction.rename, Icons.edit_outlined, l.actionRename));
  if (isSession && SessionViewState.of(session).toolbarHidden) {
    // A session whose toolbar was put away can be given it back from here.
    own.add(item(_TabAction.showToolbar, Icons.visibility_outlined, l.tabShowToolbar));
  }

  if (isSession) {
    final state = session.currentState;
    final infoWhy = state.isClosed
        ? l.tabWhyEnded
        : state.kind == SessionStateKind.connected
        ? null
        : l.tabWhyConnecting;
    device
      ..add(item(_TabAction.copyId, Icons.content_copy_rounded, l.tabCopyDeviceId))
      ..add(item(_TabAction.addToBook, Icons.collections_bookmark_outlined, l.recentAddToBook))
      ..add(item(_TabAction.editAlias, Icons.label_outline_rounded, l.recentEditAlias))
      ..add(
        item(
          _TabAction.info,
          Icons.info_outline_rounded,
          l.sessionInfo,
          enabled: infoWhy == null,
          why: infoWhy,
        ),
      );
  }

  closing
    ..add(item(_TabAction.close, Icons.close_rounded, l.actionClose))
    ..add(closeOthers)
    ..add(
      item(
        _TabAction.closeRight,
        Icons.last_page_rounded,
        l.tabCloseRight,
        enabled: workspace.closableTabsToRight(tab.id).isNotEmpty,
      ),
    );

  final groups = [connection, own, device, closing].where((g) => g.isNotEmpty);
  return [
    for (final (i, group) in groups.indexed) ...[if (i > 0) divider, ...group],
  ];
}

/// The recent entry of the device of [session]; one made up from the session
/// where the device is not in the list (it is then not found when saving).
RecentConnection _recentOf(RemoteSession session) {
  final id = session.peerId.trim().toLowerCase();
  for (final recent in KubeDeskClient.instance.currentRecentConnections) {
    if (recent.peerId.trim().toLowerCase() == id) return recent;
  }
  return RecentConnection(
    peerId: session.peerId,
    name: session.peerName,
    platform: session.peerPlatform,
    lastConnectedAt: DateTime.now(),
  );
}

/// Connects to the device of [tab] again; once it works, the new tab takes the
/// place of this one.
Future<void> _reconnect(
  BuildContext context,
  Workspace workspace,
  WindowState window,
  TabState tab,
) async {
  final opened = await ConnectFlow.run(
    context,
    ConnectRequest(peerId: tab.session!.peerId),
    intoWindow: window.viewId,
  );
  if (opened != null) await workspace.replaceTab(tab.id, Workspace.sessionTabId(opened));
}

/// Connects to the device of [tab] once more, in a tab right next to this one.
Future<void> _openAnother(
  BuildContext context,
  Workspace workspace,
  WindowState window,
  TabState tab,
) async {
  final opened = await ConnectFlow.run(
    context,
    ConnectRequest(peerId: tab.session!.peerId),
    intoWindow: window.viewId,
  );
  if (opened == null) return;
  final here = workspace.windowOfTab(tab.id);
  if (here != null) workspace.reorderTab(Workspace.sessionTabId(opened), here.indexOf(tab.id) + 1);
}

/// The panel of the connection: the path, how long it takes, and the security
/// code to compare with the other computer. It is the one the toolbar has,
/// kept up to date while it is open.
class _ConnectionInfoDialog extends StatefulWidget {
  const _ConnectionInfoDialog({required this.session});

  final RemoteSession session;

  @override
  State<_ConnectionInfoDialog> createState() => _ConnectionInfoDialogState();
}

class _ConnectionInfoDialogState extends State<_ConnectionInfoDialog> {
  late final StreamValue<SessionStats> _stats = StreamValue(
    widget.session.stats,
    widget.session.currentStats,
  );

  @override
  void dispose() {
    _stats.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final session = widget.session;
    return KdDialog(
      title: l.sessionInfo,
      icon: Icons.info_outline_rounded,
      maxWidth: 380,
      actions: [
        FilledButton(
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.actionClose),
        ),
      ],
      child: SessionStatsTable(
        stats: _stats,
        sas: session.sas,
        pathHint: true,
        peer: hasDistinctName(session.peerName, session.peerId)
            ? '${session.peerName} (${session.peerId})'
            : session.peerId,
      ),
    );
  }
}
