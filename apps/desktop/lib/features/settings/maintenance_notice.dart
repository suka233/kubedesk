import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../home/host_support.dart' show isLinuxDesktop;
import '../onboarding/permission_guide.dart';
import 'manual_download_button.dart';
import 'update_check_log.dart';
import 'update_dialogs.dart';
import 'update_failure.dart';
import 'update_notice_memory.dart';

/// The update notice at the top of a window, and the first-run host-permission
/// entry point.
///
/// The notice is for the two moments that need the person: a new version is
/// ready to restart into, and a restart is waiting for sessions to end. Each
/// has one bar, which can be closed; a closed notice does not come back for the
/// same version. Downloading and checking are not announced here; the settings
/// show them. Builds that are updated by hand keep their one bar with the link.
class MaintenanceNotice extends StatefulWidget {
  const MaintenanceNotice({super.key, this.promptForPermissions = true});

  /// Lets a background relaunch stay in the tray.
  final bool promptForPermissions;
  @override
  State<MaintenanceNotice> createState() => _MaintenanceNoticeState();
}

class _MaintenanceNoticeState extends State<MaintenanceNotice> {
  static bool _permissionPromptShown = false;

  /// Whether the bar was showing a moment ago. Installing follows a restart that
  /// was asked for on the bar, and shows there until the app closes; an install
  /// that nobody asked for here (while idle in the tray) shows nothing.
  bool _wasShowing = false;

  @override
  void initState() {
    super.initState();
    // A Linux service needs no permission from the person at the computer.
    if (widget.promptForPermissions &&
        !_permissionPromptShown &&
        !isLinuxDesktop(KubeDeskClient.instance) &&
        KubeDeskClient.instance.desktopMaintenance?.hostServiceSupported == true) {
      _permissionPromptShown = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_promptPermissions()));
    }
  }

  Future<void> _promptPermissions() async {
    try {
      final permissions = await KubeDeskClient.instance.desktopMaintenance!.helperPermissions();
      if (mounted && permissions.applicable && !permissions.allGranted) {
        await showPermissionGuideDialog(context, forService: true);
      }
    } catch (_) {
      if (mounted) await showPermissionGuideDialog(context, forService: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final maintenance = KubeDeskClient.instance.desktopMaintenance;
    if (maintenance == null) return const SizedBox.shrink();
    // Starts the record of checks here, so that it is complete without the settings open.
    UpdateCheckLog.of(maintenance);
    return StreamBuilder<UpdateStatus>(
      stream: maintenance.updates,
      initialData: maintenance.currentUpdate,
      builder: (context, snapshot) => ListenableBuilder(
        listenable: UpdateNoticeMemory.instance,
        builder: (context, _) => _bar(context, maintenance, snapshot.data!),
      ),
    );
  }

  Widget _bar(BuildContext context, DesktopMaintenance maintenance, UpdateStatus status) {
    final l = context.l10n;
    final manual = maintenance.manualUpdateDownload;
    if (manual != null) {
      _wasShowing = false;
      if (status.phase != UpdatePhase.available) return const SizedBox.shrink();
      return _NoticeBar(
        icon: Icons.system_update_alt_rounded,
        headline: l.updateManualAvailable(status.version),
        actions: [
          ManualDownloadButton(
            key: const ValueKey('update-notice-download-manual'),
            download: manual,
            compact: true,
          ),
        ],
      );
    }
    final closed = UpdateNoticeMemory.instance.isClosed(status.version);
    final showing =
        !closed &&
        switch (status.phase) {
          UpdatePhase.ready || UpdatePhase.waitingForSessions => true,
          UpdatePhase.installing => _wasShowing,
          _ => false,
        };
    _wasShowing = showing;
    if (!showing) return const SizedBox.shrink();
    void close() => UpdateNoticeMemory.instance.close(status.version);
    final notes = status.notes.isEmpty
        ? null
        : TextButton(
            key: const ValueKey('update-notice-notes'),
            style: _linkStyle,
            onPressed: () => unawaited(showUpdateNotes(context, status)),
            child: Text(l.updateNotesAction),
          );
    switch (status.phase) {
      case UpdatePhase.waitingForSessions:
        return _NoticeBar(
          icon: Icons.hourglass_top_rounded,
          headline: status.activeSessions > 0
              ? l.updateWaitForSessions(status.activeSessions)
              : l.updateWaitConfirming,
          notes: notes,
          actions: [
            TextButton(
              key: const ValueKey('update-notice-cancel'),
              style: _compact,
              onPressed: () => unawaited(_run(context, maintenance.cancelPendingUpdate)),
              child: Text(l.updateCancelPending),
            ),
            OutlinedButton(
              key: const ValueKey('update-notice-restart-now'),
              style: _compact,
              onPressed: () =>
                  unawaited(_run(context, () => confirmForcedUpdate(context, maintenance))),
              child: Text(l.updateRestartNow),
            ),
          ],
          onClose: close,
        );
      case UpdatePhase.installing:
        return _NoticeBar(spinner: true, headline: l.updateInstalling);
      default:
        return _NoticeBar(
          icon: Icons.system_update_alt_rounded,
          headline: l.updateReady(status.version),
          line: status.activeSessions > 0 ? l.updateReadySessions(status.activeSessions) : null,
          notes: notes,
          actions: [
            FilledButton(
              key: const ValueKey('update-notice-restart'),
              style: _compact,
              onPressed: () => unawaited(_run(context, maintenance.restartToUpdate)),
              child: Text(l.updateInstall),
            ),
          ],
          onClose: close,
        );
    }
  }

  Future<void> _run(BuildContext context, Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      if (context.mounted) {
        showKdToast(
          context,
          describeUpdateFailure(context.l10n, '$error').message,
          tone: KdTone.danger,
        );
      }
    }
  }
}

