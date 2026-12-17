import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import 'cast_hub.dart';
import 'cast_send_dialog.dart';
import 'cast_texts.dart';

/// The sending half of the cast card: the casts that run, how the last one ended, and the
/// devices this computer could cast to, with the way to start.
class CastSendPanel extends StatelessWidget {
  const CastSendPanel({super.key, required this.hub});

  final CastHub hub;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ListenableBuilder(
      listenable: hub,
      builder: (context, _) {
        final sending = hub.sending;
        final end = hub.lastEnd;
        final targets = sortedTargets(hub.targets);
        final lan = [
          for (final t in targets)
            if (castOnLan(t)) t,
        ];
        final book = [
          for (final t in targets)
            if (!castOnLan(t)) t,
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _PanelTitle(l.castSendTitle),
            if (end != null) ...[
              _EndedNote(end: end, onDismiss: hub.dismissEnd),
              const SizedBox(height: KdTokens.s12),
            ],
            if (sending.isNotEmpty) ...[
              _SectionLabel(l.castSendingTitle),
              for (final cast in sending) _SendingRow(key: ValueKey(cast.id), hub: hub, cast: cast),
              if (sending.length > 1)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    key: const ValueKey('cast-stop-all'),
                    style: TextButton.styleFrom(foregroundColor: context.kd.danger),
                    onPressed: hub.stopAll,
                    child: Text(l.castStopAll),
                  ),
                ),
              const SizedBox(height: KdTokens.s12),
            ],
            if (targets.isEmpty)
              _Empty(searching: !hub.targetsKnown)
            else ...[
              if (lan.isNotEmpty) ...[
                _SectionLabel(l.castGroupLan),
                for (final t in lan) _TargetRow(key: ValueKey('target-${t.id}'), target: t),
              ],
              if (book.isNotEmpty) ...[
                if (lan.isNotEmpty) const SizedBox(height: KdTokens.s12),
                _SectionLabel(l.castGroupBook),
                for (final t in book) _TargetRow(key: ValueKey('target-${t.id}'), target: t),
              ],
            ],
          ],
        );
      },
    );
  }
}

/// Heading of one half of the cast card.
class _PanelTitle extends StatelessWidget {
  const _PanelTitle(this.title);

  final String title;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: KdTokens.s12),
    child: Semantics(
      header: true,
      child: Text(title, style: Theme.of(context).textTheme.titleSmall),
    ),
  );
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.title);

  final String title;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: KdTokens.s8, bottom: KdTokens.s4),
    child: Text(
      title.toUpperCase(),
      style: Theme.of(context).textTheme.labelSmall!.copyWith(
        color: context.kd.textTertiary,
        letterSpacing: 0.5,
      ),
    ),
  );
}

class _Empty extends StatelessWidget {
  const _Empty({required this.searching});

  final bool searching;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    if (searching) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: KdTokens.s16),
        child: Column(
          children: [
            Text(
              l.castSearching,
              style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
            ),
            const SizedBox(height: KdTokens.s12),
            const KdProgressBar(value: null, height: 4),
          ],
        ),
      );
    }
    return Container(
      key: const ValueKey('cast-empty'),
      padding: const EdgeInsets.symmetric(vertical: KdTokens.s8, horizontal: KdTokens.s8),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rCard - 2),
        border: Border.all(color: t.outline),
      ),
      child: KdEmptyState(
        icon: Icons.cast_rounded,
        title: l.castEmptyTitle,
        message: l.castEmptyBody,
      ),
    );
  }
}

class _EndedNote extends StatelessWidget {
  const _EndedNote({required this.end, required this.onDismiss});

  final CastEnd end;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return KdBanner(
      key: const ValueKey('cast-ended-note'),
      tone: KdTone.warning,
      icon: Icons.cast_rounded,
      title: '${l.castPhaseEnded} · ${end.target.name}',
      message: castEndedText(l, end.reason),
      actions: [
        TextButton(onPressed: onDismiss, child: Text(l.castDismiss)),
      ],
    );
  }
}

/// A cast that runs, or is being set up.
class _SendingRow extends StatelessWidget {
  const _SendingRow({super.key, required this.hub, required this.cast});

