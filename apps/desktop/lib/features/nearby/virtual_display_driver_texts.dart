import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';

/// The driver controls of the running client; null where there are none (not Windows, or a
/// client that cannot manage the driver).
VirtualDisplayDriverApi? currentVirtualDisplayDriver() {
  final client = KubeDeskClient.instance;
  return client is VirtualDisplayDriverAccess
      ? (client as VirtualDisplayDriverAccess).virtualDisplayDriver
      : null;
}

/// What to tell about an install or removal that did not work.
class DriverFailureInfo {
  const DriverFailureInfo({
    required this.title,
    required this.body,
    this.logPath,
    this.retryable = true,
  });

  final String title;
  final String body;

  /// Where the installer wrote what happened, when the error says.
  final String? logPath;

  /// Trying again can change the result.
  final bool retryable;
}

/// The path after "Log:" in the message of a driver error, or null when it names none.
String? driverLogPath(String message) {
  final match = RegExp(r'Log:\s*(\S.*)$', dotAll: true).firstMatch(message);
  final path = match?.group(1)?.trim();
  return path == null || path.isEmpty ? null : path;
}

/// What to say about [error] from [VirtualDisplayDriverApi.install] (or [removing]); null when
/// the person only dismissed the Windows prompt, which is a choice, not an error.
DriverFailureInfo? describeDriverFailure(
  AppLocalizations l,
  Object error, {
  required bool removing,
}) {
  final code = error is KdError ? error.code : null;
  final log = error is KdError ? driverLogPath(error.message) : null;
  switch (code) {
    case KdErrorCode.cancelled:
      return null;
    case KdErrorCode.virtualDisplayCertificateDenied:
      return DriverFailureInfo(
        title: l.vddCertificateDeniedTitle,
        body: l.vddCertificateDeniedBody,
        logPath: log,
        // A policy does not change by asking again.
        retryable: false,
      );
    case KdErrorCode.virtualDisplayInstallFailed:
      return DriverFailureInfo(
        title: l.vddInstallFailedTitle,
        body: l.vddInstallFailedBody,
        logPath: log,
      );
    case KdErrorCode.virtualDisplayRemoveFailed:
      return DriverFailureInfo(
        title: l.vddRemoveFailedTitle,
        body: l.vddRemoveFailedBody,
        logPath: log,
      );
    case KdErrorCode.virtualDisplayUnavailable:
      return DriverFailureInfo(
        title: l.vddUnavailableTitle,
        body: l.vddUnavailableBody,
        retryable: false,
      );
    case 'busy':
      return DriverFailureInfo(title: l.vddBusyTitle, body: l.vddBusyBody);
    default:
      return DriverFailureInfo(
        title: removing ? l.vddRemoveFailedTitle : l.vddInstallFailedTitle,
        body: l.vddUnknownBody,
        logPath: log,
      );
  }
}
