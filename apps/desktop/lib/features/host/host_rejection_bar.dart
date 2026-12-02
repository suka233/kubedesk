import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'host_notice_bar.dart';
import 'host_rejection_notices.dart';

/// Slim bar telling that this computer refused an incoming connection attempt.
/// It stays until dismissed or replaced. Renders nothing without a host panel.
class HostRejectionBar extends StatelessWidget {
  const HostRejectionBar({super.key});

  @override
  Widget build(BuildContext context) {
    final client = KubeDeskClient.instance;
    if (client.hostPanel == null) return const SizedBox.shrink();
    final notices = HostRejectionNotices.of(client);
    return ListenableBuilder(
      listenable: notices,
      builder: (context, _) {
        final notice = notices.current;
        return HostNoticeSlot(
          child: notice == null
              ? null
              : KeyedSubtree(
                  key: const ValueKey('host-rejection-bar'),
                  child: HostNoticeBar(
                    message: hostRejectionText(context.l10n, notice),
                    icon: _icon(notice.code),
                    iconColor: context.kd.warning,
                    onDismiss: notices.dismiss,
                  ),
                ),
        );
      },
    );
  }

  static IconData _icon(String code) => switch (code) {
    HostRejectionCode.ipNotAllowed => Icons.shield_outlined,
    HostRejectionCode.connectionLimit => Icons.group_off_outlined,
    HostRejectionCode.approvalTimeout => Icons.timer_off_outlined,
    HostRejectionCode.authenticationFailed => Icons.key_off_outlined,
    _ => Icons.block_rounded,
  };
}

/// The sentence for a refusal; the address is left out when it is not known.
String hostRejectionText(AppLocalizations l, HostRejectionNotice notice) {
  final address = notice.address;
  return switch (notice.code) {
    HostRejectionCode.ipNotAllowed =>
      address == null ? l.hostRejectIp : l.hostRejectIpFrom(address),
    HostRejectionCode.connectionLimit =>
      address == null ? l.hostRejectLimit : l.hostRejectLimitFrom(address),
    HostRejectionCode.permissionDenied =>
      address == null ? l.hostRejectDenied : l.hostRejectDeniedFrom(address),
    HostRejectionCode.approvalTimeout =>
      address == null ? l.hostRejectTimeout : l.hostRejectTimeoutFrom(address),
    HostRejectionCode.authenticationFailed =>
      notice.count > 1
          ? (address == null
                ? l.hostRejectAuthMany(notice.count)
                : l.hostRejectAuthManyFrom(address, notice.count))
          : (address == null ? l.hostRejectAuth : l.hostRejectAuthFrom(address)),
    _ => address == null ? l.hostRejectOther : l.hostRejectOtherFrom(address),
  };
}
