import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/second_clock.dart';
import 'manual_download_button.dart';
import 'update_check_log.dart';
import 'update_dialogs.dart';
import 'update_failure.dart';

/// Below this width the actions sit under the text instead of beside it, as
/// they do for the other settings.
const double _kStackWidth = 540;

/// The "Software updates" row. It says where the update stands in one line and
/// offers the one action that belongs to that state: check, restart to update
/// (or wait for the sessions, or restart now), or try again. While the new
/// version downloads there is nothing to do, so it only shows the progress.
class UpdateTile extends StatefulWidget {
  const UpdateTile({super.key, required this.maintenance});

  final DesktopMaintenance maintenance;

  @override
  State<UpdateTile> createState() => _UpdateTileState();
}

class _UpdateTileState extends State<UpdateTile> {
  bool _busy = false;

  /// A problem that the status does not carry: the browser that did not open,
  /// or a call that failed without the updater saying so.
  String? _problem;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        setState(() => _problem = describeUpdateFailure(context.l10n, '$error').message);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  VoidCallback? _tap(Future<void> Function() action) =>
      _busy ? null : () => unawaited(_run(action));

  @override
  Widget build(BuildContext context) {
    final maintenance = widget.maintenance;
    return StreamBuilder<UpdateStatus>(
      stream: maintenance.updates,
      initialData: maintenance.currentUpdate,
      builder: (context, snapshot) => ListenableBuilder(
        listenable: UpdateCheckLog.of(maintenance),
        builder: (context, _) => _layout(context, snapshot.data!),
      ),
    );
  }

