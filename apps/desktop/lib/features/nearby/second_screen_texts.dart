import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';
import '../connect/connect_errors.dart';
import '../home/home_navigation.dart' show SettingsItem;

/// The picture of a side of the main screen, for the side the second screen has.
KdSide kdSideOf(SecondScreenSide side) => switch (side) {
  SecondScreenSide.left => KdSide.left,
  SecondScreenSide.right => KdSide.right,
  SecondScreenSide.top => KdSide.top,
  SecondScreenSide.bottom => KdSide.bottom,
};

SecondScreenSide secondSideOf(KdSide side) => switch (side) {
  KdSide.left => SecondScreenSide.left,
  KdSide.right => SecondScreenSide.right,
  KdSide.top => SecondScreenSide.top,
  KdSide.bottom => SecondScreenSide.bottom,
};

/// The names of the four sides, for the picker and for the lines that tell where a screen is.
Map<KdSide, String> sideLabels(AppLocalizations l) => {
  KdSide.left: l.secondSideLeft,
  KdSide.right: l.secondSideRight,
  KdSide.top: l.secondSideTop,
  KdSide.bottom: l.secondSideBottom,
};

String sideLabel(AppLocalizations l, SecondScreenSide side) => sideLabels(l)[kdSideOf(side)]!;

/// The placement direction and the display mode reported by the host.
String secondSessionDetail(AppLocalizations l, SecondScreenSession screen) {
  final rate = screen.refreshHz;
  final side = sideLabel(l, screen.side);
  return rate == null || rate <= 0
      ? l.secondSessionSide(side, screen.pixelWidth, screen.pixelHeight)
      : l.secondSessionSideRate(side, screen.pixelWidth, screen.pixelHeight, rate);
}

String secondPhaseLabel(AppLocalizations l, SecondScreenPhase phase) => switch (phase) {
  SecondScreenPhase.connecting => l.secondPhaseConnecting,
  SecondScreenPhase.waitingApproval => l.secondPhaseWaiting,
  SecondScreenPhase.live => l.secondPhaseLive,
  SecondScreenPhase.reconnecting => l.secondPhaseReconnecting,
  SecondScreenPhase.ended => l.secondPhaseEnded,
};

/// How a second screen that was in use came to an end.
String secondEndedText(AppLocalizations l, String? reason) => switch (reason) {
  'local' || 'normal' => l.secondEndedLocal,
  'remote' ||
  KdErrorCode.disconnectedByHost ||
  KdErrorCode.disconnectedByParticipant ||
  KdErrorCode.hostShutdown ||
  KdErrorCode.endedByPolicy => l.secondEndedRemote,
  KdErrorCode.network => l.sessionEndedNetwork,
  _ => l.secondEndedOther,
};

/// What to tell about a second screen that could not be set up.
@immutable
class SecondErrorInfo {
  const SecondErrorInfo({
    required this.icon,
    required this.tone,
    required this.title,
    required this.body,
    this.hint,
    this.retryable = true,
  });

  final IconData icon;
  final KdTone tone;
  final String title;
  final String body;
  final String? hint;
  final bool retryable;
}

/// The message for [error] of a connection made to become a second screen: the six reasons of a
/// second screen, and what any connection can run into (a wrong password, a computer that is not
/// there) in the words that connections use.
SecondErrorInfo describeSecondError(AppLocalizations l, Object error, {required String peer}) {
  final code = error is KdError ? error.code : null;
  switch (code) {
    case KdErrorCode.remoteSession:
      final info = describeHostSupport(l, code);
      return SecondErrorInfo(
        icon: info.icon,
        tone: info.tone,
        title: info.title,
        body: info.body,
        retryable: false,
      );
    case KdErrorCode.secondScreenNoDriver:
      return SecondErrorInfo(
        icon: Icons.memory_rounded,
        tone: KdTone.warning,
        title: l.secondErrorNoDriverTitle,
        body: l.secondErrorNoDriverBody,
        retryable: false,
      );
    case KdErrorCode.secondScreenDisabled:
      return SecondErrorInfo(
        icon: Icons.toggle_off_outlined,
        tone: KdTone.warning,
        title: l.secondErrorDisabledTitle,
        body: l.secondErrorDisabledBody,
      );
    case KdErrorCode.secondScreenPolicyDenied:
      return SecondErrorInfo(
        icon: Icons.policy_outlined,
        tone: KdTone.danger,
        title: l.secondErrorPolicyTitle,
        body: l.secondErrorPolicyBody,
        retryable: false,
      );
    case KdErrorCode.secondScreenBusy:
      return SecondErrorInfo(
        icon: Icons.hourglass_top_rounded,
        tone: KdTone.warning,
        title: l.secondErrorBusyTitle,
        body: l.secondErrorBusyBody,
      );
    case KdErrorCode.castReceiveDisabled:
      return SecondErrorInfo(
        icon: Icons.toggle_off_outlined,
        tone: KdTone.warning,
        title: l.castErrorReceiveDisabledTitle,
        body: l.castErrorReceiveDisabledBody,
      );
    case KdErrorCode.secondScreenDisplayFailed:
      return SecondErrorInfo(
        icon: Icons.monitor_outlined,
        tone: KdTone.warning,
        title: l.secondErrorDisplayFailedTitle,
        body: l.secondErrorDisplayFailedBody,
      );
    case KdErrorCode.secondScreenRejected:
      return SecondErrorInfo(
        icon: Icons.front_hand_outlined,
        tone: KdTone.warning,
        title: l.secondErrorRejectedTitle,
        body: l.secondErrorRejectedBody,
      );
    case KdErrorCode.nearAppClosed:
      return SecondErrorInfo(
        icon: Icons.desktop_access_disabled_rounded,
        tone: KdTone.warning,
        title: l.nearAppClosedTitle,
        body: l.nearAppClosedBody,
      );
    case KdErrorCode.secondScreenUnsupported:
      return SecondErrorInfo(
        icon: Icons.do_not_disturb_on_outlined,
        tone: KdTone.neutral,
        title: l.secondErrorUnsupportedTitle,
        body: l.secondErrorUnsupportedBody,
        retryable: false,
      );
    default:
      final info = describeConnectError(
        l,
        error is KdError ? error : const KdError('unknown'),
        peerId: peer,
      );
      return SecondErrorInfo(
        icon: info.icon,
        tone: info.tone,
        title: info.title,
        body: info.body,
        hint: info.hint,
        retryable: info.retryable,
      );
  }
}

