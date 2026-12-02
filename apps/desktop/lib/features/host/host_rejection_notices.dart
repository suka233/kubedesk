import 'package:flutter/foundation.dart';
import 'package:kd_bridge/kd_bridge.dart';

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
      next.at.difference(at).abs() <= HostRejectionNotices.mergeWindow;

  HostRejectionNotice merged(HostRejection next) => HostRejectionNotice(
    code: code,
    sources: {...sources, _clean(next.sourceAddress)},
    at: next.at.isAfter(at) ? next.at : at,
    count: count + 1,
  );

  static HostRejectionNotice of(HostRejection rejection) => HostRejectionNotice(
    code: rejection.code,
    sources: {_clean(rejection.sourceAddress)},
    at: rejection.at,
  );

  static String? _clean(String? address) {
    final text = address?.trim();
    return text == null || text.isEmpty ? null : text;
  }
}

/// The latest refused connection attempt, kept until it is dismissed or
/// replaced. Failed authentications that follow each other merge into one
/// notice with a count, so a password guesser cannot flood the window. One per
/// client, shared by the bars of every window.
///
/// Depends on the optional [HostPanel] of the client; without it nothing is
/// tracked.
class HostRejectionNotices extends ChangeNotifier {
  HostRejectionNotices._(this.client) {
    // The stream ends with the client; nothing else has to cancel it.
    client.hostPanel?.hostRejections.listen(_onRejection);
  }

  static final Expando<HostRejectionNotices> _all = Expando('HostRejectionNotices');

  /// The shared instance of [client], created on first use.
  static HostRejectionNotices of(KubeDeskClient client) =>
      _all[client] ??= HostRejectionNotices._(client);

  /// Failed authentications further apart than this are separate notices.
  static const Duration mergeWindow = Duration(minutes: 10);

  final KubeDeskClient client;
  HostRejectionNotice? _current;

  /// The notice to show, or null.
  HostRejectionNotice? get current => _current;

  void dismiss() {
    if (_current == null) return;
    _current = null;
    notifyListeners();
  }

  void _onRejection(HostRejection rejection) {
    final shown = _current;
    _current = shown != null && shown.absorbs(rejection)
        ? shown.merged(rejection)
        : HostRejectionNotice.of(rejection);
    notifyListeners();
  }
}
