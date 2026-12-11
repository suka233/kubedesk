import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';

/// Something the person can do about a failed update, beyond trying again.
enum UpdateFailureAction {
  /// The network proxy settings: the usual cause of a server that cannot be reached.
  proxySettings,
}

/// What to tell about a failed update: what happened, what to try, and the text
/// the updater reported for whoever looks into it.
class UpdateFailure {
  const UpdateFailure({
    required this.message,
    required this.advice,
    required this.detail,
    this.action,
  });

  /// What happened, in the person's own words. Never empty.
  final String message;

  /// What to try next. Never empty.
  final String advice;

  /// The updater's original diagnostic.
  final String detail;

  /// A place to go, when one helps with this kind of failure.
  final UpdateFailureAction? action;
}

/// Chooses localized copy from the updater's failure code.
UpdateFailure describeUpdateFailure(
  AppLocalizations l,
  UpdateErrorKind? kind, [
  String detail = '',
]) {
  final (message, advice) = switch (kind) {
    UpdateErrorKind.network => (l.updateFailNetwork, l.updateFailNetworkAdvice),
    UpdateErrorKind.verification => (l.updateFailVerify, l.updateFailVerifyAdvice),
    UpdateErrorKind.disk => (l.updateFailDisk, l.updateFailDiskAdvice),
    UpdateErrorKind.denied => (l.updateFailDenied, l.updateFailDeniedAdvice),
    UpdateErrorKind.serviceUnavailable => (l.updateFailService, l.updateFailServiceAdvice),
    UpdateErrorKind.other || null => (l.updateFailGeneric, l.updateFailGenericAdvice),
  };
  return UpdateFailure(
    message: message,
    advice: advice,
    detail: detail,
    action: kind == UpdateErrorKind.network ? UpdateFailureAction.proxySettings : null,
  );
}
