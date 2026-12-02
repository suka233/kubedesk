import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../voice/voice_actions.dart';
import '../voice/voice_live.dart';
import '../voice/voice_widgets.dart';
import 'collaboration_live.dart';
import 'participant_style.dart';
import 'voice_marks.dart';

/// The voice part of the roster: who is in the call, and what this viewer can
/// do about it. Nothing while no call is going and this viewer is not part of
/// one.
///
/// Where this viewer cannot join (voice is not offered), it only says that the
/// call is on.
class VoicePanelSection extends StatelessWidget {
  const VoicePanelSection({super.key, required this.live, required this.voice});

  final CollaborationLive live;
  final VoiceLive? voice;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([live, voice]),
    builder: (context, _) {
      final state = live.state;
      final call = voice;
      final joined = state.iAmInCall || (call?.active ?? false);
      if (!joined && !state.voiceActive) return const SizedBox.shrink();
      final l = context.l10n;
      final t = context.kd;
      final count = state.inCall.length;
      final title = joined ? l.voiceGroupPanelJoined(count) : l.voiceGroupPanelActive(count);
      // Somebody other than the person at the computer is talking, who has not
      // joined.
      final localOut = !state.localInCall && state.connected.any((p) => p.inVoice);
      final joining = call != null && (call.ringingOut || call.connecting);
      return Padding(
        key: const ValueKey('voice-panel-section'),
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: joined ? t.successSoft : t.accentSoft,
            borderRadius: BorderRadius.circular(KdTokens.rCard - 2),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 9, 8, 9),
            child: Semantics(
              container: true,
              liveRegion: true,
              label: localOut ? '$title, ${l.voiceGroupLocalOut}' : title,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      ExcludeSemantics(
                        child: Icon(
                          Icons.mic_rounded,
                          size: 18,
                          color: joined ? t.success : t.accent,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: ExcludeSemantics(
                          child: Text(
                            title,
                            key: const ValueKey('voice-panel-title'),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.labelLarge!.copyWith(
                              color: t.textPrimary,
                            ),
                          ),
                        ),
                      ),
                      if (call != null) ...[
                        const SizedBox(width: 8),
                        if (joined) ...[
                          VoiceMuteButton(live: call),
                          const SizedBox(width: 2),
                          VoiceHangUpButton(live: call, leave: true, soft: true),
                        ] else if (joining) ...[
                          SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2, color: t.accent),
                          ),
                          const SizedBox(width: 8),
                          VoiceHangUpButton(live: call, leave: true, soft: true),
                        ] else
                          FilledButton(
                            key: const ValueKey('voice-panel-join'),
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, KdTokens.compactControlHeight),
                              padding: const EdgeInsets.symmetric(horizontal: 14),
                            ),
                            onPressed: call.working ? null : () => unawaited(_join(context, call)),
                            child: Text(l.voiceGroupJoin),
                          ),
                      ],
                    ],
                  ),
                  if (localOut)
                    // Under the words and the buttons, with the whole width.
                    Padding(
                      padding: const EdgeInsets.only(left: 28, top: 1, right: 4),
                      child: ExcludeSemantics(
                        child: Text(
                          l.voiceGroupLocalOut,
                          key: const ValueKey('voice-panel-local-out'),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall!.copyWith(
                            color: t.textSecondary,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  /// Joins the call. The question about the microphone is asked in the notice
  /// under the toolbar, which the roster would cover, so it makes way for it.
  Future<void> _join(BuildContext context, VoiceLive call) async {
    final menu = MenuController.maybeOf(context);
    await placeVoiceCall(context, call);
    if (call.guide != null) menu?.close();
  }
}
