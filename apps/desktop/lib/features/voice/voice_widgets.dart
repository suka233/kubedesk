import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../../util/second_clock.dart';
import '../home/home_styles.dart';
import '../host/host_format.dart';
import 'voice_actions.dart';
import 'voice_live.dart';
import 'voice_texts.dart';

/// The mute switch of a call: the microphone icon is struck through while this
/// side is muted.
class VoiceMuteButton extends StatelessWidget {
  const VoiceMuteButton({super.key, required this.live, this.onDone});

  final VoiceLive live;

  /// Called after the switch was used, to give keyboard focus back.
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final muted = live.localMuted;
    return KdIconButton(
      key: const ValueKey('voice-mute'),
      icon: muted ? Icons.mic_off_rounded : Icons.mic_rounded,
      tooltip: muted ? l.voiceUnmute : l.voiceMute,
      selected: muted,
      onPressed: live.working
          ? null
          : () {
              unawaited(runVoiceAction(context, live, live.toggleMute));
              onDone?.call();
            },
    );
  }
}

/// Ends or cancels the call. Red and filled, so it is not mistaken for the
/// mute switch next to it.
class VoiceHangUpButton extends StatelessWidget {
  const VoiceHangUpButton({
    super.key,
    required this.live,
    this.size = 32,
    this.onDone,
    this.leave = false,
    this.soft = false,
  });

  final VoiceLive live;
  final double size;
  final VoidCallback? onDone;

  /// Tinted instead of filled, for a place that is already full of colour.
  final bool soft;

