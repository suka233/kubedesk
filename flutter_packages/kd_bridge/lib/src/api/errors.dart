/// Error codes carried by [KdError.code].
abstract final class KdErrorCode {
  static const castCodeWrong = 'castCodeWrong';
  static const castCodeExpired = 'castCodeExpired';
  static const castRejected = 'castRejected';
  static const castBusy = 'castBusy';
  static const castReceiveDisabled = 'castReceiveDisabled';
  static const castUnsupported = 'castUnsupported';
  static const castPolicyDenied = 'castPolicyDenied';
  static const secondScreenUnsupported = 'secondScreenUnsupported';
  static const secondScreenNoDriver = 'secondScreenNoDriver';
  static const secondScreenDisabled = 'secondScreenDisabled';
  static const secondScreenPolicyDenied = 'secondScreenPolicyDenied';
  static const secondScreenBusy = 'secondScreenBusy';
  static const secondScreenDisplayFailed = 'secondScreenDisplayFailed';
  static const secondScreenRejected = 'secondScreenRejected';
  static const virtualDisplayUnavailable = 'virtualDisplayUnavailable';
  static const virtualDisplayCertificateDenied = 'virtualDisplayCertificateDenied';
  static const virtualDisplayInstallFailed = 'virtualDisplayInstallFailed';
  static const virtualDisplayRemoveFailed = 'virtualDisplayRemoveFailed';
  static const castUnreachable = 'castUnreachable';
  static const nearAppClosed = 'nearAppClosed';
  static const remoteSession = 'remoteSession';

  /// A field value is invalid.
  static const invalidArgument = 'invalid_argument';

  /// The user dismissed an operating system confirmation.
  static const cancelled = 'cancelled';

  /// The opened file has no readable installer resource for this product.
  static const unrecognizedInstaller = 'unrecognized_installer';

  /// Protected settings need local PIN verification.
  static const settingsLocked = 'settings_locked';

  /// The administrator fixed this field.
  static const managed = 'managed';

  /// Another device owns this ID.
  static const idTaken = 'id_taken';

  /// The peer is not online.
  static const offline = 'offline';

  /// The client's configured server is unreachable.
  static const serverUnavailable = 'server_unavailable';

  /// No device is registered under the requested ID.
  static const notFound = 'not_found';

  /// The guest link is invalid, expired or already used.
  static const guestLinkUnavailable = 'guest_link_unavailable';

  /// A password is required or the supplied one was wrong.
  static const wrongPassword = 'wrong_password';

  /// The locally saved fixed password was rejected and removed.
  static const savedPasswordRejected = 'saved_password_rejected';

  /// The peer user declined the request.
  static const rejected = 'rejected';

  static const kvmNeedsDirect = 'kvmNeedsDirect';
  static const kvmPermissionMissing = 'kvmPermissionMissing';
  static const kvmAccessibilityMissing = 'kvmAccessibilityMissing';
  static const kvmDesktopUnavailable = 'kvmDesktopUnavailable';
  static const kvmAlreadyGrouped = 'kvmAlreadyGrouped';
  static const kvmJoinUnavailable = 'kvmJoinUnavailable';
  static const kvmInviteDeclined = 'kvmInviteDeclined';
  static const kvmRejected = 'kvmRejected';
  static const kvmUnsupported = 'kvmUnsupported';
  static const kvmPolicyDenied = 'kvmPolicyDenied';
  static const kvmGroupFull = 'kvmGroupFull';

  /// The service cannot share the Wayland sign-in screen.
  static const linuxWaylandSignIn = 'linux_wayland_sign_in';

  /// The host is on a Linux text console.
  static const linuxTextConsole = 'linux_text_console';

  /// The host has no available graphical session.
  static const linuxNoGraphicalSession = 'linux_no_graphical_session';

  /// The service is waiting for its desktop helper.
  static const linuxDesktopHelperPending = 'linux_desktop_helper_pending';

  /// The locked desktop or sign-in screen cannot confirm the connection.
  static const linuxDesktopConfirmationUnavailable = 'linux_desktop_confirmation_unavailable';