  Widget _layout(BuildContext context, UpdateStatus status) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final face = _face(context, status);
    final problem = status.phase == UpdatePhase.failed ? null : _problem;
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          context.l10n.updateTitle,
          style: text.bodyLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w500),
        ),
        const SizedBox(height: 2),
        Wrap(
          spacing: KdTokens.s12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Semantics(
              container: true,
              liveRegion: true,
              child: Text(
                face.headline,
                style: text.bodyMedium!.copyWith(color: face.headlineColor ?? t.textPrimary),
              ),
            ),
            if (face.showNotes && status.notes.isNotEmpty)
              TextButton(
                key: const ValueKey('settings-update-notes'),
                style: _linkStyle,
                onPressed: () => unawaited(showUpdateNotes(context, status)),
                child: Text(context.l10n.updateNotesAction),
              ),
          ],
        ),
        for (final line in face.details)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: line.technical
                // Meant to be copied into a report, so it can be selected.
                ? SelectableText(
                    line.text,
                    style: text.bodySmall!.copyWith(color: t.textTertiary),
                  )
                : Text(
                    line.text,
                    style: text.bodySmall!.copyWith(
                      color: line.strong ? t.textSecondary : t.textTertiary,
                    ),
                  ),
          ),
        if (face.showProgress)
          Padding(
            padding: const EdgeInsets.only(top: KdTokens.s8),
            child: _DownloadProgress(
              label: face.headline,
              value: status.progress,
            ),
          ),
        if (problem != null)
          Padding(
            padding: const EdgeInsets.only(top: KdTokens.s8),
            child: Text(problem, style: text.bodySmall!.copyWith(color: t.danger)),
          ),
      ],
    );
    final badge = _StateBadge(icon: face.icon, tone: face.tone, spinner: face.spinner);
    return LayoutBuilder(
      builder: (context, constraints) {
        final stacked = constraints.maxWidth < _kStackWidth;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: KdTokens.s12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              badge,
              const SizedBox(width: KdTokens.s12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    body,
                    if (stacked && face.actions.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: KdTokens.s12),
                        child: Wrap(
                          spacing: KdTokens.s8,
                          runSpacing: KdTokens.s8,
                          children: face.actions,
                        ),
                      ),
                  ],
                ),
              ),
              if (!stacked && face.actions.isNotEmpty) ...[
                const SizedBox(width: KdTokens.s16),
                for (var i = 0; i < face.actions.length; i++) ...[
                  if (i > 0) const SizedBox(width: KdTokens.s8),
                  face.actions[i],
                ],
              ],
            ],
          ),
        );
      },
    );
  }

  _Face _face(BuildContext context, UpdateStatus status) {
    final l = context.l10n;
    final t = context.kd;
    final maintenance = widget.maintenance;
    final manual = maintenance.manualUpdateDownload;
    final version = status.version;
    final sessions = status.activeSessions;
    Widget check([String? label]) => OutlinedButton(
      key: const ValueKey('settings-update-check'),
      onPressed: _tap(maintenance.checkForUpdates),
      child: Text(label ?? l.updateCheck),
    );
    switch (status.phase) {
      case UpdatePhase.disabled:
        return _Face(
          icon: Icons.cloud_off_rounded,
          headline: l.updateDisabled,
          details: [_Line(_installedVersion(l))],
        );
      case UpdatePhase.idle:
        final checked = UpdateCheckLog.of(maintenance).lastChecked;
        return _Face(
          icon: Icons.check_circle_outline_rounded,
          tone: KdTone.success,
          headline: l.updateCurrent,
          details: [
            _Line(
              [
                _installedVersion(l),
                if (checked != null) _checkedAt(l, checked),
              ].where((part) => part.isNotEmpty).join(' · '),
            ),
          ],
          actions: [check()],
        );
      case UpdatePhase.checking:
        return _Face(spinner: true, headline: l.updateChecking);
      case UpdatePhase.available when manual != null:
        return _Face(
          icon: Icons.system_update_alt_rounded,
          tone: KdTone.accent,
          headline: l.updateManualAvailable(version),
          actions: [
            check(),
            ManualDownloadButton(
              key: const ValueKey('settings-update-download-manual'),
              download: manual,
              onError: (message) => setState(() => _problem = message),
            ),
          ],
        );
      case UpdatePhase.available:
        return _Face(spinner: true, tone: KdTone.accent, headline: l.updateAvailable(version));
      case UpdatePhase.downloading:
        return _Face(
          icon: Icons.cloud_download_outlined,
          tone: KdTone.accent,
          headline: l.updateDownloading(version),
          details: [_Line(l.updateDownloadingHint)],
          showProgress: true,
        );
      case UpdatePhase.ready:
        return _Face(
          icon: Icons.system_update_alt_rounded,
          tone: KdTone.accent,
          headline: l.updateReady(version),
          showNotes: true,
          details: [
            if (sessions > 0)
              _Line(l.updateReadySessions(sessions), strong: true)
            else
              _Line(l.updateReadyHint),
          ],
          actions: [
            if (manual == null)
              FilledButton(
                key: const ValueKey('settings-update-restart'),
                onPressed: _tap(maintenance.restartToUpdate),
                child: Text(l.updateInstall),
              ),
          ],
        );
      case UpdatePhase.waitingForSessions:
        return _Face(
          icon: Icons.hourglass_top_rounded,
          tone: KdTone.warning,
          headline: sessions > 0 ? l.updateWaitForSessions(sessions) : l.updateWaitConfirming,
          showNotes: true,
          details: [_Line(l.updateWaitHint)],
          actions: [
            TextButton(
              key: const ValueKey('settings-update-cancel'),
              onPressed: _tap(maintenance.cancelPendingUpdate),
              child: Text(l.updateCancelPending),
            ),
            OutlinedButton(
              key: const ValueKey('settings-update-restart-now'),
              onPressed: _tap(() => confirmForcedUpdate(context, maintenance)),
              child: Text(l.updateRestartNow),
            ),
          ],
        );
      case UpdatePhase.installing:
        return _Face(
          spinner: true,
          tone: KdTone.accent,
          headline: l.updateInstalling,
          details: [_Line(l.updateInstallingHint)],
        );
      case UpdatePhase.failed:
        final failure = describeUpdateFailure(l, status.error);
        return _Face(
          icon: Icons.error_outline_rounded,
          tone: KdTone.danger,
          headline: failure.message,
          headlineColor: t.danger,
          details: [if (failure.detail.isNotEmpty) _Line(failure.detail, technical: true)],
          actions: [
            OutlinedButton(
              key: const ValueKey('settings-update-retry'),
              onPressed: _tap(maintenance.checkForUpdates),
              child: Text(l.updateRetry),
            ),
          ],
        );
    }
  }

  String _installedVersion(AppLocalizations l) {
    final version = widget.maintenance.version;
    return version.isEmpty ? '' : l.updateVersionLabel(version);
  }

  /// "Last checked 2:32 PM", or with the date when it was not today.
  String _checkedAt(AppLocalizations l, DateTime time) {
    final now = SecondClock.currentTime();
    final today = time.year == now.year && time.month == now.month && time.day == now.day;
    final format = today ? DateFormat.jm(l.localeName) : DateFormat.MMMd(l.localeName).add_jm();
    return l.updateLastChecked(format.format(time));
  }
}

