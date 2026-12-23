import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../session/session_notice.dart';
import 'collaboration_live.dart';
import 'participant_avatar.dart';
import 'participant_style.dart';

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
  CollaborationLive live,
  CollaborationParticipant person, {
  bool takeOver = false,
}) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialog) {
      final l = dialog.l10n;
      final name = participantName(l, person);
      return KdDialog(
        title: takeOver ? l.collabTakeOverTitle(name) : l.collabDisconnectTitle(name),
        icon: Icons.link_off_rounded,
        tone: KdTone.warning,
        maxWidth: 420,
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(l.actionCancel),
          ),
          FilledButton(
            key: const ValueKey('collab-disconnect-confirm'),
            autofocus: true,
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(takeOver ? l.collabActionTakeOver : l.collabActionDisconnect),
          ),
        ],
        child: Text(l.collabDisconnectBody),
      );
    },
  );
  if (!(confirmed ?? false)) return;
  final ok = await live.disconnect([person]);
  if (!ok && context.mounted) showKdToast(context, context.l10n.collabActionFailed);
}

/// Shown right after connecting while others use the computer for remote apps or a window
/// match: who and for what, and taking over with one click where this viewer may.
class ComputerInUseCard extends StatelessWidget {
  const ComputerInUseCard({super.key, required this.live});

  final CollaborationLive live;

  Future<void> _takeOver(BuildContext context) async {
    final ok = await live.disconnect(live.use.people);
    if (!ok && context.mounted) showKdToast(context, context.l10n.collabActionFailed);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final use = live.use;
    final people = use.people;
    final busy = live.busy;
    const compact = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(0, KdTokens.compactControlHeight)),
      padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14)),
    );
    return SessionNoticeCard(
      key: const ValueKey('collab-in-use'),
      tone: KdTone.accent,
      maxWidth: 680,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (people.isEmpty)
            Icon(Icons.desktop_windows_rounded, size: 24, color: t.textSecondary)
          else
            ParticipantStack(people: people, size: 28, limit: 3),
          const SizedBox(width: 10),
          Flexible(
            child: Semantics(
              container: true,
              liveRegion: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final person in people)
                    Text(
                      l.collabInUse(
                        participantName(l, person),
                        participantUseText(l, person) ?? l.collabUseMatch,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleSmall,
                    ),
                  if (people.isEmpty)
                    Text(l.collabInUseSomeone(l.collabUseMatch), style: text.titleSmall),
                  Text(
                    use.canTakeOver
                        ? l.collabInUseHint
                        : live.state.self?.canInput ?? false
                        ? l.collabInUseNotAllowed
                        : l.collabHintNoInput,
                    style: text.bodySmall!.copyWith(color: t.textSecondary),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          if (use.canTakeOver) ...[
            TextButton(
              key: const ValueKey('collab-in-use-together'),
              style: compact,
              onPressed: busy ? null : live.dismissUse,
              child: Text(l.collabActionUseTogether),
            ),
            const SizedBox(width: 4),
            FilledButton(
              key: const ValueKey('collab-in-use-take-over'),
              style: compact,
              onPressed: busy ? null : () => unawaited(_takeOver(context)),
              child: Text(l.collabActionTakeOver),
            ),
          ] else
            TextButton(
              key: const ValueKey('collab-in-use-dismiss'),
              style: compact,
              onPressed: live.dismissUse,
              child: Text(l.actionOk),
            ),
          const SizedBox(width: 6),
        ],
      ),
    );
  }
}
