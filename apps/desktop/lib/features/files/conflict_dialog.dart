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
///
/// Choosing an action calls [onResolve] and pops the dialog with the same
/// [ConflictResolution]. Pressing Enter picks "Keep both", the only choice that
/// never loses data; Escape closes the dialog without an answer.
class TransferConflictDialog extends StatefulWidget {
  const TransferConflictDialog({super.key, required this.job, this.onResolve});

  final TransferJob job;
  final ValueChanged<ConflictResolution>? onResolve;

  /// Shows the dialog; resolves to the answer, or null when dismissed.
  static Future<ConflictResolution?> show(
    BuildContext context,
    TransferJob job,
  ) {
    return showDialog<ConflictResolution>(
      context: context,
      builder: (_) => TransferConflictDialog(job: job),
    );
  }

  @override
  State<TransferConflictDialog> createState() => _TransferConflictDialogState();
}

class _TransferConflictDialogState extends State<TransferConflictDialog> {
  bool _applyToAll = false;

  void _choose(ConflictPolicy policy) {
    final r = ConflictResolution(policy, applyToAll: _applyToAll);
    widget.onResolve?.call(r);
    Navigator.of(context).pop(r);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final conflict = widget.job.conflict;
    final name = conflict?.fileName ?? '';
    // Times are shown to the minute, so only call one side newer when the
    // difference is visible.
    final gap = conflict?.incomingModified.difference(
      conflict.existingModified,
    );
    final incomingNewer = gap != null && gap >= const Duration(minutes: 1);
    final existingNewer = gap != null && gap <= const Duration(minutes: -1);
    return KdDialog(
      title: l10n.filesConflictTitle,
      icon: Icons.content_copy_rounded,
      tone: KdTone.warning,
      maxWidth: 500,
      actions: [
        TextButton(
          onPressed: () => _choose(ConflictPolicy.skip),
          child: Text(l10n.filesConflictSkip),
        ),
        OutlinedButton(
          style: OutlinedButton.styleFrom(
            foregroundColor: t.danger,
            side: BorderSide(color: t.danger.withValues(alpha: 0.5)),
          ),
          onPressed: () => _choose(ConflictPolicy.overwrite),
          child: Text(l10n.filesConflictOverwrite),
        ),
        FilledButton(
          autofocus: true,
          onPressed: () => _choose(ConflictPolicy.rename),
          child: Text(l10n.filesConflictKeepBoth),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.filesConflictBody(name),
            style: text.bodyLarge!.copyWith(fontSize: 14),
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
            borderRadius: BorderRadius.circular(KdTokens.rSmall),
            onTap: () => setState(() => _applyToAll = !_applyToAll),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  SizedBox(
                    width: 24,
                    height: 24,
                    child: Checkbox(
                      value: _applyToAll,
                      onChanged: (v) => setState(() => _applyToAll = v ?? false),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n.filesConflictApplyAll,
                      style: text.bodyMedium,
                    ),
                  ),
                ],
              ),
            ),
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
        border: Border.all(
          color: highlight ? t.accent.withValues(alpha: 0.5) : t.outline,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 24,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: text.labelMedium!.copyWith(color: t.textTertiary),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (newer)
                  KdStatusPill(
                    label: context.l10n.filesConflictNewer,
                    tone: KdTone.success,
                    dot: false,
                  ),
              ],
            ),
          ),
          const SizedBox(height: 4),
          Text(
            formatBytes(size),
            style: text.titleMedium!.copyWith(
              fontFeatures: KdTheme.tabularFigures,
            ),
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
