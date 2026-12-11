import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/second_clock.dart';
import '../home/home_styles.dart' show monoStyle;
import 'manual_download_button.dart';
import 'release_notes.dart';
import 'settings_proxy.dart';
import 'update_dialogs.dart';
import 'update_failure.dart';
import 'update_notes_preview.dart';
import 'update_time.dart';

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

  /// The failure whose technical details are open. They close by themselves
  /// when the failure is another one.
  String? _detailsOf;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _problem = null;
    });
    try {
      await action();
    } catch (_) {
      if (mounted) {
        final kind = widget.maintenance.currentUpdate.errorKind;
        setState(() => _problem = describeUpdateFailure(context.l10n, kind).message);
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
      builder: (context, snapshot) => _layout(context, snapshot.data!),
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
        Semantics(
          container: true,
          liveRegion: true,
          child: Text(
            face.headline,
            style: text.bodyMedium!.copyWith(color: face.headlineColor ?? t.textPrimary),
          ),
        ),
        for (final line in face.details)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              line.text,
              style: text.bodySmall!.copyWith(
                color: line.strong ? t.textSecondary : t.textTertiary,
              ),
            ),
          ),
        if (face.notes case final notes?)
          Padding(
            padding: const EdgeInsets.only(top: KdTokens.s12),
            child: UpdateNotesPreview(
              notes: notes,
              onViewAll: () => unawaited(showUpdateNotes(context, status)),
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
        if (face.technical case final technical?)
          Padding(
            padding: const EdgeInsets.only(top: KdTokens.s4),
            child: _TechnicalDetails(
              text: technical,
              open: _detailsOf == technical,
              onToggle: () =>
                  setState(() => _detailsOf = _detailsOf == technical ? null : technical),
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
                        // A text button's own padding would push its words in from the text above;
                        // it is taken back so that they line up.
                        child: Transform.translate(
                          offset: Offset(face.actions.first is TextButton ? -KdTokens.s12 : 0, 0),
                          child: Wrap(
                            spacing: KdTokens.s8,
                            runSpacing: KdTokens.s8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: face.actions,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (!stacked && face.actions.isNotEmpty) ...[
                const SizedBox(width: KdTokens.s16),
                // Centered on each other: a text button is not as tall as an outlined one.
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    for (var i = 0; i < face.actions.length; i++) ...[
                      if (i > 0) const SizedBox(width: KdTokens.s8),
                      face.actions[i],
                    ],
                  ],
                ),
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
        final checked = status.lastCheckedAt?.toLocal();
        return _Face(
          icon: Icons.check_circle_outline_rounded,
          tone: KdTone.success,
          headline: l.updateCurrent,
          details: [
            _Line(
              [
                _installedVersion(l),
                if (checked != null) describeLastChecked(l, checked, SecondClock.currentTime()),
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
          notes: _notes(status),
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
          notes: _notes(status),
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
        final failure = describeUpdateFailure(l, status.errorKind, status.error);
        final (icon, tone) = switch (status.errorKind) {
          UpdateErrorKind.network => (Icons.wifi_off_rounded, KdTone.danger),
          UpdateErrorKind.verification => (Icons.gpp_maybe_outlined, KdTone.danger),
          UpdateErrorKind.disk => (Icons.sd_storage_outlined, KdTone.danger),
          UpdateErrorKind.denied => (Icons.lock_outline_rounded, KdTone.warning),
          UpdateErrorKind.serviceUnavailable => (
            Icons.miscellaneous_services_outlined,
            KdTone.danger,
          ),
          UpdateErrorKind.other || null => (Icons.error_outline_rounded, KdTone.danger),
        };
        return _Face(
          icon: icon,
          tone: tone,
          headline: failure.message,
          headlineColor: tone.foreground(t),
          details: [_Line(failure.advice, strong: true)],
          technical: failure.detail.isEmpty ? null : failure.detail,
          actions: [
            if (failure.action == UpdateFailureAction.proxySettings)
              TextButton(
                key: const ValueKey('settings-update-proxy'),
                onPressed: () => unawaited(showProxyDialog(context)),
                child: Text(l.updateFailProxy),
              ),
            OutlinedButton(
              key: const ValueKey('settings-update-retry'),
              onPressed: _tap(maintenance.checkForUpdates),
              child: Text(l.updateRetry),
            ),
          ],
        );
    }
  }

  /// The notes of the update, for the preview; null when there are none.
  ReleaseNotes? _notes(UpdateStatus status) {
    final notes = ReleaseNotes.parse(status.notes);
    return notes.isEmpty ? null : notes;
  }

  String _installedVersion(AppLocalizations l) {
    final version = widget.maintenance.version;
    return version.isEmpty ? '' : l.updateVersionLabel(version);
  }
}

final ButtonStyle _linkStyle = TextButton.styleFrom(
  minimumSize: const Size(0, 28),
  padding: EdgeInsets.zero,
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
);

/// One line under the headline.
class _Line {
  const _Line(this.text, {this.strong = false});

  final String text;

  /// Read before the others: the line that explains what pressing the button does.
  final bool strong;
}

/// What the row shows for one state of the update.
class _Face {
  const _Face({
    required this.headline,
    this.icon,
    this.tone = KdTone.neutral,
    this.spinner = false,
    this.headlineColor,
    this.notes,
    this.technical,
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

  /// The release notes of the update that is ready, previewed under the lines.
  final ReleaseNotes? notes;

  /// The updater's own words about a failure, folded away under the lines.
  final String? technical;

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

/// "Technical details" under a failed update: closed, it is one small line; open,
/// it shows the updater's own words, which can be selected and copied into a report.
class _TechnicalDetails extends StatelessWidget {
  const _TechnicalDetails({required this.text, required this.open, required this.onToggle});

  final String text;
  final bool open;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final small = Theme.of(context).textTheme.bodySmall!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          expanded: open,
          child: TextButton(
            key: const ValueKey('settings-update-details-toggle'),
            style: _linkStyle.copyWith(
              foregroundColor: WidgetStateProperty.all(t.textTertiary),
              textStyle: WidgetStateProperty.all(small),
            ),
            onPressed: onToggle,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedRotation(
                  turns: open ? 0.25 : 0,
                  duration: KdTokens.fast,
                  child: const Icon(Icons.chevron_right_rounded, size: 16),
                ),
                const SizedBox(width: 2),
                Text(l.updateFailDetails),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: KdTokens.medium,
          curve: KdTokens.curve,
          alignment: Alignment.topLeft,
          child: open
              ? Container(
                  key: const ValueKey('settings-update-details'),
                  margin: const EdgeInsets.only(top: KdTokens.s4),
                  padding: const EdgeInsets.all(KdTokens.s8),
                  constraints: const BoxConstraints(maxWidth: 560),
                  decoration: BoxDecoration(
                    color: t.surfaceSunken,
                    borderRadius: BorderRadius.circular(KdTokens.rSmall),
                  ),
                  child: SelectableText(
                    text,
                    style: monoStyle(
                      context,
                      size: 11.5,
                      weight: FontWeight.w400,
                      color: t.textSecondary,
                    ).copyWith(height: 1.45, letterSpacing: 0),
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }
}
