import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import 'voice_live.dart';

/// What a finished call says, in words for the person on this side.
String voiceEndText(AppLocalizations l, VoiceEnd end) => switch (end.reason) {
  VoiceEndReason.peerRejected => l.voiceEndPeerRejected,
  VoiceEndReason.timeout => end.wasIncoming ? l.voiceEndMissed : l.voiceEndNoAnswer,
  VoiceEndReason.peerHungUp => l.voiceEndPeerHungUp,
  VoiceEndReason.busy => l.voiceEndBusy,
  VoiceEndReason.peerMicrophonePermissionDenied => l.voiceEndPeerMic,
  VoiceEndReason.microphonePermissionDenied => l.voiceEndMicDenied,
  VoiceEndReason.revoked => l.voiceEndRevoked,
  VoiceEndReason.unavailable => l.voiceEndUnavailable,
  VoiceEndReason.mediaError => l.voiceEndMedia,
  // These are this side's own doing and are not told; the words are for
  // completeness.
  VoiceEndReason.rejected || VoiceEndReason.hungUp || VoiceEndReason.disconnected => l.voiceInCall,
};

/// How serious a finished call is: a call that nobody picked up is a plain
/// fact, a missing permission needs something done.
KdTone voiceEndTone(VoiceEnd end) => switch (end.reason) {
  VoiceEndReason.peerHungUp => KdTone.neutral,
  VoiceEndReason.peerRejected || VoiceEndReason.timeout || VoiceEndReason.busy => KdTone.warning,
  _ => KdTone.danger,
};

IconData voiceEndIcon(VoiceEnd end) => switch (end.reason) {
  VoiceEndReason.peerHungUp => Icons.call_end_rounded,
  VoiceEndReason.peerRejected => Icons.phone_disabled_rounded,
  VoiceEndReason.timeout =>
    end.wasIncoming ? Icons.phone_missed_rounded : Icons.phone_disabled_rounded,
  VoiceEndReason.busy => Icons.phone_paused_rounded,
  VoiceEndReason.peerMicrophonePermissionDenied ||
  VoiceEndReason.microphonePermissionDenied => Icons.mic_off_rounded,
  _ => Icons.error_outline_rounded,
};

/// The end that is about this computer's microphone: it comes with a way to the
/// system settings.
bool voiceEndNeedsSettings(VoiceEnd end) => end.reason == VoiceEndReason.microphonePermissionDenied;

/// A short sentence for a call that could not be placed or answered.
String voiceErrorText(AppLocalizations l, Object error) {
  if (error is KdError) {
    switch (error.code) {
      case 'permission_denied':
        return l.voiceErrPermission;
      case 'voice_busy':
        return l.voiceErrBusy;
      case 'unavailable':
        return l.voiceErrUnavailable;
    }
  }
  return l.voiceErrGeneric;
}
