import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/second_clock.dart';
import '../home/home_styles.dart';
import '../nearby/cast_sender_bar.dart';
import '../nearby/kvm/kvm_indicator.dart';
import 'host_disconnect_button.dart';
import 'host_end_bar.dart';
import 'host_format.dart';
import 'host_live.dart';
import 'host_panel_controller.dart';
import 'host_rejection_bar.dart';
import 'host_session_widgets.dart';

/// Bars shown at the top of every window: one while someone controls this
/// machine, notices about the last ended session and the last refused
/// connection, and one while local input has paused the agent's pointer.
class HostBanner extends StatelessWidget {
  const HostBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final client = KubeDeskClient.instance;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        StreamBuilder<List<HostSessionInfo>>(
          initialData: client.currentHostSessions,
          stream: client.hostSessions,
          builder: (context, snapshot) {
            final sessions = snapshot.data ?? const <HostSessionInfo>[];
            return AnimatedSize(
              duration: KdTokens.medium,
              curve: KdTokens.curve,
              alignment: Alignment.topCenter,
              child: sessions.isEmpty
                  ? const SizedBox(width: double.infinity)
                  : _Bar(sessions: sessions, client: client),
            );
          },
        ),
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

class _Bar extends StatelessWidget {
  const _Bar({required this.sessions, required this.client});

  final List<HostSessionInfo> sessions;
  final KubeDeskClient client;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final first = sessions.first;
    final others = sessions.length - 1;
    final firstName = hostControllerName(l, first);
    final title = others == 0 ? l.hostBannerOne(firstName) : l.hostBannerMany(firstName, others);
    return Semantics(
      container: true,
      liveRegion: true,
      label: title,
      child: Container(
        width: double.infinity,
        constraints: const BoxConstraints(minHeight: 40),
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: 4),
        decoration: BoxDecoration(
          color: t.warningSoft,
          border: Border(bottom: BorderSide(color: t.warning.withValues(alpha: 0.35))),
        ),
        child: Row(
          children: [
            const KdStatusDot(tone: KdTone.warning, pulse: true, size: 9),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.labelLarge!.copyWith(color: t.textPrimary),
                    ),
                  ),
                  const SizedBox(width: KdTokens.s12),
                  SecondTicker(
                    builder: (context, now) => Text(
                      formatElapsed(now.difference(first.startedAt)),
                      key: const ValueKey('host-banner-elapsed'),
                      style: monoStyle(
                        context,
                        size: 12,
                        weight: FontWeight.w400,
                        color: t.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: KdTokens.s12),
            _UnreadChat(client: client),
            const _ShowPanelButton(),
            HostDisconnectButton(sessions: sessions, client: client),
          ],
        ),
      ),
    );
  }
}

/// "2 new messages": the controller wrote and nobody has read it. A click
/// opens the chat in the control window, which comes back if it was closed.
class _UnreadChat extends StatelessWidget {
  const _UnreadChat({required this.client});

  final KubeDeskClient client;

  @override
  Widget build(BuildContext context) {
    final live = HostLive.of(client);
    final panel = HostPanelController.current;
    if (!live.chatSupported || panel == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: live,
      builder: (context, _) {
        final unread = live.unread;
        if (unread == 0) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(right: KdTokens.s8),
          child: TextButton.icon(
            key: const ValueKey('host-banner-unread'),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 30),
              padding: const EdgeInsets.symmetric(horizontal: 10),
              foregroundColor: context.kd.accent,
            ),
            onPressed: () {
              panel.openChat();
              unawaited(panel.show());
            },
            icon: const Icon(Icons.chat_bubble_rounded, size: 15),
            label: Text(context.l10n.hostChatUnread(unread)),
          ),
        );
      },
    );
  }
}

/// Brings the small control window back after it was closed.
class _ShowPanelButton extends StatelessWidget {
  const _ShowPanelButton();

  @override
  Widget build(BuildContext context) {
    final panel = HostPanelController.current;
    if (panel == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: panel,
      builder: (context, _) => panel.dismissed
          ? Padding(
              padding: const EdgeInsets.only(right: KdTokens.s8),
              child: KdIconButton(
                icon: Icons.open_in_new_rounded,
                tooltip: context.l10n.hostPanelShow,
                onPressed: () => unawaited(panel.show()),
              ),
            )
          : const SizedBox.shrink(),
    );
  }
}
