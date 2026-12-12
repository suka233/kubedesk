import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';
import '../../util/labels.dart';
import 'session_match_window.dart';

/// Says in a few words why a display stopped producing a picture, for the
/// code the session reported.
String displayFailureText(AppLocalizations l, String code) => switch (code) {
  'display_not_found' => l.sessionDisplayFailNotFound,
  'capture_failed' => l.sessionDisplayFailCapture,
  'encode_failed' => l.sessionDisplayFailEncode,
  'decode_failed' => l.sessionDisplayFailDecode,
  'texture_unavailable' => l.sessionDisplayFailTexture,
  _ => l.sessionDisplayFailUnavailable,
};

/// Why a virtual display could not be added or removed, and what to do about
/// it. The one the other computer has switched off says where to switch it on.
String virtualDisplayErrorText(AppLocalizations l, Object error) {
  if (error is KdError) {
    switch (error.code) {
      case 'virtual_display_disabled':
        return l.sessionVirtualErrDisabled;
      case 'virtual_display_unsupported':
        return l.sessionVirtualErrUnsupported;
      case 'virtual_display_permission_denied':
        return l.sessionVirtualErrPermission;
      case 'virtual_display_session_limit':
        return l.sessionVirtualErrSessionLimit;
      case 'virtual_display_host_limit':
        return l.sessionVirtualErrHostLimit;
      case 'virtual_display_invalid_size':
        return l.sessionVirtualErrSize;
      case 'virtual_display_creation_failed':
        return l.sessionVirtualErrCreation;
      case 'virtual_display_not_found':
        return l.sessionVirtualErrNotFound;
    }
  }
  return l.sessionVirtualErrOther;
}

/// Why matching the window is not possible or did not work, in a few words
/// that follow a colon, for the code the other computer answered with. What the
/// user can do about it is part of the words where there is something to do. A
/// code that has no words of its own is given as it is, so that it can be
/// reported.
String matchWindowReasonText(AppLocalizations l, String? code) => switch (code) {
  'virtual_display_disabled' => l.sessionMatchWhyDisabled,
  'virtual_display_unsupported' => l.sessionMatchWhyUnsupported,
  'virtual_display_permission_denied' => l.sessionMatchWhyPermission,
  'virtual_display_session_limit' => l.sessionMatchWhySessionLimit,
  'virtual_display_host_limit' => l.sessionMatchWhyHostLimit,
  'virtual_display_invalid_size' => l.sessionMatchWhySize,
  'virtual_display_creation_failed' => l.sessionMatchWhyCreation,
  'virtual_display_not_found' => l.sessionMatchWhyNotFound,
  'virtual_display_occupied' => l.sessionMatchWhyOccupied,
  'virtual_display_accessibility_denied' => l.sessionMatchWhyAccessibility,
  'virtual_display_move_failed' => l.sessionMatchWhyMove,
  KdErrorCode.controlRequired => l.sessionMatchTakeOverWhyControl,
  KdErrorCode.timeout => l.sessionMatchWhyTimeout,
  KdErrorCode.rateLimited => l.sessionMatchWhyRateLimited,
  null => l.sessionMatchWhyNone,
  _ => l.sessionMatchWhyUnknown(code),
};

/// Why taking the matching over did not work, in a few words that follow a
/// colon: what to do about it where there is something to do.
String matchWindowTakeOverReasonText(AppLocalizations l, String? code) => switch (code) {
  KdErrorCode.controlRequired => l.sessionMatchTakeOverWhyControl,
  'virtual_display_unsupported' || 'unsupported' => l.sessionMatchTakeOverWhyUnsupported,
  'virtual_display_move_failed' => l.sessionMatchTakeOverWhyMove,
  _ => matchWindowReasonText(l, code),
};

/// Matching did not start because somebody else has it: who, and that taking it
/// over needs control where the user does not have it.
String _occupiedText(AppLocalizations l, String? who, bool canTakeOver) {
  final holder = who == null ? l.sessionMatchWhyOccupied : l.sessionMatchOccupiedBy(who);
  return canTakeOver
      ? l.sessionMatchFailedStart(holder)
      : l.sessionMatchFailedStartNeedControl(holder);
}

/// What to tell the user about [notice]: one sentence for a toast. [who] is the
/// name of the participant it is about (who has the matching, or took it over),
/// where the roster knows them; [canTakeOver] says whether the user may take
/// it over, which a notice about somebody else having it adds to.
String matchWindowNoticeText(
  AppLocalizations l,
  MatchWindowNotice notice, {
  String? who,
  bool canTakeOver = true,
}) {
  final reason = matchWindowReasonText(l, notice.code);
  return switch (notice.kind) {
    MatchWindowNoticeKind.startFailed => l.sessionMatchFailedStart(reason),
    MatchWindowNoticeKind.occupied => _occupiedText(l, who, canTakeOver),
    MatchWindowNoticeKind.resizeFailed => l.sessionMatchFailedResize(reason),
    MatchWindowNoticeKind.hostRestored => l.sessionMatchRestoredByHost,
    MatchWindowNoticeKind.hostEnded =>
      notice.code == null ? l.sessionMatchEndedByHost : l.sessionMatchEndedBecause(reason),
    MatchWindowNoticeKind.takenOver =>
      who == null ? l.sessionMatchTakenOverUnknown : l.sessionMatchTakenOver(who),
    MatchWindowNoticeKind.takeOverFailed => l.sessionMatchTakeOverFailed(
      matchWindowTakeOverReasonText(l, notice.code),
    ),
  };
}

/// Title of the window that shows the display called [displayName] of
/// [session]: the computer and the display.
String displayWindowTitle(AppLocalizations l, RemoteSession session, String displayName) =>
    l.sessionDisplayWindowTitle(nameOrId(session.peerName, session.peerId), displayName);
