import 'dart:async';

import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../collaboration/participant_avatar.dart';
import '../collaboration/participant_style.dart';
import '../collaboration/voice_marks.dart';
import '../voice/voice_live.dart';
import '../voice/voice_widgets.dart' show VoiceMicGuideRow;
import 'host_collaboration.dart';
import 'host_voice.dart';

/// The people of one desktop who are in its voice call: the person at this
/// computer, if they are in it, and the controllers.
class HostVoiceRoster {
  HostVoiceRoster(CollaborationState state)
    : person = state.byId(0),
      remotes = [
        for (final p in state.participants)
          if (p.kind != CollaborationParticipantKind.local && p.inVoice) p,
      ];

  /// The person at this computer, whether or not they are in the call; null
  /// while the roster does not list them.
  final CollaborationParticipant? person;

  /// The controllers in the call, in the order they came.
  final List<CollaborationParticipant> remotes;

  /// The person at this computer is in the call.
  bool get localIn => person?.inVoice ?? false;

  /// How many people are in the call.
  int get count => remotes.length + (localIn ? 1 : 0);

  /// Somebody is talking right now.
  bool get anyoneTalking => remotes.any((p) => p.talking) || (person?.talking ?? false);
}

/// Which desktops tell their voice call in a box of its own, and which sessions
/// that box takes over from the one-to-one call notes.
///
/// A desktop gets the box while its call is on and either several controllers
/// are connected, or the one controller has no call note to tell it with. While
/// the call rings on this computer the box waits: the note with the buttons to
/// answer it comes first.
class HostVoiceZones {
  const HostVoiceZones._(this.desktops);

  /// The zones of [collaboration]'s desktops, given the calls in [voice].
  factory HostVoiceZones.of(HostCollaboration? collaboration, HostVoice? voice) =>
      HostVoiceZones._([
        for (final desktop in collaboration?.desktops ?? const <HostCollaborationDesktop>[])
          if (_tells(desktop, voice)) desktop,
      ]);

  /// The desktops that have the box, in the order they are reported.
  final List<HostCollaborationDesktop> desktops;

  /// The desktop the small window tells about.
  HostCollaborationDesktop? get first => desktops.firstOrNull;

  /// The box tells about the call of [sessionId]'s controller: its one-to-one
  /// note and call button give way.
  bool covers(String sessionId) => desktops.any((d) => d.sessions.containsValue(sessionId));

  /// The call of [sessionId] has a note to show: something is going on that the
  /// box does not tell, or it is a one-to-one call.
  bool noteShown(VoiceLive live, String sessionId) =>
      live.noticeShown || (live.active && !covers(sessionId));

  static bool _tells(HostCollaborationDesktop desktop, HostVoice? voice) {
    final state = desktop.state;
    final controllers = state.connectedCount;
    if (!state.supported || !state.voiceActive || controllers == 0) return false;
    final lives = [
      for (final id in desktop.sessions.values) ?voice?.liveIfAny(id),
    ];
    if (lives.any((live) => live.ringingIn)) return false;
    if (controllers > 1) return true;
    final id = desktop.sessions[state.connected.first.id];
    final live = id == null ? null : voice?.liveIfAny(id);
    return live == null || !(live.noticeShown || live.active);
  }
}

String _statusText(AppLocalizations l, CollaborationParticipant person) {
  if (person.talking) return l.hostVoiceGroupTalking;
  return person.voiceMuted ? l.hostVoiceGroupMuted : l.hostVoiceGroupInCall;
}

/// Runs an action on the voice call; the person is told when it did not work.
Future<void> _act(BuildContext context, Future<bool> Function() action) async {
  final ok = await action();
  if (!ok && context.mounted) showKdToast(context, context.l10n.hostCollabActionFailed);
}

/// The title of the voice box: the microphone, "Voice", how many are in the call,
/// and a wave in a place of its own while somebody talks.
class _VoiceTitle extends StatelessWidget {
  const _VoiceTitle({required this.roster});

