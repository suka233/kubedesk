import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/second_clock.dart';
import '../collaboration/collaboration_live.dart';
import '../collaboration/voice_marks.dart';
import '../host/host_format.dart';
import '../voice/voice_actions.dart';
import '../voice/voice_live.dart';
import '../voice/voice_texts.dart';
import '../voice/voice_widgets.dart';
import 'session_notice.dart';

/// The voice call button of the toolbar.
///
/// Idle it is a plain microphone button that places a call. While a call is
/// being set up it shows that, with a way to cancel; during a call it turns into
/// the call itself: how long it has lasted, the mute switch and Hang up. It has
/// a microphone icon, where the sound of the other computer has a speaker:
/// they are two separate things.
///
/// With several people in the session the call is theirs together. While
/// others are in it and this side is not, the button says so and joins with one
/// press; in the call it also counts the people, and ending it only leaves.
class VoiceToolbarControl extends StatelessWidget {
  const VoiceToolbarControl({
    super.key,
    required this.live,
    required this.onDone,
    this.blockedWhy,
    this.collaboration,
  });

  final VoiceLive live;

  /// The people of the session; null where there is no collaboration.
  final CollaborationLive? collaboration;

  /// Why a call cannot be placed in the Windows session that is selected, or
  /// null when it can. The button stays, greyed out, and says why.
  final String? blockedWhy;

  /// Called after the button was used, to give keyboard focus back.
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([live, collaboration]),
    builder: (context, _) {
      final l = context.l10n;
      final t = context.kd;
      final room = collaboration;
      final multi = room?.multi ?? false;
      final people = room?.state.inCall.length ?? 0;
      final othersInCall = multi && room!.state.voiceActive && !room.state.iAmInCall;
      if (live.active) {
        return _Segment(
          key: const ValueKey('voice-toolbar-call'),
          background: t.successSoft,
          children: [
            const SizedBox(width: 10),
            const KdStatusDot(tone: KdTone.success, size: 8),
            const SizedBox(width: 7),
            Tooltip(
              message: live.localMuted
                  ? l.voiceYouMuted
                  : live.peerMuted
                  ? l.voicePeerMuted
                  : l.voiceInCall,
              child: VoiceElapsed(live: live, color: t.textPrimary),
            ),
            if (multi && people > 0) ...[
              const SizedBox(width: 7),
              Text(
                l.voiceGroupCount(people),
                key: const ValueKey('voice-toolbar-count'),
                maxLines: 1,
                style: Theme.of(context).textTheme.labelSmall!.copyWith(color: t.textSecondary),
              ),
            ],
            const SizedBox(width: 4),
            VoiceMuteButton(live: live, onDone: onDone),
            VoiceHangUpButton(live: live, onDone: onDone, leave: multi),
            const SizedBox(width: 2),
          ],
        );
      }
      if (live.ringingOut || live.connecting) {
        return _Segment(
          key: const ValueKey('voice-toolbar-calling'),
          background: t.accentSoft,
          children: [
            const SizedBox(width: 10),
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2, color: t.accent),
            ),
            const SizedBox(width: 8),
            VoiceHangUpButton(live: live, onDone: onDone, leave: othersInCall),
            const SizedBox(width: 2),
          ],
        );
      }
      if (live.ringingIn) {
        // The answer is given in the notice under the toolbar.
        return KdIconButton(
          key: const ValueKey('voice-toolbar-ringing'),
          icon: Icons.ring_volume_rounded,
          tooltip: l.voiceIncomingWindowTitle,
          selected: true,
          onPressed: null,
        );
      }
      if (othersInCall) {
        return _JoinPill(
          key: const ValueKey('voice-toolbar-join'),
          count: people,
          talking: room.state.anyoneTalking,
          blockedWhy: blockedWhy,
          onPressed: live.working
              ? null
              : () {
                  unawaited(placeVoiceCall(context, live).whenComplete(onDone));
                },
        );
      }
      if (blockedWhy case final why?) {
        return KdIconButton(
          key: const ValueKey('voice-toolbar-start'),
          icon: Icons.mic_outlined,
          tooltip: '${l.voiceTooltip}\n$why',
          onPressed: null,
        );
      }
      return KdIconButton(
        key: const ValueKey('voice-toolbar-start'),
        icon: Icons.mic_outlined,
        tooltip: '${l.voiceTooltip}\n${l.voiceTooltipHint}',
        onPressed: live.working
            ? null
            : () {
                unawaited(placeVoiceCall(context, live).whenComplete(onDone));
              },
      );
    },
  );
}

/// "Voice in progress, 3 people", for a call that others are in: one press
/// joins it. Three small bars beside the microphone sway while somebody talks;
/// they stand still when nobody does, or when fewer animations are asked for.
class _JoinPill extends StatelessWidget {
  const _JoinPill({
    super.key,
    required this.count,
    required this.talking,
    required this.onPressed,
    this.blockedWhy,
  });

  final int count;
  final bool talking;
  final VoidCallback? onPressed;