  /// The target device is waiting for a server administrator to approve its registration.
  static const pendingApproval = 'pending_approval';

  /// The peer did not answer in time.
  static const timeout = 'timeout';

  /// The peer's identity key differs from the one seen before. The caller must
  /// show a warning and retry with [ConnectRequest.acceptNewPeerKey] set.
  static const peerKeyChanged = 'peer_key_changed';

  /// The server's identity key differs from the pinned one.
  static const serverKeyMismatch = 'server_key_mismatch';

  /// The server protocol is incompatible with the client.
  static const serverProtocolIncompatible = 'server_protocol_incompatible';

  /// The server refused the local device identity.
  static const invalidDeviceKey = 'invalid_device_key';

  /// Too many attempts; try again later.
  static const rateLimited = 'rate_limited';

  /// The server disabled this device, its network or the target device.
  static const blocked = 'blocked';

  /// Sign-in needs a fresh verification image and answer.
  static const captchaRequired = 'captcha_required';

  /// Sign-in is temporarily blocked. See [KdError.retryAfter].
  static const loginLocked = 'login_locked';

  /// A network failure that does not fit a more specific code.
  static const network = 'network';

  /// A file operation target already exists (file transfer calls only).
  static const exists = 'exists';

  /// Current host or server grants do not permit a feature operation.
  static const permissionDenied = 'permission_denied';

  /// A host-wide action requires control of that desktop.
  static const controlRequired = 'control_required';

  /// The host's disconnect count changed after the power confirmation was prepared.
  static const confirmationChanged = 'confirmation_changed';

  /// The selected desktop has no active group voice call.
  static const noActiveGroupVoice = 'no_active_group_voice';

  /// The scanned QR code is not one this application understands.
  static const invalidQr = 'invalid_qr';

  /// The scanned QR code has expired; show a fresh one and scan again.
  static const qrExpired = 'qr_expired';

  /// Administrator QR decisions require an allowed network sign-in or two-step verification.
  static const qrApproverUntrusted = 'qr_approver_untrusted';

  /// This app has no signed-in account to approve a web sign-in with.
  static const notSignedIn = 'not_signed_in';

  /// The person at the host ended the session (disconnect button or tray).
  static const disconnectedByHost = 'disconnected_by_host';

  /// Another controller of the same computer ended the session.
  static const disconnectedByParticipant = 'disconnected_by_participant';

  /// The host app or service quit, or the host machine is shutting down.
  static const hostShutdown = 'host_shutdown';

  /// The controller was away for so long that the host gave the session up.
  static const connectionLost = 'connection_lost';

  /// The authenticated host no longer has the session to resume. It did not say why.
  static const peerSessionLost = 'peer_session_lost';

  /// The selected Windows login ended or was replaced.
  static const windowsSessionEnded = 'windows_session_ended';

  /// The server or an administrator policy ended the session.
  static const endedByPolicy = 'ended_by_policy';

  /// The host ended the session after the configured period of inactivity.
  static const idleTimeout = 'idle_timeout';

  /// Connection errors with dedicated interface text.
  static const all = <String>[
    offline,
    notFound,
    wrongPassword,
    rejected,
    timeout,
    peerKeyChanged,
    serverKeyMismatch,
    rateLimited,
    network,
  ];
}

/// Failure reported by the core. [code] is machine readable (see
/// [KdErrorCode]); [message] is a short English diagnostic for logs only.
class KdError implements Exception {
  const KdError(this.code, [this.message = '']) : reasonCode = null, retryAfter = null;
  const KdError.withReason(this.code, this.reasonCode, [this.message = '']) : retryAfter = null;
  const KdError.withRetryAfter(this.code, this.retryAfter, [this.message = '']) : reasonCode = null;

  final String code;
  final String message;

  /// Stable detail code for errors that have a more specific cause.
  final String? reasonCode;

  /// Seconds to wait before retrying, if the server provided a cooldown.
  final int? retryAfter;

  @override
  String toString() => 'KdError($code${message.isEmpty ? '' : ': $message'})';
}
