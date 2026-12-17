import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../shell/routes.dart';
import '../../util/labels.dart';
import '../scan/scan_page.dart';
import 'cast_send_sheet.dart';
import 'cast_texts.dart';
import 'cast_tracker.dart';

/// The sending half of the cast card: what is being cast now, how the last cast ended, and the
/// devices a cast can go to.
class CastSendSection extends StatefulWidget {
  const CastSendSection({super.key, required this.tracker});

  final CastTracker tracker;

  @override
  State<CastSendSection> createState() => _CastSendSectionState();
}

class _CastSendSectionState extends State<CastSendSection> {
  late final Stream<List<CastTarget>> _targets = widget.tracker.cast.targets;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final tracker = widget.tracker;
    return ListenableBuilder(
      listenable: tracker,
      builder: (context, _) {
        final sending = tracker.sending;
        final end = tracker.lastEnd;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (sending.isNotEmpty) ...[
              _SendingList(tracker: tracker, sending: sending),
              const SizedBox(height: KdTokens.s16),
            ],
            if (end != null) ...[
              _EndNote(end: end, onDismiss: tracker.dismissEnd),
              const SizedBox(height: KdTokens.s16),
            ],
            KdSectionHeader(l.castSendTitle.toUpperCase()),
            KdListGroup(
              children: [
                KdNavRow(
                  key: const ValueKey('cast-scan'),
                  icon: Icons.qr_code_scanner_rounded,
                  title: l.castScan,
                  subtitle: l.castScanBody,
                  tone: KdTone.accent,
                  minHeight: 64,
                  onTap: () => unawaited(AppRoutes.openScan(context, intent: ScanIntent.cast)),
                ),
              ],
            ),
            const SizedBox(height: KdTokens.s16),
            StreamBuilder<List<CastTarget>>(
              stream: _targets,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return _Note(icon: Icons.error_outline_rounded, text: l.castTargetsError);
                }
                final targets = snapshot.data;
                if (targets == null) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _Note(icon: Icons.wifi_find_rounded, text: l.castSearching),
                      const Padding(
                        padding: EdgeInsets.only(top: KdTokens.s4),
                        child: KdProgressBar(value: null, height: 4),
                      ),
                    ],
                  );
                }
                if (targets.isEmpty) return const _EmptyTargets();
                return _TargetGroups(
                  targets: targets,
                  onCast: (target) => unawaited(
                    showCastSendSheet(context, tracker: tracker, target: target),
                  ),
                );
              },
            ),
          ],
        );
      },
    );
  }
}

/// A quiet line with an icon, for the states that have no list.
class _Note extends StatelessWidget {
  const _Note({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: 16, color: t.textTertiary),
        ),
        const SizedBox(width: KdTokens.s8),
        Expanded(
          child: Text(
            text,
            style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
          ),
        ),
      ],
    );
  }
}

class _EmptyTargets extends StatelessWidget {
  const _EmptyTargets();

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Container(
      key: const ValueKey('cast-empty'),
      width: double.infinity,
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rCard),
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

/// Devices on this network first, then those of the address book; the ones that say they are
/// receiving come before the others.
class _TargetGroups extends StatelessWidget {
  const _TargetGroups({required this.targets, required this.onCast});

  final List<CastTarget> targets;
  final ValueChanged<CastTarget> onCast;

  static List<CastTarget> _sorted(Iterable<CastTarget> targets) {
    int rank(CastTarget t) =>
        (t.online == false ? 4 : 0) + (t.acceptsCasts ? 0 : 2) + (t.trusted ? 0 : 1);
    return targets.toList()..sort((a, b) {
      final byRank = rank(a).compareTo(rank(b));
      return byRank != 0 ? byRank : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final lan = _sorted(targets.where((t) => t.reach == CastReach.lan));
    final book = _sorted(targets.where((t) => t.reach != CastReach.lan));
    Widget group(String title, List<CastTarget> items) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: KdTokens.s8),
          child: Text(
            title,
            style: Theme.of(context).textTheme.labelMedium!.copyWith(
              color: context.kd.textTertiary,
            ),
          ),
        ),
        KdListGroup(
          children: [
            for (final target in items)
              _TargetRow(
                key: ValueKey('cast-target-${target.id}'),
                target: target,
                onCast: () => onCast(target),
              ),
          ],
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (lan.isNotEmpty) group(l.castGroupLan, lan),
        if (lan.isNotEmpty && book.isNotEmpty) const SizedBox(height: KdTokens.s16),
        if (book.isNotEmpty) group(l.castGroupBook, book),
      ],
    );
  }
}

class _TargetRow extends StatelessWidget {
  const _TargetRow({super.key, required this.target, required this.onCast});

  final CastTarget target;
  final VoidCallback onCast;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final platform = castPlatform(target.platform);
    final offline = target.online == false;
    final ready = target.acceptsCasts && !offline;
    final reach = target.reach == CastReach.lan ? l.castReachLan : l.castReachServer;
    // The group the row is in says whether the device is on this network.
    final line = platform == DevicePlatform.unknown ? reach : platformLabel(context, platform);
    final state = offline
        ? l.castTargetOffline
        : (target.acceptsCasts ? l.castTargetReady : l.castTargetNotReady);
    return Semantics(
      container: true,
      label:
          '${target.name}, $reach, $line, $state${target.trusted ? ', ${l.castTargetTrusted}' : ''}',
      excludeSemantics: true,
      button: !offline,
      child: InkWell(
        onTap: offline ? null : onCast,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 72),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s12),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: ready ? t.accentSoft : t.surfaceSunken,
                    borderRadius: BorderRadius.circular(KdTokens.rControl),
                  ),
                  child: Icon(
                    platformIcon(platform),
                    size: 21,
                    color: ready ? t.accent : t.textTertiary,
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
                          color: offline ? t.textTertiary : t.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        line,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodySmall!.copyWith(color: t.textTertiary),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          _Tag(
                            text: state,
                            tone: offline
                                ? KdTone.neutral
                                : (target.acceptsCasts ? KdTone.success : KdTone.neutral),
                            dim: !ready,
                          ),
                          if (target.trusted) _Tag(text: l.castTargetTrusted, tone: KdTone.accent),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: KdTokens.s12),
                if (!offline)
                  _CastButton(strong: ready, label: l.castTargetAction, onPressed: onCast),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The button of a row: filled when the device says it is receiving, outlined when it does not