  final HostVoiceRoster roster;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final count = l.hostVoiceGroupCount(roster.count);
    return Semantics(
      container: true,
      header: true,
      label: l.hostVoiceGroupLabel(count),
      child: ExcludeSemantics(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.mic_rounded, size: 16, color: t.success),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                l.hostVoiceGroupTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.labelLarge!.copyWith(color: t.textPrimary),
              ),
            ),
            const SizedBox(width: 8),
            Container(
              key: const ValueKey('host-voice-count'),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: t.textPrimary.withValues(alpha: 0.07),
                borderRadius: BorderRadius.circular(99),
              ),
              child: Text(
                count,
                maxLines: 1,
                style: text.labelSmall!.copyWith(
                  color: t.textSecondary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 6),
            // Reserved, so that the title does not move when somebody starts talking.
            SizedBox(
              width: 16,
              height: 16,
              child: roster.anyoneTalking
                  ? const Center(child: VoiceWave(active: true, size: 14))
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}

/// Mute switch and Leave button of the person at this computer, while they are
/// in the call.
class _LocalControls extends StatelessWidget {
  const _LocalControls({required this.collaboration, required this.desktop, required this.person});

  final HostCollaboration collaboration;
  final HostCollaborationDesktop desktop;
  final CollaborationParticipant person;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final muted = person.voiceMuted;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        KdIconButton(
          key: const ValueKey('host-voice-local-mute'),
          icon: muted ? Icons.mic_off_rounded : Icons.mic_rounded,
          tooltip: muted ? l.voiceUnmute : l.voiceMute,
          selected: muted,
          size: 28,
          iconSize: 16,
          onPressed: () => unawaited(
            _act(context, () => collaboration.setLocalVoiceMuted(desktop.id, !muted)),
          ),
        ),
        const SizedBox(width: 2),
        KdIconButton(
          key: const ValueKey('host-voice-local-leave'),
          icon: Icons.call_end_rounded,
          tooltip: l.hostVoiceGroupLeave,
          tone: KdTone.danger,
          size: 28,
          iconSize: 16,
          onPressed: () =>
              unawaited(_act(context, () => collaboration.leaveLocalVoice(desktop.id))),
        ),
      ],
    );
  }
}

/// What to tell when this computer could not join the call: that it has ended, or
/// that the audio devices are not there; anything else is told as a call that did
/// not work. A refused microphone is no error: the question about it is up.
String hostVoiceJoinErrorText(AppLocalizations l, Object error) {
  if (error is KdError) {
    switch (error.code) {
      case KdErrorCode.noActiveGroupVoice:
        return l.hostVoiceGroupJoinEnded;
      case 'unavailable':
        return l.hostVoiceGroupJoinUnavailable;
    }
  }
  return l.voiceErrGeneric;
}

/// Runs a step of joining the call; what goes wrong is told in a toast.
Future<void> _join(BuildContext context, Future<bool> Function() step) async {
  try {
    await step();
  } on Object catch (error) {
    if (context.mounted) showKdToast(context, hostVoiceJoinErrorText(context.l10n, error));
  }
}

/// Puts this computer into the call that is already going, using its own audio
/// devices. What goes wrong is told in a toast.
class _JoinButton extends StatelessWidget {
  const _JoinButton({required this.collaboration, required this.desktop, this.explain = false});

  final HostCollaboration collaboration;
  final HostCollaborationDesktop desktop;

  /// The tooltip also says why there is a button: for the small window, which
  /// has no room for the sentence.
  final bool explain;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final label = l.hostVoiceGroupJoinLabel;
    final enabled = !collaboration.joining(desktop.id) && collaboration.guideOf(desktop.id) == null;
    void join() => unawaited(_join(context, () => collaboration.joinLocalVoice(desktop.id)));
    return Tooltip(
      message: explain ? '$label\n${l.hostVoiceGroupLocalOut}' : label,
      child: Semantics(
        button: true,
        label: label,
        enabled: enabled,
        onTap: enabled ? join : null,
        excludeSemantics: true,
        child: FilledButton.tonal(
          key: const ValueKey('host-voice-join'),
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 28),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            visualDensity: VisualDensity.compact,
          ),
          onPressed: enabled ? join : null,
          child: Text(l.hostVoiceGroupJoin),
        ),
      ),
    );
  }
}

/// The question about the microphone that comes before this computer joins: why
/// it is needed, with Continue, which lets the system ask; or that it is refused,
/// with the way to the settings. It has a height of its own, so that the window
/// around it can be sized by [HostVoiceGroupZone.guideHeight].
class _JoinGuide extends StatelessWidget {
  const _JoinGuide({required this.collaboration, required this.desktop, required this.guide});

  final HostCollaboration collaboration;
  final HostCollaborationDesktop desktop;
  final VoiceMicGuide guide;

