import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// Plain-language description of a failed connection attempt.
@immutable
class ConnectErrorInfo {
  const ConnectErrorInfo({
    required this.code,
    required this.tone,
    required this.icon,
    required this.title,
    required this.body,
    required this.hint,
    required this.retryable,
    this.reasonCode,
    this.message = '',
  });

  /// The [KdErrorCode] (or whatever the core reported).
  final String code;
  final KdTone tone;
  final IconData icon;

  /// What happened, in a few words.
  final String title;

  /// A sentence of explanation.
  final String body;

  /// What the user can do next.
  final String hint;

  /// Whether running the same request again can make sense.
  final bool retryable;

  /// What the core reported besides [code], for the details that can be folded
  /// away on the error card: the more specific cause, and its own wording.
  final String? reasonCode;
  final String message;

  /// The same description, carrying what [error] reported.
  ConnectErrorInfo withDetail(KdError error) => ConnectErrorInfo(
    code: code,
    tone: tone,
    icon: icon,
    title: title,
    body: body,
    hint: hint,
    retryable: retryable,
    reasonCode: error.reasonCode,
    message: error.message,
  );
}

/// Maps a [KdError] to the texts and tone shown to the user.
///
/// [peerId] is the device the user tried to reach. [passwordSupplied] tells a
/// first "password required" apart from "wrong password".
ConnectErrorInfo describeConnectError(
  AppLocalizations l,
  KdError error, {
  required String peerId,
  bool passwordSupplied = false,
}) => _describe(l, error, peerId: peerId, passwordSupplied: passwordSupplied).withDetail(error);

/// Why a connection that only forwards a port was refused, and where that is changed.
ConnectErrorInfo describeForwardingDenied(AppLocalizations l) => ConnectErrorInfo(
  code: KdErrorCode.permissionDenied,
  tone: KdTone.warning,
  icon: Icons.connected_tv_rounded,
  title: l.rdpDeniedTitle,
  body: l.rdpDeniedBody,
  hint: l.rdpDeniedHint,
  retryable: false,
);

