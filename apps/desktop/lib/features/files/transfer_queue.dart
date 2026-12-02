import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/format.dart';
import 'format_utils.dart';
import 'path_ops.dart';

/// Collapsible list of transfer jobs with progress, state and actions.
///
/// Finished and failed jobs can be hidden with "Clear finished"; the hiding is
/// local to this widget, the jobs themselves stay in the core.
class TransferQueue extends StatefulWidget {
  const TransferQueue({
    super.key,
    required this.jobs,
    required this.onPause,
    required this.onResume,
    required this.onCancel,
    required this.onResolve,
    this.maxListHeight = 220,
  });

  final List<TransferJob> jobs;
  final ValueChanged<TransferJob> onPause;
  final ValueChanged<TransferJob> onResume;
  final ValueChanged<TransferJob> onCancel;

  /// Reopens the conflict dialog for a job in [TransferState.conflict].
  final ValueChanged<TransferJob> onResolve;
  final double maxListHeight;

  @override
  State<TransferQueue> createState() => _TransferQueueState();
}

class _TransferQueueState extends State<TransferQueue> {
  bool _expanded = false;
  final Set<String> _hidden = {};

  List<TransferJob> get _visible => [
    for (final j in widget.jobs)
      if (!_hidden.contains(j.id)) j,
  ];

  @override
  void didUpdateWidget(TransferQueue old) {
    super.didUpdateWidget(old);
    // Open the list when the first job of a batch shows up.
    final before = old.jobs.where((j) => !_hidden.contains(j.id)).length;
    if (before == 0 && _visible.isNotEmpty) _expanded = true;
  }

