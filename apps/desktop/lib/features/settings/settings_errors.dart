import 'package:flutter/services.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';
import 'unattended_background.dart' show backgroundAgentName;

/// A message for a failed settings operation, including any host service diagnostic.
String settingsErrorText(AppLocalizations l, Object error) {
  if (error is HostServiceChangeException) return hostServiceChangeText(l, error.result);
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

/// Explains the outcome of changing the background service.
String hostServiceChangeText(AppLocalizations l, HostServiceChangeResult result) =>
    switch (result.status) {
      HostServiceChangeStatus.enabled => l.hostServiceRunning,
      HostServiceChangeStatus.disabled => l.hostServiceStopped,
      HostServiceChangeStatus.requiresApproval => l.settingsUnattendedBackgroundNeedsApproval(
        backgroundAgentName(),
      ),
      HostServiceChangeStatus.requiresTrustedServer => l.settingsUnattendedBackgroundNeedsServer,
      HostServiceChangeStatus.failed => l.settingsUnattendedBackgroundFailed(
        _hostServiceErrorText(l, result.error),
      ),
    };

String _hostServiceErrorText(AppLocalizations l, Object? error) {
  if (error is PlatformException) {
    final message = error.message ?? error.code;
    if (error.details case {'domain': final String domain, 'code': final int code}) {
      return '$message ($domain $code)';
    }
    return message;
  }
  if (error is KdError) {
    if (isSettingsGateError(error)) return settingsErrorText(l, error);
    return error.message.isEmpty ? error.code : error.message;
  }
  return error?.toString() ?? l.settingsErrGeneric;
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
