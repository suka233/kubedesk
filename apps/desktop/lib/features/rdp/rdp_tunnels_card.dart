import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'rdp_open.dart';
import 'rdp_tunnels.dart';

/// Home card with one row per computer that is open in Remote Desktop.
/// Renders nothing while there is none.
class RdpTunnelsCard extends StatelessWidget {
  const RdpTunnelsCard({super.key, required this.gap});

  /// Space above the card, drawn only while the card shows something.
  final double gap;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: RdpTunnels.instance,
    builder: (context, _) {
      final tunnels = RdpTunnels.instance.all;
      if (tunnels.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: EdgeInsets.only(top: gap),
        child: KdCard(
          padding: const EdgeInsets.symmetric(
            horizontal: KdTokens.s16,
            vertical: KdTokens.s8,
          ),
          child: Column(
            children: [
              for (final tunnel in tunnels) _TunnelRow(key: ObjectKey(tunnel), tunnel: tunnel),
            ],
          ),
        ),
      );
    },
  );
}

class _TunnelRow extends StatelessWidget {
  const _TunnelRow({super.key, required this.tunnel});

  final RdpTunnel tunnel;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final state = tunnel.state;
    final (label, tone) = switch (state) {
      RdpTunnelState.waiting => (l.rdpTunnelWaiting, KdTone.neutral),
      RdpTunnelState.connected => (l.rdpTunnelConnected, KdTone.success),
      RdpTunnelState.reconnecting => (l.rdpTunnelReconnecting, KdTone.warning),
      RdpTunnelState.lost => (l.rdpTunnelLost, KdTone.danger),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: KdTokens.s8),
      child: Row(
        children: [
          Icon(Icons.connected_tv_rounded, size: 20, color: t.textSecondary),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l.rdpTunnelTitle(tunnel.name),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyLarge!.copyWith(fontWeight: FontWeight.w600, fontSize: 14),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    KdStatusDot(tone: tone),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodySmall!.copyWith(color: t.textSecondary),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (state == RdpTunnelState.lost)
            TextButton(
              onPressed: () => unawaited(
                openWithRdp(
                  Navigator.of(context, rootNavigator: true).context,
                  peerId: tunnel.peerId,
                  name: tunnel.name,
                ),
              ),
              child: Text(l.rdpTunnelReopen),
            ),
          KdIconButton(
            key: ValueKey('rdp-close-${tunnel.peerId}'),
            icon: Icons.close_rounded,
            tooltip: state == RdpTunnelState.lost ? l.actionClose : l.actionDisconnect,
            onPressed: () => unawaited(tunnel.close()),
          ),
        ],
      ),
    );
  }
}
