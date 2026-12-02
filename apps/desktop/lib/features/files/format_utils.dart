import 'package:intl/intl.dart';

import '../../l10n/l10n.dart';

final DateFormat _dateTime = DateFormat('yyyy-MM-dd HH:mm');
final DateFormat _dateOnly = DateFormat('yyyy-MM-dd');

/// `2026-11-16 09:30`, in the local time zone.
String formatModified(DateTime t) => _dateTime.format(t.toLocal());

/// `2026-11-16`, in the local time zone.
String formatDay(DateTime t) => _dateOnly.format(t.toLocal());

/// Human duration such as `8 s`, `2 min 5 s` or `1 h 3 min`.
String formatDuration(AppLocalizations l10n, Duration d) {
  final total = d.inSeconds < 1 ? 1 : d.inSeconds;
  if (total < 60) return l10n.filesDurationS(total);
  if (total < 3600) return l10n.filesDurationMS(total ~/ 60, total % 60);
  return l10n.filesDurationHM(total ~/ 3600, (total % 3600) ~/ 60);
}
