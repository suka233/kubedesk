import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../util/labels.dart';
import 'kvm_hub.dart';
import 'kvm_texts.dart';
import 'kvm_widgets.dart';

/// The devices of the group: where each stands, whether it is reachable, and the way to hand
/// the keyboard and mouse to it or to take them back.
class KvmMemberList extends StatelessWidget {
  const KvmMemberList({
    super.key,
    required this.hub,
    required this.onSwitch,
    required this.onRemove,
  });

  final KvmHub hub;

  /// Hands the keyboard and mouse to the device; null takes them back.
  final Future<void> Function(String? deviceId) onSwitch;
  final void Function(KvmMember member) onRemove;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final state = hub.state;
    final self = hub.local;
    final others = hub.others;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KvmSectionTitle(l.kvmMembersTitle),
        if (self != null)
          _MemberRow(
            key: ValueKey('kvm-member-${self.deviceId}'),
            member: self,
            local: true,
            state: state,
            onSwitch: onSwitch,
            onRemove: onRemove,
          ),
        for (final member in others)
          _MemberRow(
            key: ValueKey('kvm-member-${member.deviceId}'),
            member: member,
            local: false,
            state: state,
            onSwitch: onSwitch,
            onRemove: onRemove,
          ),
        if (others.isEmpty)
          Container(
            key: const ValueKey('kvm-members-empty'),
            margin: const EdgeInsets.only(top: KdTokens.s8),
            padding: const EdgeInsets.all(KdTokens.s16),
            decoration: BoxDecoration(
              color: t.surfaceSunken,
              borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
              border: Border.all(color: t.outline),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.devices_other_rounded, size: 22, color: t.textTertiary),
                const SizedBox(width: KdTokens.s12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l.kvmMembersEmptyTitle,
                        style: Theme.of(context).textTheme.titleSmall!.copyWith(
                          color: t.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        l.kvmMembersEmptyBody,
                        style: Theme.of(context).textTheme.bodySmall!.copyWith(
                          color: t.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _MemberRow extends StatelessWidget {
  const _MemberRow({
    super.key,
    required this.member,
    required this.local,
    required this.state,
    required this.onSwitch,
    required this.onRemove,
  });

  final KvmMember member;
  final bool local;
  final KvmState state;
  final Future<void> Function(String? deviceId) onSwitch;
  final void Function(KvmMember member) onRemove;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final platform = kvmPlatform(member.platform);
    final holding = state.role == KvmRole.sending && state.peerId == member.deviceId;
    final sending = state.role != KvmRole.idle;
    final captureAllowed =
        state.permission == KvmPermission.granted ||
        state.permission == KvmPermission.notApplicable;
    final canHand = !local && member.online && state.captureSupported && captureAllowed && !sending;
    return Container(
      constraints: const BoxConstraints(minHeight: 56),
      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s8, vertical: 6),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: !member.online
                  ? t.surfaceSunken
                  : local
                  ? t.accent
                  : t.accentSoft,
              borderRadius: BorderRadius.circular(KdTokens.rControl - 1),
            ),
            child: Icon(
              platformIcon(platform),
              size: 18,
              color: !member.online
                  ? t.textTertiary
                  : local
                  ? t.onAccent
                  : t.accent,
            ),
          ),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        member.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodyLarge!.copyWith(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: member.online ? t.textPrimary : t.textTertiary,
                        ),
                      ),
                    ),
                    if (local) ...[
                      const SizedBox(width: KdTokens.s8),
                      KvmTag(label: l.kvmMemberThis, tone: KdTone.accent),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Wrap(
                  spacing: KdTokens.s8,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      platformLabel(context, platform),
                      style: text.bodySmall!.copyWith(color: t.textTertiary),
                    ),
                    if (!local)
                      if (!member.online)
                        KvmTag(label: l.kvmMemberOffline, tone: KdTone.neutral)
                      else if (member.direct)
                        KvmTag(label: l.kvmMemberDirect, tone: KdTone.success, dot: true)
                      else
                        Tooltip(
                          message: l.kvmMemberRelayTip,
                          child: KvmTag(label: l.kvmMemberRelay, tone: KdTone.warning),
                        ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: KdTokens.s8),
          if (holding)
            OutlinedButton(
              key: const ValueKey('kvm-take-back'),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, KdTokens.compactControlHeight),
                padding: const EdgeInsets.symmetric(horizontal: 14),
              ),
              onPressed: () => unawaited(onSwitch(null)),
              child: Text(l.kvmTakeBack),
            )
          else if (!local && state.captureSupported)
            Tooltip(
              message: l.kvmHandToTip(member.name),
              child: FilledButton.tonal(
                key: ValueKey('kvm-hand-${member.deviceId}'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, KdTokens.compactControlHeight),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                ),
                onPressed: canHand ? () => unawaited(onSwitch(member.deviceId)) : null,
                child: Text(l.kvmHandTo),
              ),
            ),
          if (!local)
            KdIconButton(
              key: ValueKey('kvm-remove-${member.deviceId}'),
              icon: Icons.person_remove_outlined,
              tooltip: l.kvmRemove(member.name),
              size: 34,
              iconSize: 18,
              onPressed: () => onRemove(member),
            ),
        ],
      ),
    );
  }
}

