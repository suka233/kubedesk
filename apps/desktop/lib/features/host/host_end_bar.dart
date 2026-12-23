import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/second_clock.dart';
import 'host_end_notices.dart';
import 'host_notice_bar.dart';
import 'host_session_widgets.dart';

/// Slim bar under the "somebody controls this computer" bar telling why the
/// last incoming session ended. It stays until dismissed or replaced; routine
/// endings (the person here disconnected, the controller left) clear
/// themselves. Renders nothing without a host panel.
class HostEndBar extends StatelessWidget {
  const HostEndBar({super.key});

  @override
  Widget build(BuildContext context) {
    final client = KubeDeskClient.instance;
    if (client.hostPanel == null) return const SizedBox.shrink();
    final notices = HostEndNotices.of(client);
    return ListenableBuilder(
      listenable: notices,
      builder: (context, _) {
        final notice = notices.current;
        Widget slot(HostEndNotice? shown) => HostNoticeSlot(
          child: shown == null ? null : _Bar(notice: shown, onDismiss: notices.dismiss),
        );
        // A routine ending fades out on the shared clock; the clock only runs
        // while such a notice is on screen.
        if (notice == null || !notice.routine) return slot(notice);
        return SecondTicker(builder: (context, now) => slot(notice.visibleAt(now) ? notice : null));
      },
    );
  }
}

String hostEndText(AppLocalizations l, HostEndNotice notice) {
  final name = hostControllerName(l, notice.controller);
  return switch (notice.cause) {
    HostEndCause.idle =>
      notice.idleMinutes > 0 ? l.hostEndIdleMinutes(name, notice.idleMinutes) : l.hostEndIdle(name),
    HostEndCause.policy => l.hostEndPolicy(name),
    HostEndCause.endedHere => l.hostEndEndedHere(name),
    HostEndCause.participant => l.hostEndByParticipant(
      notice.by == null || notice.by!.isEmpty ? l.deviceUnnamed : notice.by!,
      name,
    ),
    HostEndCause.hostShutdown => l.hostEndShutdown(name),
    HostEndCause.controllerLeft => l.hostEndControllerLeft(name),
    HostEndCause.network => l.hostEndNetwork(name),
    HostEndCause.protocolError => l.hostEndProtocol(name),
    HostEndCause.authFailed => l.hostEndAuth(name),
    HostEndCause.permissionDenied => l.hostEndPermission(name),
    HostEndCause.internalError => l.hostEndInternal(name),
    HostEndCause.other => l.hostEndOther(name),
  };
}

class _Bar extends StatelessWidget {
  const _Bar({required this.notice, required this.onDismiss});

  final HostEndNotice notice;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final (icon, color) = switch (notice.cause) {
      HostEndCause.idle => (Icons.timer_off_outlined, t.accent),
      HostEndCause.policy => (Icons.admin_panel_settings_outlined, t.accent),
      HostEndCause.endedHere => (Icons.link_off_rounded, t.textSecondary),
      HostEndCause.participant => (Icons.person_off_outlined, t.accent),
      HostEndCause.hostShutdown => (Icons.power_settings_new_rounded, t.warning),
      HostEndCause.controllerLeft => (Icons.logout_rounded, t.textSecondary),
      HostEndCause.network => (Icons.wifi_off_rounded, t.warning),
      HostEndCause.protocolError || HostEndCause.internalError => (
        Icons.error_outline_rounded,
        t.warning,
      ),
      HostEndCause.authFailed => (Icons.key_off_outlined, t.warning),
      HostEndCause.permissionDenied => (Icons.block_rounded, t.warning),
      HostEndCause.other => (Icons.info_outline_rounded, t.textSecondary),
    };
    return KeyedSubtree(
      key: const ValueKey('host-end-bar'),
      child: HostNoticeBar(
        message: hostEndText(context.l10n, notice),
        icon: icon,
        iconColor: color,
        quiet: notice.routine,
        onDismiss: onDismiss,
      ),
    );
  }
}
