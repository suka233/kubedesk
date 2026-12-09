import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';

/// A short, friendly sentence for a failed settings operation. The error's own
/// message is an English diagnostic for logs and is never shown.
String settingsErrorText(AppLocalizations l, Object error) {
  if (error is KdError) {
    switch (error.code) {
      case KdErrorCode.settingsLocked:
        return l.settingsErrLocked;
      case KdErrorCode.wrongPassword:
        return l.settingsErrWrongPin;
      case KdErrorCode.rateLimited:
        return l.settingsErrRateLimited;
      case KdErrorCode.managed:
        return l.settingsErrManaged;
      case KdErrorCode.permissionDenied:
        return l.settingsErrAdminOnly;
      case KdErrorCode.invalidArgument:
        return l.settingsErrInvalid;
      case KdErrorCode.network || KdErrorCode.offline:
        return l.settingsErrNetwork;
    }
  }
  return l.settingsErrGeneric;
}

/// Whether [error] is one of the lock or administrator answers that
/// [settingsErrorText] explains better than the raw error does.
bool isSettingsGateError(Object error) =>
    error is KdError &&
    const {
      KdErrorCode.settingsLocked,
      KdErrorCode.wrongPassword,
      KdErrorCode.rateLimited,
      KdErrorCode.managed,
      KdErrorCode.permissionDenied,
    }.contains(error.code);