/// say so (the cast can still be tried).
class _CastButton extends StatelessWidget {
  const _CastButton({required this.strong, required this.label, required this.onPressed});

  final bool strong;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    const size = Size(76, kdMinTouchTarget);
    return strong
        ? FilledButton(
            style: FilledButton.styleFrom(minimumSize: size, padding: EdgeInsets.zero),
            onPressed: onPressed,
            child: Text(label),
          )
        : OutlinedButton(
            style: OutlinedButton.styleFrom(minimumSize: size, padding: EdgeInsets.zero),
            onPressed: onPressed,
            child: Text(label),
          );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({required this.text, required this.tone, this.dim = false});

  final String text;
  final KdTone tone;
  final bool dim;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final fg = dim ? t.textTertiary : tone.foreground(t);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: dim ? t.surfaceSunken : tone.background(t),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.labelSmall!.copyWith(color: fg),
      ),
    );
  }
}

/// The casts that are going on, each with the way to stop it.
class _SendingList extends StatelessWidget {
  const _SendingList({required this.tracker, required this.sending});

  final CastTracker tracker;
  final List<CastSending> sending;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        KdSectionHeader(
          l.castSendingTitle.toUpperCase(),
          trailing: sending.length > 1
              ? TextButton(
                  key: const ValueKey('cast-stop-all'),
                  style: TextButton.styleFrom(minimumSize: const Size(0, 36)),
                  onPressed: () => unawaited(tracker.cast.stopSending()),
                  child: Text(l.castStopAll),
                )
              : null,
        ),
        KdListGroup(
          children: [
            for (final cast in sending)
              _SendingRow(
                key: ValueKey('cast-sending-${cast.id}'),
                cast: cast,
                phase: tracker.phaseOf(cast.id),
                sas: tracker.sasOf(cast.id),
                onOpen: () => unawaited(
                  showCastSendSheet(context, tracker: tracker, existing: cast),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _SendingRow extends StatelessWidget {
  const _SendingRow({
    super.key,
    required this.cast,
    required this.phase,
    required this.onOpen,
    this.sas,
  });

  final CastSending cast;
  final CastSendingPhase phase;

  /// The security code to compare with the other device while it is asked to allow.
  final String? sas;

  /// Opens the step the cast is at; a cast that waits for the broadcast is started from there.
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final name = cast.target.name;
    final live = phase == CastSendingPhase.live;
    final title = switch (phase) {
      CastSendingPhase.waitingBroadcast => l.castPhaseBroadcast,
      CastSendingPhase.connecting => l.castPhaseConnecting(name),
      CastSendingPhase.waitingApproval => l.castPhaseWaiting(name),
      CastSendingPhase.live => l.castPhaseLive(name),
      CastSendingPhase.ended => l.castPhaseEnded,
    };
    final screen = cast.receiverScreen;
    final detail = [
      cast.source.name,
      if (live && screen != null) l.castContentSize(screen.pixelWidth, screen.pixelHeight),
    ].join(' · ');
    final waitingBroadcast = phase == CastSendingPhase.waitingBroadcast;
    return InkWell(
      onTap: waitingBroadcast ? onOpen : null,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 68),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s8),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: live ? t.successSoft : t.accentSoft,
                  borderRadius: BorderRadius.circular(KdTokens.rControl),
                ),
                child: live
                    ? Icon(Icons.cast_connected_rounded, size: 21, color: t.success)
                    : waitingBroadcast
                    ? Icon(Icons.sensors_rounded, size: 21, color: t.accent)
                    : const Padding(
                        padding: EdgeInsets.all(11),
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      ),
              ),
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodyLarge!.copyWith(
                          fontWeight: FontWeight.w600,
                          color: t.textPrimary,
                        ),
                      ),
                      Text(
                        detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodySmall!.copyWith(color: t.textTertiary),
                      ),
                      if (phase == CastSendingPhase.waitingApproval && sas != null) ...[
                        const SizedBox(height: KdTokens.s4),
                        KdSafetyCode(
                          key: ValueKey('cast-sas-${cast.id}'),
                          code: sas!,
                          title: l.nearbySasTitle,
                          dense: true,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(width: KdTokens.s8),
              TextButton(
                key: ValueKey('cast-stop-${cast.id}'),
                style: TextButton.styleFrom(
                  minimumSize: const Size(64, kdMinTouchTarget),
                  foregroundColor: t.danger,
                ),
                onPressed: () => unawaited(cast.stop()),
                child: Text(waitingBroadcast ? l.castCancel : l.castStopShort),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Tells that a cast that was showing came to an end that nobody asked for here.
class _EndNote extends StatelessWidget {
  const _EndNote({required this.end, required this.onDismiss});

  final CastEnd end;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return KdBanner(
      key: const ValueKey('cast-end-note'),
      tone: KdTone.neutral,
      icon: Icons.cast_rounded,
      title: l.castPhaseEnded,
      message: '${end.target.name}: ${castEndedText(l, end.reason, broadcast: end.broadcast)}',
      actions: [OutlinedButton(onPressed: onDismiss, child: Text(l.castDismiss))],
    );
  }
}
