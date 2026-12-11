import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'release_notes.dart';
import 'release_notes_view.dart';

/// Asks before the restart that does not wait: it ends the sessions that are
/// still running. With none running there is nothing to ask. Restarts when the
/// person agrees and the update is still waiting for sessions.
Future<void> confirmForcedUpdate(BuildContext context, DesktopMaintenance maintenance) async {
  final l = context.l10n;
  final sessions = maintenance.currentUpdate.activeSessions;
  if (sessions > 0) {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => KdDialog(
        title: l.updateForceTitle,
        icon: Icons.restart_alt_rounded,
        tone: KdTone.warning,
        maxWidth: 420,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l.actionCancel),
          ),
          FilledButton(
            key: const ValueKey('update-confirm-restart'),
            style: FilledButton.styleFrom(backgroundColor: context.kd.danger),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l.updateRestartNow),
          ),
        ],
        child: Text(l.updateForceConfirmation(sessions)),
      ),
    );
    if (accepted != true) return;
  }
  if (maintenance.currentUpdate.phase == UpdatePhase.waitingForSessions) {
    await maintenance.restartToUpdate(force: true);
  }
}

/// Shows the release notes of the update that is ready, as the verified
/// channel gave them.
Future<void> showUpdateNotes(BuildContext context, UpdateStatus status) {
  final l = context.l10n;
  return showDialog<void>(
    context: context,
    builder: (context) => KdDialog(
      title: l.updateNotesTitle(status.version),
      icon: Icons.article_outlined,
      maxWidth: 480,
      actions: [
        FilledButton(
          key: const ValueKey('update-notes-close'),
          autofocus: true,
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.actionClose),
        ),
      ],
      child: SelectionArea(child: ReleaseNotesView(notes: ReleaseNotes.parse(status.notes))),
    ),
  );
}
