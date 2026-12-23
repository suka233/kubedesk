import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../nearby/cast_sender_bar.dart';
import '../nearby/kvm/kvm_indicator.dart';
import 'host_end_bar.dart';
import 'host_rejection_bar.dart';

/// Notices at the top of every window: what this computer sends or takes over
/// the network right now, the last ended session, the last refused connection,
/// and one while local input has paused the agent's pointer.
class HostBanner extends StatelessWidget {
  const HostBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final client = KubeDeskClient.instance;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const CastSenderBar(),
        const KvmReceivingBar(),
        const HostEndBar(),
        const HostRejectionBar(),
        if (client is HostAgentAccess) _AgentPausedBar(agent: client as HostAgentAccess),
      ],
    );
  }
}

/// Slim bar telling that real local input paused the agent's mouse and keyboard.
class _AgentPausedBar extends StatelessWidget {
  const _AgentPausedBar({required this.agent});

  final HostAgentAccess agent;

  @override
  Widget build(BuildContext context) => StreamBuilder<bool>(
    initialData: agent.agentPaused,
    stream: agent.agentPausedChanges,
    builder: (context, snapshot) {
      final paused = snapshot.data ?? false;
      return AnimatedSize(
        duration: KdTokens.medium,
        curve: KdTokens.curve,
        alignment: Alignment.topCenter,
        child: paused ? const _PausedContent() : const SizedBox(width: double.infinity),
      );
    },
  );
}

class _PausedContent extends StatelessWidget {
  const _PausedContent();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Semantics(
      container: true,
      liveRegion: true,
      label: l.hostAgentPaused,
      child: Container(
        width: double.infinity,
        constraints: const BoxConstraints(minHeight: 36),
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: 6),
        decoration: BoxDecoration(
          color: t.surfaceSunken,
          border: Border(bottom: BorderSide(color: t.outline)),
        ),
        child: Row(
          children: [
            Icon(Icons.pause_circle_outline_rounded, size: 18, color: t.warning),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Text(
                l.hostAgentPaused,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelLarge!.copyWith(color: t.textPrimary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