  final CastHub hub;
  final CastSending cast;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final phase = hub.phaseOf(cast.id);
    final sas = hub.sasOf(cast.id);
    final live = phase == CastSendingPhase.live;
    final screen = cast.receiverScreen;
    final name = cast.target.name;
    final status = switch (phase) {
      CastSendingPhase.waitingBroadcast => l.castPhaseBroadcast,
      CastSendingPhase.connecting => l.castPhaseConnecting(name),
      CastSendingPhase.waitingApproval => l.castPhaseWaiting(name),
      CastSendingPhase.live => l.castPhaseLive(name),
      CastSendingPhase.ended => l.castPhaseEnded,
    };
    final tone = live ? KdTone.success : KdTone.warning;
    return Container(
      margin: const EdgeInsets.only(bottom: KdTokens.s8),
      padding: const EdgeInsets.fromLTRB(KdTokens.s12, 10, KdTokens.s8, 10),
      decoration: BoxDecoration(
        color: tone.background(t),
        borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
        border: Border.all(color: tone.foreground(t).withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          KdStatusDot(tone: tone, pulse: !live, size: 9),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  status,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 1),
                Text(
                  [
                    cast.source.name,
                    if (live && screen != null)
                      l.castSendingScreen(
                        screen.pixelWidth,
                        screen.pixelHeight,
                        screen.refreshHz.round(),
                      ),
                    if (phase == CastSendingPhase.waitingApproval) l.castPhaseWaitingBody,
                    if (phase == CastSendingPhase.waitingBroadcast) l.castPhaseBroadcastBody,
                  ].join(' · '),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodySmall!.copyWith(color: t.textSecondary),
                ),
                if (phase == CastSendingPhase.waitingApproval && sas != null) ...[
                  const SizedBox(height: KdTokens.s4),
                  KdSafetyCode(
                    key: ValueKey('cast-sas-${cast.id}'),
                    code: sas,
                    title: l.nearbySasTitle,
                    dense: true,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: KdTokens.s8),
          OutlinedButton(
            key: ValueKey('cast-stop-${cast.id}'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, KdTokens.compactControlHeight),
              padding: const EdgeInsets.symmetric(horizontal: 14),
              foregroundColor: t.danger,
            ),
            onPressed: cast.stop,
            child: Text(l.castStopShort),
          ),
        ],
      ),
    );
  }
}

/// One device that can be cast to.
class _TargetRow extends StatelessWidget {
  const _TargetRow({super.key, required this.target});

  final CastTarget target;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final platform = castPlatform(target.platform);
    final offline = target.online == false;
    final ready = target.acceptsCasts && !offline;
    final subtitle = [
      if (platform != DevicePlatform.unknown) platformLabel(context, platform),
      if (!castOnLan(target)) l.castReachServer,
    ].join(' · ');
    void open() => showCastDialog(context, target: target);
    return KdHover(
      cursor: offline ? SystemMouseCursors.basic : SystemMouseCursors.click,
      builder: (context, hovered) => Semantics(
        button: true,
        enabled: !offline,
        label: '${target.name}, $subtitle',
        child: Material(
          color: hovered && !offline ? t.surfaceSunken : Colors.transparent,
          borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: offline ? null : open,
            borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
            child: Container(
              constraints: const BoxConstraints(minHeight: 60),
              padding: const EdgeInsets.symmetric(horizontal: KdTokens.s8, vertical: 8),
              child: Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: offline ? t.surfaceSunken : t.accentSoft,
                      borderRadius: BorderRadius.circular(KdTokens.rControl),
                    ),
                    child: Icon(
                      platformIcon(platform),
                      size: 19,
                      color: offline ? t.textTertiary : t.accent,
                    ),
                  ),
                  const SizedBox(width: KdTokens.s12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          target.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.bodyLarge!.copyWith(
                            fontWeight: FontWeight.w600,
                            fontSize: 14,
                            color: offline ? t.textTertiary : t.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Wrap(
                          spacing: KdTokens.s8,
                          runSpacing: 2,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              subtitle,
                              style: text.bodySmall!.copyWith(color: t.textTertiary),
                            ),
                            if (offline)
                              _Tag(label: l.castTargetOffline, tone: KdTone.neutral)
                            else if (ready)
                              _Tag(label: l.castTargetReady, tone: KdTone.success, dot: true)
                            else
                              Tooltip(
                                message: l.castTargetNotReadyTip,
                                child: _Tag(label: l.castTargetNotReady, tone: KdTone.neutral),
                              ),
                            if (target.trusted)
                              _Tag(label: l.castTargetTrusted, tone: KdTone.accent),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: KdTokens.s8),
                  ready
                      ? FilledButton(
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(0, KdTokens.compactControlHeight),
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                          ),
                          onPressed: open,
                          child: Text(l.castTargetAction),
                        )
                      : OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, KdTokens.compactControlHeight),
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                          ),
                          onPressed: offline ? null : open,
                          child: Text(l.castTargetAction),
                        ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A short state of a device, in a small rounded label.
class _Tag extends StatelessWidget {
  const _Tag({required this.label, required this.tone, this.dot = false});

  final String label;
  final KdTone tone;
  final bool dot;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final fg = tone == KdTone.neutral ? t.textSecondary : tone.foreground(t);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: tone.background(t),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dot) ...[KdStatusDot(tone: tone, size: 6), const SizedBox(width: 5)],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelSmall!.copyWith(
                color: fg,
                fontWeight: FontWeight.w600,
                fontSize: 11,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
