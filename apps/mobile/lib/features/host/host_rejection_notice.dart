import 'package:flutter/material.dart';
import 'package:kd_bridge/kd_bridge.dart';

import '../../l10n/l10n.dart';

/// One refused connection attempt, or a run of refused authentications that
/// is shown as one.
@immutable
class HostRejectionNotice {
  const HostRejectionNotice({
    required this.code,
    required this.sources,
    required this.at,
    this.count = 1,
  });

  factory HostRejectionNotice.of(HostRejection rejection) => HostRejectionNotice(
    code: rejection.code,
    sources: {_clean(rejection.sourceAddress)},
    at: rejection.at,
  );

  /// Failed authentications further apart than this are separate notices.
  static const Duration mergeWindow = Duration(minutes: 10);

  /// A code of [HostRejectionCode]; any other text is shown in general words.
  final String code;

  /// Where the attempts came from; null stands for an attempt whose source the
  /// host could not tell.
  final Set<String?> sources;

  /// When the latest attempt was refused.
  final DateTime at;

  /// How many attempts this notice stands for.
  final int count;

  /// The one address every attempt came from, or null when it is unknown or
  /// the attempts came from several places.
  String? get address => sources.length == 1 ? sources.first : null;

  /// Whether [next], the following refusal, belongs to this notice: only runs
  /// of failed authentications merge, and only while they keep coming.
  bool absorbs(HostRejection next) =>
      code == HostRejectionCode.authenticationFailed &&
      next.code == code &&
      next.at.difference(at).abs() <= mergeWindow;

  HostRejectionNotice merged(HostRejection next) => HostRejectionNotice(
    code: code,
    sources: {...sources, _clean(next.sourceAddress)},
    at: next.at.isAfter(at) ? next.at : at,
    count: count + 1,
  );

  static String? _clean(String? address) {
    final text = address?.trim();
    return text == null || text.isEmpty ? null : text;
  }
}

/// The sentence for a refusal; the address is left out when it is not known.
String hostRejectionText(AppLocalizations l, HostRejectionNotice notice) {
  final address = notice.address;
  return switch (notice.code) {
    HostRejectionCode.ipNotAllowed =>
      address == null ? l.hostRejectIp : l.hostRejectIpFrom(address),
    HostRejectionCode.connectionLimit =>
      address == null ? l.hostRejectLimit : l.hostRejectLimitFrom(address),
    HostRejectionCode.permissionDenied =>
      address == null ? l.hostRejectDenied : l.hostRejectDeniedFrom(address),
    HostRejectionCode.approvalTimeout =>
      address == null ? l.hostRejectTimeout : l.hostRejectTimeoutFrom(address),
    HostRejectionCode.authenticationFailed =>
      notice.count > 1
          ? (address == null
                ? l.hostRejectAuthMany(notice.count)
                : l.hostRejectAuthManyFrom(address, notice.count))
          : (address == null ? l.hostRejectAuth : l.hostRejectAuthFrom(address)),
    _ => address == null ? l.hostRejectOther : l.hostRejectOtherFrom(address),
  };
}

IconData hostRejectionIcon(String code) => switch (code) {
  HostRejectionCode.ipNotAllowed => Icons.shield_outlined,
  HostRejectionCode.connectionLimit => Icons.group_off_outlined,
  HostRejectionCode.approvalTimeout => Icons.timer_off_outlined,
  HostRejectionCode.authenticationFailed => Icons.key_off_outlined,
  _ => Icons.block_rounded,
};
