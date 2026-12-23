import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'collab_avatar.dart';
import 'collab_labels.dart';
import 'session_collab.dart';

/// What [person] keeps open on the computer, in words; null while that is nothing.
String? participantUseText(AppLocalizations l, CollaborationParticipant person) {
  final parts = [
    if (person.remoteApps.isNotEmpty)
      l.collabUseApps(
        person.remoteApps.length,
        person.remoteApps.join(l.sessionAssistListSeparator),
      ),
    if (person.matchingWindow) l.collabUseMatch,
  ];
  return parts.isEmpty ? null : parts.join(l.sessionAssistListSeparator);
}

/// Asks before ending the session of [person], and ends it. With [takeOver] the words are
/// those of taking the computer over from them.
Future<void> confirmDisconnect(
  BuildContext context,
  SessionCollab collab,
  CollaborationParticipant person, {
  bool takeOver = false,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialog) {
      final l = dialog.l10n;
      final t = dialog.kd;
      final name = participantName(l, person);
      return KdDialog(
        title: takeOver ? l.collabTakeOverTitle(name) : l.collabDisconnectTitle(name),
        icon: Icons.link_off_rounded,
        tone: KdTone.warning,
        maxWidth: 420,
        actions: [
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(0, kdMinTouchTarget)),
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(l.actionCancel),
          ),
          FilledButton(
            key: const ValueKey('collab-disconnect-confirm'),
            style: FilledButton.styleFrom(minimumSize: const Size(0, kdMinTouchTarget)),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(takeOver ? l.collabActionTakeOver : l.collabActionDisconnect),
          ),
        ],
        child: Text(
          l.collabDisconnectBody,
          style: Theme.of(dialog).textTheme.bodyMedium!.copyWith(color: t.textSecondary),
        ),
      );
    },
  );
  if (confirmed ?? false) await collab.disconnect([person]);
}

/// Shown right after connecting while others use the computer for remote apps or a window
/// match: who and for what, and taking over with one tap where this phone may.
class ComputerInUseCard extends StatelessWidget {
  const ComputerInUseCard({super.key, required this.collab});

  final SessionCollab collab;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final text = Theme.of(context).textTheme;
    final use = collab.use;
    final people = use.people;
    final busy = collab.busy;
    final lines = [
      for (final person in people)
        l.collabInUse(
          participantName(l, person),
          participantUseText(l, person) ?? l.collabUseMatch,
        ),
      if (people.isEmpty) l.collabInUseSomeone(l.collabUseMatch),
    ];
    return Material(
      key: const ValueKey('collab-in-use'),
      color: t.surfaceRaised,
      elevation: 8,
      shadowColor: Colors.black54,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(KdTokens.rCard + 4),
        side: BorderSide(color: t.outline),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(KdTokens.s12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              container: true,
              liveRegion: true,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (people.isEmpty)
                    Icon(Icons.desktop_windows_rounded, size: 28, color: t.textSecondary)
                  else
                    AvatarStack(people: people, size: 32, limit: 3),
                  const SizedBox(width: KdTokens.s12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final line in lines)
                          Text(
                            line,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: text.titleSmall!.copyWith(color: t.textPrimary, fontSize: 14),
                          ),
                        const SizedBox(height: 2),
                        Text(
                          use.canTakeOver
                              ? l.collabInUseHint
                              : collab.canInput
                              ? l.collabInUseNotAllowed
                              : l.collabHintViewOnly,
                          style: text.bodySmall!.copyWith(color: t.textSecondary),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: KdTokens.s12),
            if (use.canTakeOver)
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      key: const ValueKey('collab-in-use-together'),
                      onPressed: busy ? null : collab.dismissUse,
                      child: Text(l.collabActionUseTogether),
                    ),
                  ),
                  const SizedBox(width: KdTokens.s8),
                  Expanded(
                    child: FilledButton(
                      key: const ValueKey('collab-in-use-take-over'),
                      onPressed: busy ? null : () => unawaited(collab.disconnect(people)),
                      child: busy
                          ? SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: t.textTertiary,
                              ),
                            )
                          : Text(l.collabActionTakeOver),
                    ),
                  ),
                ],
              )
            else
              OutlinedButton(
                key: const ValueKey('collab-in-use-dismiss'),
                onPressed: collab.dismissUse,
                child: Text(l.actionOk),
              ),
          ],
        ),
      ),
    );
  }
}