/// What to tell about a computer that cannot host a second screen.
@immutable
class HostSupportInfo {
  const HostSupportInfo({
    required this.icon,
    required this.tone,
    required this.title,
    required this.body,
    this.opensSettings = false,
    this.settingsItem,
    this.installsDriver = false,
  });

  final IconData icon;
  final KdTone tone;
  final String title;
  final String body;

  /// What to do is in Settings, so the card offers to go there.
  final bool opensSettings;

  /// The setting that is the step, when it is one: Settings open at it.
  final SettingsItem? settingsItem;

  /// What to do is to install the virtual display driver, so the card offers to.
  final bool installsDriver;
}

/// The explanation for [reason] and the step after it. For a missing driver, [driver] says
/// whether there is one to install: with none (a portable copy, or a setup that is not whole)
/// the step is to install KubeDesk first.
HostSupportInfo describeHostSupport(
  AppLocalizations l,
  String? reason, {
  VirtualDisplayDriverState? driver,
}) => switch (reason) {
  KdErrorCode.remoteSession => HostSupportInfo(
    icon: Icons.desktop_windows_outlined,
    tone: KdTone.warning,
    title: l.secondSupportRemoteSessionTitle,
    body: l.secondSupportRemoteSessionBody,
  ),
  'noDriver' => switch (driver) {
    // The driver is not there as far as second screens can tell, and it can be installed. A
    // state that says installed is a moment behind the support (or the other way round), and
    // the next poll settles it.
    VirtualDisplayDriverState.notInstalled ||
    VirtualDisplayDriverState.installed ||
    VirtualDisplayDriverState.busy => HostSupportInfo(
      icon: Icons.memory_rounded,
      tone: KdTone.warning,
      title: l.secondSupportNoDriverTitle,
      body: l.secondSupportNoDriverBody,
      installsDriver: true,
    ),
    null || VirtualDisplayDriverState.unavailable => HostSupportInfo(
      icon: Icons.memory_rounded,
      tone: KdTone.warning,
      title: l.secondSupportNoDriverTitle,
      body: l.secondSupportNoDriverUnavailableBody,
    ),
  },
  'osTooOld' => HostSupportInfo(
    icon: Icons.system_update_alt_rounded,
    tone: KdTone.warning,
    title: l.secondSupportOsTooOldTitle,
    body: l.secondSupportOsTooOldBody,
  ),
  'disabledInSettings' => HostSupportInfo(
    icon: Icons.toggle_off_outlined,
    tone: KdTone.warning,
    title: l.secondSupportDisabledTitle,
    body: l.secondSupportDisabledBody,
    opensSettings: true,
    settingsItem: SettingsItem.remoteVirtualDisplays,
  ),
  'policyDenied' => HostSupportInfo(
    icon: Icons.policy_outlined,
    tone: KdTone.danger,
    title: l.secondSupportPolicyTitle,
    body: l.secondSupportPolicyBody,
  ),
  _ => HostSupportInfo(
    icon: Icons.info_outline_rounded,
    tone: KdTone.neutral,
    title: l.secondSupportPlatformTitle,
    body: l.secondSupportPlatformBody,
  ),
};
