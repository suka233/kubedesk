import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../voice/voice_live.dart';
import 'session_assist.dart';
import 'session_elevation.dart';
import 'session_health.dart';
import 'session_input_hint.dart';
import 'session_streams.dart';
import 'session_voice.dart';
import 'session_windows.dart';

/// Status pills in the corner of the picture: view only, what the other side
/// allows, whether its computer can apply input, privacy mode, recording and
/// administrator mode, a voice call while one is on, and which Windows session
/// of the other computer is shown.
class SessionBadges extends StatelessWidget {
  const SessionBadges({
    super.key,
    required this.live,
    this.assist,
    this.health,
    this.elevation,
    this.voice,
    this.voiceInToolbar = false,
    this.windows,
    this.onSwitchWindowsSession,
  });

  final SessionLive live;
  final SessionAssistLive? assist;
  final SessionHealthLive? health;
  final ElevationLive? elevation;
  final VoiceLive? voice;

  /// The toolbar is shown and has the call in it, with how long it has lasted:
  /// the corner does not say it a second time.
  final bool voiceInToolbar;

  /// The Windows sessions of the other computer; null where there is no choice.
  final WindowsSessionsLive? windows;

  /// Opens the list of Windows sessions, for the badge that names the current one.
  final VoidCallback? onSwitchWindowsSession;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      live.viewOnly,
      live.state,
      assist?.state,
      assist?.granted,
      health?.hostInput,
      elevation,
      voice,
      windows,
    ]),
    builder: (context, _) {
      if (!live.connected) return const SizedBox.shrink();
      final l = context.l10n;
      final state = assist?.state.value;
      final canInput = assistAllows(assist, SessionPermission.input);
      final inputIssue = health?.hostInput.value;
      final badges = <Widget>[
        // Which Windows session is on comes first: it says whose desktop this is.
        if (windows != null && windows!.supported && windows!.current != null)
          WindowsSessionBadge(live: windows!, onSwitch: onSwitchWindowsSession),
        if (!canInput)
          Tooltip(
            message: l.sessionHostViewOnlyBadgeTip,
            child: KdStatusPill(
              label: l.sessionAssistHostViewOnlyBadge,
              tone: KdTone.warning,
              icon: Icons.visibility_rounded,
            ),
          )
        else if (live.viewOnly.value)
          KdStatusPill(
            label: l.sessionViewOnlyBadge,
            tone: KdTone.warning,
            icon: Icons.visibility_rounded,
          ),
        // The other computer may not apply what is sent; it is sent all the
        // same, so this sits next to the view-only badge rather than replacing it.
        if (canInput && inputIssue != null && !inputIssue.ok)
          Tooltip(
            message: hostInputExplanation(l, inputIssue.issue).$2,
            child: KdStatusPill(
              label: l.sessionHostInputBadge,
              tone: KdTone.warning,
              icon: hostInputIcon(inputIssue.issue),
            ),
          ),
        if (state != null && state.privacyEnabled)
          Tooltip(
            message: l.sessionAssistPrivacyBadgeTip,
            child: KdStatusPill(
              label: l.sessionAssistPrivacyBadge,
              tone: KdTone.accent,
              icon: Icons.hide_image_rounded,
            ),
          ),
        if (state != null && state.recordingPath != null)
          Tooltip(
            message: state.recordingPath!,
            child: KdStatusPill(label: l.sessionAssistRecordingBadge, tone: KdTone.danger),
          ),
        if (elevation?.administrator ?? false) const ElevationBadge(),
        if (voice != null && voice!.active && !voiceInToolbar) VoiceBadge(live: voice!),
      ];
      if (badges.isEmpty) return const SizedBox.shrink();
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < badges.length; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            badges[i],
          ],
        ],
      );
    },
  );
}