ConnectErrorInfo _describe(
  AppLocalizations l,
  KdError error, {
  required String peerId,
  required bool passwordSupplied,
}) {
  switch (error.code) {
    case KdErrorCode.offline:
      return ConnectErrorInfo(
        code: error.code,
        tone: KdTone.warning,
        icon: Icons.power_off_outlined,
        title: l.connectOfflineTitle,
        body: l.connectOfflineBody(peerId),
        hint: l.connectOfflineHint,
        retryable: true,
      );
    case KdErrorCode.notFound:
      return ConnectErrorInfo(
        code: error.code,
        tone: KdTone.warning,
        icon: Icons.search_off_rounded,
        title: l.connectNotFoundTitle,
        body: l.connectNotFoundBody(peerId),
        hint: l.connectNotFoundHint,
        retryable: false,
      );
    case KdErrorCode.wrongPassword:
      return ConnectErrorInfo(
        code: error.code,
        tone: KdTone.accent,
        icon: Icons.lock_outline_rounded,
        title: passwordSupplied ? l.connectWrongPasswordRetryTitle : l.connectWrongPasswordTitle,
        body: l.connectWrongPasswordBody(peerId),
        hint: l.connectWrongPasswordHint,
        retryable: true,
      );
    case KdErrorCode.rejected:
      return ConnectErrorInfo(
        code: error.code,
        tone: KdTone.warning,
        icon: Icons.block_rounded,
        title: l.connectRejectedTitle,
        body: l.connectRejectedBody(peerId),
        hint: l.connectRejectedHint,
        retryable: true,
      );
    case KdErrorCode.linuxWaylandSignIn:
      return ConnectErrorInfo(
        code: error.code,
        tone: KdTone.warning,
        icon: Icons.login_rounded,
        title: l.connectLinuxWaylandSignInTitle,
        body: l.connectLinuxWaylandSignInBody,
        hint: l.connectLinuxWaylandSignInHint,
        retryable: true,
      );
    case KdErrorCode.linuxTextConsole:
      return ConnectErrorInfo(
        code: error.code,
        tone: KdTone.warning,
        icon: Icons.terminal_rounded,
        title: l.connectLinuxTextConsoleTitle,
        body: l.connectLinuxTextConsoleBody,
        hint: l.connectLinuxTextConsoleHint,
        retryable: true,
      );
    case KdErrorCode.linuxNoGraphicalSession:
      return ConnectErrorInfo(
        code: error.code,
        tone: KdTone.warning,
        icon: Icons.desktop_access_disabled_outlined,
        title: l.connectLinuxNoGraphicalSessionTitle,
        body: l.connectLinuxNoGraphicalSessionBody,
        hint: l.connectLinuxNoGraphicalSessionHint,
        retryable: true,
      );
    case KdErrorCode.linuxDesktopHelperPending:
      // Nothing is wrong: the other side only needs a moment.
      return ConnectErrorInfo(
        code: error.code,
        tone: KdTone.accent,
        icon: Icons.hourglass_top_rounded,
        title: l.connectLinuxDesktopHelperPendingTitle,
        body: l.connectLinuxDesktopHelperPendingBody,
        hint: l.connectLinuxDesktopHelperPendingHint,
        retryable: true,
      );
    case KdErrorCode.linuxDesktopConfirmationUnavailable:
      return ConnectErrorInfo(
        code: error.code,
        tone: KdTone.warning,
        icon: Icons.lock_clock_outlined,
        title: l.connectLinuxConfirmationUnavailableTitle,
        body: l.connectLinuxConfirmationUnavailableBody,
        hint: l.connectLinuxConfirmationUnavailableHint,
        retryable: true,
      );
    case KdErrorCode.pendingApproval:
      return ConnectErrorInfo(
        code: error.code,
        tone: KdTone.warning,
        icon: Icons.pending_actions_rounded,
        title: l.connectPendingApprovalTitle,
        body: l.connectPendingApprovalBody,
        hint: l.connectPendingApprovalHint,
        retryable: true,
      );
    case KdErrorCode.timeout:
      return ConnectErrorInfo(
        code: error.code,
        tone: KdTone.warning,
        icon: Icons.hourglass_empty_rounded,
        title: l.connectTimeoutTitle,
        body: l.connectTimeoutBody(peerId),
        hint: l.connectTimeoutHint,
        retryable: true,
      );
    case KdErrorCode.peerKeyChanged:
      return ConnectErrorInfo(
        code: error.code,
        tone: KdTone.danger,
        icon: Icons.gpp_maybe_rounded,
        title: l.connectPeerKeyChangedTitle,
        body: l.connectPeerKeyChangedBody(peerId),
        hint: l.connectPeerKeyChangedHint,
        retryable: false,
      );
    case KdErrorCode.serverKeyMismatch:
      return ConnectErrorInfo(
        code: error.code,
        tone: KdTone.danger,
        icon: Icons.gpp_bad_rounded,
        title: l.connectServerKeyTitle,
        body: l.connectServerKeyBody,
        hint: l.connectServerKeyHint,
        retryable: false,
      );
    case KdErrorCode.rateLimited:
      return ConnectErrorInfo(
        code: error.code,
        tone: KdTone.warning,
        icon: Icons.speed_rounded,
        title: l.connectRateLimitedTitle,
        body: l.connectRateLimitedBody(peerId),
        hint: l.connectRateLimitedHint,
        retryable: true,
      );
    case KdErrorCode.blocked:
      return ConnectErrorInfo(
        code: error.code,
        tone: KdTone.warning,
        icon: Icons.do_not_disturb_on_outlined,
        title: l.connectBlockedTitle,
        body: l.connectBlockedBody(peerId),
        hint: l.connectBlockedHint,
        retryable: false,
      );
    case KdErrorCode.serverUnavailable:
      return ConnectErrorInfo(
        code: error.code,
        tone: KdTone.warning,
        icon: Icons.cloud_off_rounded,
        title: l.connectServerUnavailableTitle,
        body: l.connectServerUnavailableBody(peerId),
        hint: l.connectServerUnavailableHint,
        retryable: true,
      );
    case KdErrorCode.network:
      return ConnectErrorInfo(
        code: error.code,
        tone: KdTone.warning,
        icon: Icons.wifi_off_rounded,
        title: l.connectNetworkTitle,
        body: l.connectNetworkBody(peerId),
        hint: l.connectNetworkHint,
        retryable: true,
      );
    default:
      return ConnectErrorInfo(
        code: error.code,
        tone: KdTone.danger,
        icon: Icons.error_outline_rounded,
        title: l.connectUnknownTitle,
        body: l.connectUnknownBody(error.code),
        hint: l.connectUnknownHint,
        retryable: true,
      );
  }
}

/// Like [describeConnectError] for a guest link. A link works once, so a
/// declined attempt is explained but not offered again.
ConnectErrorInfo describeGuestLinkError(
  AppLocalizations l,
  KdError error, {
  required String label,
}) {
  if (error.code == KdErrorCode.guestLinkUnavailable) {
    return ConnectErrorInfo(
      code: error.code,
      tone: KdTone.warning,
      icon: Icons.link_off_rounded,
      title: l.hostShareLink,
      body: l.connectUnknownTitle,
      hint: l.connectGuestRejectedExtra,
      retryable: false,
    ).withDetail(error);
  }
  final info = describeConnectError(l, error, peerId: label);
  final rejected = error.code == KdErrorCode.rejected;
  return ConnectErrorInfo(
    code: info.code,
    tone: info.tone,
    icon: info.icon,
    title: info.title,
    body: rejected ? '${info.body}\n${l.connectGuestRejectedExtra}' : info.body,
    hint: info.hint,
    retryable: info.retryable && !rejected,
    reasonCode: info.reasonCode,
    message: info.message,
  );
}
