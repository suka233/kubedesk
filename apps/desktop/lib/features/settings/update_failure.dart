import '../../l10n/l10n.dart';

/// What to tell about a failed update: one plain sentence, and the text the
/// updater reported for whoever looks into it.
class UpdateFailure {
  const UpdateFailure({required this.message, required this.detail});

  /// The reason in the person's own words. Never empty.
  final String message;

  /// The updater's own text without the error wrapper. Empty when there is none.
  final String detail;
}

final _wrapped = RegExp(r'^KdError\(\w+(?:: (.*))?\)$', dotAll: true);

/// The updater reports a failure as one string. This picks the sentence that
/// fits the cause when it can tell, and a general one otherwise; the string
/// itself stays available as [UpdateFailure.detail].
UpdateFailure describeUpdateFailure(AppLocalizations l, String raw) {
  final wrapped = _wrapped.firstMatch(raw.trim());
  final detail = (wrapped == null ? raw : wrapped.group(1) ?? '').trim();
  final text = detail.toLowerCase();
  bool has(List<String> needles) => needles.any(text.contains);
  final message = has(const ['no space left', 'os error 28', 'disk full', 'not enough space'])
      ? l.updateFailDisk
      : has(const ['cancel', 'access is denied', 'permission denied', 'os error 1223'])
      ? l.updateFailDenied
      : has(const ['sha-256', 'signature', 'does not match', 'hash mismatch'])
      ? l.updateFailVerify
      : has(const [
          'stalled',
          'error sending request',
          'timed out',
          'timeout',
          'connect error',
          'connection refused',
          'connection reset',
          'dns',
          'proxy',
          'network',
          'unreachable',
          'tls',
          'http status',
        ])
      ? l.updateFailNetwork
      : l.updateFailGeneric;
  return UpdateFailure(message: message, detail: detail);
}
