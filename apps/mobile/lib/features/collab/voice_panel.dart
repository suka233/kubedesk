import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../session/session_voice.dart';
import 'session_collab.dart';
import 'voice_marks.dart';

/// The voice part of the list of people: who is in the call, and what this phone can do
/// about it. Nothing while no call goes on and this phone is not part of one.
///
/// This phone has not joined: how many are in the call, and a button to join (none where voice
/// is not allowed). It has: the same, with Mute and Leave. The user at the computer not being
/// in the call is told in a line of its own.
class VoicePanelSection extends StatelessWidget {
  const VoicePanelSection({
    super.key,
    required this.collab,
    required this.voice,
    required this.canJoin,
    required this.onJoin,
  });

  final SessionCollab collab;

  /// This phone's call; null where the session has no voice interface.
  final VoiceLive? voice;

  /// Whether this phone may join the call (voice is allowed and works).
  final bool Function() canJoin;

  /// Joins the call.
  final VoidCallback onJoin;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([collab, ?voice]),
    builder: (context, _) {
      final live = voice;
      final mine = live != null && live.active;
      final joining = live != null && (live.ringingOut || live.connecting);
      if (!collab.multi || !(collab.voiceActive || mine || joining)) {
        return const SizedBox.shrink();
      }
      final t = context.kd;
      final l = context.l10n;
      final text = Theme.of(context).textTheme;
      final title = mine
          ? l.voiceGroupPanelMine(collab.voiceCount)
          : joining
          ? l.voiceGroupPanelJoining
          : l.voiceGroupPanelActive(collab.voiceCount);
      final Widget? actions = live != null && mine
          ? Row(
              children: [
                Expanded(child: _MuteButton(live: live)),
                const SizedBox(width: KdTokens.s8),
                Expanded(child: _LeaveButton(live: live)),
              ],
            )
          : live != null && joining
          ? _LeaveButton(live: live)
          : canJoin()
          ? FilledButton.icon(
              key: const ValueKey('voice-panel-join'),
              onPressed: onJoin,
              icon: const Icon(Icons.mic_rounded, size: 18),
              label: Text(l.voiceGroupJoin, maxLines: 1, overflow: TextOverflow.ellipsis),
            )
          : null;
      return Padding(
        padding: const EdgeInsets.only(top: KdTokens.s12),
        child: Semantics(
          container: true,
          liveRegion: true,
          child: Container(
            key: const ValueKey('voice-panel'),
            padding: const EdgeInsets.all(KdTokens.s12),
            decoration: BoxDecoration(
              color: t.surfaceSunken,
              borderRadius: BorderRadius.circular(KdTokens.rControl + 2),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: SizedBox.square(
                        dimension: 20,
                        child: joining
                            ? Padding(
                                padding: const EdgeInsets.all(2),
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: t.textSecondary,
                                ),
                              )
                            : VoiceWave(
                                active: collab.anyoneTalking,
                                color: mine ? t.success : t.accent,
                                size: 20,
                              ),
                      ),
                    ),
                    const SizedBox(width: KdTokens.s12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            title,
                            key: const ValueKey('voice-panel-title'),
                            style: text.bodyMedium!.copyWith(
                              color: t.textPrimary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (collab.localOutOfVoice)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                l.voiceGroupLocalOut,
                                key: const ValueKey('voice-panel-local-out'),
                                style: text.bodySmall!.copyWith(color: t.textTertiary),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (actions != null) ...[const SizedBox(height: KdTokens.s12), actions],
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _MuteButton extends StatelessWidget {
  const _MuteButton({required this.live});

  final VoiceLive live;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final l = context.l10n;
    final muted = live.localMuted;
    final onPressed = live.working
        ? null
        : () => unawaited(runVoiceAction(context, live.toggleMute));
    final label = Text(
      muted ? l.voiceGroupUnmute : l.voiceGroupMute,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final icon = Icon(muted ? Icons.mic_off_rounded : Icons.mic_rounded, size: 18);
    return Semantics(
      toggled: muted,
      child: muted
          ? FilledButton.icon(
              key: const ValueKey('voice-panel-mute'),
              onPressed: onPressed,
              style: FilledButton.styleFrom(
                backgroundColor: t.accentSoft,
                foregroundColor: t.accent,
              ),
              icon: icon,
              label: label,
            )
          : OutlinedButton.icon(
              key: const ValueKey('voice-panel-mute'),
              onPressed: onPressed,
              icon: icon,
              label: label,
            ),
    );
  }
}

class _LeaveButton extends StatelessWidget {
  const _LeaveButton({required this.live});

  final VoiceLive live;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    key: const ValueKey('voice-panel-leave'),
    onPressed: live.working ? null : () => unawaited(runVoiceAction(context, live.hangUp)),
    icon: const Icon(Icons.call_end_rounded, size: 18),
    label: Text(context.l10n.voiceGroupLeave, maxLines: 1, overflow: TextOverflow.ellipsis),
  );
}