final ButtonStyle _linkStyle = TextButton.styleFrom(
  minimumSize: const Size(0, 28),
  padding: EdgeInsets.zero,
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
);

/// One line under the headline.
class _Line {
  const _Line(this.text, {this.strong = false, this.technical = false});

  final String text;

  /// Read before the others: the line that explains what pressing the button does.
  final bool strong;

  /// The updater's own words, for whoever looks into a failure.
  final bool technical;
}

/// What the row shows for one state of the update.
class _Face {
  const _Face({
    required this.headline,
    this.icon,
    this.tone = KdTone.neutral,
    this.spinner = false,
    this.headlineColor,
    this.showNotes = false,
    this.showProgress = false,
    this.details = const [],
    this.actions = const [],
  });

  final String headline;
  final IconData? icon;
  final KdTone tone;

  /// A spinner in the badge, for a state that takes time but has no measure.
  final bool spinner;
  final Color? headlineColor;

  /// An entry to the release notes next to the headline.
  final bool showNotes;

  /// The download bar under the lines.
  final bool showProgress;
  final List<_Line> details;
  final List<Widget> actions;
}

/// Rounded square with the mark of the state, in the colour of its tone.
class _StateBadge extends StatelessWidget {
  const _StateBadge({required this.icon, required this.tone, required this.spinner});

  final IconData? icon;
  final KdTone tone;
  final bool spinner;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final color = tone.foreground(t);
    return ExcludeSemantics(
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: tone.background(t),
          borderRadius: BorderRadius.circular(KdTokens.rControl),
        ),
        alignment: Alignment.center,
        child: spinner
            ? SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2, color: color),
              )
            : Icon(icon, size: 20, color: color),
      ),
    );
  }
}

/// The download bar with its percentage. Without a measure it only moves.
class _DownloadProgress extends StatelessWidget {
  const _DownloadProgress({required this.label, required this.value});

  /// Spoken name of the bar.
  final String label;
  final double? value;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final progress = value?.clamp(0.0, 1.0);
    final percent = progress == null
        ? null
        : NumberFormat.percentPattern(l.localeName).format(progress);
    return Semantics(
      label: label,
      value: percent,
      child: ExcludeSemantics(
        child: Row(
          children: [
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: progress == null
                    ? const KdProgressBar(value: null, height: 4)
                    : TweenAnimationBuilder<double>(
                        tween: Tween(end: progress),
                        duration: KdTokens.medium,
                        curve: KdTokens.curve,
                        builder: (context, value, _) => KdProgressBar(value: value, height: 4),
                      ),
              ),
            ),
            if (percent != null) ...[
              const SizedBox(width: KdTokens.s12),
              SizedBox(
                width: 40,
                child: Text(
                  percent,
                  style: Theme.of(context).textTheme.labelMedium!.copyWith(
                    color: context.kd.textSecondary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