  /// The call is one of several people: this side leaves it and the others go
  /// on, which the label says.
  final bool leave;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final label = leave
        ? l.voiceGroupLeave
        : live.ringingOut
        ? l.voiceCancelCall
        : l.voiceHangUp;
    final enabled = !live.working;
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        enabled: enabled,
        excludeSemantics: true,
        child: Material(
          color: soft
              ? (enabled ? t.dangerSoft : t.dangerSoft.withValues(alpha: 0.5))
              : (enabled ? t.danger : t.danger.withValues(alpha: 0.45)),
          borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
          child: InkWell(
            key: const ValueKey('voice-hang-up'),
            borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
            onTap: enabled
                ? () {
                    unawaited(runVoiceAction(context, live, live.hangUp));
                    onDone?.call();
                  }
                : null,
            child: SizedBox(
              width: size,
              height: size,
              child: Icon(
                Icons.call_end_rounded,
                size: 18,
                color: soft ? t.danger : (t.isDark ? const Color(0xFF2A0A12) : Colors.white),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The time of a call in the monospaced face, counted by the shared clock.
class VoiceElapsed extends StatelessWidget {
  const VoiceElapsed({super.key, required this.live, this.size = 12.5, this.color});

  final VoiceLive live;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) => SecondTicker(
    builder: (context, now) => Text(
      formatElapsed(live.elapsed(now)),
      key: const ValueKey('voice-elapsed'),
      style: monoStyle(context, size: size, weight: FontWeight.w500, color: color),
    ),
  );
}

/// The call of one session as a line with its buttons: calling, ringing,
/// connecting, in progress, or how it ended. Idle it is nothing. The same line
/// serves the notice over a controller's picture and the control panel of a
/// host.
class VoiceCallBody extends StatelessWidget {
  const VoiceCallBody({
    super.key,
    required this.live,
    required this.peerName,
    this.dense = false,
    this.leave = false,
    this.onAnswered,
    this.onDone,
  });

  final VoiceLive live;

  /// For a box of a fixed height: no explaining line under the title.
  final bool dense;

  /// A call that is joined rather than placed: its way out is leaving it.
  final bool leave;

  /// The other side, as a person would name it.
  final String peerName;

  /// Called once an incoming call was answered.
  final VoidCallback? onAnswered;

  /// Called after any button was used, to give keyboard focus back.
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final end = live.end;

    Widget row({
      int? titleLines,
      required Widget leading,
      required String title,
      Widget? subtitle,
      required List<Widget> actions,
      required String semantics,
    }) => Semantics(
      container: true,
      liveRegion: true,
      label: semantics,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(width: 20, height: 20, child: Center(child: leading)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  maxLines: titleLines ?? (dense ? 1 : 2),
                  overflow: TextOverflow.ellipsis,
                  style: text.labelLarge!.copyWith(color: t.textPrimary),
                ),
                ?subtitle,
              ],
            ),
          ),
          if (actions.isNotEmpty) ...[
            const SizedBox(width: 8),
            for (var i = 0; i < actions.length; i++) ...[
              if (i > 0) const SizedBox(width: 6),
              actions[i],
            ],
          ],
        ],
      ),
    );

    Widget hint(String value, {Color? color}) => Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Text(
        value,
        maxLines: dense ? 1 : 3,
        overflow: TextOverflow.ellipsis,
        style: text.bodySmall!.copyWith(color: color ?? t.textSecondary, fontSize: 12),
      ),
    );

    Widget spinner(Color color) => SizedBox(
      width: 18,
      height: 18,
      child: CircularProgressIndicator(strokeWidth: 2.2, color: color),
    );

    if (live.guide case final guide?) {
      return VoiceMicGuideRow(
        guide: guide,
        dense: dense,
        onDismiss: live.dismissGuide,
        onContinue: () => unawaited(runVoiceAction(context, live, live.continueGuide)),
      );
    }
    if (live.ringingIn) {
      final title = l.voiceIncoming(peerName);
      return row(
        semantics: title,
        leading: Icon(Icons.ring_volume_rounded, size: 20, color: t.accent),
        title: title,
        subtitle: SecondTicker(
          builder: (context, now) {
            final left = live.ringSecondsLeft(now);
            if (left > 0) return hint(l.voiceIncomingCountdown(left));
            return dense ? const SizedBox.shrink() : hint(l.voiceIncomingHint);
          },
        ),
        actions: dense
            ? [
                _CallAction(
                  key: const ValueKey('voice-decline'),
                  icon: Icons.call_end_rounded,
                  label: l.voiceDecline,
                  color: t.danger,
                  onPressed: live.working
                      ? null
                      : () {
                          unawaited(runVoiceAction(context, live, live.reject));
                          onDone?.call();
                        },
                ),
                _CallAction(
                  key: const ValueKey('voice-answer'),
                  icon: Icons.call_rounded,
                  label: l.voiceAnswer,
                  color: t.success,
                  onPressed: live.working
                      ? null
                      : () async {
                          final answered = await answerVoiceCall(context, live);
                          if (answered) onAnswered?.call();
                          onDone?.call();
                        },
                ),
              ]
            : [
                OutlinedButton(
                  key: const ValueKey('voice-decline'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  onPressed: live.working
                      ? null
                      : () {
                          unawaited(runVoiceAction(context, live, live.reject));
                          onDone?.call();
                        },
                  child: Text(l.voiceDecline),
                ),
                FilledButton(
                  key: const ValueKey('voice-answer'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    backgroundColor: t.success,
                    foregroundColor: t.isDark ? const Color(0xFF06241A) : Colors.white,
                  ),
                  onPressed: live.working
                      ? null
                      : () async {
                          final answered = await answerVoiceCall(context, live);
                          if (answered) onAnswered?.call();
                          onDone?.call();
                        },
                  child: Text(l.voiceAnswer),
                ),
              ],
      );
    }
    if (live.ringingOut) {
      final title = l.voiceCalling(peerName);
      return row(
        semantics: title,
        leading: spinner(t.accent),
        title: title,
        subtitle: dense ? null : hint(l.voiceCallingHint),
        actions: [VoiceHangUpButton(live: live, onDone: onDone, leave: leave)],
      );
    }
    if (live.connecting) {
      return row(
        semantics: l.voiceConnecting,
        leading: spinner(t.accent),
        title: l.voiceConnecting,
        actions: [VoiceHangUpButton(live: live, onDone: onDone, leave: leave)],
      );
    }
    if (live.active) {
      final title = l.voiceInCallWith(peerName);
      final note = live.localMuted
          ? l.voiceNoteYouMuted
          : live.peerMuted
          ? l.voiceNotePeerMuted
          : null;
      return row(
        semantics: title,
        leading: const KdStatusDot(tone: KdTone.success, pulse: true, size: 9),
        title: title,
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Row(
            children: [
              VoiceElapsed(live: live, color: t.textSecondary),
              if (note != null) ...[
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    note,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall!.copyWith(color: t.warning, fontSize: 12),
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          VoiceMuteButton(live: live, onDone: onDone),
          VoiceHangUpButton(live: live, onDone: onDone),
        ],
      );
    }
    if (end != null) {
      final tone = voiceEndTone(end);
      final message = voiceEndText(l, end);
      return row(
        titleLines: dense ? 3 : 4,
        semantics: message,
        leading: Icon(voiceEndIcon(end), size: 20, color: tone.foreground(t)),
        title: message,
        actions: [
          if (voiceEndNeedsSettings(end))
            TextButton(
              key: const ValueKey('voice-end-open-settings'),
              onPressed: () => unawaited(openMicrophoneSettingsWithNotice(context)),
              child: Text(l.voiceMicOpenSettings),
            ),
          KdIconButton(
            key: const ValueKey('voice-end-dismiss'),
            icon: Icons.close_rounded,
            tooltip: l.actionClose,
            onPressed: live.dismissEnd,
          ),
        ],
      );
    }
    return const SizedBox.shrink();
  }
}

/// A small filled button with an icon only, for a box that has no room for words:
/// the label is in its tooltip and its semantics.
class _CallAction extends StatelessWidget {
  const _CallAction({
    super.key,
    required this.icon,
    required this.label,
    required this.color,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final t = context.kd;
    final enabled = onPressed != null;
    return Tooltip(
      message: label,
      child: Semantics(
        button: true,
        label: label,
        enabled: enabled,
        excludeSemantics: true,
        child: Material(
          color: enabled ? color : color.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
          child: InkWell(
            borderRadius: BorderRadius.circular(KdTokens.rSmall + 2),
            onTap: onPressed,
            child: SizedBox(
              width: 32,
              height: 32,
              child: Icon(
                icon,
                size: 18,
                color: t.isDark ? const Color(0xFF06241A) : Colors.white,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The question about the microphone that comes before a call: why it is needed,
/// with Continue, which lets the system ask; or that it is refused, with the way
/// to the settings. In a box of its own width, the words below the title.
class VoiceMicGuideRow extends StatelessWidget {
  const VoiceMicGuideRow({
    super.key,
    required this.guide,
    required this.onDismiss,
    required this.onContinue,
    this.dense = false,
  });

  final VoiceMicGuide guide;

  /// Puts the question away: "Not now", or "Close" once the microphone is refused.
  final VoidCallback onDismiss;

  /// Lets the system ask, after the reason was told.
  final VoidCallback onContinue;

  /// For a box of a fixed height: the words are held to fewer lines.
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final explain = guide == VoiceMicGuide.explain;
    final title = explain ? l.voiceMicExplainTitle : l.voiceMicDeniedTitle;
    final body = explain
        ? l.voiceMicExplainBody
        : switch (defaultTargetPlatform) {
            TargetPlatform.macOS => l.voiceMicDeniedBodyMac,
            TargetPlatform.windows => l.voiceMicDeniedBodyWindows,
            _ => l.voiceMicDeniedBodyOther,
          };
    final color = explain ? t.accent : t.warning;
    return Semantics(
      container: true,
      liveRegion: true,
      label: title,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                explain ? Icons.mic_none_rounded : Icons.mic_off_rounded,
                size: 20,
                color: color,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  maxLines: dense ? 1 : 2,
                  overflow: TextOverflow.ellipsis,
                  style: text.labelLarge!.copyWith(color: t.textPrimary),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 30, top: 4),
            child: Text(
              body,
              maxLines: dense ? 4 : 6,
              overflow: TextOverflow.ellipsis,
              style: text.bodySmall!.copyWith(color: t.textSecondary, fontSize: 12),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            runSpacing: 4,
            children: [
              TextButton(
                key: const ValueKey('voice-mic-dismiss'),
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                onPressed: onDismiss,
                child: Text(explain ? l.voiceMicNotNow : l.actionClose),
              ),
              if (explain)
                FilledButton(
                  key: const ValueKey('voice-mic-continue'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  onPressed: onContinue,
                  child: Text(l.voiceMicContinue),
                )
              else
                FilledButton(
                  key: const ValueKey('voice-mic-open-settings'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  onPressed: () => unawaited(openMicrophoneSettingsWithNotice(context)),
                  child: Text(l.voiceMicOpenSettings),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
