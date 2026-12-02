import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/format.dart';
import 'format_utils.dart';

/// The user's answer to a file-name conflict.
class ConflictResolution {
  const ConflictResolution(this.policy, {this.applyToAll = false});

  final ConflictPolicy policy;
  final bool applyToAll;

  @override
  bool operator ==(Object other) =>
      other is ConflictResolution && other.policy == policy && other.applyToAll == applyToAll;

  @override
  int get hashCode => Object.hash(policy, applyToAll);
}

/// Asks what to do when a transferred file already exists at the destination.
/// Resolves to the answer, or null when the sheet was dismissed.
Future<ConflictResolution?> showConflictSheet(BuildContext context, TransferJob job) =>
    showKdSheet<ConflictResolution>(
      context,
      title: context.l10n.filesConflictTitle,
      builder: (_) => ConflictSheet(job: job),
    );

/// Content of the conflict sheet: both versions side by side and three
/// full-width choices. "Keep both" is the primary one because it never loses
/// data.
class ConflictSheet extends StatefulWidget {
  const ConflictSheet({super.key, required this.job});

  final TransferJob job;

  @override
  State<ConflictSheet> createState() => _ConflictSheetState();
}

class _ConflictSheetState extends State<ConflictSheet> {
  bool _applyToAll = false;

  void _choose(ConflictPolicy policy) =>
      Navigator.of(context).pop(ConflictResolution(policy, applyToAll: _applyToAll));

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final conflict = widget.job.conflict;
    // Times are shown to the minute, so only call one side newer when the
    // difference is visible.
    final gap = conflict?.incomingModified.difference(conflict.existingModified);
    final incomingNewer = gap != null && gap >= const Duration(minutes: 1);
    final existingNewer = gap != null && gap <= const Duration(minutes: -1);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(KdTokens.s20, 0, KdTokens.s20, KdTokens.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.filesConflictBody(conflict?.fileName ?? ''),
            style: text.bodyLarge!.copyWith(color: t.textPrimary),
          ),
          if (conflict != null) ...[
            const SizedBox(height: KdTokens.s16),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: _VersionCard(
                      label: l10n.filesConflictExisting,
                      size: conflict.existingSize,
                      modified: conflict.existingModified,
                      newer: existingNewer,
                    ),
                  ),
                  const SizedBox(width: KdTokens.s12),
                  Expanded(
                    child: _VersionCard(
                      label: l10n.filesConflictIncoming,
                      size: conflict.incomingSize,
                      modified: conflict.incomingModified,
                      newer: incomingNewer,
                      highlight: true,
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: KdTokens.s12),
          Text(
            l10n.filesConflictHint,
            style: text.bodySmall!.copyWith(color: t.textTertiary),
          ),
          const SizedBox(height: KdTokens.s8),
          InkWell(
            borderRadius: BorderRadius.circular(KdTokens.rControl),
            onTap: () => setState(() => _applyToAll = !_applyToAll),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: kdMinTouchTarget),
              child: Row(
                children: [
                  Switch(
                    value: _applyToAll,
                    onChanged: (v) => setState(() => _applyToAll = v),
                  ),
                  const SizedBox(width: KdTokens.s8),
                  Expanded(child: Text(l10n.filesConflictApplyAll, style: text.bodyMedium)),
                ],
              ),
            ),
          ),
          const SizedBox(height: KdTokens.s12),
          FilledButton(
            onPressed: () => _choose(ConflictPolicy.rename),
            child: Text(l10n.filesConflictKeepBoth),
          ),
          const SizedBox(height: KdTokens.s8),
          OutlinedButton(
            style: OutlinedButton.styleFrom(
              foregroundColor: t.danger,
              side: BorderSide(color: t.danger.withValues(alpha: 0.5)),
            ),
            onPressed: () => _choose(ConflictPolicy.overwrite),
            child: Text(l10n.filesConflictOverwrite),
          ),
          const SizedBox(height: KdTokens.s8),
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(0, 48)),
            onPressed: () => _choose(ConflictPolicy.skip),
            child: Text(l10n.filesConflictSkip),
          ),
        ],
      ),
    );
  }
}

class _VersionCard extends StatelessWidget {
  const _VersionCard({
    required this.label,
    required this.size,
    required this.modified,
    required this.newer,
    this.highlight = false,
  });

  final String label;
  final int size;
  final DateTime modified;
  final bool newer;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.all(KdTokens.s12),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        border: Border.all(color: highlight ? t.accent.withValues(alpha: 0.5) : t.outline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 2,
            style: text.labelMedium!.copyWith(color: t.textTertiary),
          ),
          if (newer) ...[
            const SizedBox(height: 4),
            KdStatusPill(label: context.l10n.filesConflictNewer, tone: KdTone.success, dot: false),
          ],
          const SizedBox(height: 4),
          Text(
            formatBytes(size),
            style: text.titleMedium!.copyWith(fontFeatures: KdTheme.tabularFigures),
          ),
          const SizedBox(height: 2),
          Text(
            formatModified(modified),
            style: text.bodySmall!.copyWith(
              color: t.textSecondary,
              fontFeatures: KdTheme.tabularFigures,
            ),
          ),
        ],
      ),
    );
  }
}
