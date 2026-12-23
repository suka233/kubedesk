import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import '../../util/line_separator.dart';
import '../../util/second_clock.dart';
import '../../windowing/window_chrome.dart';
import '../files/format_utils.dart';
import 'host_disconnect_button.dart';
import 'host_live.dart';
import 'host_panel_controller.dart';
import 'host_session_widgets.dart';

/// The quiet sign in every window that somebody controls this computer. It is
/// there for as long as that lasts and cannot be put away. A click tells who it
/// is and for how long, and lets the person here cut them off.
class HostControlPill extends StatelessWidget {
  const HostControlPill({super.key, this.place = ControlNotePlace.titleBar});

  final ControlNotePlace place;

  @override
  Widget build(BuildContext context) {
    final client = KubeDeskClient.instance;
    return StreamBuilder<List<HostSessionInfo>>(
      initialData: client.currentHostSessions,
      stream: client.hostSessions,
      builder: (context, snapshot) {
        final sessions = snapshot.data ?? const <HostSessionInfo>[];
        if (sessions.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: switch (place) {
            ControlNotePlace.titleBar => const EdgeInsets.symmetric(horizontal: KdTokens.s8),
            ControlNotePlace.sidebar => const EdgeInsets.all(KdTokens.s12),
            ControlNotePlace.floating => EdgeInsets.zero,
          },
          child: MenuAnchor(
            consumeOutsideTap: true,
            alignmentOffset: const Offset(0, _menuGap),
            menuChildren: [
              for (final info in sessions) _Controller(info: info, client: client),
              _PanelItems(client: client),
            ],
            builder: (context, menu, _) => _Pill(
              sessions: sessions,
              client: client,
              raised: place == ControlNotePlace.floating,
              open: menu.isOpen,
              onTap: () => menu.isOpen ? menu.close() : _open(context, menu),
            ),
          ),
        );
      },
    );
  }

  /// Opens the menu below the pill, clear of the right edge of the window.
  void _open(BuildContext context, MenuController menu) {
    final box = context.findRenderObject()! as RenderBox;
    final left = box.localToGlobal(Offset.zero).dx;
    final last = MediaQuery.sizeOf(context).width - KdTokens.s8 - _menuWidth(context);
    menu.open(position: Offset(math.min(0, last - left), box.size.height + _menuGap));
  }
}

const double _menuGap = 6;

double _menuWidth(BuildContext context) =>
    math.min(420, MediaQuery.sizeOf(context).width - KdTokens.s24);

class _Pill extends StatelessWidget {
  const _Pill({
    required this.sessions,
    required this.client,
    required this.raised,
    required this.open,
    required this.onTap,
  });

  final List<HostSessionInfo> sessions;
  final KubeDeskClient client;

  /// Over a picture instead of on a bar.
  final bool raised;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final name = hostControllerName(l, sessions.first);
    final others = sessions.length - 1;
    final title = others == 0 ? l.hostBannerOne(name) : l.hostBannerMany(name, others);
    final live = HostLive.of(client);
    return Semantics(
      container: true,
      liveRegion: true,
      button: true,
      expanded: open,
      label: title,
      excludeSemantics: true,
      onTap: onTap,
      child: Tooltip(
        message: title,
        excludeFromSemantics: true,
        child: DecoratedBox(
          key: const ValueKey('host-pill'),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(99),
            boxShadow: raised
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: t.isDark ? 0.5 : 0.2),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Stack(
            children: [
              // A message that nobody has read shows as a dot.
              ListenableBuilder(
                listenable: live,
                builder: (context, child) => Badge(
                  isLabelVisible: live.unread > 0,
                  smallSize: 8,
                  backgroundColor: t.accent,
                  child: child,
                ),
                child: KdStatusPill(
                  label: others == 0 ? l.hostPillLabel : l.hostPillLabelMany(sessions.length),
                  tone: KdTone.warning,
                ),
              ),
              Positioned.fill(
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(customBorder: const StadiumBorder(), onTap: onTap),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One controller: who, on what device, for how long, and the button to
/// disconnect them.
class _Controller extends StatelessWidget {
  const _Controller({required this.info, required this.client});

  final HostSessionInfo info;
  final KubeDeskClient client;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Container(
      key: ValueKey('host-pill-session-${info.sessionId}'),
      width: _menuWidth(context),
      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12, vertical: KdTokens.s8),
      child: Row(
        children: [
          HostControllerIcon(info: info),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  hostControllerName(l, info),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.titleSmall,
                ),
                SecondTicker(
                  builder: (context, now) => Text.rich(
                    TextSpan(
                      children: joinFacts(context, [
                        if (info.controllerPlatform != DevicePlatform.unknown)
                          TextSpan(text: platformName(l, info.controllerPlatform)),
                        TextSpan(
                          text: l.hostConnectedFor(
                            formatDuration(l, now.difference(info.startedAt)),
                          ),
                        ),
                      ]),
                    ),
                    key: ValueKey('host-pill-since-${info.sessionId}'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall!.copyWith(
                      color: t.textSecondary,
                      fontFeatures: KdTheme.tabularFigures,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: KdTokens.s8),
          OutlinedButton(
            key: ValueKey('host-pill-disconnect-${info.sessionId}'),
            style: HostDisconnectButton.style(t),
            onPressed: () => client.disconnectHostSession(info.sessionId),
            child: Text(l.actionDisconnect),
          ),
        ],
      ),
    );
  }
}

/// What leads to the control window: the messages that nobody has read, which open
/// its chat, and the window itself, which comes back if it was closed.
class _PanelItems extends StatelessWidget {
  const _PanelItems({required this.client});

  final KubeDeskClient client;

  @override
  Widget build(BuildContext context) {
    final panel = HostPanelController.current;
    if (panel == null) return const SizedBox.shrink();
    final l = context.l10n;
    final live = HostLive.of(client);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 9),
        ListenableBuilder(
          listenable: live,
          builder: (context, _) {
            if (live.unread == 0) return const SizedBox.shrink();
            final accent = context.kd.accent;
            return MenuItemButton(
              key: const ValueKey('host-pill-unread'),
              leadingIcon: Icon(Icons.chat_bubble_rounded, size: 18, color: accent),
              onPressed: () {
                panel.openChat();
                unawaited(panel.show());
              },
              child: Text(l.hostChatUnread(live.unread), style: TextStyle(color: accent)),
            );
          },
        ),
        MenuItemButton(
          key: const ValueKey('host-pill-show-panel'),
          leadingIcon: const Icon(Icons.open_in_new_rounded, size: 18),
          onPressed: () => unawaited(panel.show()),
          child: Text(l.hostPanelShow),
        ),
      ],
    );
  }
}
