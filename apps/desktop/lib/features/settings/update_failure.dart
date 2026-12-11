import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';

/// What to tell about a failed update: one plain sentence, and the text the
/// updater reported for whoever looks into it.
class UpdateFailure {
  const UpdateFailure({required this.message, required this.detail});

  /// The reason in the person's own words. Never empty.
  final String message;

  /// The updater's original diagnostic.
  final String detail;
}

/// Chooses localized copy from the updater's failure code.
UpdateFailure describeUpdateFailure(
  AppLocalizations l,
  UpdateErrorKind? kind, [
  String detail = '',
]) => UpdateFailure(
  message: switch (kind) {
    UpdateErrorKind.network => l.updateFailNetwork,
    UpdateErrorKind.verification => l.updateFailVerify,
    UpdateErrorKind.disk => l.updateFailDisk,
    UpdateErrorKind.denied => l.updateFailDenied,
    UpdateErrorKind.serviceUnavailable || UpdateErrorKind.other || null => l.updateFailGeneric,
  },
  detail: detail,
);
