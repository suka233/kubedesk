import 'package:flutter/widgets.dart';
import 'package:kd_bridge/kd_bridge.dart';
import 'package:kd_ui/kd_ui.dart';

import '../../l10n/l10n.dart';

/// Plain-language text for a failed settings change. The error's own message
/// is an English log line and is never shown.
String settingsErrorText(AppLocalizations l, Object error) {
  if (error is! KdError) return l.settingsErrGeneric;
  return switch (error.code) {
    KdErrorCode.settingsLocked => l.settingsErrLocked,
    KdErrorCode.wrongPassword => l.settingsLockWrong,
    KdErrorCode.rateLimited => l.settingsLockRateLimited,
    KdErrorCode.managed => l.settingsErrManaged,
    KdErrorCode.invalidArgument => l.settingsErrInvalid,
    KdErrorCode.network => l.settingsErrNetwork,
    KdErrorCode.offline => l.settingsErrOffline,
    _ => l.settingsErrGeneric,
  };
}

/// Tells the user why a change did not go through.
void showSettingsError(BuildContext context, Object error) {
  showKdToast(context, settingsErrorText(context.l10n, error), tone: KdTone.danger);
}
