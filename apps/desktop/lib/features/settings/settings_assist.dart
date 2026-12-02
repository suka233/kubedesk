import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/home_styles.dart';
import '../home/relative_time.dart';
import 'settings_errors.dart';
import 'settings_lock.dart';
import 'settings_widgets.dart';

/// "Discovery and agents": local network visibility and AI agent access.
/// Renders nothing (not even its gap) when the client offers neither.
class AssistSettingsSection extends StatelessWidget {
  const AssistSettingsSection({super.key});

  @override
  Widget build(BuildContext context) {
    final client = KubeDeskClient.instance;
    final hasLan = client is ClientAssistance;
    final agent = client is HostAgentAccess ? client as HostAgentAccess : null;
    if (!hasLan && agent == null) return const SizedBox.shrink();
    Widget section(bool agentOn) => Padding(
      padding: const EdgeInsets.only(top: KdTokens.s24),
      child: SettingsSection(
        title: context.l10n.settingsAssistSection,
        children: [
          if (hasLan) _LanTile(client: client as ClientAssistance),
          if (agent != null) _AgentTile(agent: agent),
          if (agent != null && agentOn) _AgentDetails(agent: agent),
        ],
      ),
    );
    if (agent == null) return section(false);
    return StreamBuilder<bool>(
      initialData: agent.agentEnabled,
      stream: agent.agentEnabledChanges,
      builder: (context, snapshot) => section(snapshot.data ?? false),
    );
  }
}

class _LanTile extends StatelessWidget {
  const _LanTile({required this.client});

  final ClientAssistance client;

  /// The switch follows `lanDiscoveryChanges`; a failed change leaves it alone.
  Future<void> _change(BuildContext context, bool value) async {
    try {
      await client.setLanDiscovery(value);
    } on KdError {
      if (context.mounted) showKdToast(context, context.l10n.settingsAssistLanFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return StreamBuilder<bool>(
      initialData: client.lanDiscoveryEnabled,
      stream: client.lanDiscoveryChanges,
      builder: (context, snapshot) => SettingTile(
        title: l.settingsAssistLan,
        hint: l.settingsAssistLanHint,
        child: Switch(
          key: const ValueKey('settings-lan-discovery'),
          value: snapshot.data ?? client.lanDiscoveryEnabled,
          onChanged: (v) => unawaited(_change(context, v)),
        ),
      ),
    );
  }
}

class _AgentTile extends StatelessWidget {
  const _AgentTile({required this.agent});

  final HostAgentAccess agent;

  Future<void> _change(BuildContext context, bool value) async {
    final l = context.l10n;
    try {
      if (value) {
        // Ask for the PIN before the risk question, so a yes is never wasted.
        if (!await ensureUnlocked(context) || !context.mounted) return;
        final ok = await showAgentRiskDialog(context);
        if (ok != true || !context.mounted) return;
        await runUnlocked(context, () => agent.setAgentEnabled(true));
      } else {
        final done = await runUnlocked(context, () => agent.setAgentEnabled(false));
        if (done && context.mounted) showKdToast(context, l.settingsAssistAgentOff);
      }
    } on KdError catch (error) {
      if (!context.mounted) return;
      showKdToast(
        context,
        isSettingsGateError(error) ? settingsErrorText(l, error) : l.settingsAssistAgentFailed,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return StreamBuilder<bool>(
      initialData: agent.agentEnabled,
      stream: agent.agentEnabledChanges,
      builder: (context, snapshot) => SettingTile(
        title: l.settingsAssistAgent,
        hint: l.settingsAssistAgentHint,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const ProtectedMark(),
            const SizedBox(width: KdTokens.s8),
            Switch(
              key: const ValueKey('settings-agent-access'),
              value: snapshot.data ?? false,
              onChanged: (v) => unawaited(_change(context, v)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Explains what agent access means and asks for a deliberate yes. Cancel has
/// the initial focus, so Enter never turns the access on by accident.
Future<bool?> showAgentRiskDialog(BuildContext context) => showDialog<bool>(
  context: context,
  builder: (context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    Widget bullet(IconData icon, String message) => Padding(
      padding: const EdgeInsets.only(bottom: KdTokens.s12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 18, color: t.textSecondary),
          ),
          const SizedBox(width: KdTokens.s12),
          Expanded(child: Text(message, style: text.bodyMedium)),
        ],
      ),
    );
    return KdDialog(
      title: l.hostAgentRiskTitle,
      icon: Icons.smart_toy_outlined,
      tone: KdTone.warning,
      maxWidth: 520,
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.pop(context, false),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: t.danger,
            foregroundColor: t.isDark ? const Color(0xFF2A0A12) : Colors.white,
          ),
          onPressed: () => Navigator.pop(context, true),
          child: Text(l.hostAgentRiskAllow),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l.hostAgentRiskIntro,
            style: text.bodyMedium!.copyWith(color: t.textSecondary),
          ),
          const SizedBox(height: KdTokens.s16),
          bullet(Icons.visibility_outlined, l.hostAgentRiskSee),
          bullet(Icons.mouse_outlined, l.hostAgentRiskAct),
          bullet(Icons.verified_user_outlined, l.hostAgentRiskConfirm),
          bullet(Icons.pause_circle_outline_rounded, l.hostAgentRiskPause),
          bullet(Icons.power_settings_new_rounded, l.hostAgentRiskOff),
        ],
      ),
    );
  },
);

/// The paused notice and the activity list, shown while access is on.
class _AgentDetails extends StatelessWidget {
  const _AgentDetails({required this.agent});

  final HostAgentAccess agent;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      StreamBuilder<bool>(
        initialData: agent.agentPaused,
        stream: agent.agentPausedChanges,
        builder: (context, paused) => paused.data == true
            ? Padding(
                padding: const EdgeInsets.only(top: KdTokens.s16),
                child: KdBanner(
                  tone: KdTone.warning,
                  title: context.l10n.hostAgentPaused,
                  icon: Icons.pause_circle_outline_rounded,
                ),
              )
            : const SizedBox.shrink(),
      ),
      _ActivityList(agent: agent),
    ],
  );
}

class _ActivityList extends StatelessWidget {
  const _ActivityList({required this.agent});