/// The devices that could be invited into the group.
class KvmCandidateList extends StatelessWidget {
  const KvmCandidateList({
    super.key,
    required this.hub,
    required this.invited,
    required this.onInvite,
  });

  final KvmHub hub;

  /// The devices that were invited and have not answered.
  final Set<String> invited;
  final Future<void> Function(String deviceId) onInvite;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final candidates = hub.candidates;
    final full = !hub.hasRoom;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KvmSectionTitle(l.kvmCandidatesTitle),
        if (full)
          Padding(
            padding: const EdgeInsets.only(bottom: KdTokens.s8),
            child: Text(
              l.kvmGroupFullNote,
              key: const ValueKey('kvm-group-full'),
              style: text.bodySmall!.copyWith(color: t.warning),
            ),
          ),
        if (candidates.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: KdTokens.s8),
            child: Text(
              l.kvmCandidatesNone,
              key: const ValueKey('kvm-candidates-none'),
              style: text.bodySmall!.copyWith(color: t.textTertiary),
            ),
          )
        else
          for (final candidate in candidates)
            _CandidateRow(
              key: ValueKey('kvm-candidate-${candidate.deviceId}'),
              candidate: candidate,
              waiting: invited.contains(candidate.deviceId),
              full: full,
              onInvite: onInvite,
            ),
      ],
    );
  }
}

class _CandidateRow extends StatelessWidget {
  const _CandidateRow({
    super.key,
    required this.candidate,
    required this.waiting,
    required this.full,
    required this.onInvite,
  });

  final KvmCandidate candidate;
  final bool waiting;
  final bool full;
  final Future<void> Function(String deviceId) onInvite;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final platform = kvmPlatform(candidate.platform);
    return Container(
      constraints: const BoxConstraints(minHeight: 56),
      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s8, vertical: 6),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: t.surfaceSunken,
              borderRadius: BorderRadius.circular(KdTokens.rControl - 1),
            ),
            child: Icon(platformIcon(platform), size: 18, color: t.textSecondary),
          ),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  candidate.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Wrap(
                  spacing: KdTokens.s8,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      platformLabel(context, platform),
                      style: text.bodySmall!.copyWith(color: t.textTertiary),
                    ),
                    if (candidate.sameAccount) KvmTag(label: l.kvmSameAccount, tone: KdTone.accent),
                    if (waiting)
                      Text(
                        l.kvmInvited,
                        key: ValueKey('kvm-invited-${candidate.deviceId}'),
                        style: text.bodySmall!.copyWith(color: t.accent),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: KdTokens.s8),
          OutlinedButton(
            key: ValueKey('kvm-invite-${candidate.deviceId}'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, KdTokens.compactControlHeight),
              padding: const EdgeInsets.symmetric(horizontal: 14),
            ),
            onPressed: full ? null : () => unawaited(onInvite(candidate.deviceId)),
            child: Text(waiting ? l.kvmInviteAgain : l.kvmInvite),
          ),
        ],
      ),
    );
  }
}