/// Below this width the actions go under the text.
const double _kStackWidth = 560;

final ButtonStyle _compact = ButtonStyle(
  minimumSize: WidgetStateProperty.all(const Size(0, 32)),
  padding: WidgetStateProperty.all(const EdgeInsets.symmetric(horizontal: 14)),
);

final ButtonStyle _linkStyle = TextButton.styleFrom(
  minimumSize: const Size(0, 28),
  padding: EdgeInsets.zero,
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
);

/// The bar itself: the mark of the state, the words, the actions, and the close.
class _NoticeBar extends StatelessWidget {
  const _NoticeBar({
    required this.headline,
    this.icon,
    this.spinner = false,
    this.line,
    this.notes,
    this.actions = const [],
    this.onClose,
  });

  final String headline;
  final IconData? icon;

  /// A spinner instead of the icon, for the install that is under way.
  final bool spinner;

  /// A second, quieter line under the headline.
  final String? line;

  /// The entry to the release notes, next to the headline.
  final Widget? notes;
  final List<Widget> actions;

  /// Null where the bar cannot be closed.
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final mark = ExcludeSemantics(
      child: spinner
          ? SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: t.accent),
            )
          : Icon(icon, size: 20, color: t.accent),
    );
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: KdTokens.s12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Semantics(
              container: true,
              liveRegion: true,
              child: Text(headline, style: text.labelLarge!.copyWith(color: t.textPrimary)),
            ),
            ?notes,
          ],
        ),
        if (line != null)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(line!, style: text.bodySmall!.copyWith(color: t.textSecondary)),
          ),
      ],
    );
    final close = onClose == null
        ? null
        : KdIconButton(
            key: const ValueKey('update-notice-close'),
            icon: Icons.close_rounded,
            tooltip: context.l10n.actionClose,
            size: 28,
            iconSize: 16,
            onPressed: onClose,
          );
    Widget buttons() => Wrap(
      spacing: KdTokens.s8,
      runSpacing: KdTokens.s8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: actions,
    );
    return Material(
      color: t.accentSoft,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: t.accent.withValues(alpha: 0.22))),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: KdTokens.s16, vertical: KdTokens.s8),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final stacked = constraints.maxWidth < _kStackWidth;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      SizedBox(width: 20, child: Center(child: mark)),
                      const SizedBox(width: KdTokens.s12),
                      Expanded(child: words),
                      if (!stacked && actions.isNotEmpty) ...[
                        const SizedBox(width: KdTokens.s12),
                        buttons(),
                      ],
                      if (close != null) ...[const SizedBox(width: KdTokens.s4), close],
                    ],
                  ),
                  if (stacked && actions.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(
                        top: KdTokens.s8,
                        left: 20 + KdTokens.s12,
                        bottom: KdTokens.s4,
                      ),
                      child: buttons(),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
