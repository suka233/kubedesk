import 'dart:async';

import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';
import 'remote_app_controller.dart';

/// Why an application cannot be opened or something did not work with it, in a few words that
/// follow a colon.
String remoteAppReason(AppLocalizations l, Object? error) =>
    switch (error is KdError ? error.code : error) {
      'app_view_unsupported' => l.remoteAppWhyUnsupported,
      'app_view_disabled' => l.remoteAppWhyDisabled,
      'app_view_view_denied' => l.remoteAppWhyViewDenied,
      'app_view_input_denied' => l.remoteAppWhyInputDenied,
      'app_view_screen_recording_denied' => l.remoteAppWhyScreenRecording,
      'app_view_accessibility_denied' => l.remoteAppWhyAccessibility,
      'app_view_occupied' => l.remoteAppWhyOccupied,
      'app_view_control_required' || KdErrorCode.controlRequired => l.remoteAppWhyControl,
      'app_view_app_not_found' => l.remoteAppWhyAppNotFound,
      'app_view_launch_failed' => l.remoteAppWhyLaunch,
      'app_view_no_window' => l.remoteAppWhyNoWindow,
      'app_view_window_not_found' => l.remoteAppWhyWindowGone,
      'app_view_window_busy' => l.remoteAppWhyBusy,
      'app_view_creation_failed' => l.remoteAppWhyCreation,
      'app_view_move_failed' => l.remoteAppWhyMove,
      'app_view_capture_failed' => l.remoteAppWhyCapture,
      'app_view_not_active' => l.remoteAppWhyNotActive,
      KdErrorCode.permissionDenied => l.remoteAppWhyNotAllowed,
      TimeoutException() => l.remoteAppWhyTimeout,
      _ => l.remoteAppWhyOther,
    };

/// A reminder of the other computer, naming who it is about where that is known.
String remoteAppNotice(AppLocalizations l, AppViewNotice notice) {
  final name = notice.subject;
  return switch (notice.kind) {
    AppViewNoticeKind.inputBlocked =>
      name == null ? l.remoteAppNoticeBlocked : l.remoteAppNoticeBlockedBy(name),
    AppViewNoticeKind.foregroundChanged =>
      name == null ? l.remoteAppNoticeForegroundUnknown : l.remoteAppNoticeForeground(name),
    AppViewNoticeKind.systemWindow =>
      name == null ? l.remoteAppNoticeSystemUnknown : l.remoteAppNoticeSystem(name),
  };
}

/// What happened to an application that went away or did not open. [who] has the screen for
/// applications now, where that is known.
String remoteAppEnded(AppLocalizations l, RemoteAppEnd end, {String? who}) => switch (end.reason) {
  null => l.remoteAppOpenFailed(
    end.app,
    who == null ? remoteAppReason(l, end.error) : l.remoteAppsOccupied(who),
  ),
  AppViewEndReason.appExited => l.remoteAppEndedExited(end.app),
  AppViewEndReason.takenOver =>
    who == null ? l.remoteAppEndedTakenOverUnknown : l.remoteAppEndedTakenOver(who),
  AppViewEndReason.disconnected => l.remoteAppEndedDisconnected,
  AppViewEndReason.requested || AppViewEndReason.hostEnded => l.remoteAppEndedHost,
  AppViewEndReason.failed => l.remoteAppEndedFailed(remoteAppReason(l, end.error)),
};
