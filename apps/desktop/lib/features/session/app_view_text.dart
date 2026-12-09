import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';
import 'session_app_view.dart';

/// Why a remote app is not possible or did not work, in a few words that follow
/// a colon, for the `app_view_*` code the other computer answered with.
String appViewReasonText(AppLocalizations l, String? code) => switch (code) {
  'app_view_unsupported' => l.sessionAppWhyUnsupported,
  'app_view_disabled' => l.sessionAppWhyDisabled,
  'app_view_view_denied' => l.sessionAppWhyViewDenied,
  'app_view_input_denied' => l.sessionAppWhyInputDenied,
  'app_view_screen_recording_denied' => l.sessionAppWhyScreenRecording,
  'app_view_accessibility_denied' => l.sessionAppWhyAccessibility,
  'app_view_occupied' => l.sessionAppWhyOccupied,
  'app_view_control_required' || KdErrorCode.controlRequired => l.sessionAppWhyControl,
  'app_view_invalid_size' => l.sessionAppWhySize,
  'app_view_app_not_found' => l.sessionAppWhyAppNotFound,
  'app_view_launch_failed' => l.sessionAppWhyLaunch,
  'app_view_no_window' => l.sessionAppWhyNoWindow,
  'app_view_window_busy' => l.sessionAppWhyBusy,
  'app_view_creation_failed' => l.sessionAppWhyCreation,
  'app_view_move_failed' => l.sessionAppWhyMove,
  'app_view_capture_failed' => l.sessionAppWhyCapture,
  'app_view_not_active' => l.sessionAppWhyNotActive,
  _ => l.sessionMatchWhyOther,
};

/// The reminder of the other computer, in a sentence for the window of the app.
/// It names who the reminder is about (the owner of the window that took the
/// click or is up in front, never the app of the window itself), and without a
/// name says it without one.
String appViewNoticeText(AppLocalizations l, AppViewNotice notice) {
  final name = notice.subject;
  return switch (notice.kind) {
    AppViewNoticeKind.inputBlocked =>
      name == null ? l.appViewNoticeInputBlocked : l.appViewNoticeInputBlockedBy(name),
    AppViewNoticeKind.foregroundChanged =>
      name == null ? l.appViewNoticeForegroundUnknown : l.appViewNoticeForeground(name),
    AppViewNoticeKind.systemWindow =>
      name == null ? l.appViewNoticeSystemUnknown : l.appViewNoticeSystem(name),
  };
}

/// What happened to a remote app that ended without the user's doing. [who] is
/// the name of the participant that took it over, where the roster knows them.
String appViewEndText(AppLocalizations l, AppViewEnd end, {String? who}) => switch (end.reason) {
  AppViewEndReason.appExited => l.appViewEndedAppExited(end.appName),
  AppViewEndReason.takenOver =>
    who == null ? l.appViewEndedTakenOverUnknown : l.appViewEndedTakenOver(who),
  AppViewEndReason.hostEnded => l.appViewEndedHost,
  AppViewEndReason.disconnected => l.appViewEndedDisconnected,
  AppViewEndReason.requested => l.appViewEndedHost,
  AppViewEndReason.failed =>
    end.failureCode == null
        ? l.appViewEndedFailed
        : l.appViewEndedBecause(appViewReasonText(l, end.failureCode)),
};

/// Why a notice in a toast is worth a message: what went wrong outside the
/// window, in one sentence.
String appViewEventText(
  AppLocalizations l,
  AppViewEvent event, {
  String? who,
  String? device,
}) => switch (event.kind) {
  AppViewEventKind.resizeFailed => l.appViewResizeFailed(appViewReasonText(l, event.code)),
  AppViewEventKind.endFailed => l.appViewEndFailed(appViewReasonText(l, event.code)),
  AppViewEventKind.keyMappingFailed => l.appViewKeyMappingFailed(
    appViewReasonText(l, event.code),
  ),
  AppViewEventKind.ended => appViewEndText(l, event.end!, who: who),
  AppViewEventKind.opening => l.appViewOpening(event.name ?? '', device ?? ''),
  AppViewEventKind.openFailed => l.appViewStartFailedBecause(
    event.name ?? '',
    appViewReasonText(l, event.code),
  ),
};

/// Why the remote app cannot be used now, for the code the other computer
/// reported ([AppViewState.unavailableCode]): the sentence of the menu.
String appViewUnavailableText(AppLocalizations l, String? code) =>
    l.sessionMatchUnavailable(appViewReasonText(l, code));
