import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/format.dart';
import 'format_utils.dart';
import 'path_ops.dart';
import 'transfers_model.dart';

/// Compact bar above the page's bottom area: how many transfers run, one
/// progress line, tap to open the list.
class TransferStrip extends StatelessWidget {
  const TransferStrip({super.key, required this.model, required this.onTap});

  final TransfersModel model;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: model,
      builder: (context, _) {
        final jobs = model.visible;
        if (jobs.isEmpty) return const SizedBox.shrink();
        final l10n = context.l10n;
        final t = context.kd;
        final text = Theme.of(context).textTheme;

        final (label, tone, icon) = _summary(l10n);
        final fg = tone == KdTone.neutral ? t.textSecondary : tone.foreground(t);
        final progress = model.overallProgress;
        return Semantics(
          button: true,
          label: l10n.filesTransfersOpen,
          child: Material(
            color: t.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
              side: BorderSide(color: t.outline),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    KdTokens.s12,
                    KdTokens.s8,
                    KdTokens.s8,
                    KdTokens.s8,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Icon(icon, size: 20, color: fg),
                          const SizedBox(width: KdTokens.s8),
                          Expanded(
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: text.titleSmall!.copyWith(color: t.textPrimary),
                            ),
                          ),
                          Icon(Icons.expand_less_rounded, color: t.textTertiary),
                        ],
                      ),
                      if (model.activeCount > 0) ...[
                        const SizedBox(height: KdTokens.s8),
                        Padding(
                          padding: const EdgeInsets.only(right: KdTokens.s4),
                          child: KdProgressBar(
                            value: progress,
                            tone: model.hasConflict ? KdTone.warning : KdTone.accent,
                            height: 4,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  (String, KdTone, IconData) _summary(AppLocalizations l10n) {
    if (model.hasConflict) {
      return (l10n.filesStripConflict, KdTone.warning, Icons.content_copy_rounded);
    }
    if (model.activeCount > 0) {
      if (model.allPaused) {
        return (l10n.filesStripPaused, KdTone.warning, Icons.pause_circle_outline_rounded);
      }
      return (l10n.filesStripActive(model.activeCount), KdTone.accent, Icons.swap_vert_rounded);
    }
    if (model.failedCount > 0) {
      return (l10n.filesStripFailed(model.failedCount), KdTone.danger, Icons.error_outline_rounded);
    }
    return (l10n.filesStripDone, KdTone.success, Icons.check_circle_outline_rounded);
  }
}

/// Opens the transfer list as a sheet.
Future<void> showTransfersSheet(BuildContext context, TransfersModel model) => showKdSheet<void>(
  context,
  title: context.l10n.filesTransfers,
  builder: (_) => TransfersSheet(model: model),
);

/// List of all transfers with their controls.
class TransfersSheet extends StatelessWidget {
  const TransfersSheet({super.key, required this.model});

  final TransfersModel model;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: model,
      builder: (context, _) {
        final l10n = context.l10n;
        final jobs = model.visible;
        if (jobs.isEmpty) {
          return Padding(
            padding: const EdgeInsets.only(bottom: KdTokens.s24),
            child: KdEmptyState(
              icon: Icons.swap_vert_rounded,
              title: l10n.filesTransfersEmpty,
              message: l10n.filesTransfersEmptyHint,
            ),
          );
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (model.hasFinished)
              Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.only(right: KdTokens.s12),
                  child: TextButton(
                    onPressed: model.clearFinished,
                    child: Text(l10n.filesClearFinished),
                  ),
                ),
              ),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                padding: const EdgeInsets.only(bottom: KdTokens.s16),
                itemCount: jobs.length,
                separatorBuilder: (_, _) =>
                    Divider(height: 1, indent: KdTokens.s20, color: context.kd.outline),
                itemBuilder: (context, i) => TransferJobRow(
                  key: ValueKey(jobs[i].id),
                  job: jobs[i],
                  onPause: (j) => _safe(model.pause(j)),
                  onResume: (j) => _safe(model.resume(j)),
                  onCancel: (j) => _safe(model.cancel(j)),
                  onResolve: model.reopenConflict,
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  static void _safe(Future<void> action) {
    unawaited(action.catchError((Object _) {}));
  }
}

KdTone _toneFor(TransferState s) => switch (s) {
  TransferState.queued => KdTone.neutral,
  TransferState.running => KdTone.accent,
  TransferState.paused => KdTone.warning,
  TransferState.done => KdTone.success,
  TransferState.failed => KdTone.danger,
  TransferState.conflict => KdTone.warning,
};

String _stateLabel(AppLocalizations l10n, TransferState s) => switch (s) {
  TransferState.queued => l10n.filesStateQueued,
  TransferState.running => l10n.filesStateRunning,
  TransferState.paused => l10n.filesStatePaused,
  TransferState.done => l10n.filesStateDone,
  TransferState.failed => l10n.filesStateFailed,
  TransferState.conflict => l10n.filesStateConflict,
};

/// Explains a failed job; free-text errors from the core are shown as is.
String jobErrorText(AppLocalizations l10n, String? error) {
  if (error == null || error.isEmpty) return l10n.filesJobErrorGeneric;
  return switch (error) {
    'cancelled' => l10n.filesJobErrorCancelled,
    KdErrorCode.notFound => l10n.filesJobErrorNotFound,
    KdErrorCode.offline ||
    KdErrorCode.network ||
    KdErrorCode.timeout => l10n.filesJobErrorConnection,
    _ when KdErrorCode.all.contains(error) => l10n.filesJobErrorGeneric,
    _ => error,
  };
}

/// One job of the list: name, state, progress and the buttons that fit its state.
class TransferJobRow extends StatelessWidget {
  const TransferJobRow({
    super.key,
    required this.job,
    required this.onPause,
    required this.onResume,
    required this.onCancel,
    required this.onResolve,
  });

  final TransferJob job;
  final ValueChanged<TransferJob> onPause;
  final ValueChanged<TransferJob> onResume;
  final ValueChanged<TransferJob> onCancel;
  final ValueChanged<TransferJob> onResolve;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final upload = job.direction == TransferDirection.upload;
    final name = PathOps.basenameAny(job.source);
    final targetDir = PathOps.dirnameAny(job.target);

    final details = <String>[
      if (job.state != TransferState.done || job.totalBytes > 0)
        l10n.filesJobProgress(formatBytes(job.doneBytes), formatBytes(job.totalBytes)),
      if (job.state == TransferState.running && job.bytesPerSecond > 0) ...[
        formatRate(job.bytesPerSecond),
        l10n.filesJobEta(
          formatDuration(
            l10n,
            Duration(
              seconds: (math.max(job.totalBytes - job.doneBytes, 0) / job.bytesPerSecond).ceil(),
            ),
          ),
        ),
      ],
    ];
    final failedText = job.state == TransferState.failed ? jobErrorText(l10n, job.error) : null;
    final finished = job.state == TransferState.done || job.state == TransferState.failed;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Tooltip(
            message: upload ? l10n.filesJobUploading : l10n.filesJobDownloading,
            child: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(color: t.accentSoft, shape: BoxShape.circle),
              child: Icon(
                upload ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
                size: 18,
                color: t.accent,
              ),
            ),
          ),
          const SizedBox(width: KdTokens.s12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.titleSmall!.copyWith(fontSize: 14.5, color: t.textPrimary),
                ),
                if (targetDir.isNotEmpty)
                  Text(
                    l10n.filesJobTo(targetDir),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall!.copyWith(color: t.textTertiary),
                  ),
                const SizedBox(height: KdTokens.s8),
                KdStatusPill(
                  label: _stateLabel(l10n, job.state),
                  tone: _toneFor(job.state),
                  pulse: false,
                ),
                if (!finished) ...[
                  const SizedBox(height: KdTokens.s8),
                  KdProgressBar(
                    value: job.totalBytes > 0 ? job.progress : null,
                    tone: job.state == TransferState.running ? KdTone.accent : KdTone.neutral,
                    height: 5,
                  ),
                ],
                const SizedBox(height: KdTokens.s8),
                if (failedText != null)
                  Text(failedText, style: text.bodySmall!.copyWith(color: t.danger))
                else if (details.isNotEmpty)
                  Text(
                    details.join('  ·  '),
                    style: text.bodySmall!.copyWith(
                      color: t.textSecondary,
                      fontFeatures: KdTheme.tabularFigures,
                    ),
                  ),
                if (job.state == TransferState.conflict) ...[
                  const SizedBox(height: KdTokens.s8),
                  FilledButton.tonal(
                    style: FilledButton.styleFrom(minimumSize: const Size(0, kdMinTouchTarget)),
                    onPressed: () => onResolve(job),
                    child: Text(l10n.filesResolve),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: KdTokens.s4),
          ..._actions(context),
        ],
      ),
    );
  }

  List<Widget> _actions(BuildContext context) {
    final l10n = context.l10n;
    final cancel = KdIconButton(
      icon: Icons.close_rounded,
      tooltip: l10n.filesCancelJob,
      size: kdMinTouchTarget,
      iconSize: 22,
      onPressed: () => onCancel(job),
    );
    switch (job.state) {
      case TransferState.running:
        return [
          KdIconButton(
            icon: Icons.pause_rounded,
            tooltip: l10n.filesPause,
            size: kdMinTouchTarget,
            iconSize: 22,
            onPressed: () => onPause(job),
          ),
          cancel,
        ];
      case TransferState.paused:
        return [
          KdIconButton(
            icon: Icons.play_arrow_rounded,
            tooltip: l10n.filesResume,
            size: kdMinTouchTarget,
            iconSize: 22,
            onPressed: () => onResume(job),
          ),
          cancel,
        ];
      case TransferState.queued || TransferState.conflict:
        return [cancel];
      case TransferState.done || TransferState.failed:
        return const [];
    }
  }
}