  /// Why joining is not possible from the selected Windows session, or null.
  final String? blockedWhy;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final enabled = onPressed != null && blockedWhy == null;
    final tip = [l.voiceGroupJoinTip(count), ?blockedWhy].join('\n');
    return Tooltip(
      message: tip,
      child: KdHover(
        cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
        builder: (context, hovered) => Semantics(
          button: true,
          label: tip,
          enabled: enabled,
          excludeSemantics: true,
          child: InkResponse(
            onTap: enabled ? onPressed : null,
            containedInkWell: true,
            highlightShape: BoxShape.rectangle,
            borderRadius: BorderRadius.circular(99),
            child: AnimatedContainer(
              duration: KdTokens.fast,
              height: KdTokens.compactControlHeight,
              padding: const EdgeInsetsDirectional.only(start: 10, end: 12),
              decoration: BoxDecoration(
                color: hovered && enabled
                    ? Color.alphaBlend(t.accent.withValues(alpha: 0.1), t.accentSoft)
                    : t.accentSoft,
                borderRadius: BorderRadius.circular(99),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.mic_rounded, size: 16, color: enabled ? t.accent : t.textTertiary),
                  const SizedBox(width: 4),
                  VoiceWave(
                    active: talking,
                    color: enabled ? t.accent : t.textTertiary,
                    size: 12,
                  ),
                  const SizedBox(width: 7),
                  Text(
                    l.voiceGroupInProgress,
                    maxLines: 1,
                    style: text.labelMedium!.copyWith(
                      color: t.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    l.voiceGroupCount(count),
                    key: const ValueKey('voice-toolbar-count'),
                    maxLines: 1,
                    style: text.labelSmall!.copyWith(color: t.textSecondary),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A rounded stretch inside the toolbar that holds the state of a call.
class _Segment extends StatelessWidget {
  const _Segment({super.key, required this.background, required this.children});

  final Color background;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
    height: KdTokens.compactControlHeight,
    decoration: BoxDecoration(
      color: background,
      borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
    ),
    child: Row(mainAxisSize: MainAxisSize.min, children: children),
  );
}

/// The notice under the toolbar for a call that is not up yet or has just ended:
/// who is calling and the buttons to answer, that the call is being placed, or
/// how it ended. A call in progress has none: the toolbar and the badge say it.
///
/// In a session of several people it also says when the computer muted this
/// side, and a call that others are in is left rather than hung up.
class VoiceNotice extends StatelessWidget {
  const VoiceNotice({
    super.key,
    required this.live,
    required this.peerName,
    this.onDone,
    this.collaboration,
  });

  final VoiceLive live;
  final String peerName;
  final VoidCallback? onDone;

  /// The people of the session; null where there is no collaboration.
  final CollaborationLive? collaboration;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([live, collaboration]),
    builder: (context, _) {
      final group = collaboration?.multi ?? false;
      Widget? card;
      if (live.noticeShown) {
        final end = live.end;
        final tone = live.guide == VoiceMicGuide.denied
            ? KdTone.warning
            : end != null
            ? voiceEndTone(end)
            : KdTone.accent;
        final kind = live.guide != null
            ? 'guide-${live.guide!.name}'
            : end != null
            ? 'end-${end.reason.code}'
            : live.phase.name;
        card = SessionNoticeCard(
          key: ValueKey('session-voice-notice-$kind'),
          tone: tone,
          child: VoiceCallBody(
            live: live,
            peerName: peerName,
            leave: group && collaboration!.state.voiceActive,
            onDone: onDone,
          ),
        );
      } else if (group && live.mutedByHost) {
        card = SessionNoticeCard(
          key: const ValueKey('session-voice-notice-muted'),
          tone: KdTone.accent,
          child: _MutedByHostBody(live: live, onDone: onDone),
        );
      }
      return SessionNoticeSwitcher(child: card);
    },
  );
}

/// The line that the computer muted this side's microphone, with the way to
/// unmute. Calm rather than alarming: somebody there may have a reason.
class _MutedByHostBody extends StatelessWidget {
  const _MutedByHostBody({required this.live, this.onDone});

  final VoiceLive live;
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    return Semantics(
      container: true,
      liveRegion: true,
      label: l.voiceGroupMutedByLocal,
      child: Row(
        children: [
          Icon(Icons.mic_off_rounded, size: 20, color: t.accent),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              l.voiceGroupMutedByLocal,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelLarge!.copyWith(color: t.textPrimary),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            key: const ValueKey('voice-muted-unmute'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 14),
            ),
            onPressed: live.working
                ? null
                : () {
                    unawaited(runVoiceAction(context, live, live.toggleMute));
                    onDone?.call();
                  },
            child: Text(l.voiceGroupUnmute),
          ),
        ],
      ),
    );
  }
}

/// The badge in the corner of the picture while a call is on, with how long it
/// has lasted and who is muted. It is there also while the toolbar is tucked
/// away.
class VoiceBadge extends StatelessWidget {
  const VoiceBadge({super.key, required this.live});

  final VoiceLive live;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Tooltip(
      message: l.voiceBadgeTip,
      child: SecondTicker(
        builder: (context, now) {
          final parts = [
            l.voiceBadge(formatElapsed(live.elapsed(now))),
            if (live.localMuted) l.voiceBadgeYouMuted,
            if (live.peerMuted) l.voiceBadgePeerMuted,
          ];
          return KdStatusPill(
            key: const ValueKey('session-voice-badge'),
            label: parts.join(l.voiceBadgeSeparator),
            tone: KdTone.success,
            icon: live.localMuted ? Icons.mic_off_rounded : Icons.mic_rounded,
          );
        },
      ),
    );
  }
}
