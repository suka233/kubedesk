import 'package:flutter/foundation.dart';

import 'models.dart';

/// What a scanned QR code asks the app to do; see `KubeDeskClient.resolveQr`.
///
/// The text inside the code is defined by the core and the server; the
/// interface never parses it, it only shows the decoded request and asks the
/// user to confirm.
@immutable
sealed class QrAction {
  const QrAction();
}

/// A web page shows a sign-in code and waits for an already signed-in app to
/// approve it.
final class QrWebLogin extends QrAction {
  const QrWebLogin({
    required this.requestId,
    required this.serverAddress,
    required this.clientLabel,
    required this.expiresAt,
    this.accountName,
    this.isAdmin = false,
    this.clientIp,
    this.userAgent,
  });

  /// Identifier to pass to `approveWebLogin` / `rejectWebLogin`.
  final String requestId;

  /// Server the web page belongs to, for display.
  final String serverAddress;

  /// Short description of the browser asking, such as `Chrome on Windows`.
  final String clientLabel;
  final DateTime expiresAt;

  /// Account the page would be signed in as; null when this app has no
  /// signed-in account (approving then fails with `KdErrorCode.notSignedIn`).
  final String? accountName;

  /// Whether the code requests an administrator web sign-in.
  final bool isAdmin;

  /// IP address of the requester, when available.
  final String? clientIp;

  /// Browser User-Agent of the requester, when available.
  final String? userAgent;
}

/// A device offers a one-time connection: scanning its code connects without
/// typing the ID and password.
final class QrConnect extends QrAction {
  const QrConnect({
    required this.peerId,
    required this.peerName,
    required this.platform,
    this.password,
    this.serverAddress,
    this.connectCode = '',
    this.serverFingerprint,
  });

  final String peerId;
  final String peerName;
  final DevicePlatform platform;

  /// One-time code carried by the QR; pass it as `ConnectRequest.password`.
  final String? password;

  /// Server the device is registered on, when the code names one. The
  /// interface warns when it differs from the configured server.
  final String? serverAddress;

  /// One-use server authorization passed as ConnectRequest.connectCode.
  final String connectCode;
  final String? serverFingerprint;
}