  void _clearFinished() {
    setState(() {
      for (final j in widget.jobs) {
        if (j.state == TransferState.done || j.state == TransferState.failed) {
          _hidden.add(j.id);
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final visible = _visible;
    final active = visible.where((j) => j.isActive).length;
    final hasFinished = visible.any(
      (j) => j.state == TransferState.done || j.state == TransferState.failed,
    );
    return Container(
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(KdTokens.rCard - 2),
        border: Border.all(color: t.outline),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: _expanded,
            label: _expanded ? l10n.filesCollapseTransfers : l10n.filesExpandTransfers,
            child: InkWell(
              onTap: () => setState(() => _expanded = !_expanded),
              child: SizedBox(
                height: 40,
                child: Padding(
                  padding: const EdgeInsets.only(left: 10, right: 6),
                  child: Row(
                    children: [
                      AnimatedRotation(
                        turns: _expanded ? 0.25 : 0,
                        duration: KdTokens.medium,
                        curve: KdTokens.curve,
                        child: Icon(
                          Icons.chevron_right_rounded,
                          size: 20,
                          color: t.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(l10n.filesTransfers, style: text.titleSmall),
                      if (active > 0) ...[
                        const SizedBox(width: 8),
                        Container(
                          constraints: const BoxConstraints(minWidth: 20),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: t.accent,
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: Text(
                            '$active',
                            textAlign: TextAlign.center,
                            style: text.labelSmall!.copyWith(color: t.onAccent),
                          ),
                        ),
                      ],
                      const Spacer(),
                      if (hasFinished)
                        TextButton(
                          onPressed: _clearFinished,
                          child: Text(l10n.filesClearFinished),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          AnimatedSize(
            duration: KdTokens.medium,
            curve: KdTokens.curve,
            alignment: Alignment.topCenter,
            child: _expanded && widget.maxListHeight >= 56
                ? ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: widget.maxListHeight,
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border(top: BorderSide(color: t.outline)),
                      ),
                      child: visible.isEmpty
                          ? _EmptyQueue()
                          : ListView.separated(
                              shrinkWrap: true,
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              itemCount: visible.length,
                              separatorBuilder: (_, _) => Divider(height: 1, color: t.outline),
                              itemBuilder: (context, i) => _JobRow(
                                key: ValueKey(visible[i].id),
                                job: visible[i],
                                onPause: widget.onPause,
                                onResume: widget.onResume,
                                onCancel: widget.onCancel,
                                onResolve: widget.onResolve,
                              ),
                            ),
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
        ],
      ),
    );
  }
}

class _EmptyQueue extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l10n = context.l10n;
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.all(KdTokens.s16),
      child: Row(
        children: [
          Icon(Icons.swap_vert_rounded, size: 20, color: t.textTertiary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.filesTransfersEmpty,
                  style: text.titleSmall!.copyWith(color: t.textSecondary),
                ),
                Text(
                  l10n.filesTransfersEmptyHint,
                  style: text.bodySmall!.copyWith(color: t.textTertiary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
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
    KdErrorCode.notFound => l10n.filesJobErrorNotFound,
    KdErrorCode.offline ||
    KdErrorCode.network ||
    KdErrorCode.timeout => l10n.filesJobErrorConnection,
    _ when KdErrorCode.all.contains(error) => l10n.filesJobErrorGeneric,
    _ => error,
  };
}

class _JobRow extends StatelessWidget {
  const _JobRow({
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
    final tone = _toneFor(job.state);
    final upload = job.direction == TransferDirection.upload;
    final name = PathOps.basenameAny(job.source);
    final targetDir = PathOps.dirnameAny(job.target);
    final progressLabel = StringBuffer();

    String? eta;
    if (job.state == TransferState.running && job.bytesPerSecond > 0) {
      final remaining = math.max(job.totalBytes - job.doneBytes, 0);
      eta = l10n.filesJobEta(
        formatDuration(
          l10n,
          Duration(seconds: (remaining / job.bytesPerSecond).ceil()),
        ),
      );
    }
    final details = <String>[
      if (job.state != TransferState.done || job.totalBytes > 0)
        l10n.filesJobProgress(
          formatBytes(job.doneBytes),
          formatBytes(job.totalBytes),
        ),
      if (job.state == TransferState.running && job.bytesPerSecond > 0)
        formatRate(job.bytesPerSecond),
      ?eta,
    ];
    progressLabel.writeAll(details, '  ·  ');

    final failedText = job.state == TransferState.failed ? jobErrorText(l10n, job.error) : null;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Tooltip(
            message: upload ? l10n.filesJobUploading : l10n.filesJobDownloading,
            child: Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                color: t.accentSoft,
                shape: BoxShape.circle,
              ),
              child: Icon(
                upload ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
                size: 16,
                color: t.accent,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Tooltip(
                        message: job.source,
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: text.titleSmall,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    KdStatusPill(
                      label: _stateLabel(l10n, job.state),
                      tone: tone,
                      pulse: job.state == TransferState.running,
                    ),
                  ],
                ),
                if (targetDir.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Tooltip(
                    message: job.target,
                    child: Text(
                      l10n.filesJobTo(targetDir),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall!.copyWith(color: t.textTertiary),
                    ),
                  ),
                ],
                if (job.state != TransferState.done && job.state != TransferState.failed) ...[
                  const SizedBox(height: 8),
                  KdProgressBar(
                    value: job.totalBytes > 0 ? job.progress : null,
                    tone: job.state == TransferState.running ? KdTone.accent : KdTone.neutral,
                    height: 5,
                  ),
                ],
                const SizedBox(height: 6),
                if (failedText != null)
                  Text(
                    failedText,
                    style: text.bodySmall!.copyWith(color: t.danger),
                  )
                else if (progressLabel.isNotEmpty)
                  Text(
                    progressLabel.toString(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall!.copyWith(
                      color: t.textSecondary,
                      fontFeatures: KdTheme.tabularFigures,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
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
      onPressed: () => onCancel(job),
    );
    switch (job.state) {
      case TransferState.running:
        return [
          KdIconButton(
            icon: Icons.pause_rounded,
            tooltip: l10n.filesPause,
            onPressed: () => onPause(job),
          ),
          cancel,
        ];
      case TransferState.paused:
        return [
          KdIconButton(
            icon: Icons.play_arrow_rounded,
            tooltip: l10n.filesResume,
            onPressed: () => onResume(job),
          ),
          cancel,
        ];
      case TransferState.conflict:
        return [
          FilledButton.tonal(
            style: FilledButton.styleFrom(minimumSize: const Size(0, 32)),
            onPressed: () => onResolve(job),
            child: Text(l10n.filesResolve),
          ),
          cancel,
        ];
      case TransferState.queued:
        return [cancel];
      case TransferState.done:
      case TransferState.failed:
        return const [];
    }
  }
}
