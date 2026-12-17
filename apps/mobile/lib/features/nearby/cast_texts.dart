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

/// The message for [error], one of the seven reasons a cast does not start, or a general one.
CastErrorInfo describeCastError(AppLocalizations l, Object error) {
  final code = error is KdError ? error.code : null;
  return switch (code) {
    KdErrorCode.castCodeWrong => CastErrorInfo(
      icon: Icons.pin_outlined,
      tone: KdTone.warning,
      title: l.castErrorCodeWrongTitle,
      body: l.castErrorCodeWrongBody,
      codeRelated: true,
    ),
    KdErrorCode.castCodeExpired => CastErrorInfo(
      icon: Icons.timer_off_outlined,
      tone: KdTone.warning,
      title: l.castErrorCodeExpiredTitle,
      body: l.castErrorCodeExpiredBody,
      codeRelated: true,
    ),
    KdErrorCode.castRejected => CastErrorInfo(
      icon: Icons.front_hand_outlined,
      tone: KdTone.warning,
      title: l.castErrorRejectedTitle,
      body: l.castErrorRejectedBody,
    ),
    KdErrorCode.castBusy => CastErrorInfo(
      icon: Icons.hourglass_top_rounded,
      tone: KdTone.warning,
      title: l.castErrorBusyTitle,
      body: l.castErrorBusyBody,
    ),
    KdErrorCode.castUnsupported => CastErrorInfo(
      icon: Icons.do_not_disturb_on_outlined,
      tone: KdTone.neutral,
      title: l.castErrorUnsupportedTitle,
      body: l.castErrorUnsupportedBody,
    ),
    KdErrorCode.castPolicyDenied => CastErrorInfo(
      icon: Icons.policy_outlined,
      tone: KdTone.danger,
      title: l.castErrorPolicyTitle,
      body: l.castErrorPolicyBody,
    ),
    KdErrorCode.nearAppClosed => CastErrorInfo(
      icon: Icons.desktop_access_disabled_rounded,
      tone: KdTone.warning,
      title: l.nearAppClosedTitle,
      body: l.nearAppClosedBody,
    ),
    KdErrorCode.castUnreachable => CastErrorInfo(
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
}

/// The seven reasons a cast does not start or is refused on the way, as the codes that say them.
const Set<String> kCastErrorCodes = {
  KdErrorCode.castCodeWrong,
  KdErrorCode.castCodeExpired,
  KdErrorCode.castRejected,
  KdErrorCode.castBusy,
  KdErrorCode.castUnsupported,
  KdErrorCode.castPolicyDenied,
  KdErrorCode.castUnreachable,
};

/// One line on how a cast that was showing came to an end.
String castEndedText(AppLocalizations l, String? reason) => switch (reason) {
  'local' || 'normal' => l.castEndedLocal,
  'remote' ||
  KdErrorCode.disconnectedByHost ||
  KdErrorCode.hostShutdown ||
  KdErrorCode.endedByPolicy => l.castEndedRemote,
  KdErrorCode.castRejected => l.castErrorRejectedTitle,
  KdErrorCode.castBusy => l.castErrorBusyTitle,
  KdErrorCode.castPolicyDenied => l.castErrorPolicyTitle,
  KdErrorCode.castUnreachable => l.castErrorUnreachableTitle,
  _ => l.castEndedOther,
};

/// The platform of a device named by the wire name that a cast target carries.
DevicePlatform castPlatform(String name) => DevicePlatform.fromName(name) ?? DevicePlatform.unknown;
