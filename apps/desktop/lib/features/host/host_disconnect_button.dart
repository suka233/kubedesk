import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'host_session_widgets.dart';

/// "Disconnect" for the sessions that control this computer: one button for a
/// single session, a menu naming each controller when there are several.
class HostDisconnectButton extends StatelessWidget {
  const HostDisconnectButton({super.key, required this.sessions, required this.client});

  final List<HostSessionInfo> sessions;
  final KubeDeskClient client;

  static ButtonStyle style(KdTokens t) => OutlinedButton.styleFrom(
    foregroundColor: t.danger,
    side: BorderSide(color: t.danger.withValues(alpha: 0.55)),
    minimumSize: const Size(0, 30),
    padding: const EdgeInsets.symmetric(horizontal: 14),
  );

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    if (sessions.length == 1) {
      return OutlinedButton(
        style: style(t),
        onPressed: () => client.disconnectHostSession(sessions.first.sessionId),
        child: Text(l.actionDisconnect),
      );
    }
    return MenuAnchor(
      menuChildren: [
        for (final s in sessions)
          MenuItemButton(
            leadingIcon: Icon(Icons.link_off_rounded, size: 18, color: t.danger),
            onPressed: () => client.disconnectHostSession(s.sessionId),
            child: Text(l.hostBannerDisconnectName(hostControllerName(l, s))),
          ),
      ],
      builder: (context, controller, _) => OutlinedButton.icon(
        style: style(t),
        onPressed: () => controller.isOpen ? controller.close() : controller.open(),
        icon: const Icon(Icons.expand_more_rounded, size: 18),
        label: Text(l.actionDisconnect),
      ),
    );
  }
}