  @override
  Widget build(BuildContext context) => SizedBox(
    key: const ValueKey('host-voice-guide'),
    height: HostVoiceGroupZone.guideHeight,
    child: Align(
      alignment: Alignment.center,
      child: VoiceMicGuideRow(
        guide: guide,
        dense: true,
        onDismiss: () => collaboration.dismissJoinGuide(desktop.id),
        onContinue: () =>
            unawaited(_join(context, () => collaboration.continueJoinGuide(desktop.id))),
      ),
    ),
  );
}

/// One person of the voice call: picture (with its ring while they talk and its
/// microphone while they are muted), name, what they are doing, and [actions].
class _MemberRow extends StatelessWidget {
  const _MemberRow({required this.person, required this.actions});

  final CollaborationParticipant person;
  final Widget? actions;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final name = participantName(l, person);
    final status = _statusText(l, person);
    return SizedBox(
      key: ValueKey('host-voice-row-${person.id}'),
      height: HostVoiceGroupZone.rowHeight,
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              container: true,
              label: l.hostVoiceGroupRowLabel(name, status),
              child: ExcludeSemantics(
                child: Row(
                  children: [
                    SizedBox(
                      width: ParticipantAvatar.extentOf(24),
                      child: ParticipantAvatar(
                        key: ValueKey('host-voice-avatar-${person.id}'),
                        person: person,
                        size: 24,
                        surface: t.surfaceSunken,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.labelLarge!.copyWith(color: t.textPrimary),
                          ),
                          Text(
                            status,
                            key: ValueKey('host-voice-status-${person.id}'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: text.bodySmall!.copyWith(
                              color: person.talking ? t.success : t.textSecondary,
                              fontWeight: person.talking ? FontWeight.w600 : null,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (actions != null) ...[const SizedBox(width: 6), actions!],
        ],
      ),
    );
  }
}

/// The line that stands in for this computer while it is not in the call: the
/// controllers talk, this computer is not part of it, with the button to join.
class _LocalOutRow extends StatelessWidget {
  const _LocalOutRow({required this.collaboration, required this.desktop, required this.person});

  final HostCollaboration collaboration;
  final HostCollaborationDesktop desktop;
  final CollaborationParticipant? person;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final person = this.person;
    if (collaboration.guideOf(desktop.id) case final guide?) {
      return _JoinGuide(collaboration: collaboration, desktop: desktop, guide: guide);
    }
    return SizedBox(
      key: const ValueKey('host-voice-local-out'),
      height: HostVoiceGroupZone.outHeight,
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              container: true,
              label: l.hostVoiceGroupLocalOut,
              child: ExcludeSemantics(
                child: Row(
                  children: [
                    SizedBox(
                      width: ParticipantAvatar.extentOf(24),
                      child: person == null
                          ? Icon(Icons.computer_rounded, size: 20, color: t.textSecondary)
                          : ParticipantAvatar(person: person, size: 24, surface: t.surfaceSunken),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        l.hostVoiceGroupLocalOut,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(
                          context,
                        ).textTheme.bodySmall!.copyWith(color: t.textPrimary),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          _JoinButton(collaboration: collaboration, desktop: desktop),
        ],
      ),
    );
  }
}

/// The voice call of a desktop with several controllers, as the person at the
/// controlled computer sees it: who is in it, who talks, who is muted, with a
/// button to mute a controller and the switches of this computer's own part. While
/// this computer is not in the call it says so, with a button to join.
///
/// Every row has a fixed height, so that the window around it can be sized by
/// [heightOf].
class HostVoiceGroupZone extends StatelessWidget {
  const HostVoiceGroupZone({
    super.key,
    required this.collaboration,
    required this.desktop,
    this.maxRows,
  });

  final HostCollaboration collaboration;
  final HostCollaborationDesktop desktop;

  /// How many people are listed at most, this computer's line among them; the
  /// rest are counted in a last line. Null lists everybody.
  final int? maxRows;

  static const double rowHeight = 40;
  static const double outHeight = 56;

  /// The height of the question about the microphone, which takes the place of
  /// the line that says this computer is out of the call.
  static const double guideHeight = 136;
  static const double titleHeight = 32;
  static const double moreHeight = 24;
  static const double _padding = 6;
  static const double _border = 1;

  /// The most people the small window lists.
  static const int panelRows = 4;

  /// The height of the box for [desktop] when it lists at most [maxRows], with
  /// the question about the microphone in it when [guided].
  static double heightOf(HostCollaborationDesktop desktop, {int? maxRows, bool guided = false}) {
    final roster = HostVoiceRoster(desktop.state);
    final shown = _remotesShown(roster, maxRows);
    final hidden = roster.remotes.length - shown;
    return 2 * _border +
        2 * _padding +
        titleHeight +
        (roster.localIn ? rowHeight : (guided ? guideHeight : outHeight)) +
        shown * rowHeight +
        (hidden > 0 ? moreHeight : 0);
  }

  static int _remotesShown(HostVoiceRoster roster, int? maxRows) =>
      maxRows == null ? roster.remotes.length : roster.remotes.length.clamp(0, maxRows - 1);

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final t = context.kd;
    final text = Theme.of(context).textTheme;
    final roster = HostVoiceRoster(desktop.state);
    final shown = _remotesShown(roster, maxRows);
    final hidden = roster.remotes.length - shown;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: _padding),
      decoration: BoxDecoration(
        color: t.surfaceSunken,
        borderRadius: BorderRadius.circular(KdTokens.rControl),
        border: Border.all(color: t.outline, width: _border),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: titleHeight,
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: _VoiceTitle(roster: roster),
            ),
          ),
          if (roster.localIn)
            _MemberRow(
              person: roster.person!,
              actions: _LocalControls(
                collaboration: collaboration,
                desktop: desktop,
                person: roster.person!,
              ),
            )
          else
            _LocalOutRow(collaboration: collaboration, desktop: desktop, person: roster.person),
          for (final person in roster.remotes.take(shown))
            _MemberRow(
              person: person,
              actions: _MuteButton(collaboration: collaboration, desktop: desktop, person: person),
            ),
          if (hidden > 0)
            SizedBox(
              key: const ValueKey('host-voice-more'),
              height: moreHeight,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Padding(
                  padding: EdgeInsetsDirectional.only(start: ParticipantAvatar.extentOf(24) + 10),
                  child: Text(
                    l.hostVoiceGroupMore(hidden),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall!.copyWith(color: t.textSecondary),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Turns off the microphone of one controller. It shows the microphone as it is
/// now, as the rows of the call do: open while they can be heard, struck through
/// and grey once they are muted, when it says they can turn it on again
/// themselves.
class _MuteButton extends StatelessWidget {
  const _MuteButton({required this.collaboration, required this.desktop, required this.person});

  final HostCollaboration collaboration;
  final HostCollaborationDesktop desktop;
  final CollaborationParticipant person;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final name = participantName(l, person);
    final muted = person.voiceMuted;
    return KdIconButton(
      key: ValueKey('host-voice-mute-${person.id}'),
      icon: muted ? Icons.mic_off_rounded : Icons.mic_rounded,
      tooltip: muted ? l.hostVoiceGroupAlreadyMuted(name) : l.hostVoiceGroupMuteSomeone(name),
      size: 28,
      iconSize: 16,
      onPressed: muted
          ? null
          : () => unawaited(_act(context, () => collaboration.muteVoice(desktop.id, person.id))),
    );
  }
}

/// The voice call in one line, for the slim bar: the title with how many are in
/// it, and this computer's switches or the button to join. Who is in it is told
/// in the expanded window.
class HostVoiceGroupBar extends StatelessWidget {
  const HostVoiceGroupBar({super.key, required this.collaboration, required this.desktop});

  final HostCollaboration collaboration;
  final HostCollaborationDesktop desktop;

  /// The height of the line.
  static const double height = 32;

  /// The height of the bar with the question about the microphone under its line.
  static const double guidedHeight = height + HostVoiceGroupZone.guideHeight;

  @override
  Widget build(BuildContext context) {
    final roster = HostVoiceRoster(desktop.state);
    final guide = collaboration.guideOf(desktop.id);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: height,
          child: Row(
            children: [
              Expanded(
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: _VoiceTitle(roster: roster),
                ),
              ),
              if (roster.localIn)
                // The bar has no line for this computer: its buttons say whose they are.
                Semantics(
                  container: true,
                  label: context.l10n.hostVoiceGroupLocalIn,
                  child: _LocalControls(
                    collaboration: collaboration,
                    desktop: desktop,
                    person: roster.person!,
                  ),
                )
              else
                _JoinButton(collaboration: collaboration, desktop: desktop, explain: true),
            ],
          ),
        ),
        if (guide != null && !roster.localIn)
          _JoinGuide(collaboration: collaboration, desktop: desktop, guide: guide),
      ],
    );
  }
}
