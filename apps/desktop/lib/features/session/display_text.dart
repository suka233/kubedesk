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
/// that follow a colon, for the code the other computer answered with.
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
  _ => l.sessionMatchWhyOther,
};

/// What to tell the user about [notice]: one sentence for a toast.
String matchWindowNoticeText(AppLocalizations l, MatchWindowNotice notice) {
  final reason = matchWindowReasonText(l, notice.code);
  return switch (notice.kind) {
    MatchWindowNoticeKind.startFailed => l.sessionMatchFailedStart(reason),
    MatchWindowNoticeKind.resizeFailed => l.sessionMatchFailedResize(reason),
    MatchWindowNoticeKind.endFailed => l.sessionMatchFailedEnd(reason),
    MatchWindowNoticeKind.hostEnded =>
      notice.code == null ? l.sessionMatchEndedByHost : l.sessionMatchEndedBecause(reason),
  };
}

/// Title of the window that shows [display] of [session]: the computer and the
/// display.
String displayWindowTitle(AppLocalizations l, RemoteSession session, RemoteDisplay display) =>
    l.sessionDisplayWindowTitle(nameOrId(session.peerName, session.peerId), display.name);