  final HostAgentAccess agent;

  static const double _rowHeight = 44;
  static const int _visibleRows = 8;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l.settingsAssistActivityTitle,
            style: Theme.of(
              context,
            ).textTheme.bodyLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: KdTokens.s8),
          StreamBuilder<List<AgentActivity>>(
            initialData: agent.currentAgentActivity,
            stream: agent.agentActivity,
            builder: (context, snapshot) {
              final items = snapshot.data ?? const <AgentActivity>[];
              if (items.isEmpty) {
                return Container(
                  padding: const EdgeInsets.symmetric(vertical: KdTokens.s20),
                  decoration: BoxDecoration(
                    color: t.surfaceSunken,
                    borderRadius: BorderRadius.circular(KdTokens.rControl),
                  ),
                  child: Center(
                    child: Text(
                      l.settingsAssistActivityEmpty,
                      style: Theme.of(
                        context,
                      ).textTheme.bodyMedium!.copyWith(color: t.textTertiary),
                    ),
                  ),
                );
              }
              return Container(
                constraints: const BoxConstraints(maxHeight: _rowHeight * _visibleRows),
                decoration: BoxDecoration(
                  color: t.surfaceSunken,
                  borderRadius: BorderRadius.circular(KdTokens.rControl),
                  border: Border.all(color: t.outline),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(KdTokens.rControl),
                  child: ListView.builder(
                    shrinkWrap: true,
                    primary: false,
                    padding: EdgeInsets.zero,
                    itemExtent: _rowHeight,
                    itemCount: items.length,
                    itemBuilder: (context, i) => _ActivityRow(item: items[i]),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}

class _ActivityRow extends StatelessWidget {
  const _ActivityRow({required this.item});

  final AgentActivity item;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final tone = item.allowed ? KdTone.success : KdTone.danger;
    final state = item.allowed ? l.settingsAssistActivityAllowed : l.settingsAssistActivityDenied;
    return Semantics(
      container: true,
      label: '${item.method}, ${item.peerName}, $state',
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: KdTokens.s12),
        child: Row(
          children: [
            Tooltip(
              message: state,
              child: Icon(
                item.allowed ? Icons.check_circle_outline_rounded : Icons.block_rounded,
                size: 18,
                color: tone.foreground(t),
              ),
            ),
            const SizedBox(width: KdTokens.s12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.method,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: monoStyle(
                      context,
                      size: 13,
                      color: item.allowed ? t.textPrimary : t.danger,
                    ),
                  ),
                  Text(
                    item.peerName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall!.copyWith(color: t.textTertiary),
                  ),
                ],
              ),
            ),
            const SizedBox(width: KdTokens.s8),
            Text(
              relativeTime(l, item.at, DateTime.now()),
              style: text.bodySmall!.copyWith(color: t.textTertiary),
            ),
          ],
        ),
      ),
    );
  }
}
