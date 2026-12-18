import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// What to tell about a cast that could not start: a title, a sentence on what to do, and the
/// look of the message.
@immutable
class CastErrorInfo {
  const CastErrorInfo({
    required this.icon,
    required this.tone,
    required this.title,
    required this.body,
    this.codeRelated = false,
  });

  final IconData icon;
  final KdTone tone;
  final String title;
  final String body;

  /// The fix is a new cast code, so the page offers to type one again.
  final bool codeRelated;
}

/// Why a cast did not start or came to an end, for [error] (what a failed attempt throws): the
/// same causes the end of a cast that was going on reports, so that both read alike.
CastEndReason castReasonOfError(Object error) => error is KdError
    ? CastSendingState(CastSendingPhase.ended, reason: error.code).endReason ??
          CastEndReason.unknown
    : CastEndReason.unknown;

/// The message for [error]: one of the reasons a cast does not start, or a general one.
CastErrorInfo describeCastError(AppLocalizations l, Object error) =>
    describeCastReason(l, castReasonOfError(error));

/// The message for a cast that ended, or did not start, for [reason].
CastErrorInfo describeCastReason(AppLocalizations l, CastEndReason reason) => switch (reason) {
  CastEndReason.codeWrong => CastErrorInfo(
    icon: Icons.pin_outlined,
    tone: KdTone.warning,
    title: l.castErrorCodeWrongTitle,
    body: l.castErrorCodeWrongBody,
    codeRelated: true,
  ),
  CastEndReason.codeExpired => CastErrorInfo(
    icon: Icons.timer_off_outlined,
    tone: KdTone.warning,
    title: l.castErrorCodeExpiredTitle,
    body: l.castErrorCodeExpiredBody,
    codeRelated: true,
  ),
  CastEndReason.rejected => CastErrorInfo(
    icon: Icons.front_hand_outlined,
    tone: KdTone.warning,
    title: l.castErrorRejectedTitle,
    body: l.castErrorRejectedBody,
  ),
  CastEndReason.busy => CastErrorInfo(
    icon: Icons.hourglass_top_rounded,
    tone: KdTone.warning,
    title: l.castErrorBusyTitle,
    body: l.castErrorBusyBody,
  ),
  CastEndReason.receiveDisabled => CastErrorInfo(
    icon: Icons.toggle_off_outlined,
    tone: KdTone.warning,
    title: l.castErrorReceiveDisabledTitle,
    body: l.castErrorReceiveDisabledBody,
  ),
  CastEndReason.unsupported => CastErrorInfo(
    icon: Icons.do_not_disturb_on_outlined,
    tone: KdTone.neutral,
    title: l.castErrorUnsupportedTitle,
    body: l.castErrorUnsupportedBody,
  ),
  CastEndReason.policyDenied => CastErrorInfo(
    icon: Icons.policy_outlined,
    tone: KdTone.danger,
    title: l.castErrorPolicyTitle,
    body: l.castErrorPolicyBody,
  ),
  CastEndReason.appClosed => CastErrorInfo(
    icon: Icons.desktop_access_disabled_rounded,
    tone: KdTone.warning,
    title: l.nearAppClosedTitle,
    body: l.nearAppClosedBody,
  ),
  CastEndReason.replaced => CastErrorInfo(
    icon: Icons.swap_horiz_rounded,
    tone: KdTone.warning,
    title: l.castErrorReplacedTitle,
    body: l.castErrorReplacedBody,
  ),
  CastEndReason.unreachable || CastEndReason.network => CastErrorInfo(
    icon: Icons.wifi_off_rounded,
    tone: KdTone.danger,
    title: l.castErrorUnreachableTitle,
    body: l.castErrorUnreachableBody,
  ),
  _ => CastErrorInfo(
    icon: Icons.error_outline_rounded,
    tone: KdTone.danger,
    title: l.castErrorUnknownTitle,
    body: l.castErrorUnknownBody,
  ),
};

/// The reasons that have a message of their own on the page that tells why a cast did not
/// start, as opposed to the one line about a cast that was showing.
const Set<CastEndReason> kCastFailureReasons = {
  CastEndReason.codeWrong,
  CastEndReason.codeExpired,
  CastEndReason.rejected,
  CastEndReason.busy,
  CastEndReason.receiveDisabled,
  CastEndReason.unsupported,
  CastEndReason.policyDenied,
  CastEndReason.appClosed,
  CastEndReason.replaced,
  CastEndReason.unreachable,
};

/// One line on how a cast that was showing came to an end.
///
/// A [broadcast] is what an iPhone or iPad sends through the system: stopping it from Control
/// Center ends it the same way the other device closing it does, so it is not said who stopped it.
String castEndedText(AppLocalizations l, CastEndReason? reason, {bool broadcast = false}) =>
    switch (reason) {
      CastEndReason.localStop => l.castEndedLocal,
      CastEndReason.remoteStop when broadcast => l.castEndedBroadcast,
      CastEndReason.remoteStop => l.castEndedRemote,
      CastEndReason.replaced => l.castEndedReplaced,
      CastEndReason.rejected => l.castErrorRejectedTitle,
      CastEndReason.busy => l.castErrorBusyTitle,
      CastEndReason.receiveDisabled => l.castErrorReceiveDisabledTitle,
      CastEndReason.policyDenied => l.castErrorPolicyTitle,
      CastEndReason.unreachable => l.castErrorUnreachableTitle,
      CastEndReason.appClosed => l.nearAppClosedTitle,
      _ => l.castEndedOther,
    };

/// The platform of a device named by the wire name that a cast target carries.
DevicePlatform castPlatform(String name) => DevicePlatform.fromName(name) ?? DevicePlatform.unknown;
